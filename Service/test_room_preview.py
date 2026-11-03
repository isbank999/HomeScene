"""Controlled contract tests; no provider transport and no actual AI output."""
import base64
import copy
import io
import json
import tempfile
import unittest
import ssl
import threading
import urllib.request
import urllib.error
from pathlib import Path
from unittest.mock import patch

from PIL import Image
from contract import Failure, canonical, sha, validate_submission
from engine import Engine
from provider import OpenAIProvider
from room_preview import guide, inspection_issues, normalize_image, png, validate_image, validate_inspection
from test_service import fixture, FixtureProvider, uid
from server import CoordinatorHTTPServer, initialize


class BatchFixture(FixtureProvider):
    def __init__(self):
        super().__init__(); self.images=0;self.checks=0
    def pricing(self): return .05,0
    def capability(self):
        return {**super().capability(),'generationMode':'experimental-room-batch'}
    def room_image(self,room,appearance,photos,guide_data,mapping,expected,record):
        self.calls+=1;self.images+=1;record('fixture-room-image')
        return png(Image.new('RGB',(1024,1024),'#be996d')),{'fixture':True},None
    def inspect_room(self,room,photos,guide_data,candidate,expected,record):
        self.calls+=1;self.checks+=1;record('fixture-room-check')
        return report(expected),{'fixture':True},'fixture-check'
    def sprite(self,*args):
        raise AssertionError('Room batch must never call per-object generation')


def report(expected):
    return {'topDown':True,'sameRoomShape':True,'extraMajorObjects':0,'labelsOrGridVisible':False,
            'objects':[{'id':key,'visible':True,'box':box,'appearanceMatchesReferences':True}
                       for key,box in expected.items()]}


def replace_layout(value,layout,photos):
    value=copy.deepcopy(value)
    a,b=canonical(layout),canonical(photos)
    value['inputs'].update(layoutDigest=sha(a),photosDigest=sha(b))
    value['request']['inputDigest']=sha(canonical(value['inputs']))
    value.update(layoutData=base64.b64encode(a).decode(),photosData=base64.b64encode(b).decode())
    return value


class RoomPreviewTests(unittest.TestCase):
    def setUp(self):
        self.folder=tempfile.TemporaryDirectory();self.root=Path(self.folder.name)
        self.provider=BatchFixture();self.engine=Engine(self.root,self.provider)
        self.value,self.photo,self.photo_data=fixture()
        layout,photos,_=validate_submission(self.value)
        item=layout['rooms'][0]['sourceObjects'][0]
        for x,z,category in [(-1,-.5,'table'),(-1,.6,'storage')]:
            other=copy.deepcopy(item);other['id']=uid();other['category']=category
            other['transform'][12]=x;other['transform'][14]=z
            layout['rooms'][0]['sourceObjects'].append(other)
        self.value=replace_layout(self.value,layout,photos)
    def tearDown(self): self.folder.cleanup()
    def prepare(self,value=None):
        value=copy.deepcopy(value or self.value);layout,photos,count=validate_submission(value)
        quote=self.engine.estimate({'inputDigest':value['request']['inputDigest'],'roomCount':len(layout['rooms']),
                'objectCount':count,'photoCount':len(photos),'photoBytes':sum(p['bytes'] for p in photos)})
        value.update(estimateID=quote['id'],acceptedEstimateUSD=quote['estimatedUSD'],
                     consent={'upload':True,'providerProcessing':True,'estimatedUSD':quote['estimatedUSD']})
        self.engine.create(value)
        for photo in photos:self.engine.put_photo(value['request']['id'],photo['id'],self.photo_data)
        self.engine.commit(value['request']['id'])
        return value['request']['id'],quote
    def test_three_furniture_items_need_one_room_image_and_no_sprite_calls(self):
        job,quote=self.prepare();self.assertEqual(quote['objectCount'],3)
        self.assertEqual(quote['imageCount'],1);self.assertEqual(quote['maximumProviderCalls'],3)
        self.assertEqual(quote['estimatedUSD'],.05)
        self.engine.run_next();state=self.engine.status(job)
        self.assertEqual(state['status'],'done');self.assertEqual((state['completed'],state['total']),(3,3))
        self.assertEqual((self.provider.calls,self.provider.images,self.provider.checks),(3,1,1))
        manifest=json.loads(self.engine.artifact(job,'design.json'))
        self.assertEqual(manifest['layout'],validate_submission(self.value)[0])
        self.assertEqual(manifest['assets'],{});self.assertEqual(len(manifest['roomPreviews']),1)
        self.engine.commit(job);self.assertFalse(self.engine.run_next());self.assertEqual(self.provider.calls,3)
    def test_two_rooms_are_composed_in_original_shared_coordinates(self):
        layout,photos,_=validate_submission(self.value)
        other=copy.deepcopy(layout['rooms'][0]);other['id']=uid()
        for vertex in other['plan']['vertices']:vertex['x']+=4
        for item in other['sourceObjects']:item['transform'][12]+=4;item['id']=uid()
        photo=copy.deepcopy(photos[0]);photo.update(id=uid(),roomID=other['id'])
        layout['rooms'].append(other);photos.append(photo)
        value=replace_layout(self.value,layout,photos);job,quote=self.prepare(value)
        self.engine.run_next();self.assertEqual(self.engine.status(job)['status'],'done')
        self.assertEqual((self.provider.images,self.provider.calls),(2,6))
        self.assertEqual((quote['imageCount'],quote['estimatedUSD']),(2,.1))
        output=self.engine.artifact(job,'preview.png')
        with Image.open(io.BytesIO(output)) as image:
            # Shared origin, padding and scale: room centres occupy both halves.
            self.assertEqual(image.getpixel((1020,780)),(190,153,109))
            self.assertEqual(image.getpixel((2920,780)),(190,153,109))
            self.assertEqual(image.getpixel((10,10)),(248,245,239))
    def test_inspection_mismatch_retains_candidate_without_publish_or_retry(self):
        job,_=self.prepare()
        def mismatch(*args):
            value=report(args[-2]);value['objects'][0]['visible']=False
            return value,{},None
        with patch.object(self.provider,'inspect_room',side_effect=mismatch) as inspect:
            self.engine.run_next();self.assertEqual(inspect.call_count,1)
        state=self.engine.status(job);self.assertEqual(state['status'],'failed')
        self.assertEqual(state['error']['code'],'room_preview_mismatch');self.assertIsNone(state['result'])
        assets=self.root/'jobs'/job/'assets'
        self.assertEqual(len(list(assets.glob('*-room.png'))),1)
        self.assertFalse((self.root/'jobs'/job/'preview.png').exists())
        self.assertFalse(self.engine.run_next());self.assertEqual(self.provider.images,1)
    def test_cancel_after_room_image_does_not_start_visual_inspection(self):
        job,_=self.prepare();original=self.provider.room_image
        def finish(*args):
            result=original(*args);self.engine.cancel(job);return result
        with patch.object(self.provider,'room_image',side_effect=finish):self.engine.run_next()
        self.assertEqual(self.engine.status(job)['status'],'cancelled');self.assertEqual(self.provider.checks,0)
    def test_quote_cannot_switch_back_to_per_object_after_consent(self):
        job,_=self.prepare()
        capability={**self.provider.capability(),'generationMode':'experimental-per-object'}
        with patch.object(self.provider,'capability',return_value=capability):self.engine.run_next()
        self.assertEqual(self.engine.status(job)['status'],'failed');self.assertEqual(self.provider.calls,0)
    def test_missing_extra_shifted_and_wrong_style_objects_are_rejected(self):
        room=validate_submission(self.value)[0]['rooms'][0];_,_,expected=guide(room)
        valid=report(expected);self.assertEqual(validate_inspection(room,expected,valid),valid)
        bad=[]
        value=copy.deepcopy(valid);value['objects'].pop();bad.append(value)
        value=copy.deepcopy(valid);value['objects'][0]['box']=[.7,.7,.8,.8];bad.append(value)
        value=copy.deepcopy(valid);value['objects'][0]['appearanceMatchesReferences']=False;bad.append(value)
        value=copy.deepcopy(valid);value['objects'][0]['box'][0]=float('nan');bad.append(value)
        value=copy.deepcopy(valid);value['topDown']=False;bad.append(value)
        value=copy.deepcopy(valid);value['objects'][1]=copy.deepcopy(value['objects'][0]);bad.append(value)
        value=copy.deepcopy(valid);value['extraMajorObjects']=True;bad.append(value)
        for value in bad:
            with self.assertRaises(Failure):validate_inspection(room,expected,value)
    def test_wrong_resolution_and_transparent_room_images_are_rejected(self):
        for image in [Image.new('RGB',(512,512)),Image.new('RGBA',(1024,1024),(0,0,0,0))]:
            with self.assertRaises(Failure):validate_image(png(image))
        validate_image(png(Image.new('RGB',(1024,1024),'#112233')))
    def test_square_jpeg_can_be_normalized_without_stretching_or_cropping(self):
        buffer=io.BytesIO();Image.new('RGB',(1536,1536),'#c5aa86').save(buffer,format='JPEG')
        data,metadata=normalize_image(buffer.getvalue())
        self.assertEqual(metadata,{'format':'JPEG','width':1536,'height':1536})
        validate_image(data)
        with self.assertRaises(Failure):normalize_image(png(Image.new('RGB',(1536,1024))))
    def test_bad_provider_canvas_is_saved_before_rejection_without_a_second_call(self):
        job,_=self.prepare();raw=png(Image.new('RGB',(1536,1024),'#112233'))
        with patch.object(self.provider,'room_image',return_value=(raw,{},None)) as send:self.engine.run_next()
        self.assertEqual(send.call_count,1);self.assertEqual(self.provider.checks,0)
        self.assertEqual(self.engine.status(job)['status'],'failed')
        files=list((self.root/'jobs'/job/'assets').glob('*-candidate.bin'))
        self.assertEqual(len(files),1);self.assertEqual(files[0].read_bytes(),raw)
    def test_batch_estimate_requires_separate_configuration_and_sprite_is_disabled(self):
        env={'HOMESCENE_GENERATION_POLICY':'room_batch_pilot','HOMESCENE_ESTIMATE_ROOM_USD':'.3','HOMESCENE_ESTIMATE_IMAGE_USD':'.75'}
        provider=OpenAIProvider(env);self.assertIsNone(provider.pricing())
        provider.env['HOMESCENE_ESTIMATE_ROOM_BATCH_USD']='.12';self.assertEqual(provider.pricing(),(.12,0))
        with self.assertRaises(Failure):provider.sprite({}, {}, [],lambda _:None)
    def test_room_edit_payload_contains_one_image_request_and_all_furniture(self):
        room=validate_submission(self.value)[0]['rooms'][0];guide_data,mapping,expected=guide(room)
        reference=self.root/'style.png';reference.write_bytes(png(Image.new('RGB',(32,32))))
        provider=OpenAIProvider({'HOMESCENE_GENERATION_POLICY':'room_batch_pilot','HOMESCENE_STYLE_REFERENCE':str(reference)})
        appearance=self.provider.analyze(room,[],lambda _:None)[0]
        result={'data':[{'b64_json':base64.b64encode(png(Image.new('RGB',(1024,1024)))).decode()}]}
        with patch.object(provider,'request',return_value=result) as send:
            provider.room_image(room,appearance,[(self.photo,self.photo_data)],guide_data,mapping,expected,lambda _:None)
            self.assertEqual(send.call_count,1)
            route,payload,_=send.call_args.args;self.assertEqual(route,'images/edits');self.assertEqual(payload['n'],1)
            self.assertEqual(len(payload['images']),3)
            self.assertTrue(all(item['id'] in payload['prompt'] for item in room['sourceObjects']))
    def reject_job(self):
        job,_=self.prepare()
        def mismatch(*args):
            value=report(args[-2]);value['sameRoomShape']=False
            value['objects'][0]['box']=[.7,.7,.8,.8]
            return value,{},None
        with patch.object(self.provider,'inspect_room',side_effect=mismatch):self.engine.run_next()
        return job
    def test_rejected_image_can_be_downloaded_and_reopened_but_never_approved(self):
        job=self.reject_job();status=self.engine.status(job);review=status['review']
        self.assertEqual(review['requestID'],job);self.assertEqual(review['inputDigest'],self.value['request']['inputDigest'])
        self.assertIn('room_shape',[v['code'] for v in review['issues']]);self.assertIn('position',[v['code'] for v in review['issues']])
        data=self.engine.artifact(job,'review.png');self.assertEqual(sha(data),review['imageDigest'])
        self.assertIsNone(status['result'])
        with self.assertRaises(Failure):self.engine.approve(job,{'explicitConfirmation':True})
        with self.assertRaises(Failure):self.engine.artifact(job,'preview.png')
        reopened=Engine(self.root,self.provider);reopened.recover()
        self.assertEqual(reopened.status(job)['review'],review);self.assertFalse(reopened.run_next())
        self.assertEqual(self.provider.images,1)
    def test_corrupt_review_pixels_are_not_downloaded_as_valid_candidate(self):
        job=self.reject_job();review=self.engine.status(job)['review']
        path=self.root/'jobs'/job/'assets'/(review['roomID']+'-room.png')
        path.write_bytes(b'corrupt')
        with self.assertRaises(Failure):self.engine.artifact(job,'review.png')
    def test_completed_then_superseded_plan_is_not_mislabeled_as_rejected_room(self):
        old,_=self.prepare();self.engine.run_next();self.assertIsNone(self.engine.status(old)['review'])
        newer=copy.deepcopy(self.value);newer['request']['id']=uid();self.prepare(newer)
        self.assertEqual(self.engine.status(old)['status'],'superseded');self.assertIsNone(self.engine.status(old)['review'])
        with self.assertRaises(Failure):self.engine.artifact(old,'review.png')
    def test_semantic_guide_uses_analysis_colors_without_moving_the_layout(self):
        room=validate_submission(self.value)[0]['rooms'][0]
        plain,mapping,expected=guide(room)
        appearance=self.provider.analyze(room,[],lambda _:None)[0]
        colored,actual_frame,actual_boxes=guide(room,appearance)
        self.assertEqual((mapping,expected),(actual_frame,actual_boxes));self.assertNotEqual(plain,colored)
        with Image.open(io.BytesIO(colored)) as image:self.assertEqual(image.getpixel((850,750)),(190,153,109))
    def test_plan_preview_returns_png_after_photos_uploaded(self):
        job,_=self.prepare()
        result=self.engine.plan_preview(job)
        self.assertTrue(result.startswith(b'\x89PNG'))
        with Image.open(io.BytesIO(result)) as image:
            self.assertGreater(image.width,0);self.assertGreater(image.height,0)
    def test_plan_preview_uses_fallback_colors_when_photos_not_uploaded(self):
        # Color sampling catches all load errors and falls back gracefully;
        # plan_preview still returns a valid PNG rather than raising.
        value=copy.deepcopy(self.value);layout,photos,count=validate_submission(value)
        quote=self.engine.estimate({'inputDigest':value['request']['inputDigest'],'roomCount':len(layout['rooms']),
            'objectCount':count,'photoCount':len(photos),'photoBytes':sum(p['bytes'] for p in photos)})
        value.update(estimateID=quote['id'],acceptedEstimateUSD=quote['estimatedUSD'],
                     consent={'upload':True,'providerProcessing':True,'estimatedUSD':quote['estimatedUSD']})
        self.engine.create(value);job=value['request']['id']
        result=self.engine.plan_preview(job)
        self.assertTrue(result.startswith(b'\x89PNG'))
    def test_inspection_codes_do_not_echo_provider_prose_or_foreign_ids(self):
        room=validate_submission(self.value)[0]['rooms'][0];_,_,expected=guide(room)
        value=report(expected);value['message']='CANARY-SECRET';value['sameRoomShape']=False
        issues=inspection_issues(expected,value)
        self.assertEqual(issues,[{'code':'room_shape','objectID':None}]);self.assertNotIn('CANARY',json.dumps(issues))
    def test_rejected_image_download_requires_the_existing_device_credential(self):
        job=self.reject_job();connection=initialize(self.root/'tls','localhost',7443)
        server=CoordinatorHTTPServer(('127.0.0.1',0),self.engine,connection['token'])
        context=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER);context.load_cert_chain(self.root/'tls/server.crt',self.root/'tls/server.key')
        server.socket=context.wrap_socket(server.socket,server_side=True)
        worker=threading.Thread(target=server.serve_forever,daemon=True);worker.start()
        trust=ssl.create_default_context(cafile=str(self.root/'tls/server.crt'))
        # Loopback test traffic must not use the host's system proxy; TLS verification remains enabled.
        opener=urllib.request.build_opener(urllib.request.ProxyHandler({}),urllib.request.HTTPSHandler(context=trust))
        url=f'https://localhost:{server.server_port}/v1/jobs/{job}/review.png'
        try:
            with self.assertRaises(urllib.error.HTTPError) as denied:opener.open(url,timeout=10)
            self.assertEqual(denied.exception.code,401)
            denied.exception.close()
            request=urllib.request.Request(url,headers={'Authorization':'Bearer '+connection['token']})
            with opener.open(request,timeout=10) as response:
                self.assertEqual(sha(response.read()),self.engine.status(job)['review']['imageDigest'])
        finally:server.shutdown();server.server_close();worker.join()


if __name__=='__main__':unittest.main()
