import copy,json,tempfile,threading,unittest,urllib.request,urllib.error
from pathlib import Path
from contract import Failure,canonical,sha
from engine import Engine
from local_furniture_analysis import VERSION
from test_service import fixture,FixtureProvider,uid
from server import CoordinatorHTTPServer


class LocalFixture:
    def __init__(self):self.calls=0;self.on_run=lambda:None
    def fingerprint(self):return 'f'*64
    def capability(self):return {'configured':True,'version':VERSION}
    def run(self,source,photos,folder,current):
        self.calls+=1;folder.mkdir(parents=True);self.on_run()
        result={'version':VERSION,'inputDigest':source['inputDigest'],
            'layoutDigest':sha(canonical(source['layout'])),'photosDigest':sha(canonical(source['photos'])),
            'providerRequests':0,'selectedAssetCount':0,'automaticSelectionEnabled':False,
            'materialApplicationAllowed':False,'geometryOverrides':[],
            'status':'evidence-insufficient','furnitureCount':1,'categoryCoverageCount':1,'visualCandidateObjectCount':0}
        (folder/'summary.json').write_bytes(canonical(result));return result


class JobLocalAnalysisTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.root=Path(self.temp.name);self.provider=FixtureProvider()
        self.engine=Engine(self.root,self.provider);self.worker=LocalFixture();self.engine.local_analysis_worker=self.worker
        self.value,self.photo,self.image=fixture()
        q=self.engine.estimate({'inputDigest':self.value['request']['inputDigest'],'roomCount':1,'objectCount':1,
            'photoCount':1,'photoBytes':len(self.image)})
        self.value.update(estimateID=q['id'],acceptedEstimateUSD=q['estimatedUSD'],
            consent={'upload':True,'providerProcessing':True,'estimatedUSD':q['estimatedUSD']})
        self.job=self.value['request']['id'];self.engine.create(self.value)
    def tearDown(self):self.temp.cleanup()
    def upload(self):self.engine.put_photo(self.job,self.photo['id'],self.image)

    def test_local_analysis_without_commit_or_provider_readiness_and_cached_reopen(self):
        self.upload();self.provider.ready=False
        original=self.engine.get(self.job)['submission'];r=self.engine.analyze_local_inputs(self.job)
        self.assertEqual(r['providerRequests'],0);self.assertEqual(self.provider.calls,0)
        self.assertEqual(self.engine.status(self.job)['status'],'uploading')
        reopened=Engine(self.root,self.provider);reopened.local_analysis_worker=self.worker
        self.assertEqual(reopened.analyze_local_inputs(self.job),r);self.assertEqual(self.worker.calls,1)
        self.assertEqual(self.engine.get(self.job)['submission'],original)
        self.assertIsNone(self.engine.status(self.job)['result']);self.assertIsNone(self.engine.status(self.job)['approvalID'])

    def test_ordinary_worker_runs_local_stage_before_any_provider_request(self):
        self.upload();self.engine.commit(self.job)
        self.worker.on_run=lambda:self.assertEqual(self.provider.calls,0)
        self.engine.run_next();self.assertEqual(self.worker.calls,1)
        self.assertEqual(self.engine.status(self.job)['status'],'done')

    def test_missing_or_changed_photo_cannot_bypass_verification(self):
        with self.assertRaises(Failure):self.engine.analyze_local_inputs(self.job)
        self.upload();self.engine.analyze_local_inputs(self.job)
        (self.root/'jobs'/self.job/'photos'/(self.photo['id']+'.jpg')).write_bytes(b'changed')
        with self.assertRaises(Failure):self.engine.analyze_local_inputs(self.job)

    def test_cancel_during_local_work_does_not_publish_and_calls_no_provider(self):
        self.upload();self.worker.on_run=lambda:self.engine.cancel(self.job)
        with self.assertRaises(Failure):self.engine.analyze_local_inputs(self.job)
        self.assertFalse((self.root/'jobs'/self.job/'local-furniture-analysis.json').exists())
        self.assertEqual(self.provider.calls,0);self.assertEqual(self.engine.status(self.job)['status'],'cancelled')

    def test_local_failure_stops_before_paid_work_without_automatic_retry(self):
        self.upload();self.engine.commit(self.job)
        def fail():raise Failure('local_unavailable','Local fixture failure')
        self.worker.on_run=fail;self.engine.run_next()
        self.assertEqual(self.provider.calls,0);self.assertEqual(self.engine.status(self.job)['status'],'failed')
        self.worker.on_run=lambda:None;self.engine.analyze_local_inputs(self.job)
        self.assertEqual(self.provider.calls,0);self.assertEqual(self.engine.status(self.job)['status'],'failed')

    def test_runtime_change_during_analysis_never_publishes_stale_results(self):
        self.upload()
        self.worker.on_run=lambda:setattr(self.worker,'fingerprint',lambda:'e'*64)
        with self.assertRaises(Failure):self.engine.analyze_local_inputs(self.job)
        self.assertFalse((self.root/'jobs'/self.job/'local-furniture-analysis.json').exists())

    def test_changed_summary_and_injected_geometry_or_selection_are_refused(self):
        self.upload();self.engine.analyze_local_inputs(self.job)
        pointer=json.loads((self.root/'jobs'/self.job/'local-furniture-analysis.json').read_bytes())
        path=self.root/'jobs'/self.job/'local-furniture'/pointer['runID']/'summary.json'
        data=json.loads(path.read_bytes());data['selectedAssetCount']=1;path.write_bytes(canonical(data))
        with self.assertRaises(Failure):self.engine.local_furniture_summary(self.job)
        self.assertEqual(self.engine.status(self.job)['localFurnitureAnalysis']['status'],'invalid-evidence')

    def test_authenticated_http_can_only_request_explicit_local_analysis(self):
        self.upload();self.provider.ready=False
        server=CoordinatorHTTPServer(('127.0.0.1',0),self.engine,'local-test-token')
        thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
        base=f'http://127.0.0.1:{server.server_address[1]}/v1/jobs/{self.job}/'
        try:
            def request(path,data=None,token='local-test-token'):
                return urllib.request.urlopen(urllib.request.Request(base+path,data=canonical(data) if data is not None else None,
                    headers={'Authorization':'Bearer '+token,'Content-Type':'application/json'}),timeout=10)
            with self.assertRaises(urllib.error.HTTPError) as error:request('analyze-furniture',{'localOnly':True},token='wrong')
            self.assertEqual(error.exception.code,401)
            with self.assertRaises(urllib.error.HTTPError):request('analyze-furniture',{'localOnly':False})
            with request('analyze-furniture',{'localOnly':True}) as response:result=json.load(response)
            with request('furniture-analysis.json') as response:self.assertEqual(json.load(response),result)
            self.assertEqual(self.provider.calls,0);self.assertEqual(self.engine.status(self.job)['status'],'uploading')
        finally:server.shutdown();server.server_close();thread.join(timeout=5)


if __name__=='__main__':unittest.main()
