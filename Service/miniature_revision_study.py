"""Durable internal local-edit pilot; not an app approval/adoption API.

Preparation is offline. A trusted coordinator supplies fresh human consent for
the frozen scope. An attempted call is never automatically repeated, including
after a crash. Saved provider responses can be finalized locally after restart.
"""
import base64
import fcntl
import json
import threading
from pathlib import Path

from contract import Failure,canonical,require,sha
from engine import atomic
from miniature_local_revision import edit_payload,finalize_edit


class MiniatureRevisionStudy:
    def __init__(self,root):
        self.root=Path(root);self.lock=threading.RLock()

    def read(self,name):return json.loads((self.root/name).read_bytes())

    def write_state(self,*,if_status=None,**changes):
        # A separate state lock lets cancellation finish while HTTP is pending.
        with self.lock,(self.root/'.state.lock').open('a+b') as handle:
            fcntl.flock(handle,fcntl.LOCK_EX)
            state=self.read('state.json')
            if if_status is not None and state['status'] not in if_status:return state
            state.update(changes)
            atomic(self.root/'state.json',canonical(state));return state

    def prepare(self,baseline,mask,guide,instruction,*,model,route,references=(),basis):
        require(route in ('official','local-proxy') and isinstance(basis,dict))
        payload,receipt=edit_payload(baseline,mask,guide,instruction,model=model,references=references)
        self.root.mkdir(parents=True,exist_ok=False,mode=0o700)
        files={'baseline.png':baseline,'editable-mask.png':mask,'guide.png':guide,
               **{'reference-'+str(i)+'.bin':raw for i,raw in enumerate(references)}}
        for name,data in files.items():atomic(self.root/name,data)
        packet={'version':'miniature-local-edit-pilot-v1','model':model,'route':route,
            'receipt':receipt,'basis':basis,'instruction':instruction,
            'files':{name:sha(data) for name,data in files.items()},
            'maximumGenerationRequests':1,'automaticRetries':0,'homeAdopted':False,'threeDGenerated':False}
        atomic(self.root/'packet.json',canonical(packet))
        scope={'scopeDigest':sha(canonical(packet)),'requestDigest':receipt['requestDigest'],
            'imageCount':receipt['imageCount'],'model':model,'route':route,
            'maximumGenerationRequests':1,'actualUSDUnknown':route=='local-proxy',
            'sourceBaselineDigest':receipt['baselineDigest']}
        atomic(self.root/'scope.json',canonical(scope))
        atomic(self.root/'state.json',canonical({'status':'prepared','attempts':0,
            'homeAdopted':False,'threeDGenerated':False,'scopeDigest':scope['scopeDigest']}))
        return scope

    def inputs(self):
        packet=self.read('packet.json');scope=self.read('scope.json')
        require(sha(canonical(packet))==scope['scopeDigest'],'局部修正范围已变化，未发起请求。')
        data={}
        for name,expected in packet['files'].items():
            require(Path(name).name==name and not (self.root/name).is_symlink())
            raw=(self.root/name).read_bytes();require(sha(raw)==expected,'局部修正资料已变化，未发起请求。');data[name]=raw
        refs=[data['reference-'+str(i)+'.bin'] for i in range(packet['receipt']['imageCount']-2)]
        payload,receipt=edit_payload(data['baseline.png'],data['editable-mask.png'],data['guide.png'],
            packet['instruction'],model=packet['model'],references=refs)
        require(receipt==packet['receipt'] and sha(canonical(payload))==scope['requestDigest'])
        return packet,scope,data,payload

    def authorize(self,consent):
        # This is a trusted internal entry point, not a consent assertion accepted
        # from an unauthenticated client. Matching an old image's consent fails.
        _,scope,_,_=self.inputs()
        require(isinstance(consent,dict) and consent.get('scopeDigest')==scope['scopeDigest']
            and consent.get('explicitGeneration') is True and consent.get('maximumGenerationRequests')==1
            and consent.get('upload') is True and consent.get('providerProcessing') is True
            and isinstance(consent.get('humanSource'),str) and len(consent['humanSource'])>0)
        if scope['actualUSDUnknown']:require(consent.get('acknowledgeUnpricedProxy') is True)
        with self.lock,(self.root/'.worker.lock').open('a+b') as handle:
            fcntl.flock(handle,fcntl.LOCK_EX|fcntl.LOCK_NB)
            state=self.read('state.json');require(state['status'] in ('prepared','authorized') and state['attempts']==0)
            atomic(self.root/'consent.json',canonical(consent))
            return self.write_state(if_status=('prepared','authorized'),status='authorized')

    def cancel(self):return self.write_state(if_status=('prepared','authorized','working','needs_review','failed'),status='cancelled')

    def finish_response(self):
        _,_,data,_=self.inputs();value=self.read('provider-response.json')
        require(len(value.get('data',[]))==1 and isinstance(value['data'][0].get('b64_json'),str))
        try:raw=base64.b64decode(value['data'][0]['b64_json'],validate=True)
        except ValueError:raise Failure('provider_image_invalid','局部修正结果无法解码，原图保留。') from None
        atomic(self.root/'provider-candidate.bin',raw)
        image,report=finalize_edit(data['baseline.png'],data['editable-mask.png'],raw)
        report.update(externalCalls=1,usage=value.get('usage',{}),visualAcceptance='pending')
        atomic(self.root/'candidate.png',image);atomic(self.root/'result.json',canonical(report))
        self.write_state(if_status=('working','needs_review','failed'),status='done',candidateDigest=sha(image))

    def run(self,provider):
        with (self.root/'.worker.lock').open('a+b') as handle:
            try:fcntl.flock(handle,fcntl.LOCK_EX|fcntl.LOCK_NB)
            except BlockingIOError:return False
            state=self.read('state.json')
            if state['status']!='authorized' or state['attempts']!=0:return False
            packet,scope,_,payload=self.inputs();consent=self.read('consent.json')
            require(consent['scopeDigest']==scope['scopeDigest'])
            require(provider.image==packet['model'] and provider.route==packet['route'])
            require(provider.env.get('HOMESCENE_MINIATURE_LOCAL_REVISION_ENABLED')=='1'
                and provider.env.get('HOMESCENE_GENERATION_POLICY')=='miniature_scene_pilot')
            if self.write_state(if_status=('authorized',),status='working',attempts=1)['status']!='working':return False
            try:
                def record(request_id):self.write_state(providerRequestID=request_id)
                # Persist before parsing/decoding/shape validation. Recovery can
                # then reuse a paid response instead of submitting another call.
                value=provider.request('images/edits',payload,record)
                atomic(self.root/'provider-response.json',canonical(value))
                if self.read('state.json')['status']!='cancelled':self.finish_response()
            except Exception as error:
                if self.read('state.json')['status']!='cancelled':
                    unknown=isinstance(error,Failure) and error.code=='outcome_unknown'
                    self.write_state(if_status=('working',),status='needs_review' if unknown else 'failed',
                        errorCode=error.code if isinstance(error,Failure) else 'revision_failed')
            return True

    def recover(self):
        # A live run holds this lock; a stale state file alone never means the
        # process died. Recovery must first establish that no worker owns it.
        with (self.root/'.worker.lock').open('a+b') as handle:
            try:fcntl.flock(handle,fcntl.LOCK_EX|fcntl.LOCK_NB)
            except BlockingIOError:return False
            state=self.read('state.json')
            if state['status'] in ('cancelled','done','prepared','authorized'):return False
            if (self.root/'provider-response.json').is_file():
                try:self.finish_response()
                except Exception:self.write_state(if_status=('working','needs_review','failed'),status='failed',errorCode='saved_revision_invalid')
            elif state['status']=='working':self.write_state(if_status=('working',),status='needs_review',errorCode='outcome_unknown')
            return True
