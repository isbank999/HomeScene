"""Frozen whole-house source/worker tests; controlled 2D only, no AI/adoption."""
import base64,copy,json,sys,tempfile,unittest
from pathlib import Path
from unittest.mock import patch
from PIL import Image
from contract import Failure,STYLE_DIGEST,canonical,sha
from engine import Engine,atomic
from whole_home_worker import WholeHomeWorker,approved_scene
from scene_recipe import compiler_digest
from test_scene_recipe import sample
from test_service import FixtureProvider,uid


def controlled_scene(root):
    plan,source,photo,image=sample()
    inputs={'projectID':source['layout']['draftID'],'layoutDigest':sha(canonical(source['layout'])),
            'photosDigest':sha(canonical(source['photos'])),'styleDigest':STYLE_DIGEST}
    source['inputDigest']=plan['inputDigest']=sha(canonical(inputs))
    class Provider(FixtureProvider):
        name='openai'
        def pricing(self):return (.02,0)
        def capability(self):return {**super().capability(),'generationMode':'experimental-geometry-recipe'}
        def geometry_recipe(self,*args):self.calls+=1;return plan['rooms'][0],{},'controlled-recipe'
    class Renderer:
        def run(self,plan,source,**kwargs):
            folder=root/'controlled-render';(folder/'result').mkdir(parents=True)
            Image.new('RGB',(1600,1600),'#ece6de').save(folder/'result/preview.png')
            return {'directory':folder,'manifest':{'artifactKind':'internal-2d-preview','productionThreeD':False,
                'compilerDigest':compiler_digest(),'inputDigest':source['inputDigest'],'planDigest':sha(canonical(plan)),
                'imageDigest':sha((folder/'result/preview.png').read_bytes())}}
    e=Engine(root/'preview',Provider(),preview_renderer=Renderer())
    q=e.estimate({'inputDigest':source['inputDigest'],'roomCount':1,'objectCount':1,'roomObjectCounts':[1],
        'photoCount':1,'photoBytes':len(image),'supportsGeometryRecipe':True})
    job=uid();v={'version':1,'inputs':inputs,'request':{'id':job,'inputDigest':source['inputDigest']},
        'layoutData':base64.b64encode(canonical(source['layout'])).decode(),'photosData':base64.b64encode(canonical(source['photos'])).decode(),
        'estimateID':q['id'],'acceptedEstimateUSD':q['estimatedUSD'],'consent':{'upload':True,'providerProcessing':True,'estimatedUSD':q['estimatedUSD']}}
    e.create(v);e.put_photo(job,photo['id'],image);e.commit(job);e.run_next()
    assert e.status(job)['status']=='done',e.status(job)
    return e,job,plan


class WholeHomeWorkerTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.root=Path(self.temp.name)
        self.engine,self.preview,self.plan=controlled_scene(self.root)
        self.worker=WholeHomeWorker(self.root/'models',self.engine,sys.executable)
        self.result=self.engine.status(self.preview)['result']
        self.approval=self.engine.approve(self.preview,{**self.result,'explicitConfirmation':True})['approvalID']
    def tearDown(self):self.temp.cleanup()
    def create(self):return self.worker.create(self.preview,self.approval)['id']
    def test_whole_home_source_requires_current_real_explicit_approval(self):
        with self.assertRaises(Failure):self.worker.create(self.preview,uid())
        with self.engine.db() as db:db.execute('update jobs set approval=null where id=?',(self.preview,))
        with self.assertRaises(Failure):self.create()
    def test_only_frozen_server_plan_can_be_submitted_no_caller_recipe_or_python(self):
        job=self.create();packet=json.loads((self.worker.folder(job)/'input.json').read_bytes())
        self.assertEqual(packet['recipe'],self.plan);self.assertEqual(packet['source']['planDigest'],sha(canonical(self.plan)))
        with self.assertRaises(TypeError):self.worker.create(self.preview,self.approval,recipe={'python':'print(1)'})
        self.assertEqual(self.engine.provider.calls,1)
    def test_same_model_identity_is_idempotent_without_another_process_or_provider_call(self):
        job=uid();a=self.worker.create(self.preview,self.approval,job_id=job);b=self.worker.create(self.preview,self.approval,job_id=job)
        self.assertEqual(a,b);self.assertEqual(self.engine.provider.calls,1)
    def test_changed_frozen_plan_or_preview_bytes_cannot_grant_three_d(self):
        folder=self.engine.root/'jobs'/self.preview
        path=folder/'geometry-plan.json';original=path.read_bytes();path.write_bytes(original+b' ')
        with self.assertRaises(Failure):self.create()
        path.write_bytes(original);(folder/'preview.png').write_bytes(b'corrupt')
        with self.assertRaises(Failure):self.create()
    def test_changed_compiler_version_fails_before_process_and_on_download(self):
        job=self.create()
        with patch('whole_home_worker.compiler_digest',return_value='b'*64):
            with self.assertRaises(Failure):self.worker.check_source(self.worker.state(job))
            with patch('blender_worker.subprocess.Popen') as call:self.worker.run(job);call.assert_not_called()
        self.assertEqual(self.worker.state(job)['status'],'failed')
    def test_superseded_approval_invalidates_status_export_and_artifact(self):
        job=self.create()
        with self.engine.db() as db:db.execute("update jobs set status='superseded',approval=null where id=?",(self.preview,))
        with self.assertRaises(Failure):self.worker.public_status(job)
        with patch('blender_worker.subprocess.Popen') as call:self.worker.run(job);call.assert_not_called()
        with self.assertRaises(Failure):self.worker.artifact(job,'model.usdz')
    def test_partial_output_never_appears_as_a_downloadable_whole_home(self):
        job=self.create();stage=self.worker.folder(job)/'staging';stage.mkdir();(stage/'model.usdz').write_bytes(b'partial')
        with self.assertRaises(Failure):self.worker.artifact(job,'model.usdz')
        self.worker.cancel(job);self.assertEqual(self.worker.public_status(job)['status'],'cancelled')
        with patch('blender_worker.subprocess.Popen') as call:self.assertFalse(self.worker.run_next());call.assert_not_called()
    def test_public_status_has_no_runtime_paths_process_ids_or_internal_packet(self):
        job=self.create();self.worker.write(job,pid=123456)
        status=self.worker.public_status(job)
        self.assertNotIn('pid',status);self.assertNotIn('packetDigest',status);self.assertNotIn(str(self.root),json.dumps(status))
        self.assertIsNone(status.get('result'));self.assertEqual(status['approvalID'],self.approval)

if __name__=='__main__':unittest.main()

class WholeHomeHTTPTests(unittest.TestCase):
    def setUp(self):
        import threading
        from server import CoordinatorHTTPServer
        self.temp=tempfile.TemporaryDirectory();root=Path(self.temp.name)
        self.engine,self.preview,self.plan=controlled_scene(root)
        self.worker=WholeHomeWorker(root/'models',self.engine,sys.executable);self.engine.model_worker=self.worker
        result=self.engine.status(self.preview)['result']
        self.approval=self.engine.approve(self.preview,{**result,'explicitConfirmation':True})['approvalID']
        self.token='c'*64;self.http=CoordinatorHTTPServer(('127.0.0.1',0),self.engine,self.token)
        self.thread=threading.Thread(target=self.http.serve_forever,daemon=True);self.thread.start()
        self.url='http://127.0.0.1:'+str(self.http.server_address[1])
    def tearDown(self):self.http.shutdown();self.http.server_close();self.thread.join(2);self.temp.cleanup()
    def request(self,path,body=None,token=None):
        import urllib.request,urllib.error
        data=canonical(body) if body is not None else None
        request=urllib.request.Request(self.url+path,data=data,headers={'Authorization':'Bearer '+(token or self.token),'Content-Type':'application/json'})
        opener=urllib.request.build_opener(urllib.request.ProxyHandler({}))
        try:
            with opener.open(request,timeout=5) as response:return response.status,json.load(response)
        except urllib.error.HTTPError as error:return error.code,json.load(error)
    def test_explicit_creation_is_idempotent_and_polling_does_not_start_a_child(self):
        job=uid();body={'id':job,'approvalID':self.approval,'explicitGeneration':True}
        with patch('blender_worker.subprocess.Popen') as launch:
            code,a=self.request('/v1/jobs/'+self.preview+'/models',body);self.assertEqual(code,200);self.assertEqual(a['status'],'queued')
            code,b=self.request('/v1/jobs/'+self.preview+'/models',body);self.assertEqual(code,200);self.assertEqual(a['id'],b['id'])
            self.assertEqual(self.request('/v1/models/'+job)[1]['status'],'queued')
            self.assertEqual(self.request('/v1/models/'+job+'/model.usdz')[0],422)
            code,c=self.request('/v1/models/'+job+'/cancel',{'explicitCancellation':True});self.assertEqual(code,200);self.assertEqual(c['status'],'cancelled')
            self.assertEqual(self.request('/v1/models/'+job)[1]['status'],'cancelled');launch.assert_not_called()
        self.assertEqual(self.engine.provider.calls,1)
    def test_auth_approval_and_explicit_generation_cannot_be_bypassed(self):
        job=uid();body={'id':job,'approvalID':self.approval,'explicitGeneration':True};path='/v1/jobs/'+self.preview+'/models'
        self.assertEqual(self.request(path,body,token='wrong')[0],401)
        for bad in ({**body,'explicitGeneration':False},{**body,'recipe':{}},{**body,'approvalID':uid()}):
            self.assertEqual(self.request(path,bad)[0],422)
        self.assertEqual(self.request('/v1/models/'+job)[0],404)
        self.assertFalse(self.worker.state_path(job).exists());self.assertEqual(self.engine.provider.calls,1)
