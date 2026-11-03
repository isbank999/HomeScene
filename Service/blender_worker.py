"""Local geometry worker, disabled in the public coordinator until integration.

Only validated JSON reaches a fixed, checked-in Blender script. This internal
worker never calls a provider, approves a design, adopts a scene or writes lamps.
"""
import fcntl
import json
import os
import signal
import subprocess
import threading
import time
import uuid
from pathlib import Path

from contract import Failure, canonical, identity, require, sha
from engine import atomic
from model_recipe import approved_source, validate_recipe, MAX_TRIANGLES


class BlenderWorker:
    def __init__(self, root, engine, binary, *, timeout=180, max_bytes=250_000_000):
        self.root=Path(root).resolve();self.root.mkdir(parents=True,exist_ok=True,mode=0o700)
        self.engine=engine;self.binary=Path(binary).resolve()
        self.script=Path(__file__).resolve().parents[1]/'Scripts/Blender/compile-recipe.py'
        require(self.binary.is_file() and os.access(self.binary,os.X_OK), '尚未配置可执行的Blender。')
        require(0<timeout<=900 and 1_000_000<=max_bytes<=1_000_000_000)
        self.timeout=timeout;self.max_bytes=max_bytes;self.lock=threading.RLock()

    def folder(self, job_id):return self.root/identity(job_id)
    def state_path(self, job_id):return self.folder(job_id)/'state.json'
    def state(self, job_id):return json.loads(self.state_path(job_id).read_bytes())
    def write(self, job_id, **changes):
        with self.lock:
            value=self.state(job_id);value.update(changes);atomic(self.state_path(job_id),canonical(value));return value

    def source_for(self, preview_job, approval_id):return approved_source(self.engine,preview_job,approval_id)
    def validate_input(self, recipe, source):return validate_recipe(recipe,source)

    def create(self, preview_job, approval_id, recipe, *, job_id=None):
        source=self.source_for(preview_job,approval_id)
        statistics=self.validate_input(recipe,source);packet={'source':source,'recipe':recipe}
        signature=sha(canonical(packet));job_id=identity(job_id or str(uuid.uuid4()))
        with self.lock:
            folder=self.folder(job_id)
            # File-level serialization covers two coordinator instances too.
            with (self.root/'.create.lock').open('a+b') as lock:
                fcntl.flock(lock,fcntl.LOCK_EX)
                if self.state_path(job_id).exists():
                    state=self.state(job_id);require(state['packetDigest']==signature,'同一三维任务对应了不同资料。');return state
                folder.mkdir(mode=0o700)
                atomic(folder/'input.json',canonical(packet))
                value={'id':job_id,'previewJob':source['jobID'],'approvalID':source['approvalID'],'packetDigest':signature,
                       'recipeDigest':sha(canonical(recipe)),'inputDigest':source['inputDigest'],'previewDigest':source['previewDigest'],
                       'status':'queued','stage':'等待建模','statistics':statistics,'createdAt':time.time(),'providerCalls':0,'adopted':False}
                atomic(folder/'state.json',canonical(value));return value

    def cancel(self, job_id):
        with self.lock:
            state=self.state(job_id)
            if state['status'] not in ('done','failed','cancelled','needs_review'):
                return self.write(job_id,status='cancelled',stage='已取消',cancelledAt=time.time())
            return state

    def status(self, job_id):
        state=self.state(job_id)
        if state['status']=='working':
            progress=self.folder(job_id)/'staging/progress.json'
            try:
                if progress.stat().st_size<1000:
                    value=json.loads(progress.read_bytes())
                    if value.get('phase') in ('geometry','export','render','done'):state={**state,'progress':value}
            except (OSError,ValueError):pass
        return state

    def check_source(self, state):
        source=self.source_for(state['previewJob'],state['approvalID'])
        require(source['inputDigest']==state['inputDigest'] and source['previewDigest']==state['previewDigest'], '户型或二维方案已变化，旧模型不会交付。')
        return source

    @staticmethod
    def stop(process):
        if process.poll() is None:
            try:os.killpg(process.pid,signal.SIGTERM)
            except ProcessLookupError:pass
            try:process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                try:os.killpg(process.pid,signal.SIGKILL)
                except ProcessLookupError:pass
                process.wait(timeout=3)

    def run(self, job_id):
        job_id=identity(job_id)
        with (self.root/'.worker.lock').open('a+b') as lock:
            try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
            except BlockingIOError:return False
            with self.lock:
                state=self.state(job_id)
                if state['status']!='queued':return False
                self.write(job_id,status='working',stage='正在建立三维',startedAt=time.time())
            folder=self.folder(job_id);process=None
            try:
                source=self.check_source(state)
                data=(folder/'input.json').read_bytes();require(sha(data)==state['packetDigest'])
                packet=json.loads(data);require(packet['source']==source);self.validate_input(packet['recipe'],source)
                stage=folder/'staging';stage.mkdir(mode=0o700)
                home=folder/'runtime';home.mkdir(mode=0o700);(home/'tmp').mkdir(mode=0o700)
                # No credentials, user scripts or caller-supplied Python/paths in
                # the child environment. This is not an OS network/memory jail.
                env={'PATH':'/usr/bin:/bin','HOME':str(home),'TMPDIR':str(home/'tmp')+'/',
                     'BLENDER_USER_CONFIG':str(home/'config'),'BLENDER_USER_SCRIPTS':str(home/'scripts'),'LANG':'en_US.UTF-8'}
                with (folder/'blender.log').open('wb') as log:
                    process=subprocess.Popen([str(self.binary),'--background','--factory-startup','--disable-autoexec',
                         '--python-exit-code','1','--python',str(self.script),'--',str(folder/'input.json'),str(stage)],stdin=subprocess.DEVNULL,
                         stdout=log,stderr=log,env=env,start_new_session=True,close_fds=True)
                    self.write(job_id,pid=process.pid)
                    started=time.monotonic();last_check=started
                    while process.poll() is None:
                        if self.state(job_id)['status']=='cancelled':self.stop(process);return True
                        if time.monotonic()-started>self.timeout:raise Failure('model_timeout','建模超时，已停止；原场景保留。')
                        if time.monotonic()-last_check>=.5:
                            last_check=time.monotonic();self.check_source(state)
                            size=sum(p.stat().st_size for p in folder.rglob('*') if p.is_file())
                            require(size<=self.max_bytes,'建模输出超出本次任务上限。')
                        time.sleep(.1)
                require(process.returncode==0,'Blender未完成建模，原资料已保留。')
                with self.engine.lock, self.lock:
                    if self.state(job_id)['status']=='cancelled':return True
                    self.check_source(state)
                    manifest=self.validate_output(job_id)
                    os.rename(stage,folder/'result')
                    self.write(job_id,status='done',stage='三维草稿已准备',finishedAt=time.time(),
                               manifestDigest=sha(canonical(manifest)),result=manifest)
            except Exception as error:
                if process is not None:self.stop(process)
                with self.lock:
                    if self.state(job_id)['status']!='cancelled':
                        self.write(job_id,status='failed',stage='未交付新模型',error={'code':error.code if isinstance(error,Failure) else 'model_failed',
                            'message':error.message if isinstance(error,Failure) else '建模未完成，原资料已保留。'})
            return True

    def run_next(self):
        for p in sorted(self.root.glob('*/state.json'),key=lambda p:p.stat().st_mtime):
            state=json.loads(p.read_bytes())
            if state['status']=='queued':return self.run(state['id'])
        return False

    def validate_output(self, job_id):
        folder=self.folder(job_id)/'staging';state=self.state(job_id)
        path=folder/'manifest.json';require(path.is_file() and not path.is_symlink() and path.stat().st_size<=2_000_000)
        result=json.loads(path.read_bytes())
        require(result['inputDigest']==state['inputDigest'] and result['approvalID']==state['approvalID'] and
                result['previewDigest']==state['previewDigest'] and result['recipeDigest']==state['recipeDigest'])
        require(result['artifactKind']=='furniture-layer' and type(result['triangles']) is int and 0<result['triangles']<=MAX_TRIANGLES)
        require({'model.usdz','model.glb','source.blend','preview.png'}<=set(result['files']))
        count=0
        for name,record in result['files'].items():
            require(isinstance(name,str) and Path(name).name==name and '\\' not in name and not name.startswith('.'))
            p=folder/name;require(p.is_file() and not p.is_symlink() and p.stat().st_size==record['bytes'] and 0<record['bytes']<=self.max_bytes)
            count+=record['bytes'];require(sha(p.read_bytes())==record['digest'])
        require(count<=self.max_bytes)
        packet=json.loads((self.folder(job_id)/'input.json').read_bytes())
        require(result['packedImages']==sum(m['texture']!='none' for m in packet['recipe']['materials']), '可编辑源文件未包含完整纹理。')
        expected={(o['roomID'],o['sourceID']) for o in packet['recipe']['objects']}
        require({(o['roomID'],o['sourceID']) for o in result['objects']}==expected and len(result['objects'])==len(expected))
        sources={(r['id'],o['id']):o for r in packet['source']['layout']['rooms'] for o in r['sourceObjects']}
        for o in result['objects']:
            original=sources[(o['roomID'],o['sourceID'])]
            require(o['sourceTransformYUp']==original['transform'] and o['sourceDimensions']==original['dimensions'], '导出的原位置或尺寸不一致。')
        return result

    def artifact(self, job_id, name):
        state=self.state(job_id);require(state['status']=='done','三维任务尚未完成。');self.check_source(state)
        require(name in ('model.usdz','model.glb','source.blend','preview.png','manifest.json'))
        folder=self.folder(job_id)/'result';manifest=json.loads((folder/'manifest.json').read_bytes())
        require(sha(canonical(manifest))==state['manifestDigest'])
        if name=='manifest.json':return canonical(manifest)
        record=manifest['files'][name];p=folder/name
        require(p.is_file() and not p.is_symlink() and p.stat().st_size==record['bytes'] and sha(p.read_bytes())==record['digest'])
        return p.read_bytes()

    def recover(self):
        """Never replay an interrupted process on initialization or polling."""
        with (self.root/'.worker.lock').open('a+b') as lock:
            try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
            except BlockingIOError:return {'activeWorker':True,'changed':0,'restarted':0}
            changed=0
            for p in self.root.glob('*/state.json'):
                state=json.loads(p.read_bytes())
                if state['status']!='working':continue
                live=False
                if type(state.get('pid')) is int:
                    try:os.kill(state['pid'],0);live=True
                    except ProcessLookupError:pass
                    except PermissionError:live=True
                self.write(state['id'],status='needs_review',stage='上次建模中断，未自动重启',possibleLivePID=live);changed+=1
            return {'activeWorker':False,'changed':changed,'restarted':0}
