"""Worker control tests use controlled previews; no AI/network or home stores."""
import copy
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest.mock import patch

from blender_worker import BlenderWorker
from contract import Failure, STYLE_DIGEST, canonical, sha, validate_submission
from engine import Engine, atomic
from model_recipe import approved_source, validate_recipe
from test_service import FixtureProvider, fixture


def sample_recipe(source):
    room=source['layout']['rooms'][0];item=room['sourceObjects'][0]
    return {'version':'blender-recipe-v1','inputDigest':source['inputDigest'],'styleDigest':STYLE_DIGEST,'scope':'selected-objects',
        'materials':[{'id':'leather','color':'#A76E4C','roughness':.53,'metallic':0,'texture':'leather'}],
        'objects':[{'roomID':room['id'],'sourceID':item['id'],'sourceLongAxis':'x','frontSign':1,'referencePhotoIDs':[source['photos'][0]['id']],
                    'parts':[{'id':'seat','kind':'cushion','material':'leather','position':[0,0,.5],'rotation':[0,0,0],
                              'dimensions':[.6,.6,.1],'buttons':True,'seamMaterial':'leather','cornerExponent':6}]}]}


def controlled_preview(engine, value, photo, image):
    value=copy.deepcopy(value);layout,photos,count=validate_submission(value)
    q=engine.estimate({'inputDigest':value['request']['inputDigest'],'roomCount':len(layout['rooms']),
        'objectCount':count,'photoCount':len(photos),'photoBytes':sum(p['bytes'] for p in photos)})
    value.update(estimateID=q['id'],acceptedEstimateUSD=q['estimatedUSD'],consent={'upload':True,'providerProcessing':True,'estimatedUSD':q['estimatedUSD']})
    engine.create(value);job=value['request']['id']
    engine.put_photo(job,photo['id'],image);engine.commit(job);engine.run_next()
    preview=engine.status(job)['result']
    approval=engine.approve(job,{**preview,'explicitConfirmation':True})
    return job,approval['approvalID']


class BlenderWorkerTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.root=Path(self.temp.name)
        self.engine=Engine(self.root/'preview',FixtureProvider());self.value,self.photo,self.image=fixture()
        self.job,self.approval=controlled_preview(self.engine,self.value,self.photo,self.image)
        self.source=approved_source(self.engine,self.job,self.approval);self.recipe=sample_recipe(self.source)
        self.worker=BlenderWorker(self.root/'models',self.engine,sys.executable)
    def tearDown(self):self.temp.cleanup()
    def create(self):return self.worker.create(self.job,self.approval,self.recipe)['id']
    def test_requires_current_explicit_2d_approval_and_real_unchanged_preview_files(self):
        with self.assertRaises(Failure):approved_source(self.engine,self.job,'00000000-0000-0000-0000-000000000001')
        (self.engine.root/'jobs'/self.job/'preview.png').write_bytes(b'changed')
        with self.assertRaises(Failure):self.create()
    def test_unapproved_result_cannot_start_local_geometry(self):
        with self.engine.db() as db:db.execute('update jobs set approval=null where id=?',(self.job,))
        with self.assertRaises(Failure):self.create()
    def test_local_recipe_may_not_supply_global_poses_code_urls_or_file_paths(self):
        for key,value in [('transform',[1]*16),('python','import os'),('url','https://example.org'),('texturePath','/private/file')]:
            changed=copy.deepcopy(self.recipe);changed['objects'][0][key]=value
            with self.assertRaises(Failure):validate_recipe(changed,self.source)
    def test_foreign_reference_or_duplicate_object_and_nonfinite_geometry_are_rejected(self):
        variants=[]
        a=copy.deepcopy(self.recipe);a['objects'][0]['referencePhotoIDs']=['foreign'];variants.append(a)
        a=copy.deepcopy(self.recipe);a['objects']*=2;variants.append(a)
        a=copy.deepcopy(self.recipe);a['objects'][0]['parts'][0]['position'][0]=float('nan');variants.append(a)
        a=copy.deepcopy(self.recipe);a['objects'][0]['parts'][0]['dimensions'][0]=False;variants.append(a)
        for a in variants:
            with self.assertRaises(Failure):validate_recipe(a,self.source)
    def test_triangle_budget_is_checked_before_launch(self):
        part=self.recipe['objects'][0]['parts'][0]
        self.recipe['objects'][0]['parts']=[{**part,'id':'part'+str(i)} for i in range(80)]
        with self.assertRaises(Failure):self.create()
    def test_malformed_nested_types_are_rejected_as_contract_failures(self):
        for key,value in [('kind',[]),('material',{}),('seamMaterial',[]),('cornerExponent',True)]:
            recipe=copy.deepcopy(self.recipe);recipe['objects'][0]['parts'][0][key]=value
            with self.assertRaises(Failure):validate_recipe(recipe,self.source)
        recipe=copy.deepcopy(self.recipe);recipe['objects'][0]['referencePhotoIDs']=[[]]
        with self.assertRaises(Failure):validate_recipe(recipe,self.source)
    def test_same_task_is_idempotent_but_changed_recipe_cannot_reuse_its_identity(self):
        job=self.create();again=self.worker.create(self.job,self.approval,self.recipe,job_id=job)
        self.assertEqual(again['id'],job)
        self.recipe['materials'][0]['color']='#000000'
        with self.assertRaises(Failure):self.worker.create(self.job,self.approval,self.recipe,job_id=job)
    def test_cancelled_queued_job_never_spawns(self):
        job=self.create();self.worker.cancel(job)
        with patch('blender_worker.subprocess.Popen') as p:self.assertFalse(self.worker.run(job));p.assert_not_called()
    def test_superseded_preview_prevents_process_and_old_artifact_access(self):
        job=self.create()
        with self.engine.db() as db:db.execute("update jobs set status='superseded',approval=null where id=?",(self.job,))
        with patch('blender_worker.subprocess.Popen') as p:self.worker.run(job);p.assert_not_called()
        self.assertEqual(self.worker.state(job)['status'],'failed')
    def test_whole_furniture_scope_cannot_silently_omit_an_object(self):
        source=copy.deepcopy(self.source);other=copy.deepcopy(source['layout']['rooms'][0]['sourceObjects'][0]);other['id']='00000000-0000-0000-0000-000000000001'
        source['layout']['rooms'][0]['sourceObjects'].append(other)
        self.recipe['scope']='all-furniture'
        with self.assertRaises(Failure):validate_recipe(self.recipe,source)
        self.recipe['scope']='selected-objects';self.assertEqual(validate_recipe(self.recipe,source)['objects'],1)
    def sleeping_process(self, command, **kwargs):
        # A real controlled subprocess tests termination and environment, not
        # Blender rendering. Actual Blender integration is separately recorded.
        self.child_environment=kwargs['env']
        return self.real_popen([sys.executable,'-c','import time;time.sleep(30)'],**kwargs)
    def wait_live(self, job):
        deadline=time.monotonic()+5
        while time.monotonic()<deadline:
            state=self.worker.state(job)
            if state.get('pid'):
                os.kill(state['pid'],0);return state['pid']
            time.sleep(.02)
        self.fail('specific worker process never started')
    def test_running_cancel_terminates_only_its_owned_process_and_hides_partial_output(self):
        job=self.create();self.real_popen=subprocess.Popen
        with patch('blender_worker.subprocess.Popen',side_effect=self.sleeping_process):
            thread=threading.Thread(target=self.worker.run,args=(job,));thread.start();pid=self.wait_live(job)
            self.worker.cancel(job);thread.join(5)
        self.assertFalse(thread.is_alive());self.assertEqual(self.worker.state(job)['status'],'cancelled')
        with self.assertRaises(ProcessLookupError):os.kill(pid,0)
        with self.assertRaises(Failure):self.worker.artifact(job,'model.usdz')
        self.assertFalse((self.worker.folder(job)/'result').exists());self.assertNotIn('OPENAI_API_KEY',self.child_environment)
    def test_timeout_stops_real_owned_child_and_polling_does_not_restart(self):
        job=self.create();self.worker.timeout=.15;self.real_popen=subprocess.Popen
        with patch('blender_worker.subprocess.Popen',side_effect=self.sleeping_process) as p:
            self.worker.run(job);self.assertEqual(self.worker.state(job)['error']['code'],'model_timeout')
            self.worker.status(job);self.assertFalse(self.worker.run(job));self.assertEqual(p.call_count,1)
    def test_source_superseded_while_running_stops_owned_child_and_never_publishes(self):
        job=self.create();self.real_popen=subprocess.Popen
        with patch('blender_worker.subprocess.Popen',side_effect=self.sleeping_process):
            thread=threading.Thread(target=self.worker.run,args=(job,));thread.start();pid=self.wait_live(job)
            with self.engine.db() as db:db.execute("update jobs set status='superseded',approval=null where id=?",(self.job,))
            thread.join(5)
        self.assertFalse(thread.is_alive());self.assertEqual(self.worker.state(job)['status'],'failed')
        self.assertFalse((self.worker.folder(job)/'result').exists())
        with self.assertRaises(ProcessLookupError):os.kill(pid,0)
    def test_worker_recovery_marks_unknown_outcome_without_replay(self):
        job=self.create();self.worker.write(job,status='working',pid=99999999)
        with patch('blender_worker.subprocess.Popen') as p:
            result=self.worker.recover();self.assertEqual(result['changed'],1);self.assertEqual(result['restarted'],0);p.assert_not_called()
        self.assertEqual(self.worker.state(job)['status'],'needs_review')
    def test_corrupt_completed_asset_is_not_served(self):
        job=self.create();folder=self.worker.folder(job)/'result';folder.mkdir()
        manifest={'files':{'model.usdz':{'bytes':3,'digest':sha(b'old')}}}
        atomic(folder/'manifest.json',canonical(manifest));(folder/'model.usdz').write_bytes(b'new')
        self.worker.write(job,status='done',manifestDigest=sha(canonical(manifest)))
        with self.assertRaises(Failure):self.worker.artifact(job,'model.usdz')


if __name__=='__main__':unittest.main()
