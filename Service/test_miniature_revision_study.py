import base64,io,tempfile,threading,unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock
from PIL import Image,ImageDraw
from contract import Failure,canonical
from engine import atomic
from miniature_revision_study import MiniatureRevisionStudy


def png(color,size=(320,256)):
    image=Image.new('RGB',size,color);stream=io.BytesIO();image.save(stream,format='PNG');return stream.getvalue()


class RevisionStudyTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.addCleanup(self.temp.cleanup)
        self.study=MiniatureRevisionStudy(Path(self.temp.name)/'pilot')
        mask=Image.new('L',(320,256));ImageDraw.Draw(mask).rectangle((90,80,150,160),fill=255)
        stream=io.BytesIO();mask.save(stream,format='PNG')
        self.scope=self.study.prepare(png('beige'),stream.getvalue(),png('white'),'Rotate bed',
            model='test',route='local-proxy',basis={'humanDirection':'fixture'})
        self.consent={'scopeDigest':self.scope['scopeDigest'],'explicitGeneration':True,'maximumGenerationRequests':1,
            'upload':True,'providerProcessing':True,'humanSource':'fixture only','acknowledgeUnpricedProxy':True}
        self.response={'data':[{'b64_json':base64.b64encode(png('blue')).decode()}]}
        self.provider=SimpleNamespace(image='test',route='local-proxy',
            env={'HOMESCENE_GENERATION_POLICY':'miniature_scene_pilot','HOMESCENE_MINIATURE_LOCAL_REVISION_ENABLED':'1'},
            request=Mock(return_value=self.response))

    def test_prepared_and_foreign_consent_never_submit(self):
        self.assertFalse(self.study.run(self.provider));self.provider.request.assert_not_called()
        with self.assertRaises(Failure):self.study.authorize({**self.consent,'scopeDigest':'a'*64})
        self.assertEqual(self.study.read('state.json')['attempts'],0)

    def test_authorized_run_once_then_restart_keeps_candidate_and_base(self):
        original=(self.study.root/'baseline.png').read_bytes();self.study.authorize(self.consent)
        self.assertTrue(self.study.run(self.provider));self.assertEqual(self.study.read('state.json')['status'],'done')
        resumed=MiniatureRevisionStudy(self.study.root)
        self.assertFalse(resumed.run(self.provider));self.assertFalse(resumed.recover())
        self.assertEqual(self.provider.request.call_count,1)
        self.assertEqual((self.study.root/'baseline.png').read_bytes(),original)
        with Image.open(self.study.root/'candidate.png') as result:
            self.assertEqual(result.getpixel((10,10)),(245,245,220));self.assertEqual(result.getpixel((100,100)),(0,0,255))

    def test_timeout_and_restart_never_replay_attempt(self):
        self.study.authorize(self.consent);self.provider.request.side_effect=Failure('outcome_unknown','Fixture timeout')
        self.study.run(self.provider);self.assertEqual(self.study.read('state.json')['status'],'needs_review')
        resumed=MiniatureRevisionStudy(self.study.root);resumed.recover()
        self.assertFalse(resumed.run(self.provider));self.assertEqual(self.provider.request.call_count,1)
        with self.assertRaises(Failure):resumed.authorize(self.consent)

    def test_saved_response_is_finalized_locally_after_crash(self):
        self.study.authorize(self.consent);self.study.write_state(status='working',attempts=1)
        atomic(self.study.root/'provider-response.json',canonical(self.response))
        resumed=MiniatureRevisionStudy(self.study.root);self.assertTrue(resumed.recover())
        self.assertEqual(resumed.read('state.json')['status'],'done');self.provider.request.assert_not_called()

    def test_cancel_during_request_cannot_publish_result(self):
        entered=threading.Event();release=threading.Event()
        def delayed(*_):entered.set();release.wait(3);return self.response
        self.provider.request.side_effect=delayed;self.study.authorize(self.consent)
        thread=threading.Thread(target=lambda:self.study.run(self.provider));thread.start()
        self.assertTrue(entered.wait(2));self.assertFalse(MiniatureRevisionStudy(self.study.root).recover())
        self.study.cancel();release.set();thread.join(3);self.assertFalse(thread.is_alive())
        self.assertEqual(self.study.read('state.json')['status'],'cancelled')
        self.assertTrue((self.study.root/'provider-response.json').is_file())
        self.assertFalse((self.study.root/'candidate.png').exists())

    def test_tampered_asset_stops_before_request(self):
        self.study.authorize(self.consent);atomic(self.study.root/'guide.png',png('red'))
        with self.assertRaises(Failure):self.study.run(self.provider)
        self.provider.request.assert_not_called();self.assertEqual(self.study.read('state.json')['attempts'],0)

    def test_canvas_mismatch_saves_paid_response_without_auto_retry(self):
        self.provider.request.return_value={'data':[{'b64_json':base64.b64encode(png('blue',(400,300))).decode()}]}
        self.study.authorize(self.consent);self.study.run(self.provider)
        self.assertEqual(self.study.read('state.json')['status'],'failed');self.assertTrue((self.study.root/'provider-candidate.bin').is_file())
        self.study.recover();self.assertFalse(self.study.run(self.provider));self.assertEqual(self.provider.request.call_count,1)


if __name__=='__main__':unittest.main()
