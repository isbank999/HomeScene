import io,json,tempfile,unittest,urllib.error
from pathlib import Path
from unittest.mock import Mock,patch
from PIL import Image
from contract import Failure,canonical,sha
from tripo_asset import TripoAssetClient,download,prepare
from test_generated_asset import fixture,encode


class TripoTransportTests(unittest.TestCase):
    def response(self,value):
        response=Mock();response.read.return_value=canonical(value);response.__enter__=Mock(return_value=response);response.__exit__=Mock(return_value=False);return response
    def test_upload_sends_only_one_file_to_fixed_endpoint_and_generation_is_separate(self):
        c=TripoAssetClient('unit-test-key');opener=Mock();c._opener=opener
        image=io.BytesIO();Image.new('RGBA',(256,256),(160,100,60,200)).save(image,format='PNG')
        opener.open.return_value=self.response({'code':0,'data':{'file_token':'file_fixture'}})
        self.assertEqual(c.upload(image.getvalue()),'file_fixture');req=opener.open.call_args.args[0]
        self.assertEqual(req.full_url,'https://openapi.tripo3d.ai/v3/files');self.assertIn(b'filename="reference.png"',req.data)
        self.assertNotIn(b'unit-test-key',req.data)
        opener.open.return_value=self.response({'code':0,'data':{'task_id':'task_fixture'}})
        self.assertEqual(c.create('file_fixture'),'task_fixture');req=opener.open.call_args.args[0];payload=json.loads(req.data)
        self.assertEqual(payload['input'],'file_fixture');self.assertEqual(payload['model'],'v3.1-20260211');self.assertTrue(payload['pbr']);self.assertEqual(payload['geometry_quality'],'standard')
        self.assertEqual(payload['texture_version'],'v3.5-20260815');self.assertTrue(payload['delight'])
    def test_credential_and_provider_body_do_not_escape_http_error(self):
        c=TripoAssetClient('unit-test-secret');c._opener=Mock()
        c._opener.open.side_effect=urllib.error.HTTPError('https://example.invalid',401,'secret detail',{},io.BytesIO(b'unit-test-secret private provider text'))
        with self.assertRaises(Failure) as e:c.create('file_fixture')
        self.assertNotIn('unit-test-secret',str(e.exception));self.assertNotIn('private provider',str(e.exception));self.assertEqual(e.exception.diagnostics,{'httpStatus':401})
        self.assertEqual(c._opener.open.call_count,1)
    def test_poll_never_posts_or_changes_task_identity(self):
        c=TripoAssetClient('unit-test-key');c._opener=Mock();c._opener.open.return_value=self.response({'code':0,'data':{'task_id':'task_fixture','status':'running','progress':40}})
        self.assertEqual(c.status('task_fixture')['progress'],40);self.assertEqual(c._opener.open.call_args.args[0].get_method(),'GET')
        c._opener.open.return_value=self.response({'code':0,'data':{'task_id':'task_other','status':'success','progress':100}})
        with self.assertRaises(Failure):c.status('task_fixture')
        with self.assertRaises(Failure):c.status('task_../../private')


class TripoDownloadTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.root=Path(self.temp.name);self.task='task_fixture'
        self.binary=encode(*fixture());self.journal('https://cdn.tripo3d.ai/model.glb?signature=private')
    def tearDown(self):self.temp.cleanup()
    def journal(self,url):
        (self.root/'state.json').write_bytes(canonical({'status':'success','taskID':self.task}))
        (self.root/'provider-status.json').write_bytes(canonical({'status':'success','task_id':self.task,'output':{'model_url':url}}))
    def response(self,data,length=None):
        response=io.BytesIO(data);response.headers={'Content-Length':str(len(data) if length is None else length)};return response
    def test_model_download_has_no_bearer_header_and_is_locally_verified(self):
        response=self.response(self.binary);opener=Mock();opener.open.return_value=response
        with patch('tripo_asset.urllib.request.build_opener',return_value=opener):result=download(self.root)
        req=opener.open.call_args.args[0];self.assertIsNone(req.get_header('Authorization'));self.assertEqual(result['digest'],sha(self.binary));self.assertFalse(result['visualAcceptance'])
        self.assertTrue((self.root/'asset.glb').is_file());self.assertFalse((self.root/'asset.glb.part').exists())
    def test_truncated_download_leaves_no_published_asset_and_does_not_generate(self):
        response=self.response(self.binary[:-4],len(self.binary));opener=Mock();opener.open.return_value=response
        with patch('tripo_asset.urllib.request.build_opener',return_value=opener):
            with self.assertRaises(Failure):download(self.root)
        self.assertFalse((self.root/'asset.glb').exists());self.assertFalse((self.root/'asset.glb.part').exists());self.assertEqual(opener.open.call_args.args[0].get_method(),'GET')
    def test_untrusted_host_credentials_and_redirect_target_are_never_contacted(self):
        for url in ('http://cdn.tripo3d.ai/a','https://127.0.0.1/a','https://cdn.tripo3d.ai.evil.test/a','https://x@cdn.tripo3d.ai/a'):
            self.journal(url)
            with patch('tripo_asset.urllib.request.build_opener') as opener:
                with self.assertRaises(Failure):download(self.root)
                opener.assert_not_called()

if __name__=='__main__':unittest.main()
