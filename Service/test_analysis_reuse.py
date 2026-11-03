"""Controlled analysis reuse/cost tests. No model transport or home mutations."""
import copy
import io
import json
import tempfile
import unittest
import threading
import urllib.request
import urllib.error
from pathlib import Path
from unittest.mock import patch
from PIL import Image
import analysis_reuse as reuse
import appearance_atlas as atlas
from contract import Failure,canonical,sha,validate_submission
from engine import Engine,atomic
from test_service import fixture,uid
from test_appearance_atlas import AtlasFixture
from test_room_preview import replace_layout
from server import CoordinatorHTTPServer


class AnalysisReuseTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.root=Path(self.temp.name)
        self.provider=AtlasFixture();self.engine=Engine(self.root,self.provider)
        self.value,self.photo,self.image=fixture();self.data={self.photo['id']:self.image}
    def tearDown(self):self.temp.cleanup()
    def quote(self,value=None,proof=True):
        value=value or self.value;layout,photos,count=validate_submission(value)
        body={'inputDigest':value['request']['inputDigest'],'roomCount':len(layout['rooms']),'objectCount':count,'photoCount':len(photos),
              'photoBytes':sum(p['bytes'] for p in photos),'roomObjectCounts':[len(atlas.furniture(r)) for r in layout['rooms']],
              'roomViewCounts':[atlas.view_counts(r) for r in layout['rooms']],
              'supportsSurfaceAwareAtlas':True,'supportsSourceContext':True,'supportsCameraBatches':True}
        if proof:body['analysisSource']=reuse.proof_for_submission(value)
        return self.engine.estimate(body)
    def submit(self,value=None,quote=None):
        value=copy.deepcopy(value or self.value);value['request']['id']=uid()
        quote=quote or self.quote(value)
        value.update(estimateID=quote['id'],acceptedEstimateUSD=quote['estimatedUSD'],consent={'upload':True,'providerProcessing':True,'estimatedUSD':quote['estimatedUSD']})
        self.engine.create(value);job=value['request']['id']
        for p in validate_submission(value)[1]:self.engine.put_photo(job,p['id'],self.data[p['id']])
        self.engine.commit(job);return job,quote
    def complete(self):
        job,q=self.submit();self.engine.run_next();self.assertEqual(self.engine.status(job)['status'],'done');return job,q
    def append_photo(self):
        layout,photos,_=validate_submission(self.value);p=copy.deepcopy(self.photo);p['id']=uid()
        out=io.BytesIO();Image.new('RGB',(64,48),'#99bbaa').save(out,format='JPEG');data=out.getvalue()
        p.update(digest=sha(data),bytes=len(data));photos.append(p);self.data[p['id']]=data
        return replace_layout(self.value,layout,photos)
    def test_fingerprint_is_stable_across_decimal_spelling_and_has_shared_swift_vector(self):
        value={'id':'A','timestamp':1.25,'pose':None,'values':[-0.,.1,True],'note':'奶油'}
        self.assertEqual(reuse.photo_fingerprint(value),reuse.photo_fingerprint(json.loads(json.dumps(value))))
        self.assertEqual(reuse.photo_fingerprint({'x':1}),reuse.photo_fingerprint({'x':1.0}))
        self.assertNotEqual(reuse.photo_fingerprint({'x':True}),reuse.photo_fingerprint({'x':1}))
        self.assertEqual(reuse.photo_fingerprint(value),'b5ddbc919cea5c15417793540f1513cb70a09bef34d8ec135ac068324481c938')
    def test_same_sources_reduce_quote_and_skip_analysis_while_retaining_new_image_checks(self):
        old,_=self.complete();before=self.provider.calls;q=self.quote()
        self.assertEqual(q['analysisCallCount'],0);self.assertEqual(q['maximumProviderCalls'],2);self.assertEqual(q['estimatedUSD'],.04)
        self.assertEqual(q['analysisReuses'][0]['sourceJobID'],old)
        self.assertNotIn('每房一次',q['disclosure']);self.assertIn('不生成三维',q['disclosure'])
        job,_=self.submit(quote=q)
        with patch.object(self.provider,'analyze',side_effect=AssertionError('No reanalysis')):self.engine.run_next()
        status=self.engine.status(job);self.assertEqual(status['status'],'done');self.assertEqual(self.provider.calls-before,2)
        self.assertEqual((status['completed'],status['total']),(2,2))
        design=json.loads(self.engine.artifact(job,'design.json'));self.assertEqual(design['analysisReuses'],q['analysisReuses'])
    def test_appended_photos_keep_old_understanding_but_enter_new_drawing_and_inspection(self):
        self.complete();value=self.append_photo();q=self.quote(value);self.assertEqual(len(q['analysisReuses']),1)
        job,_=self.submit(value,q);self.engine.run_next();self.assertEqual(self.engine.status(job)['status'],'done')
        room=validate_submission(value)[0]['rooms'][0]['id'];saved=json.loads((self.root/'jobs'/job/'analysis'/(room+'.json')).read_bytes())
        self.assertEqual(saved['referencePhotoIDs'],[self.photo['id']]);self.assertEqual(len(saved['drawingReferencePhotoIDs']),2)
        self.assertEqual(len(json.loads(self.engine.artifact(job,'design.json'))['referencePhotoIDs'][room]),2)
    def test_rejected_image_does_not_discard_a_valid_completed_analysis(self):
        original=self.provider.inspect_atlas
        def fail(*args):
            report,usage,rid=original(*args);report['objects'][0]['appearanceMatchesReferences']=False;return report,usage,rid
        job,_=self.submit()
        with patch.object(self.provider,'inspect_atlas',side_effect=fail):self.engine.run_next()
        self.assertEqual(self.engine.status(job)['status'],'failed');self.assertEqual(len(self.quote()['analysisReuses']),1)
    def test_uncertain_analysis_is_never_reused(self):
        original=self.provider.analyze
        def uncertain(*args):
            app,usage,rid=original(*args);app['objects'][0]['representation']['evidenceSufficient']=False;return app,usage,rid
        self.submit()
        with patch.object(self.provider,'analyze',side_effect=uncertain):self.engine.run_next()
        self.assertEqual(self.quote()['analysisReuses'],[])
    def test_photo_metadata_change_and_deleted_old_photo_invalidate_reuse(self):
        self.complete();layout,photos,_=validate_submission(self.value)
        for field,value in [('width',65),('depthDigest','f'*64),('digest','f'*64)]:
            changed=copy.deepcopy(photos);changed[0][field]=value
            self.assertEqual(self.quote(replace_layout(self.value,layout,changed))['analysisReuses'],[],field)
        changed=copy.deepcopy(photos);changed[0]['id']=uid()
        self.assertEqual(self.quote(replace_layout(self.value,layout,changed))['analysisReuses'],[])
    def test_model_or_layout_change_cannot_borrow_old_understanding(self):
        self.complete();self.provider.vision='changed-model';self.assertEqual(self.quote()['analysisReuses'],[])
        self.provider.vision='fixture-vision';layout,photos,_=validate_submission(self.value);layout['revision']+=1
        self.assertEqual(self.quote(replace_layout(self.value,layout,photos))['analysisReuses'],[])
    def test_quote_contains_fingerprints_not_pose_or_jpeg_data(self):
        proof=reuse.proof_for_submission(self.value);text=canonical(proof)
        for key in (b'transform',b'intrinsics',b'timestamp',b'layoutData',b'photosData',b'base64'):self.assertNotIn(key,text)
        self.assertIn(b'recordDigest',text)
    def test_estimate_http_accepts_36_photo_fingerprints_but_rejects_oversize_body(self):
        layout,photos,_=validate_submission(self.value)
        photos=[{**photos[0],'id':uid()} for _ in range(36)]
        value=replace_layout(self.value,layout,photos)
        body={'inputDigest':value['request']['inputDigest'],'roomCount':1,'objectCount':1,'photoCount':36,'photoBytes':sum(p['bytes'] for p in photos),
              'roomObjectCounts':[1],'roomViewCounts':[[1,0]],'supportsSurfaceAwareAtlas':True,'supportsSourceContext':True,'supportsCameraBatches':True,
              'analysisSource':reuse.proof_for_submission(value)}
        server=CoordinatorHTTPServer(('127.0.0.1',0),self.engine,'controlled-test-token')
        thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
        try:
            data=canonical(body);self.assertGreater(len(data),4000)
            request=urllib.request.Request(f'http://127.0.0.1:{server.server_port}/v1/estimates',data=data,headers={'Authorization':'Bearer controlled-test-token','Content-Type':'application/json'})
            with urllib.request.urlopen(request,timeout=5) as response:q=json.loads(response.read())
            self.assertEqual(q['photoCount'],36);self.assertEqual(self.provider.calls,0)
            request.data=b' '*64_001
            with self.assertRaises(urllib.error.HTTPError) as e:urllib.request.urlopen(request,timeout=5)
            self.assertEqual(e.exception.code,413);self.assertEqual(self.provider.calls,0)
        finally:server.shutdown();server.server_close();thread.join(3)
    def test_tampering_after_quote_fails_before_create_or_any_new_provider_call(self):
        old,_=self.complete();q=self.quote();before=self.provider.calls
        room=validate_submission(self.value)[0]['rooms'][0]['id'];p=self.root/'jobs'/old/'analysis'/(room+'.json')
        data=json.loads(p.read_bytes());data['appearance']['wall']['color']='#000000';atomic(p,canonical(data))
        with self.assertRaises(Failure):self.submit(quote=q)
        self.assertEqual(self.provider.calls,before)
    def test_missing_reuse_after_commit_stops_without_falling_back_to_analysis(self):
        old,_=self.complete();job,_=self.submit();before=self.provider.calls
        room=validate_submission(self.value)[0]['rooms'][0]['id'];(self.root/'jobs'/old/'analysis'/(room+'.json')).unlink()
        with patch.object(self.provider,'analyze',side_effect=AssertionError('No paid fallback')):self.engine.run_next()
        self.assertEqual(self.engine.status(job)['status'],'failed');self.assertEqual(self.provider.calls,before)
    def test_changed_photo_proof_cannot_be_used_for_another_submission(self):
        self.complete();q=self.quote();value=self.append_photo()
        with self.assertRaises(Failure):self.submit(value,q)
    def test_cancelled_source_and_unknown_analysis_protocol_are_not_reused(self):
        old,_=self.complete();self.engine.cancel(old);self.assertEqual(self.quote()['analysisReuses'],[])
        with self.engine.db() as db:db.execute("update jobs set status='done' where id=?",(old,))
        room=validate_submission(self.value)[0]['rooms'][0]['id'];p=self.root/'jobs'/old/'analysis'/(room+'.json')
        data=json.loads(p.read_bytes());data['analysisProtocolVersion']='unknown';atomic(p,canonical(data))
        self.assertEqual(self.quote()['analysisReuses'],[])
    def test_old_client_without_proof_keeps_full_quote_and_no_silent_reuse(self):
        self.complete();q=self.quote(proof=False);self.assertNotIn('analysisReuses',q);self.assertEqual(q['maximumProviderCalls'],3)
    def test_provider_calls_cannot_exceed_the_accepted_maximum(self):
        job,_=self.submit()
        with self.engine.db() as db:db.execute("update jobs set status='working',total=1 where id=?",(job,))
        operations=[]
        def op(record):operations.append(True);return None,{},None
        self.engine.call(job,'first',op)
        with self.assertRaises(Failure):self.engine.call(job,'extra',op)
        self.assertEqual(len(operations),1)
    def test_nonsquare_candidate_can_be_viewed_without_becoming_an_approvable_atlas(self):
        job,_=self.submit()
        def landscape(*args):
            self.provider.calls+=1;self.provider.images+=1
            image=Image.new('RGBA',(1448,1086));image.paste((200,100,50,255),(100,100,300,500))
            out=io.BytesIO();image.save(out,format='PNG');return out.getvalue(),{},None
        with patch.object(self.provider,'atlas_image',side_effect=landscape):self.engine.run_next()
        self.assertEqual(self.engine.get(job)['status'],'failed');self.assertEqual(self.provider.checks,0)
        files={str(p.relative_to(self.root)):sha(p.read_bytes()) for p in (self.root/'jobs'/job).rglob('*') if p.is_file()}
        before=self.provider.calls;review=self.engine.status(job)['appearanceReview']
        self.assertTrue(review['previewOnlySource']['diagnosticOnly']);self.assertFalse(review['previewOnlySource']['cellMappingVerified'])
        data=self.engine.artifact(job,'appearance-review.png');self.assertEqual(sha(data),review['imageDigest'])
        with Image.open(io.BytesIO(data)) as image:
            self.assertEqual(image.size,(1536,1536));b=image.getchannel('A').getbbox()
            self.assertAlmostEqual((b[3]-b[1])/(b[2]-b[0]),2,delta=.04)
        self.assertEqual(self.provider.calls,before)
        self.assertEqual(files,{str(p.relative_to(self.root)):sha(p.read_bytes()) for p in (self.root/'jobs'/job).rglob('*') if p.is_file()})
        with self.assertRaises(Failure):self.engine.approve(job,{'explicitConfirmation':True})
        with self.assertRaises(Failure):atlas.normalize(next((self.root/'jobs'/job/'assets').glob('*candidate.bin')).read_bytes())


if __name__=='__main__':unittest.main()
