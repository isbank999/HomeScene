"""Single-request asset/miniature-scene pilot. No automatic resubmission."""
import io,json,re,socket,time,urllib.request,urllib.error,urllib.parse,uuid
from pathlib import Path
from contract import Failure,canonical,require,sha,identity,digest
from PIL import Image
from engine import atomic
from generated_asset import inspect_glb,MAX_BYTES

BASE='https://openapi.tripo3d.ai/v3/'
MODEL='v3.1-20260211'
OPTIONS={'model':MODEL,'texture':True,'pbr':True,'texture_quality':'standard','geometry_quality':'standard',
         'texture_version':'v3.5-20260815','delight':True,
         'enable_image_autofix':False,'auto_size':False,'face_limit':50000,'export_uv':True}
CREDITS=30


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*args,**kwargs):return None


class TripoAssetClient:
    def __init__(self,key):
        require(isinstance(key,str) and 1<=len(key)<=4096 and not any(c in key for c in '\r\n'))
        self._key=key;self._opener=urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect())
    def request(self,path,method='GET',data=None,content_type='application/json'):
        require(path=='files' or path=='generation/image-to-model' or re.fullmatch(r'tasks/task_[a-zA-Z0-9_-]{1,150}',path) is not None)
        req=urllib.request.Request(BASE+path,data=data,method=method,headers={'Authorization':'Bearer '+self._key,'Content-Type':content_type})
        try:
            with self._opener.open(req,timeout=60) as response:
                body=response.read(2_000_001);require(len(body)<=2_000_000);value=json.loads(body)
            require(isinstance(value,dict) and value.get('code')==0 and isinstance(value.get('data'),dict),'三维服务返回未确认；没有自动重发。')
            return value['data']
        except urllib.error.HTTPError as e:
            # No raw provider body, URL or headers in an operator-facing error.
            raise Failure('asset_provider_http','三维服务请求失败，未自动重发。',502,{'httpStatus':e.code}) from None
        except (OSError,TimeoutError,socket.timeout,ValueError):
            raise Failure('asset_outcome_unknown','三维请求结果尚未确认；没有自动重发或另建任务。',502) from None
    def upload(self,data):
        require(isinstance(data,bytes) and 0<len(data)<=6_000_000)
        png=data.startswith(b'\x89PNG\r\n\x1a\n');require(png or data.startswith(b'\xff\xd8\xff'))
        mime,suffix=('image/png','png') if png else ('image/jpeg','jpg')
        boundary='HomeScene'+uuid.uuid4().hex
        body=(f'--{boundary}\r\nContent-Disposition: form-data; name="file"; filename="reference.{suffix}"\r\nContent-Type: {mime}\r\n\r\n'.encode()+data+f'\r\n--{boundary}--\r\n'.encode())
        result=self.request('files','POST',body,'multipart/form-data; boundary='+boundary);token=result.get('file_token')
        require(isinstance(token,str) and re.fullmatch(r'file_[a-zA-Z0-9_-]{1,150}',token) is not None)
        return token
    def create(self,file_token):
        require(isinstance(file_token,str) and re.fullmatch(r'file_[a-zA-Z0-9_-]{1,150}',file_token) is not None)
        value=self.request('generation/image-to-model','POST',canonical({**OPTIONS,'input':file_token}));task=value.get('task_id')
        require(isinstance(task,str) and re.fullmatch(r'task_[a-zA-Z0-9_-]{1,150}',task) is not None)
        return task
    def status(self,task):
        require(isinstance(task,str) and re.fullmatch(r'task_[a-zA-Z0-9_-]{1,150}',task) is not None)
        value=self.request('tasks/'+task)
        require(value.get('task_id')==task and value.get('status') in ('queued','running','success','failed','cancelled'))
        require(type(value.get('progress')) is int and 0<=value['progress']<=100)
        return value


def prepare(directory,reference,*,room_id,source_id,source_digest,scope='developer-single-object-pilot'):
    """Freeze one file/scope/options; this performs no upload or model call."""
    require(isinstance(reference,bytes) and 0<len(reference)<=6_000_000)
    require(scope in ('developer-single-object-pilot','developer-room-scene-pilot','developer-home-scene-pilot'))
    if scope=='developer-home-scene-pilot':require(room_id is None)
    else:identity(room_id)
    identity(source_id);require(digest(source_digest))
    try:
        with Image.open(io.BytesIO(reference)) as image:
            require(image.format in ('JPEG','PNG') and 256<=min(image.size) and max(image.size)<=6000);format=image.format;image.verify()
    except (OSError,ValueError):raise Failure('asset_reference_invalid','三维参考图片无法读取。') from None
    out=Path(directory);out.mkdir(parents=True,exist_ok=False,mode=0o700)
    spec={'version':'tripo-asset-pilot-v1','scope':scope,'provider':'tripo','endpoint':'generation/image-to-model',
          'options':OPTIONS,'roomID':room_id,'sourceID':source_id,'inputDigest':source_digest,
          'referenceDigest':sha(reference),'referenceBytes':len(reference),'referenceFileName':'reference.png' if format=='PNG' else 'reference.jpg','maximumGenerationCalls':1,
          'listedCredits':CREDITS,'listedUSD':.30,'pricingURL':'https://developers.tripo3d.ai/en/pricing',
          'pricingReviewedDate':'2026-10-28','expiresAt':int(time.time())+3600,
          'adoptable':False,'referenceIsIsolated':False,'needsBackgroundPreparationReview':True}
    atomic(out/spec['referenceFileName'],reference);atomic(out/'request.json',canonical(spec))
    atomic(out/'state.json',canonical({'status':'prepared','generationAttempts':0,'uploadAttempts':0,'taskID':None}))
    return spec


def submit(directory,client,consent):
    """Persist before network writes. An uncertain outcome can only be queried.

    Consent is an operator record created after the human authorizes this exact
    frozen request. It is not manufactured by setup, polling or a view load.
    """
    root=Path(directory)
    # A per-pilot exclusive lock prevents concurrent operator invocations from
    # turning one authorization into two POSTs. A crash leaves the lock/state
    # for inspection rather than silently reissuing generation.
    lock=root/'submit.lock'
    try:handle=lock.open('x')
    except FileExistsError:raise Failure('asset_busy','本次场景或资产的提交已开始；先核对原任务，不能重复提交。') from None
    try:
        spec=json.loads((root/'request.json').read_bytes());require(spec.get('referenceFileName') in ('reference.jpg','reference.png'))
        raw=(root/spec['referenceFileName']).read_bytes();state=json.loads((root/'state.json').read_bytes())
        require(spec.get('version')=='tripo-asset-pilot-v1' and spec.get('scope') in ('developer-single-object-pilot','developer-room-scene-pilot','developer-home-scene-pilot') and spec.get('options')==OPTIONS and spec.get('maximumGenerationCalls')==1 and spec.get('listedCredits')==CREDITS and sha(raw)==spec.get('referenceDigest'))
        require(type(spec.get('expiresAt')) is int and spec['expiresAt']>time.time(),'本次费用核对已过期，尚未提交；需要重新核实。')
        require(isinstance(consent,dict) and set(consent)=={'requestDigest','upload','providerProcessing','maximumCredits','maximumGenerationCalls','humanAuthorized'})
        require(consent['requestDigest']==sha(canonical(spec)) and consent['upload'] is True and consent['providerProcessing'] is True and consent['humanAuthorized'] is True and type(consent['maximumCredits']) is int and consent['maximumCredits']==CREDITS and type(consent['maximumGenerationCalls']) is int and consent['maximumGenerationCalls']==1,'本次三维素材与费用尚未明确确认。')
        require(state.get('status')=='prepared' and state.get('uploadAttempts')==0 and state.get('generationAttempts')==0,'原提交已经开始；请核对原任务，不能重新收费生成。')
        state.update(status='uploading',uploadAttempts=1);atomic(root/'state.json',canonical(state))
        token=client.upload(raw);state.update(status='submitting',fileToken=token,generationAttempts=1);atomic(root/'state.json',canonical(state))
        task=client.create(token);state.update(status='queued',taskID=task);atomic(root/'state.json',canonical(state));return state
    except Exception:
        if (root/'state.json').is_file():
            current=json.loads((root/'state.json').read_bytes())
            if current.get('status') in ('uploading','submitting'):
                current['status']='outcome_unknown';atomic(root/'state.json',canonical(current))
        raise
    finally:
        handle.close();lock.unlink()


def poll(directory,client):
    root=Path(directory);state=json.loads((root/'state.json').read_bytes());task=state.get('taskID')
    require(isinstance(task,str),'尚无可核对的服务任务身份；不会自动重发。')
    result=client.status(task)
    # Signed download links stay in the private local journal, never operator
    # logs. Polling cannot enter upload/create or claim an asset is adopted.
    atomic(root/'provider-status.json',canonical(result));state['status']=result['status'];state['progress']=result['progress']
    if 'credits_consumed' in result:state['creditsConsumed']=result['credits_consumed']
    atomic(root/'state.json',canonical(state));return {k:v for k,v in state.items() if k!='fileToken'}


def download(directory):
    """Download the already-created model, with no API credential or POST.

    A new/expired signed URL may be obtained by polling the same task. It never
    means repeating the generation request.
    """
    root=Path(directory);state=json.loads((root/'state.json').read_bytes());result=json.loads((root/'provider-status.json').read_bytes())
    require(state.get('taskID')==result.get('task_id') and result.get('status')=='success')
    url=(result.get('output') or {}).get('model_url');require(isinstance(url,str))
    address=urllib.parse.urlsplit(url)
    require(address.scheme=='https' and address.username is None and address.password is None and address.port in (None,443) and not address.fragment
            and address.hostname is not None and (address.hostname=='tripo3d.ai' or address.hostname.endswith('.tripo3d.ai') or address.hostname=='tripo-data.rg1.data.storage'),
            '模型下载地址尚未核对；原任务保留，不重复生成。')
    part=root/'asset.glb.part';destination=root/'asset.glb'
    opener=urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect())
    try:
        # The generation bearer token is deliberately absent on the CDN GET.
        with opener.open(urllib.request.Request(url,headers={'Accept':'model/gltf-binary,application/octet-stream'}),timeout=60) as response:
            expected=response.headers.get('Content-Length');expected=int(expected) if expected is not None else None
            require(expected is None or 0<expected<=MAX_BYTES)
            count=0
            with part.open('wb') as stream:
                while True:
                    data=response.read(512*1024)
                    if not data:break
                    count+=len(data);require(count<=MAX_BYTES);stream.write(data)
            require(expected is None or expected==count,'模型尚未完整下载；保留原任务，稍后可继续下载。')
        report=inspect_glb(part.read_bytes());part.replace(destination);atomic(root/'asset-receipt.json',canonical({**report,'taskID':state['taskID'],'provider':'tripo'}))
        return report
    except (OSError,ValueError):raise Failure('asset_download_incomplete','三维下载未完成；原任务保留，没有重新生成。',502) from None
    finally:part.unlink(missing_ok=True)
