"""Protocol/provider/worker checks; no real inference or home writes."""
import copy
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from contract import Failure, STYLE_DIGEST, validate_submission
from layout_render import LayoutRenderer
from provider import OpenAIProvider
from scene_recipe import VERSION, assemble, packet, room_schema, validate_scene
from test_blender_worker import sample_recipe
from test_service import fixture, uid


def sample():
    value,photo,image=fixture();layout,photos,_=validate_submission(value)
    room=layout['rooms'][0]
    room['sourceObjects'].append({'id':uid(),'kind':'floor','category':'floor','dimensions':[4,0,3],
        'transform':[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]})
    source={'inputDigest':'a'*64,'layout':layout,'photos':photos};recipe=sample_recipe(source)
    plan={'version':VERSION,'inputDigest':source['inputDigest'],'styleDigest':STYLE_DIGEST,'rooms':[
        {'roomID':room['id'],'materials':recipe['materials'],
         'wall':{'material':'leather','referencePhotoIDs':[photo['id']]},
         'floor':{'material':'leather','referencePhotoIDs':[photo['id']]},'objects':recipe['objects']}]}
    return plan,source,photo,image


class SceneRecipeTests(unittest.TestCase):
    def test_complete_scene_deduplicates_materials_without_mutating_inputs(self):
        plan,source,_,_=sample();original=copy.deepcopy(plan)
        self.assertEqual(validate_scene(plan,source),{'rooms':1,'objects':1,'parts':1})
        recipe,finishes=assemble(plan,source)
        self.assertEqual(recipe['scope'],'all-furniture');self.assertEqual(recipe['materials'][0]['id'],'m0')
        self.assertEqual(finishes[source['layout']['rooms'][0]['id']],{'wall':'m0','floor':'m0'})
        self.assertEqual(plan,original);self.assertNotIn('approvalID',packet(plan,source))
    def test_empty_room_requires_no_fake_furniture(self):
        plan,source,_,_=sample();source['layout']['rooms'][0]['sourceObjects'].pop(0);plan['rooms'][0]['objects']=[]
        self.assertEqual(validate_scene(plan,source)['objects'],0)
    def test_missing_room_missing_furniture_wrong_reference_finish_or_world_pose_are_rejected(self):
        plan,source,_,_=sample();changes=[]
        p=copy.deepcopy(plan);p['rooms']=[];changes.append(p)
        p=copy.deepcopy(plan);p['rooms'][0]['objects']=[];changes.append(p)
        p=copy.deepcopy(plan);p['rooms'][0]['floor']['referencePhotoIDs']=[uid()];changes.append(p)
        p=copy.deepcopy(plan);p['rooms'][0]['wall']['material']='unknown';changes.append(p)
        p=copy.deepcopy(plan);p['rooms'][0]['objects'][0]['worldTransform']=[1]*16;changes.append(p)
        p=copy.deepcopy(plan);p['rooms'][0]['objects'][0]['parts'][0]['position'][0]=float('nan');changes.append(p)
        for p in changes:
            with self.assertRaises(Failure):validate_scene(p,source)
    def test_no_floor_does_not_invent_a_height(self):
        plan,source,_,_=sample();source['layout']['rooms'][0]['sourceObjects'].pop()
        with self.assertRaises(Failure):validate_scene(plan,source)
    def test_same_named_materials_in_two_rooms_stay_independent_and_both_rooms_required(self):
        plan,source,photo,_=sample();room=copy.deepcopy(source['layout']['rooms'][0]);rid=uid();room['id']=rid
        room['sourceObjects'][0]['id']=uid();source['layout']['rooms'].append(room)
        photo=copy.deepcopy(photo);photo['roomID']=rid;photo['id']=uid();source['photos'].append(photo)
        other=copy.deepcopy(plan['rooms'][0]);other['roomID']=rid;other['materials'][0]['color']='#123456'
        for key in ('wall','floor'):other[key]['referencePhotoIDs']=[photo['id']]
        other['objects'][0].update(roomID=rid,sourceID=room['sourceObjects'][0]['id'],referencePhotoIDs=[photo['id']]);plan['rooms'].append(other)
        recipe,finishes=assemble(plan,source)
        self.assertEqual(len(recipe['objects']),2);self.assertEqual(len(recipe['materials']),2)
        self.assertNotEqual(finishes[rid]['wall'],finishes[plan['rooms'][0]['roomID']]['wall'])
    def test_strict_schema_objects_closed_required_and_part_variants_nested(self):
        _,source,photo,_=sample();schema=room_schema(source['layout']['rooms'][0],[photo['id']])
        def walk(v):
            if isinstance(v,dict):
                if v.get('type')=='object':
                    self.assertFalse(v['additionalProperties']);self.assertEqual(set(v['required']),set(v['properties']))
                for a in v.values():walk(a)
            elif isinstance(v,list):
                for a in v:walk(a)
        walk(schema);self.assertEqual(len(schema['properties']['objects']['items']['properties']['parts']['items']['anyOf']),5)
    def provider(self):
        p=OpenAIProvider({'OPENAI_API_KEY':'unit-test-not-a-key','OPENAI_VISION_MODEL':'fixture','HOMESCENE_GENERATION_POLICY':'geometry_recipe_pilot'})
        p.reference=Path(__file__);return p
    def test_provider_makes_one_strict_structured_request(self):
        plan,source,photo,image=sample();p=self.provider();calls=[]
        def request(endpoint,payload,record):
            calls.append((endpoint,payload));return {'status':'completed','output':[{'content':[{'type':'output_text','text':json.dumps(plan['rooms'][0])}]}],'usage':{'input_tokens':1},'id':'fixture-response'}
        p.request=request
        result,usage,_=p.geometry_recipe(source['layout']['rooms'][0],[(photo,image)],source,lambda _:None)
        self.assertEqual(result,plan['rooms'][0]);self.assertEqual(len(calls),1)
        payload=calls[0][1];self.assertFalse(payload['store']);self.assertTrue(payload['text']['format']['strict'])
        self.assertEqual(payload['model'],'fixture');self.assertEqual(usage['input_tokens'],1)
        self.assertFalse(p.capability()['configured'])
    def test_incomplete_refused_malformed_or_partial_output_is_not_retried(self):
        plan,source,photo,image=sample()
        responses=[{'status':'incomplete'},{'status':'completed','output':[{'content':[{'type':'refusal'}]}]},
            {'status':'completed','output':[{'content':[{'type':'output_text','text':'{'}]}]},
            {'status':'completed','output':[{'content':[{'type':'output_text','text':json.dumps({**plan['rooms'][0],'objects':[]})}]}]}]
        for response in responses:
            p=self.provider()
            with patch.object(p,'request',return_value=response) as call:
                with self.assertRaises(Failure):p.geometry_recipe(source['layout']['rooms'][0],[(photo,image)],source,lambda _:None)
                self.assertEqual(call.call_count,1)
    def test_old_policy_and_changed_photo_cannot_start_new_use(self):
        _,source,photo,image=sample();p=self.provider()
        with patch.object(p,'request') as call:
            p.env['HOMESCENE_GENERATION_POLICY']='room_atlas_pilot'
            with self.assertRaises(Failure):p.geometry_recipe(source['layout']['rooms'][0],[(photo,image)],source,lambda _:None)
            p.env['HOMESCENE_GENERATION_POLICY']='geometry_recipe_pilot'
            with self.assertRaises(Failure):p.geometry_recipe(source['layout']['rooms'][0],[(photo,image+b'changed')],source,lambda _:None)
            call.assert_not_called()
    def test_cancel_timeout_and_stale_source_stop_owned_process_without_retry(self):
        plan,source,_,_=sample()
        for mode in ('timeout','cancel','stale'):
            with tempfile.TemporaryDirectory() as temp:
                renderer=LayoutRenderer(temp,sys.executable,timeout=.2);live=[];real=subprocess.Popen
                def child(command,**kwargs):
                    self.assertNotIn('OPENAI_API_KEY',kwargs['env'])
                    p=real([sys.executable,'-c','import time;time.sleep(30)'],**kwargs);live.append(p);return p
                with patch('layout_render.subprocess.Popen',side_effect=child) as call:
                    with self.assertRaises(Failure):renderer.run(plan,source,
                        cancelled=lambda:mode=='cancel' and bool(live),source_current=lambda:not(mode=='stale' and bool(live)))
                    self.assertEqual(call.call_count,1);self.assertIsNotNone(live[0].poll())
                state=json.loads(next(Path(temp).glob('*/state.json')).read_bytes())
                self.assertEqual(state['status'],'failed');self.assertEqual(state['providerCalls'],0)
                self.assertFalse(any(Path(temp).glob('*/result')))

if __name__=='__main__':unittest.main()

class GeometryCoordinatorTests(unittest.TestCase):
    def test_failed_local_render_resumes_completed_archived_response_without_another_provider_call(self):
        job,_=self.prepare_photo_checked();original=self.provider.geometry_recipe
        def archived(room,photos,source,record):
            result,usage,rid=original(room,photos,source,record)
            record.archive_image_result({'id':rid,'status':'completed','output':[{'content':[{'type':'output_text','text':json.dumps(result)}]}]})
            return result,usage,rid
        self.provider.geometry_recipe=archived
        self.engine.run_next();self.assertEqual(self.engine.status(job)['status'],'failed');self.assertEqual(self.provider.calls,1)
        self.assertTrue(self.engine.status(job)['canResumeLocalRender'])
        def render(*args,**kwargs):
            folder=Path(self.temp.name)/'recovered-render';(folder/'result').mkdir(parents=True)
            data=b'controlled recovered preview';(folder/'result/preview.png').write_bytes(data)
            from contract import sha
            return {'directory':folder,'manifest':{'imageDigest':sha(data)}}
        self.renderer.run=render;self.engine.resume_local_render(job);self.engine.run_next()
        self.assertEqual(self.engine.status(job)['status'],'done');self.assertEqual(self.provider.calls,1)
        self.assertFalse(self.engine.status(job)['canResumeLocalRender'])
        with self.engine.db() as db:self.assertEqual(db.execute('select count(*) from calls where job=?',(job,)).fetchone()[0],1)

    def test_local_resume_rejects_changed_archive_identity_without_resubmitting(self):
        job,_=self.prepare_photo_checked();original=self.provider.geometry_recipe
        def archived(room,photos,source,record):
            result,usage,rid=original(room,photos,source,record)
            record.archive_image_result({'id':'different-response','status':'completed','output':[{'content':[{'type':'output_text','text':json.dumps(result)}]}]})
            return result,usage,rid
        self.provider.geometry_recipe=archived;self.engine.run_next()
        self.assertFalse(self.engine.status(job)['canResumeLocalRender'])
        with self.assertRaises(Failure):self.engine.resume_local_render(job)
        self.assertEqual(self.provider.calls,1)
    def setUp(self):
        from engine import Engine
        from test_service import FixtureProvider
        from contract import canonical,sha
        import base64
        self.temp=tempfile.TemporaryDirectory();self.plan,self.source,self.photo,self.image=sample()
        class GeometryProvider(FixtureProvider):
            def pricing(s):return (.02,0)
            def capability(s):return {**super().capability(),'generationMode':'experimental-geometry-recipe'}
            def geometry_recipe(s,room,photos,source,record):
                s.calls+=1;record('fixture-geometry');return copy.deepcopy(self.plan['rooms'][0]),{},'fixture-response'
        self.provider=GeometryProvider();self.renderer=type('Renderer',(),{})()
        self.renderer.run=lambda *a,**k: (_ for _ in ()).throw(RuntimeError('Controlled renderer not assigned'))
        self.engine=Engine(Path(self.temp.name)/'service',self.provider,preview_renderer=self.renderer)
        inputs={'projectID':self.source['layout']['draftID'],'layoutDigest':sha(canonical(self.source['layout'])),
                'photosDigest':sha(canonical(self.source['photos'])),'styleDigest':STYLE_DIGEST}
        self.source['inputDigest']=sha(canonical(inputs));self.plan['inputDigest']=self.source['inputDigest']
        self.value={'version':1,'inputs':inputs,'request':{'id':uid(),'inputDigest':self.source['inputDigest']},
            'layoutData':base64.b64encode(canonical(self.source['layout'])).decode(),
            'photosData':base64.b64encode(canonical(self.source['photos'])).decode()}
        self.body={'inputDigest':self.source['inputDigest'],'roomCount':1,'objectCount':1,'photoCount':1,'photoBytes':len(self.image),
            'roomObjectCounts':[1],'supportsGeometryRecipe':True}
    def tearDown(self):self.temp.cleanup()
    def prepare(self):
        q=self.engine.estimate(self.body)
        self.value.update(estimateID=q['id'],acceptedEstimateUSD=q['estimatedUSD'],consent={'upload':True,'providerProcessing':True,'estimatedUSD':q['estimatedUSD']})
        self.engine.create(self.value);job=self.value['request']['id'];self.engine.put_photo(job,self.photo['id'],self.image);self.engine.commit(job)
        return job,q
    def test_quote_requires_updated_client_and_limits_calls_to_one_per_room(self):
        with self.assertRaises(Failure):self.engine.estimate({**self.body,'supportsGeometryRecipe':False})
        q=self.engine.estimate(self.body);self.assertEqual(q['maximumProviderCalls'],1);self.assertEqual(q['imageCount'],0)
        self.assertEqual(q['geometryRecipeVersion'],VERSION);self.assertNotIn('analysisReuseVersion',q);self.engine.check_configuration(q)
        for key,value in [('maximumProviderCalls',2),('rendererVersion','unknown'),('imageCount',1)]:
            with self.assertRaises(Failure):self.engine.check_configuration({**q,key:value})
    def test_window_style_contract_is_only_added_for_supporting_clients(self):
        self.provider.photographic_room=True
        body={**self.body,'supportsRoomPhotoAppearance':'room-photo-appearance-v3'}
        self.assertNotIn('windowAppearanceVersion',self.engine.estimate(body))
        quote=self.engine.estimate({**body,'supportsWindowAppearance':True})
        self.assertEqual(quote['windowAppearanceVersion'],'accepted-window-appearance-v1');self.engine.check_configuration(quote)
        with self.assertRaises(Failure):self.engine.check_configuration({**quote,'windowAppearanceVersion':'unknown'})
    def test_normal_generation_records_photo_candidates_before_provider(self):
        job,_=self.prepare()
        checked=[]
        def check(room,photos,source,record):
            report=json.loads((self.engine.root/'jobs'/job/'furniture-photo-evidence.json').read_bytes())
            self.assertEqual(report['mode'],'diagnostic-only')
            self.assertFalse(report['changesSelection'])
            self.assertEqual({o['sourceObjectID'] for o in report['objects']},
                             {o['id'] for o in room['sourceObjects'] if o['kind']=='furniture'})
            self.assertTrue(all(not c['visibilityVerified'] for o in report['objects'] for c in o['candidates']))
            shortlist=json.loads((self.engine.root/'jobs'/job/'standard-furniture-candidates.json').read_bytes())
            self.assertTrue(shortlist['catalogAvailable'])
            self.assertEqual({o['sourceObjectID'] for o in shortlist['objects']},{o['sourceObjectID'] for o in report['objects']})
            self.assertTrue(all(o['selectedAssetID'] is None for o in shortlist['objects']))
            checked.append(True)
            raise RuntimeError('Stop before any external operation')
        self.provider.geometry_recipe=check
        self.engine.run_next()
        self.assertEqual(self.engine.status(job)['status'],'failed')
        self.assertEqual(self.provider.calls,0)
        self.assertEqual(checked,[True])

    def test_render_failure_does_not_retry_inference_or_publish_partial_home(self):
        job,_=self.prepare();self.engine.run_next();self.assertEqual(self.provider.calls,1)
        status=self.engine.status(job);self.assertEqual(status['status'],'failed');self.assertIsNone(status['result']);self.assertIsNone(status['approvalID'])
        self.engine.run_next();self.engine.status(job);self.assertEqual(self.provider.calls,1)
        self.assertTrue((self.engine.root/'jobs'/job/'geometry-plan.json').is_file())
    def test_cancel_during_render_does_not_publish_or_approve(self):
        job,_=self.prepare()
        def cancel(*args,**kwargs):self.engine.cancel(job);raise Failure('render_cancelled','cancelled')
        self.renderer.run=cancel;self.engine.run_next()
        self.assertEqual(self.engine.status(job)['status'],'cancelled');self.assertEqual(self.provider.calls,1);self.assertIsNone(self.engine.status(job)['result'])
    def test_bad_floor_is_detected_before_any_provider_call(self):
        import base64
        from contract import canonical,sha
        self.source['layout']['rooms'][0]['sourceObjects'].pop()
        self.value['layoutData']=base64.b64encode(canonical(self.source['layout'])).decode()
        self.value['inputs']['layoutDigest']=sha(canonical(self.source['layout']))
        self.body['inputDigest']=sha(canonical(self.value['inputs']));self.value['request']['inputDigest']=self.body['inputDigest']
        job,_=self.prepare();self.engine.run_next();self.assertEqual(self.provider.calls,0);self.assertEqual(self.engine.status(job)['status'],'failed')


    def prepare_photo_checked(self, missing=None, different_wall_finishes=False):
        from scene_photo_assets import VERSION as photo_version
        self.provider.photographic_room=True
        self.body['supportsRoomPhotoAppearance']=photo_version
        base=self.plan['rooms'][0]
        def analyze(room,photos,source,record):
            self.provider.calls+=1
            checks=[{'target':t,'status':'missing' if t==missing else
                     'different-wall-finishes' if t=='wall' and different_wall_finishes else 'supported',
                     'photoIDs':[] if t==missing else [self.photo['id']]}
                    for t in source['appearanceChecklist']['targets']]
            plan={**copy.deepcopy(base),'wallArt':[],'floorFinishes':[]}
            for item in plan['objects']:item['fitMode']='scan-bounds'
            return {'checks':checks,'plan':None if missing or different_wall_finishes else plan},{},'fixture-evidence'
        self.provider.geometry_recipe=analyze
        return self.prepare()

    def test_corrupt_reference_stops_before_provider_and_renderer(self):
        from unittest.mock import Mock
        job,_=self.prepare_photo_checked()
        folder=self.engine.root/'jobs'/job
        (folder/'photos'/(self.photo['id']+'.jpg')).write_bytes(b'not the approved photo')
        self.renderer.run=Mock()
        self.engine.run_next()
        self.assertEqual(self.provider.calls,0)
        self.renderer.run.assert_not_called()
        self.assertIsNone(self.engine.status(job)['result'])

    def test_missing_finish_stops_before_render_and_cannot_be_approved(self):
        from unittest.mock import Mock
        job,_=self.prepare_photo_checked(missing='floor')
        self.renderer.run=Mock()
        self.engine.run_next()
        self.assertEqual(self.provider.calls,1)
        self.renderer.run.assert_not_called()
        status=self.engine.status(job)
        self.assertEqual(status['status'],'needs_review')
        self.assertEqual(status['error']['code'],'appearance_preflight_required')
        self.assertIsNone(status['result'])
        with self.assertRaises(Failure):self.engine.approve(job,{})

    def test_distinct_wall_materials_stop_a_single_finish_renderer(self):
        from unittest.mock import Mock
        job,_=self.prepare_photo_checked(different_wall_finishes=True)
        self.renderer.run=Mock()
        self.engine.run_next()
        self.renderer.run.assert_not_called()
        status=self.engine.status(job)
        self.assertEqual(status['status'],'needs_review')
        self.assertIn('不同墙面材质',status['error']['message'])

    def test_render_and_approval_bind_the_verified_checklist(self):
        from contract import sha
        job,quote=self.prepare_photo_checked()
        folder=self.engine.root/'jobs'/job
        def render(*args,**kwargs):
            receipt=json.loads((folder/'appearance-preflight.json').read_bytes())
            self.assertEqual(receipt['version'],quote['appearancePreflightVersion'])
            self.assertEqual(receipt['inputDigest'],self.value['request']['inputDigest'])
            self.assertEqual(len(receipt['rooms'][0]['confirmedChecks']),3)
            out=folder/'controlled-render';(out/'result').mkdir(parents=True)
            data=b'controlled preview bytes'
            (out/'result/preview.png').write_bytes(data)
            return {'directory':out,'manifest':{'imageDigest':sha(data)}}
        self.renderer.run=render
        self.engine.run_next()
        result=self.engine.status(job)['result']
        self.assertIsNotNone(result)
        design=folder/'design.json';data=design.read_bytes()
        self.assertIn('appearancePreflight',json.loads(data))
        approval={**result,'explicitConfirmation':True}
        design.write_bytes(data+b' ')
        with self.assertRaises(Failure):self.engine.approve(job,approval)
        design.write_bytes(data)
        self.assertIsNotNone(self.engine.approve(job,approval)['approvalID'])
