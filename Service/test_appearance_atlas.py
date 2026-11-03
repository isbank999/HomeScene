"""Synthetic transport/geometry checks, never evidence of generated visual quality."""
import copy
import io
import json
import math
import tempfile
import shutil
import sqlite3
import ssl
import threading
import unittest
import urllib.request
from pathlib import Path
from unittest.mock import patch

from PIL import Image, ImageDraw
import appearance_atlas as atlas
from contract import Failure, canonical, sha, validate_submission
from engine import Engine
from provider import render, OpenAIProvider
from room_preview import png
from test_service import FixtureProvider, fixture, uid
from test_room_preview import replace_layout
from server import CoordinatorHTTPServer, initialize


def inspection(items):
    return {'noLabels':True,'objects':[{'id':item['id'],'objectCount':1,**{key:True for key in
            ('visible','categoryMatches','appearanceMatchesReferences','topDown','frontFacesBottom','isolated','expectedViewMatches','identityMatches')}} for item in items]}


class AtlasFixture(FixtureProvider):
    def __init__(self):super().__init__();self.images=0;self.checks=0
    def pricing(self):return .02,.04
    def capability(self):return {**super().capability(),'generationMode':'experimental-room-atlas'}
    def atlas_image(self,items,appearance,photos,guide,spec,record,album=None):
        self.calls+=1;self.images+=1;record('fixture-atlas-image')
        image=Image.new('RGBA',(atlas.SIZE,atlas.SIZE));draw=ImageDraw.Draw(image)
        for slot in spec['slots']:
            a,b,c,d=slot['cell'];margin=(c-a)*.2
            draw.rectangle((a+margin,b+margin,c-margin,d-margin),fill='#cd251e')
        return png(image),{'fixture':True},None
    def inspect_atlas(self,items,photos,candidate,spec,record,album=None):
        self.calls+=1;self.checks+=1;record('fixture-atlas-inspection')
        return inspection(items),{'fixture':True},None
    def sprite(self,*args):raise AssertionError('No per-object image requests')
    def room_image(self,*args):raise AssertionError('No free whole-room image requests')


class UnpricedFixture(AtlasFixture):
    def pricing(self):return None
    def capability(self):return {**super().capability(),'billingMode':'proxy_unpriced','providerRoute':'local-proxy'}


class AppearanceAtlasTests(unittest.TestCase):
    def setUp(self):
        self.folder=tempfile.TemporaryDirectory();self.root=Path(self.folder.name)
        self.provider=AtlasFixture();self.engine=Engine(self.root,self.provider)
        self.value,self.photo,self.photo_data=fixture()
    def tearDown(self):self.folder.cleanup()
    def facade_room(self):
        layout,photos,_=validate_submission(self.value);item=layout['rooms'][0]['sourceObjects'][0]
        item['category']='storage';item['dimensions']=[1.5,2.4,.02];item['transform'][12:15]=[0,1.2,-1.49]
        return replace_layout(self.value,layout,photos)
    def test_wall_facade_preserves_source_geometry_and_renders_only_on_existing_wall(self):
        value=self.facade_room();layout,photos,_=validate_submission(value);original=self.provider.analyze;check=self.provider.inspect_atlas
        def analyze(*args):
            appearance,usage,rid=original(*args);appearance['objects'][0]['representation']['kind']='wall_facade';return appearance,usage,rid
        def inspect(*args):
            report,usage,rid=check(*args)
            report['objects'][0]['topDown']=False;report['objects'][0]['frontFacesBottom']=False
            return report,usage,rid
        with patch.object(self.provider,'analyze',side_effect=analyze),patch.object(self.provider,'inspect_atlas',side_effect=inspect):
            job,_=self.prepare(value);self.engine.run_next()
        self.assertEqual(self.engine.status(job)['status'],'done');self.assertEqual(self.provider.calls,3)
        design=json.loads(self.engine.artifact(job,'design.json'));self.assertEqual(design['layout'],layout)
        item=layout['rooms'][0]['sourceObjects'][0];key=layout['rooms'][0]['id']+'/'+item['id']
        self.assertEqual(design['composition']['placements'][key]['renderKind'],'wall_facade')
        frame=design['composition']['frame']
        with Image.open(io.BytesIO(self.engine.artifact(job,'preview.png'))) as image:
            wall=(round((0-frame['originX'])*frame['scale']),round((-1.5-frame['originZ'])*frame['scale']))
            self.assertEqual(image.getpixel(wall),(153,92,53))
            # No invented cabinet volume projects into the room.
            self.assertNotEqual(image.getpixel((wall[0],round((-.9-frame['originZ'])*frame['scale']))),(153,92,53))
    def test_elevated_cabinet_is_not_allowed_to_borrow_a_floor_cabinet_identity(self):
        layout,photos,_=validate_submission(self.value);item=layout['rooms'][0]['sourceObjects'][0]
        item['category']='storage';item['dimensions']=[.8,.8,.3];item['transform'][13]=1.8
        layout['rooms'][0]['sourceObjects'].append({'id':uid(),'kind':'floor','category':'floor','dimensions':[4,0,3],
            'transform':[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]})
        value=replace_layout(self.value,layout,photos);job,_=self.prepare(value);self.engine.run_next()
        self.assertEqual(self.engine.status(job)['status'],'failed');self.assertEqual(self.provider.images,0)
        self.assertEqual(self.engine.status(job)['photoReview']['rooms'][0]['objectIDs'],[item['id']])
        value['request']['id']=uid();original=self.provider.analyze
        def analyze(*args):
            appearance,usage,rid=original(*args);appearance['objects'][0]['representation']['kind']='elevated_furniture';return appearance,usage,rid
        with patch.object(self.provider,'analyze',side_effect=analyze):job,_=self.prepare(value);self.engine.run_next()
        self.assertEqual(self.engine.status(job)['status'],'done')
        design=json.loads(self.engine.artifact(job,'design.json'));key=layout['rooms'][0]['id']+'/'+item['id']
        self.assertEqual(design['composition']['placements'][key]['renderKind'],'elevated_asset')
        self.assertEqual(design['sourceContextVersion'],'source-context-v1');self.assertEqual(design['layout'],layout)
        context=self.root/'jobs'/job/'source-context'/(layout['rooms'][0]['id']+'.json')
        self.assertEqual(json.loads(context.read_bytes())['objects'][0]['placementClass'],'elevated')
    def test_uncertain_or_foreign_photo_evidence_stops_before_image_generation(self):
        for variant in ('uncertain','foreign','wrong_kind'):
            with self.subTest(variant=variant):
                value=self.facade_room();value['request']['id']=uid();original=self.provider.analyze
                def analyze(*args):
                    appearance,usage,rid=original(*args);rep=appearance['objects'][0]['representation']
                    rep['kind']='wall_facade'
                    if variant=='uncertain':rep['evidenceSufficient']=False
                    elif variant=='foreign':rep['evidencePhotoIDs']=[uid()]
                    else:rep['kind']='floor_furniture'
                    return appearance,usage,rid
                before=self.provider.images
                with patch.object(self.provider,'analyze',side_effect=analyze):job,_=self.prepare(value);self.engine.run_next()
                self.assertEqual(self.engine.status(job)['status'],'failed');self.assertEqual(self.provider.images,before)
                review=self.engine.status(job)['photoReview']
                if variant=='foreign':self.assertIsNone(review)
                else:
                    self.assertEqual(review['requestID'],job);self.assertEqual(len(review['rooms']),1)
                    self.assertEqual(review['rooms'][0]['objectIDs'],[validate_submission(value)[0]['rooms'][0]['sourceObjects'][0]['id']])
                    self.assertEqual(Engine(self.root,self.provider).status(job)['photoReview'],review)
                    self.assertEqual(self.provider.images,before)
    def test_photo_review_rejects_stale_or_foreign_saved_analysis_without_hiding_failure(self):
        value=self.facade_room();original=self.provider.analyze
        def analyze(*args):
            appearance,usage,rid=original(*args);appearance['objects'][0]['representation']['kind']='uncertain';return appearance,usage,rid
        with patch.object(self.provider,'analyze',side_effect=analyze):job,_=self.prepare(value);self.engine.run_next()
        review=self.engine.status(job)['photoReview'];self.assertIsNotNone(review)
        analysis=self.root/'jobs'/job/'analysis'/(review['rooms'][0]['roomID']+'.json');source=json.loads(analysis.read_bytes())
        for changed in ('input','photo','object'):
            bad=copy.deepcopy(source)
            if changed=='input':bad['inputDigest']='f'*64
            elif changed=='photo':bad['referencePhotoIDs']=[uid()]
            else:bad['appearance']['objects'][0]['id']=uid()
            analysis.write_bytes(canonical(bad));status=self.engine.status(job)
            self.assertEqual(status['status'],'failed');self.assertIsNone(status['photoReview']);self.assertEqual(self.provider.calls,1)
    def test_floor_furniture_still_needs_true_overhead_and_identity_after_component_extraction(self):
        for field in ('topDown','identityMatches','expectedViewMatches'):
            value=copy.deepcopy(self.value);value['request']['id']=uid();original=self.provider.inspect_atlas
            def inspect(*args):
                report,usage,rid=original(*args);report['objects'][0][field]=False;return report,usage,rid
            with patch.object(self.provider,'inspect_atlas',side_effect=inspect):job,_=self.prepare(value);self.engine.run_next()
            self.assertEqual(self.engine.status(job)['status'],'failed');self.assertIsNone(self.engine.status(job)['result'])
    def test_isolated_subjects_can_cross_guide_cells_without_truncation(self):
        value=self.rooms([2]);original=self.provider.atlas_image
        def drifted(items,appearance,photos,guide,spec,record,album=None):
            self.provider.calls+=1;self.provider.images+=1;record('fixture-drift')
            image=Image.new('RGBA',(atlas.SIZE,atlas.SIZE));draw=ImageDraw.Draw(image)
            draw.rectangle((300,180,790,580),fill='red');draw.rectangle((940,180,1320,580),fill='blue')
            return png(image),{},None
        with patch.object(self.provider,'atlas_image',side_effect=drifted):job,_=self.prepare(value);self.engine.run_next()
        self.assertEqual(self.engine.status(job)['status'],'done')
        design=json.loads(self.engine.artifact(job,'design.json'));page=next(iter(design['atlasPages'].values()))
        self.assertEqual(page['extractionVersion'],atlas.EXTRACTION_VERSION);self.assertTrue(page['extraction']['inspectionComplete'])
        self.assertTrue(page['extraction']['canPublish'])
        bounds=list(page['bounds'].values());self.assertTrue(any(box[2]>.5 and box[0]<.5 for box in bounds))
    def rooms(self,counts):
        layout,photos,_=validate_submission(self.value);template=copy.deepcopy(layout['rooms'][0]);rooms=[];references=[]
        for n,count in enumerate(counts):
            room=copy.deepcopy(template);room['id']=uid()
            for v in room['plan']['vertices']:v['x']+=4*n
            base=template['sourceObjects'][0];room['sourceObjects']=[]
            for i in range(count):
                item=copy.deepcopy(base);item['id']=uid();item['dimensions']=[.35,.8,.3]
                item['transform'][12]=4*n-1.5+(i%5)*.65;item['transform'][14]=-.8+(i//5)*.8
                room['sourceObjects'].append(item)
            photo=copy.deepcopy(photos[0]);photo.update(id=uid(),roomID=room['id'])
            rooms.append(room);references.append(photo)
        layout['rooms']=rooms;return replace_layout(self.value,layout,references)
    def prepare(self,value=None):
        value=copy.deepcopy(value or self.value);layout,photos,count=validate_submission(value)
        quote=self.engine.estimate({'inputDigest':value['request']['inputDigest'],'roomCount':len(layout['rooms']),
                'objectCount':count,'roomObjectCounts':[len(atlas.furniture(r)) for r in layout['rooms']],
                'photoCount':len(photos),'photoBytes':sum(p['bytes'] for p in photos),'supportsUnpricedProxy':True,'supportsSurfaceAwareAtlas':True,'supportsSourceContext':True,'supportsCameraBatches':True,'roomViewCounts':[atlas.view_counts(r) for r in layout['rooms']]})
        value.update(estimateID=quote['id'],acceptedEstimateUSD=quote['estimatedUSD'],
                     consent={'upload':True,'providerProcessing':True,'estimatedUSD':quote['estimatedUSD']})
        if quote['billingMode']=='proxy_unpriced':value['consent']['acknowledgeUnpricedProxy']=True
        self.engine.create(value)
        for photo in photos:self.engine.put_photo(value['request']['id'],photo['id'],self.photo_data)
        self.engine.commit(value['request']['id']);return value['request']['id'],quote
    def test_batch_size_counts_and_manifest_keep_exact_confirmed_layout(self):
        value=self.rooms([10,1]);job,quote=self.prepare(value)
        self.assertEqual((quote['imageCount'],quote['maximumProviderCalls'],quote['estimatedUSD']),(3,8,.16))
        self.assertTrue(self.engine.run_next());state=self.engine.status(job)
        self.assertEqual((state['status'],state['completed'],state['total']),('done',8,8))
        self.assertEqual((self.provider.calls,self.provider.images,self.provider.checks),(8,3,3))
        design=json.loads(self.engine.artifact(job,'design.json'));layout=validate_submission(value)[0]
        self.assertEqual(design['layout'],layout);self.assertEqual(design['composition'],atlas.composition(layout,design['appearances']))
        self.assertEqual(len(design['assets']),11);self.assertEqual(len(design['atlasPages']),3)
        self.assertEqual(design['roomPreviews'],{});self.assertEqual(design['roomInspections'],{})
        self.engine.commit(job);self.assertFalse(self.engine.run_next());self.assertEqual(self.provider.calls,8)
    def test_mixed_room_uses_two_single_camera_batches_without_losing_objects_or_geometry(self):
        value=self.rooms([7]);layout,photos,_=validate_submission(value);room=layout['rooms'][0]
        facade=room['sourceObjects'][3];facade.update(category='storage',dimensions=[1.5,2.4,.02]);facade['transform'][12:15]=[0,1.2,-1.49]
        value=replace_layout(value,layout,photos);before=canonical(layout);observed=[]
        analyze=self.provider.analyze;check=self.provider.inspect_atlas;draw=self.provider.atlas_image
        def analysis(room,*args):
            result,usage,rid=analyze(room,*args)
            for a in result['objects']:
                item=next(i for i in room['sourceObjects'] if i['id']==a['id'])
                a['representation']['kind']=atlas.expected_representation(room,item)
            return result,usage,rid
        def image(items,appearance,photos,guide,spec,*args):
            observed.append((spec['cameraView'],[i['id'] for i in items]))
            self.assertTrue(all(s['expectedView']==spec['cameraView'] for s in spec['slots']))
            return draw(items,appearance,photos,guide,spec,*args)
        def inspect(items,photos,candidate,spec,*args):
            report,usage,rid=check(items,photos,candidate,spec,*args)
            if spec['cameraView']=='front_elevation':
                for a in report['objects']:a.update(topDown=False,frontFacesBottom=False)
            return report,usage,rid
        with patch.object(self.provider,'analyze',side_effect=analysis),patch.object(self.provider,'atlas_image',side_effect=image),patch.object(self.provider,'inspect_atlas',side_effect=inspect):
            job,quote=self.prepare(value);self.engine.run_next()
        self.assertEqual(self.engine.status(job)['status'],'done');self.assertEqual(self.provider.calls,5)
        self.assertEqual(quote['roomViewCounts'],[[6,1]]);self.assertEqual(quote['maximumProviderCalls'],5)
        self.assertEqual(quote['atlasCameraVersion'],atlas.CAMERA_VERSION)
        self.assertEqual([v[0] for v in observed],['overhead','front_elevation'])
        self.assertEqual(observed[1][1],[facade['id']]);self.assertEqual(len(observed[0][1]),6)
        design=json.loads(self.engine.artifact(job,'design.json'))
        self.assertEqual(canonical(design['layout']),before);self.assertEqual(len(design['assets']),7)
        self.assertEqual(design['atlasCameraVersion'],atlas.CAMERA_VERSION)
        self.assertEqual({p['cameraView'] for p in design['atlasPages'].values()},{'overhead','front_elevation'})
        # Reject a dishonest one-page cost estimate before any paid request.
        bad=copy.deepcopy(quote);bad['roomViewCounts']=[[7,0]];bad['imageCount']=bad['pricingImageUnits']=1
        bad['maximumProviderCalls']=3;bad['estimatedUSD']=.06
        new=copy.deepcopy(value);new['request']['id']=uid();new['estimateID']=bad['id'];new['acceptedEstimateUSD']=bad['estimatedUSD']
        new['consent']={'upload':True,'providerProcessing':True,'estimatedUSD':bad['estimatedUSD']}
        with self.engine.db() as db:db.execute('update estimates set data=?,used_job=null where id=?',(canonical(bad),bad['id']))
        with self.assertRaises(Failure):self.engine.create(new)
        self.assertEqual(self.provider.calls,5)
    def test_old_client_and_invalid_view_counts_stop_before_quote_or_provider_calls(self):
        body={'inputDigest':self.value['request']['inputDigest'],'roomCount':1,'objectCount':1,'roomObjectCounts':[1],
              'photoCount':1,'photoBytes':len(self.photo_data),'supportsSurfaceAwareAtlas':True,'supportsSourceContext':True}
        with self.assertRaises(Failure):self.engine.estimate(body)
        for views in (None,[],[[1]],[[True,0]],[[.5,.5]],[[2,-1]],[[0,0]],[[1,0],[0,0]]):
            with self.subTest(views=views),self.assertRaises(Failure):
                self.engine.estimate({**body,'supportsCameraBatches':True,'roomViewCounts':views})
        self.assertEqual(self.provider.calls,0)
    def test_round_table_guide_shows_only_a_top_and_never_mutates_source_dimensions(self):
        room=validate_submission(self.value)[0]['rooms'][0];item=atlas.furniture(room)[0]
        item['category']='table';item['dimensions']=[.6,.7,.6];before=canonical(item)
        appearance=self.provider.analyze(room,[],lambda _:None)[0];appearance['objects'][0]['style']='round pedestal table'
        data,spec=atlas.guide([item],appearance);self.assertEqual(spec['cameraView'],'overhead')
        self.assertEqual(spec['slots'][0]['topShape'],'round');self.assertEqual(canonical(item),before)
        with Image.open(io.BytesIO(data)) as image:
            # Corners outside the circular tabletop remain the board background.
            self.assertEqual(image.getpixel((400,400)),(246,243,237,255))
            self.assertNotEqual(image.getpixel((768,768)),(246,243,237,255))
        appearance['objects'][0]['style']='rectangular table with rounded corners'
        self.assertEqual(atlas.guide([item],appearance)[1]['slots'][0]['topShape'],'from_references')
    def test_larger_album_keeps_all_source_ids_through_analysis_drawing_and_inspection(self):
        layout,photos,_=validate_submission(self.value);photos=[{**photos[0],'id':uid()} for _ in range(11)]
        value=replace_layout(self.value,layout,photos);analyze=self.provider.analyze;draw=self.provider.atlas_image;check=self.provider.inspect_atlas
        observed=[]
        def analysis(room,images,record,album):
            observed.append(('analysis',len(images),len(album['photos'])))
            return analyze(room,images,record,album)
        def drawing(items,appearance,images,guide,spec,record,album):
            observed.append(('drawing',len(images),len(album['photos'])))
            return draw(items,appearance,images,guide,spec,record,album)
        def inspection(items,images,candidate,spec,record,album):
            observed.append(('inspection',len(images),len(album['photos'])))
            return check(items,images,candidate,spec,record,album)
        with patch.object(self.provider,'analyze',side_effect=analysis),patch.object(self.provider,'atlas_image',side_effect=drawing),patch.object(self.provider,'inspect_atlas',side_effect=inspection):
            job,quote=self.prepare(value);self.engine.run_next()
        self.assertEqual(self.engine.status(job)['status'],'done');self.assertEqual(self.provider.calls,3)
        self.assertEqual(quote['photoSelectionVersion'],'album-views-v1')
        self.assertEqual([x[0] for x in observed],['analysis','drawing','inspection'])
        self.assertTrue(all(count+1<=8 and sources==11 for _,count,sources in observed))
        design=json.loads(self.engine.artifact(job,'design.json'));rid=layout['rooms'][0]['id']
        self.assertEqual(set(design['referencePhotoIDs'][rid]),{p['id'] for p in photos})
        proof=json.loads((self.root/'jobs'/job/'reference-selection'/(rid+'.json')).read_bytes())
        self.assertEqual(set(proof['overviewPhotoIDs']),{p['id'] for p in photos});self.assertFalse(proof['completeCoverageVerified'])
        self.engine.commit(job);self.assertFalse(self.engine.run_next());self.assertEqual(self.provider.calls,3)
    def test_empty_room_has_no_image_request_and_one_room_analysis(self):
        job,quote=self.prepare(self.rooms([0,1]));self.engine.run_next()
        self.assertEqual(quote['imageCount'],1);self.assertEqual(quote['maximumProviderCalls'],4)
        self.assertEqual(self.engine.status(job)['status'],'done');self.assertEqual(self.provider.calls,4)
    def test_per_room_counts_cannot_be_rearranged_under_same_total_and_quote(self):
        value=self.rooms([10,1]);layout,photos,_=validate_submission(value)
        q=self.engine.estimate({'inputDigest':value['request']['inputDigest'],'roomCount':2,'objectCount':11,
             'roomObjectCounts':[9,2],'supportsCameraBatches':True,'roomViewCounts':[[9,0],[2,0]],'photoCount':2,'photoBytes':sum(p['bytes'] for p in photos),'supportsSurfaceAwareAtlas':True,'supportsSourceContext':True})
        value.update(estimateID=q['id'],acceptedEstimateUSD=q['estimatedUSD'],consent={'upload':True,'providerProcessing':True,'estimatedUSD':q['estimatedUSD']})
        with self.assertRaises(Failure):self.engine.create(value)
        self.assertEqual(self.provider.calls,0)
    def test_invalid_count_lists_are_rejected_before_any_call(self):
        for counts in (None,[],[True],[1.0],[-1],[2],[0,1]):
            with self.subTest(counts=counts),self.assertRaises(Failure):
                self.engine.estimate({'inputDigest':self.value['request']['inputDigest'],'roomCount':1,'objectCount':1,
                      'roomObjectCounts':counts,'photoCount':1,'photoBytes':len(self.photo_data)})
        self.assertEqual(self.provider.calls,0)
    def test_failed_orientation_inspection_preserves_raw_without_publish_or_retry(self):
        job,_=self.prepare()
        original=self.provider.inspect_atlas
        def wrong(*args):
            report,usage,rid=original(*args);report['objects'][0]['frontFacesBottom']=False;return report,usage,rid
        with patch.object(self.provider,'inspect_atlas',side_effect=wrong):self.engine.run_next()
        self.assertEqual(self.engine.status(job)['status'],'failed');self.assertEqual(self.provider.calls,3)
        self.assertEqual(len(list((self.root/'jobs'/job/'assets').glob('*candidate.bin'))),1)
        with self.assertRaises(Failure):self.engine.artifact(job,'preview.png')
        self.assertFalse(self.engine.run_next());self.assertEqual(self.provider.calls,3)
        analysis=list((self.root/'jobs'/job/'analysis').glob('*.json'));self.assertEqual(len(analysis),1)
        saved=json.loads(analysis[0].read_bytes());self.assertEqual(saved['inputDigest'],self.value['request']['inputDigest'])
        self.assertEqual(len(saved['appearance']['objects']),1)
    def reject(self):
        job,_=self.prepare();original=self.provider.inspect_atlas
        def wrong(*args):
            value,usage,rid=original(*args);value['objects'][0]['topDown']=False;return value,usage,rid
        with patch.object(self.provider,'inspect_atlas',side_effect=wrong):self.engine.run_next()
        return job
    def test_failed_appearance_can_be_reopened_read_only_but_never_approved(self):
        job=self.reject();state=self.engine.status(job);review=state['appearanceReview']
        self.assertEqual(review['issues'],['atlas_visual_review']);self.assertIsNone(state['review']);self.assertIsNone(state['result'])
        data=self.engine.artifact(job,'appearance-review.png');self.assertEqual(sha(data),review['imageDigest'])
        reopened=Engine(self.root,self.provider);reopened.recover()
        self.assertEqual(reopened.status(job)['appearanceReview'],review)
        self.assertEqual(reopened.artifact(job,'appearance-review.png'),data)
        with self.assertRaises(Failure):reopened.approve(job,{'explicitConfirmation':True})
        with self.assertRaises(Failure):reopened.artifact(job,'preview.png')
        self.assertFalse(reopened.run_next());self.assertEqual(self.provider.calls,3)
    def test_successful_design_is_not_relabelled_as_rejected_appearance(self):
        job,_=self.prepare();self.engine.run_next()
        self.assertEqual(self.engine.status(job)['status'],'done');self.assertIsNone(self.engine.status(job)['appearanceReview'])
        with self.assertRaises(Failure):self.engine.artifact(job,'appearance-review.png')
    def test_corrupt_appearance_cannot_replace_candidate_or_hide_terminal_job_status(self):
        job=self.reject();state=self.engine.status(job);self.assertIsNotNone(state['appearanceReview'])
        for p in (self.root/'jobs'/job/'assets').glob('*-atlas-0.png'):p.write_bytes(b'broken')
        state=self.engine.status(job);self.assertEqual(state['status'],'failed');self.assertIsNone(state['appearanceReview'])
        with self.assertRaises(Failure):self.engine.artifact(job,'appearance-review.png')
        self.assertEqual(self.provider.calls,3)
    def test_appearance_download_requires_device_authentication_and_has_matching_digest(self):
        job=self.reject();connection=initialize(self.root/'tls','localhost',7443)
        server=CoordinatorHTTPServer(('127.0.0.1',0),self.engine,connection['token'])
        context=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER);context.load_cert_chain(self.root/'tls/server.crt',self.root/'tls/server.key')
        server.socket=context.wrap_socket(server.socket,server_side=True)
        worker=threading.Thread(target=server.serve_forever,daemon=True);worker.start()
        trust=ssl.create_default_context(cafile=str(self.root/'tls/server.crt'))
        # Verify loopback TLS directly, independently of the host's system proxy.
        opener=urllib.request.build_opener(urllib.request.ProxyHandler({}),urllib.request.HTTPSHandler(context=trust))
        url=f'https://localhost:{server.server_port}/v1/jobs/{job}/appearance-review.png'
        try:
            with self.assertRaises(urllib.error.HTTPError) as denied:opener.open(url,timeout=10)
            self.assertEqual(denied.exception.code,401);denied.exception.close()
            request=urllib.request.Request(url,headers={'Authorization':'Bearer '+connection['token']})
            with opener.open(request,timeout=10) as response:self.assertEqual(sha(response.read()),self.engine.status(job)['appearanceReview']['imageDigest'])
        finally:server.shutdown();server.server_close();worker.join()
        self.assertEqual(self.provider.calls,3)
    def test_retained_real_failed_sheet_recovers_without_new_requests_or_job_changes(self):
        workspace=Path(__file__).resolve().parents[3];source=workspace/'work/home-generator-lan/state'
        if not (source/'tasks.sqlite3').exists():self.skipTest('Retained real local task is not available')
        original=sqlite3.connect('file:'+str((source/'tasks.sqlite3').resolve())+'?mode=ro',uri=True)
        row=original.execute("select id from jobs where id='A8FA7C9B-890E-40CC-872A-D709B6282CAE' and status in ('failed','superseded')").fetchone()
        if row is None:original.close();self.skipTest('Original failed task is not present')
        target=self.root/'retained';target.mkdir();copydb=sqlite3.connect(target/'tasks.sqlite3');original.backup(copydb);copydb.close();original.close()
        job=row[0];shutil.copytree(source/'jobs'/job/'assets',target/'jobs'/job/'assets')
        provider=AtlasFixture();engine=Engine(target,provider)
        with engine.db() as db:before=[tuple(r) for r in db.execute('select * from jobs')]
        review=engine.status(job)['appearanceReview'];self.assertEqual(len(review['objectIDs']),7)
        self.assertEqual(review['issues'],['atlas_cell_overlap']);self.assertEqual(review['size'],1536)
        self.assertEqual(sha(engine.artifact(job,'appearance-review.png')),review['imageDigest'])
        submission=json.loads(engine.get(job)['submission']);layout=validate_submission(submission)[0];room=layout['rooms'][0]
        recovered,proof=atlas.isolated_candidates(engine.artifact(job,'appearance-review.png'),atlas.furniture(room))
        self.assertEqual(len(recovered),7);self.assertFalse(proof['canPublish']);self.assertTrue(proof['requiresVisualInspection'])
        self.assertEqual(proof['ignoredTinyPixels'],0)
        with engine.db() as db:self.assertEqual([tuple(r) for r in db.execute('select * from jobs')],before)
        self.assertEqual(provider.calls,0)
    def test_connected_or_ambiguous_subjects_are_not_sliced_into_fake_objects(self):
        room=validate_submission(self.rooms([2]))[0]['rooms'][0];items=atlas.furniture(room)
        image=Image.new('RGBA',(atlas.SIZE,atlas.SIZE));draw=ImageDraw.Draw(image)
        draw.rectangle((100,100,1400,650),fill='red')
        with self.assertRaises(Failure):atlas.isolated_candidates(png(image),items)
        image=Image.new('RGBA',(atlas.SIZE,atlas.SIZE));draw=ImageDraw.Draw(image)
        draw.rectangle((100,100,250,400),fill='red');draw.rectangle((300,100,450,400),fill='blue')
        with self.assertRaises(Failure):atlas.isolated_candidates(png(image),items)
    def test_new_top_down_guide_retains_cells_and_old_quotes_cannot_silently_use_it(self):
        layout,_,_=validate_submission(self.rooms([7]));room=layout['rooms'][0]
        image,spec=atlas.guide(atlas.furniture(room))
        self.assertEqual(spec['gridSide'],3);self.assertEqual(spec['guideVersion'],atlas.GUIDE_VERSION)
        self.assertEqual(spec['slots'][-1]['cell'],[0,1024,512,1536])
        with Image.open(io.BytesIO(image)) as source:self.assertEqual(source.getpixel((3,3)),(88,102,117,255))
        _,quote=self.prepare();quote['atlasGuideVersion']='old'
        with self.assertRaises(Failure):self.engine.check_configuration(quote)
    def test_singular_footprint_is_rejected_before_photo_analysis_cost(self):
        layout,photos,_=validate_submission(self.value);layout['rooms'][0]['sourceObjects'][0]['transform'][0]=0
        job,_=self.prepare(replace_layout(self.value,layout,photos));self.engine.run_next()
        self.assertEqual(self.engine.status(job)['status'],'failed');self.assertEqual(self.provider.calls,0)
    def test_unassigned_cells_labels_and_duplicate_identity_are_not_accepted(self):
        layout,_,_=validate_submission(self.rooms([3]));items=atlas.furniture(layout['rooms'][0])
        data,_,_=self.provider.atlas_image(items,{},[],None,atlas.guide(items,self.provider.analyze(layout['rooms'][0],[],lambda _:None)[0])[1],lambda _:None)
        with Image.open(io.BytesIO(data)) as source:
            bad=source.copy();ImageDraw.Draw(bad).rectangle((900,900,1000,1000),fill='red')
        with self.assertRaises(Failure):atlas.extract(png(bad),items)
        for variant in ('label','duplicate','count','category'):
            report=inspection(items)
            if variant=='label':report['noLabels']=False
            elif variant=='duplicate':report['objects'][1]['id']=report['objects'][0]['id']
            elif variant=='count':report['objects'][0]['objectCount']=True
            else:report['objects'][0]['categoryMatches']=False
            with self.subTest(variant=variant),self.assertRaises(Failure):atlas.validate_inspection(items,report)
    def test_cross_cell_and_opaque_and_empty_images_are_rejected(self):
        layout,_,_=validate_submission(self.value);items=atlas.furniture(layout['rooms'][0])
        with self.assertRaises(Failure):atlas.normalize(png(Image.new('RGB',(1536,1536),'white')))
        for image in (Image.new('RGBA',(1536,1536)),Image.new('RGBA',(1536,1536),'red')):
            with self.assertRaises(Failure):atlas.extract(png(image),items)
    def test_program_projection_preserves_position_yaw_reflection_and_full_footprint(self):
        layout,_,_=validate_submission(self.value);room=layout['rooms'][0];item=room['sourceObjects'][0]
        app=self.provider.analyze(room,[],lambda _:None)[0];image=Image.new('RGBA',(120,30),'red')
        ImageDraw.Draw(image).rectangle((0,15,119,29),fill='blue');sprite=png(image)
        item['dimensions']=[1.2,.8,.5];item['transform'][12:15]=[-.4,.4,.2]
        for yaw,mirror in ((0,1),(math.pi/2,1),(.35,-1)):
            t=item['transform'];c,s=math.cos(yaw),math.sin(yaw);t[0],t[2],t[8],t[10]=c*mirror,s*mirror,-s,c
            before=canonical(layout);proof=atlas.composition(layout);mapping=proof['frame']
            output=render(layout,{room['id']:app},{(room['id'],item['id']):sprite},refined=True)
            with Image.open(io.BytesIO(output)) as result:
                for z,color in ((-.15,(255,0,0)),(.15,(0,0,255))):
                    x=t[12]+t[8]*z;worldz=t[14]+t[10]*z
                    p=round((x-mapping['originX'])*mapping['scale']),round((worldz-mapping['originZ'])*mapping['scale'])
                    self.assertEqual(result.getpixel(p),color)
                # The source drawing is 4:1 but scanned furniture is 2.4:1.
                # Its far side must still occupy the complete physical footprint.
                x=t[12]+t[0]*.5+t[8]*.1;z=t[14]+t[2]*.5+t[10]*.1
                self.assertIn(result.getpixel((round((x-mapping['originX'])*mapping['scale']),round((z-mapping['originZ'])*mapping['scale']))),((255,0,0),(0,0,255)))
            self.assertEqual(canonical(layout),before)
    def test_unconfigured_atlas_prices_do_not_enable_generation(self):
        p=OpenAIProvider({'HOMESCENE_GENERATION_POLICY':'room_atlas_pilot'})
        self.assertIsNone(p.pricing());self.assertFalse(p.capability()['configured'])
        self.assertEqual(OpenAIProvider({}).capability()['costPlanStatus'],'review_required')
    def test_unpriced_proxy_requires_new_client_and_additional_explicit_consent(self):
        self.provider=UnpricedFixture();self.engine=Engine(self.root,self.provider)
        body={'inputDigest':self.value['request']['inputDigest'],'roomCount':1,'objectCount':1,'roomObjectCounts':[1],'photoCount':1,'photoBytes':len(self.photo_data),'supportsSurfaceAwareAtlas':True,'supportsSourceContext':True,'supportsCameraBatches':True,'roomViewCounts':[[1,0]]}
        with self.assertRaises(Failure):self.engine.estimate(body)
        q=self.engine.estimate({**body,'supportsUnpricedProxy':True})
        self.assertIsNone(q['estimatedUSD']);self.assertEqual(q['maximumProviderCalls'],3)
        self.assertIn('不代表免费',q['disclosure']);self.assertEqual(q['providerRoute'],'local-proxy')
        value={**self.value,'estimateID':q['id'],'acceptedEstimateUSD':None,'consent':{'upload':True,'providerProcessing':True,'estimatedUSD':None}}
        with self.assertRaises(Failure):self.engine.create(value)
        value['consent']['acknowledgeUnpricedProxy']=True
        self.engine.create(value);self.assertEqual(self.provider.calls,0)
    def test_unpriced_proxy_still_has_fixed_calls_and_idempotent_execution(self):
        self.provider=UnpricedFixture();self.engine=Engine(self.root,self.provider)
        job,q=self.prepare(self.rooms([7,4]));self.assertIsNone(q['estimatedUSD'])
        self.engine.run_next();self.assertEqual(self.engine.status(job)['status'],'done');self.assertEqual(self.provider.calls,6)
        self.engine.commit(job);self.assertFalse(self.engine.run_next());self.assertEqual(self.provider.calls,6)
    def test_local_gateway_handshake_has_only_two_gets_and_keeps_key_in_memory(self):
        env={'HOMESCENE_PROVIDER_ROUTE':'local-proxy','HOMESCENE_GENERATION_POLICY':'room_atlas_pilot','HOMESCENE_PROXY_UNPRICED_CONSENT_REQUIRED':'1',
             'OPENAI_VISION_MODEL':'fixture-vision','OPENAI_IMAGE_MODEL':'fixture-image'}
        payloads=[{'base_url':'http://127.0.0.1:8317','api_key':'fixture-not-a-real-key'},
                  {'data':[{'id':'fixture-vision'},{'id':'fixture-image'}]}]
        class FakeOpener:
            def __init__(self):self.calls=[]
            def open(self,request,**kwargs):
                self.calls.append((request.get_method(),request.full_url) if isinstance(request,urllib.request.Request) else ('GET',request))
                return io.BytesIO(canonical(payloads.pop(0)))
        opener=FakeOpener()
        with patch('provider.urllib.request.build_opener',return_value=opener):p=OpenAIProvider.from_local_gateway(env)
        self.assertTrue(p.unpriced_proxy);self.assertNotIn('OPENAI_API_KEY',env)
        self.assertEqual(opener.calls,[('GET','http://127.0.0.1:5000/api/usage-guide'),('GET','http://127.0.0.1:8317/v1/models')])
    def test_local_gateway_does_not_follow_arbitrary_remote_guide_addresses(self):
        env={'HOMESCENE_PROVIDER_ROUTE':'local-proxy','HOMESCENE_GENERATION_POLICY':'room_atlas_pilot'}
        with patch('provider.urllib.request.build_opener') as factory:
            factory.return_value.open.return_value=io.BytesIO(canonical({'base_url':'https://foreign.invalid/v1','api_key':'fixture-not-a-real-key'}))
            with self.assertRaises(Failure):OpenAIProvider.from_local_gateway(env)
            self.assertEqual(factory.return_value.open.call_count,1)


if __name__=='__main__':unittest.main()
