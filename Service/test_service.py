import base64
import copy
import io
import json
import ssl
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
import uuid
from pathlib import Path
from unittest.mock import PropertyMock, patch

from PIL import Image
from contract import Failure, STYLE_DIGEST, canonical, sha, validate_submission
from engine import Engine
from provider import OpenAIProvider
from server import CoordinatorHTTPServer, initialize
from cryptography import x509
from cryptography.x509.oid import ExtendedKeyUsageOID


def uid():
    return str(uuid.uuid4()).upper()


def fixture():
    project, coordinate, layout_id, room_id = uid(), uid(), uid(), uid()
    vertices = [{'id': uid(), 'x': x, 'z': z} for x, z in [(-2,-1.5),(2,-1.5),(2,1.5),(-2,1.5)]]
    furniture = {'id': uid(), 'kind': 'furniture', 'category': 'chair', 'dimensions': [.7,.9,.6],
                 'transform': [1,0,0,0,0,1,0,0,0,0,1,0,.5,.45,0,1]}
    layout = {'version': 1, 'id': layout_id, 'draftID': project, 'coordinateSessionID': coordinate,
              'sourceDigest': 'a'*64, 'revision': 1, 'acceptedAt': 1, 'shared': [], 'manuallyAdjusted': False,
              'rooms': [{'id': room_id, 'name': '测试房间', 'height': 2.8, 'plan': {'vertices': vertices, 'openings': [], 'floorID': uid(), 'thickness': .1},
                         'sourceObjects': [furniture], 'unplacedOpenings': [], 'internalPassages': []}]}
    output = io.BytesIO(); Image.new('RGB', (64,48), '#d9c7ad').save(output, format='JPEG'); image = output.getvalue()
    photo = {'id': uid(), 'roomID': room_id, 'layoutID': layout_id, 'digest': sha(image), 'width': 64, 'height': 48, 'bytes': len(image)}
    a, b = canonical(layout), canonical([photo])
    inputs = {'projectID': project, 'layoutDigest': sha(a), 'photosDigest': sha(b), 'styleDigest': STYLE_DIGEST}
    value = {'version': 1, 'inputs': inputs, 'request': {'id': uid(), 'inputDigest': sha(canonical(inputs))},
             'layoutData': base64.b64encode(a).decode(), 'photosData': base64.b64encode(b).decode()}
    return value, photo, image


class FixtureProvider:
    name, vision, image, ready = 'fixture', 'fixture-vision', 'fixture-image', True
    def __init__(self):
        self.calls = 0
    def pricing(self):
        return (.01, .02)
    def capability(self):
        return {'configured': True, 'provider': self.name, 'visionModel': self.vision, 'imageModel': self.image, 'threeDConfigured': False, 'message': 'controlled fixture only'}
    def analyze(self, room, photos, record, album=None):
        self.calls += 1; record('fixture-request')
        return {'wall': {'color': '#fff5e3', 'material': 'paint'}, 'floor': {'color': '#be996d', 'material': 'wood'},
                'objects': [{'id': item['id'], 'color': '#995c35', 'material': 'leather', 'style': 'controlled chair',
                             'representation':{'kind':'floor_furniture','evidenceSufficient':True,'evidencePhotoIDs':[p['id'] for p,_ in photos]}} for item in room['sourceObjects'] if item['kind']=='furniture']}, {}, 'fixture-response'
    def sprite(self, item, appearance, photos, record):
        self.calls += 1; record('fixture-request')
        image = Image.new('RGBA', (64,64), (0,0,0,0))
        image.paste((150,90,50,255), (12,6,52,58))
        data=io.BytesIO(); image.save(data, format='PNG'); return data.getvalue(), {}, None


class ServiceTests(unittest.TestCase):
    def setUp(self):
        self.folder=tempfile.TemporaryDirectory(); self.root=Path(self.folder.name)
        self.provider=FixtureProvider(); self.engine=Engine(self.root,self.provider)
        self.value,self.photo,self.image=fixture()
    def tearDown(self):
        self.folder.cleanup()
    def prepare(self, value=None):
        value=copy.deepcopy(value or self.value)
        layout,photos,count=validate_submission(value)
        q=self.engine.estimate({'inputDigest':value['request']['inputDigest'],'roomCount':len(layout['rooms']),
                                'objectCount':count,'photoCount':len(photos),'photoBytes':sum(p['bytes'] for p in photos)})
        value.update(estimateID=q['id'],acceptedEstimateUSD=q['estimatedUSD'],consent={'upload':True,'providerProcessing':True,'estimatedUSD':q['estimatedUSD']})
        self.engine.create(value); return value
    def complete(self, value=None):
        value=self.prepare(value);job=value['request']['id']
        self.engine.put_photo(job,self.photo['id'],self.image);self.engine.commit(job)
        self.assertTrue(self.engine.run_next());return job
    def test_complete_job_has_real_png_and_exact_confirmed_geometry(self):
        job=self.complete();status=self.engine.status(job)
        self.assertEqual(status['status'],'done');self.assertEqual(self.provider.calls,2)
        png=self.engine.artifact(job,'preview.png');design=self.engine.artifact(job,'design.json')
        self.assertEqual(sha(png),status['result']['imageDigest']);self.assertEqual(sha(design),status['result']['designDigest'])
        expected=validate_submission(self.value)[0]
        self.assertEqual(json.loads(design)['layout'],expected)
        with Image.open(io.BytesIO(png)) as image:self.assertGreater(image.width,512)
    def test_duplicate_submit_commit_and_poll_do_not_repeat_provider_calls(self):
        value=self.prepare();job=value['request']['id']
        self.engine.create(value);self.engine.put_photo(job,self.photo['id'],self.image)
        self.engine.put_photo(job,self.photo['id'],self.image);self.engine.commit(job);self.engine.commit(job)
        self.engine.run_next();self.engine.commit(job);self.assertFalse(self.engine.run_next())
        self.assertEqual(self.provider.calls,2)
    def test_changed_input_cannot_reuse_task_or_estimate(self):
        value=self.prepare();changed=copy.deepcopy(value);changed['consent']['upload']=False
        with self.assertRaises(Failure):self.engine.create(changed)
        changed=copy.deepcopy(value);changed['request']['id']=uid()
        with self.assertRaises(Failure):self.engine.create(changed)
        self.assertEqual(self.provider.calls,0)
    def test_upload_integrity_and_explicit_consent_precede_any_provider_call(self):
        value=self.prepare();job=value['request']['id']
        with self.assertRaises(Failure):self.engine.put_photo(job,self.photo['id'],b'wrong')
        with self.assertRaises(Failure):self.engine.commit(job)
        self.assertEqual(self.provider.calls,0)
    def test_approval_is_explicit_bound_to_preview_and_idempotent(self):
        job=self.complete();preview=self.engine.status(job)['result']
        with self.assertRaises(Failure):self.engine.approve(job,preview)
        body={**preview,'explicitConfirmation':True};first=self.engine.approve(job,body)
        self.assertEqual(self.engine.approve(job,body),first);self.assertFalse(first['threeDConfigured'])
        with self.assertRaises(Failure):self.engine.approve(job,{**body,'imageDigest':'a'*64})
    def test_new_job_supersedes_old_approval_and_late_result(self):
        old=self.complete();preview=self.engine.status(old)['result'];self.engine.approve(old,{**preview,'explicitConfirmation':True})
        new=copy.deepcopy(self.value);new['request']['id']=uid();self.prepare(new)
        self.assertEqual(self.engine.status(old)['status'],'superseded')
        self.assertIsNone(self.engine.status(old)['approvalID'])
        with self.assertRaises(Failure):self.engine.approve(old,{**preview,'explicitConfirmation':True})
    def test_cancel_before_work_prevents_calls_and_generation(self):
        value=self.prepare();job=value['request']['id'];self.engine.put_photo(job,self.photo['id'],self.image)
        self.engine.commit(job);self.engine.cancel(job);self.assertFalse(self.engine.run_next());self.assertEqual(self.provider.calls,0)
    def test_restart_does_not_retry_unknown_started_call(self):
        value=self.prepare();job=value['request']['id']
        with self.engine.db() as db:
            db.execute("update jobs set status='working' where id=?",(job,))
            db.execute("insert into calls(job,step,status) values(?,?,'started')",(job,'uncertain'))
        restarted=Engine(self.root,self.provider);restarted.recover()
        self.assertEqual(restarted.status(job)['status'],'needs_review');self.assertFalse(restarted.run_next());self.assertEqual(self.provider.calls,0)
    def test_incomplete_or_tampered_layout_never_enters_queue(self):
        value=copy.deepcopy(self.value);value['layoutData']=base64.b64encode(b'{}').decode()
        with self.assertRaises(Failure):validate_submission(value)
        value=copy.deepcopy(self.value);layout=validate_submission(value)[0];layout['acceptedAt']=None
        a=canonical(layout);value['layoutData']=base64.b64encode(a).decode();value['inputs']['layoutDigest']=sha(a);value['request']['inputDigest']=sha(canonical(value['inputs']))
        with self.assertRaises(Failure):validate_submission(value)
    def test_unconfigured_server_never_issues_estimate(self):
        provider=OpenAIProvider({});engine=Engine(self.root/'empty',provider)
        with self.assertRaises(Failure):engine.estimate({'inputDigest':'a'*64})
        self.assertFalse(provider.ready)
    def test_unreviewed_cost_policy_blocks_the_old_per_object_path_before_transport(self):
        for policy in [None,'cost_review','unknown']:
            values={'OPENAI_API_KEY':'unit-test-not-a-key','OPENAI_VISION_MODEL':'fixture'}
            if policy is not None:values['HOMESCENE_GENERATION_POLICY']=policy
            provider=OpenAIProvider(values)
            with patch.object(OpenAIProvider,'ready',new_callable=PropertyMock,return_value=True),patch('urllib.request.urlopen') as send:
                engine=Engine(self.root/str(policy),provider)
                self.assertFalse(engine.capability()['configured']);self.assertFalse(engine.capability()['productionReady'])
                with self.assertRaises(Failure) as raised:provider.request('responses',{},lambda _:None)
                self.assertEqual(raised.exception.code,'cost_review')
                with self.assertRaises(Failure):engine.estimate({})
                send.assert_not_called()
    def test_provider_timeout_is_not_retried_and_never_exposes_headers(self):
        provider=OpenAIProvider({'OPENAI_API_KEY':'unit-test-not-a-key','OPENAI_VISION_MODEL':'fixture','HOMESCENE_GENERATION_POLICY':'per_object_pilot'})
        with patch.object(OpenAIProvider,'ready',new_callable=PropertyMock,return_value=True),patch('urllib.request.urlopen',side_effect=TimeoutError('sensitive request')) as request:
            with self.assertRaises(Failure) as raised:provider.request('responses',{},lambda _:None)
            self.assertEqual(request.call_count,1);self.assertEqual(raised.exception.code,'outcome_unknown');self.assertNotIn('sensitive',raised.exception.message)
    def test_http_errors_preserve_status_and_distinguish_quota_from_rate_without_retry(self):
        provider=OpenAIProvider({'OPENAI_API_KEY':'unit-test-not-a-key','OPENAI_VISION_MODEL':'fixture','HOMESCENE_GENERATION_POLICY':'per_object_pilot'})
        cases=[(429,'insufficient_quota','provider_quota'),(429,'rate_limit_exceeded','provider_rate_limit'),
               (401,'invalid_api_key','provider_auth'),(403,'permission_denied','provider_access'),
               (400,'invalid_request_error','provider_input'),(503,None,'provider_unavailable'),
               (429,None,'provider_rejected')]
        for status,code,expected in cases:
            with self.subTest(status=status,code=code):
                data=canonical({'error':{'code':code,'type':'invalid_request_error','param':'input.private-message','message':'CANARY-SECRET should never be stored'}})
                error=urllib.error.HTTPError('https://api.openai.com/v1/responses',status,'failure',{'x-request-id':'req_unit'},io.BytesIO(data))
                with patch.object(OpenAIProvider,'ready',new_callable=PropertyMock,return_value=True),patch('urllib.request.urlopen',side_effect=error) as send:
                    with self.assertRaises(Failure) as raised:provider.request('responses',{},lambda _:None)
                    failure=raised.exception;self.assertEqual(send.call_count,1);self.assertEqual(failure.code,expected)
                    self.assertEqual(failure.diagnostics['httpStatus'],status);self.assertEqual(failure.diagnostics['parameterRoot'],'input')
                    self.assertNotIn('CANARY-SECRET',failure.message+json.dumps(failure.diagnostics))
                    self.assertNotIn('private-message',json.dumps(failure.diagnostics))
    def test_malformed_or_secret_bearing_provider_fields_are_not_stored(self):
        for body in [b'not-json',b'x'*20_000,canonical({'error':{'code':['secret'],'type':{'secret':True},'param':'CANARY-SECRET','message':'CANARY-SECRET'}})]:
            error=urllib.error.HTTPError('https://api.openai.com/v1/responses',400,'failure',{},io.BytesIO(body))
            failure=OpenAIProvider.http_failure(error)
            self.assertEqual(failure.code,'provider_input');self.assertEqual(failure.diagnostics['httpStatus'],400)
            self.assertNotIn('CANARY-SECRET',failure.message+json.dumps(failure.diagnostics))
    def test_current_billing_limit_codes_are_preserved_and_not_mistaken_for_rate_limits(self):
        cases={'credit_balance_exhausted':'provider_credit_balance',
               'organization_spend_limit_exceeded':'provider_org_spend_limit',
               'project_spend_limit_exceeded':'provider_project_spend_limit',
               'organization_usage_limit_exceeded':'provider_org_usage_limit'}
        for code,expected in cases.items():
            with self.subTest(code=code):
                body=canonical({'error':{'code':code,'type':'insufficient_quota','message':'CANARY-SECRET'}})
                failure=OpenAIProvider.http_failure(urllib.error.HTTPError('https://api.openai.com/v1/responses',429,'failure',{},io.BytesIO(body)))
                self.assertEqual(failure.code,expected);self.assertEqual(failure.diagnostics['providerCode'],code)
                self.assertNotIn('CANARY-SECRET',failure.message+json.dumps(failure.diagnostics))
    def test_quota_hold_is_visible_after_restart_and_blocks_new_estimates_without_provider_calls(self):
        diagnostic={'httpStatus':429,'providerType':'insufficient_quota'}
        self.assertTrue(self.engine.hold_generation(Failure('provider_quota','API额度不足',502,diagnostics=diagnostic),'req_unit'))
        restored=Engine(self.root,self.provider);restored.recover()
        capability=restored.capability()
        self.assertFalse(capability['configured']);self.assertTrue(capability['configurationComplete']);self.assertTrue(capability['generationHeld'])
        self.assertEqual(capability['generationHold']['diagnostics'],diagnostic)
        with self.assertRaises(Failure) as raised:restored.estimate({'inputDigest':'a'*64,'roomCount':1,'objectCount':1,'photoCount':1,'photoBytes':1})
        self.assertEqual(raised.exception.code,'provider_quota');self.assertFalse(restored.run_next());self.assertEqual(self.provider.calls,0)
    def test_quota_holds_other_queued_uploads_and_clearing_never_replays_them(self):
        first=self.prepare();a=first['request']['id'];self.engine.put_photo(a,self.photo['id'],self.image);self.engine.commit(a)
        other,photo,image=fixture();second=self.prepare(other);b=second['request']['id']
        with patch.object(self.provider,'analyze',side_effect=Failure('provider_quota','API额度不足',502)) as send:
            self.assertTrue(self.engine.run_next());self.assertEqual(send.call_count,1)
            self.assertEqual(self.engine.status(a)['status'],'failed');self.assertEqual(self.engine.status(b)['status'],'needs_review')
            self.assertFalse(self.engine.run_next())
            with self.assertRaises(Failure):self.engine.clear_generation_hold()
            cleared=self.engine.clear_generation_hold(confirmed=True)
            self.assertEqual(cleared,{'cleared':True,'resumedJobs':0,'providerRequests':0})
            self.assertTrue(self.engine.capability()['configured']);self.assertFalse(self.engine.run_next());self.assertEqual(send.call_count,1)
            self.assertEqual(self.engine.status(b)['status'],'needs_review')
    def test_quota_blocks_already_quoted_new_job_and_commit_but_leaves_existing_data(self):
        value=self.prepare();job=value['request']['id']
        other,photo,image=fixture()
        quote=self.engine.estimate({'inputDigest':other['request']['inputDigest'],'roomCount':1,'objectCount':1,'photoCount':1,'photoBytes':len(image)})
        other.update(estimateID=quote['id'],acceptedEstimateUSD=quote['estimatedUSD'],consent={'upload':True,'providerProcessing':True,'estimatedUSD':quote['estimatedUSD']})
        self.engine.hold_generation(Failure('provider_credit_balance','API余额不足',502))
        self.assertEqual(self.engine.status(job)['status'],'needs_review')
        self.assertEqual(self.engine.commit(job)['status'],'needs_review')
        with self.assertRaises(Failure):self.engine.create(other)
        with self.assertRaises(Failure):self.prepare()
        self.assertEqual(self.provider.calls,0)
    def test_input_error_does_not_suspend_unrelated_generation_and_corrupt_hold_fails_closed(self):
        self.assertFalse(self.engine.hold_generation(Failure('provider_input','输入有误',502)))
        self.assertTrue(self.engine.capability()['configured'])
        with self.engine.db() as db:db.execute("insert into service_state values('generation_hold',?)",(b'not-json',))
        self.assertFalse(self.engine.capability()['configured']);self.assertFalse(self.engine.run_next())
        with self.assertRaises(Failure):self.engine.estimate({})
        self.assertEqual(self.provider.calls,0)
    def test_provider_diagnostic_survives_failed_job_and_restart_without_replaying(self):
        self.prepare();job=self.value['request']['id']
        self.engine.put_photo(job,self.photo['id'],self.image);self.engine.commit(job)
        diagnostic={'httpStatus':429,'providerCode':'insufficient_quota','providerType':'insufficient_quota'}
        with patch.object(self.provider,'analyze',side_effect=Failure('provider_quota','额度不足',502,diagnostics=diagnostic)) as send:
            self.assertTrue(self.engine.run_next());self.assertEqual(send.call_count,1)
            result=self.engine.status(self.value['request']['id']);self.assertEqual(result['status'],'failed')
            self.assertEqual(result['error']['providerError'],diagnostic)
            with self.engine.db() as db:
                call=db.execute('select usage from calls').fetchone()
            self.assertEqual(json.loads(call['usage'])['providerError'],diagnostic)
            self.engine.recover();self.assertFalse(self.engine.run_next());self.assertEqual(send.call_count,1)
    def test_https_auth_and_input_boundary(self):
        connection=initialize(self.root/'tls','localhost',7443)
        server=CoordinatorHTTPServer(('127.0.0.1',0),self.engine,connection['token'])
        context=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER);context.load_cert_chain(self.root/'tls/server.crt',self.root/'tls/server.key')
        server.socket=context.wrap_socket(server.socket,server_side=True)
        thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
        trust=ssl.create_default_context(cafile=str(self.root/'tls/server.crt'));url=f'https://localhost:{server.server_port}/v1/capabilities'
        opener=urllib.request.build_opener(urllib.request.ProxyHandler({}),urllib.request.HTTPSHandler(context=trust))
        try:
            with self.assertRaises(urllib.error.HTTPError) as error:opener.open(url)
            self.assertEqual(error.exception.code,401)
            error.exception.close()
            request=urllib.request.Request(url,headers={'Authorization':'Bearer '+connection['token']})
            with opener.open(request) as response:self.assertEqual(json.load(response)['provider'],'fixture')
        finally:server.shutdown();server.server_close();thread.join()
    def test_certificate_has_server_usage_and_is_not_a_ca(self):
        initialize(self.root/'certificate','localhost',7443)
        cert=x509.load_pem_x509_certificate((self.root/'certificate/server.crt').read_bytes())
        self.assertIn(ExtendedKeyUsageOID.SERVER_AUTH,cert.extensions.get_extension_for_class(x509.ExtendedKeyUsage).value)
        self.assertFalse(cert.extensions.get_extension_for_class(x509.BasicConstraints).value.ca)


if __name__=='__main__':unittest.main()
