"""Internal fixed-layout preview renderer. No provider calls or 3D adoption.

The coordinator must separately authorize photo inference before supplying a
recipe. This worker renders validated local data and publishes only a 2D PNG.
"""
import fcntl
import json
import os
import signal
import subprocess
import time
import uuid
from pathlib import Path
from PIL import Image
from contract import Failure, canonical, require, sha
from engine import atomic
from scene_recipe import packet, RENDERER_VERSION, compiler_digest,renderer_version,OBLIQUE_RENDERER_VERSION
from source_geometry import floor_y,wall_cells


class LayoutRenderer:
    def __init__(self, root, binary, *, timeout=180, max_bytes=100_000_000):
        self.root=Path(root).resolve();self.root.mkdir(parents=True,exist_ok=True,mode=0o700)
        self.binary=Path(binary).resolve()
        require(self.binary.is_file() and os.access(self.binary,os.X_OK))
        require(0<timeout<=900 and 1_000_000<=max_bytes<=250_000_000)
        self.timeout=timeout;self.max_bytes=max_bytes
        self.script=Path(__file__).resolve().parents[1]/'Scripts/Blender/render-layout-preview.py'

    @staticmethod
    def stop(process):
        if process.poll() is not None:return
        try:os.killpg(process.pid,signal.SIGTERM)
        except ProcessLookupError:pass
        try:process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            try:os.killpg(process.pid,signal.SIGKILL)
            except ProcessLookupError:pass
            process.wait(timeout=3)

    def run(self, plan, source, *, cancelled=lambda:False, source_current=lambda:True,read_photo=None):
        packet(plan,source)
        from scene_photo_assets import prepare,validate
        if 'photoAssets' in source:validate(plan,source,source['photoAssets'])
        else:
            assets=prepare(plan,source,read_photo)
            if assets:source={**source,'photoAssets':assets}
        from scene_material_assets import prepare as prepare_materials,validate as validate_materials
        if 'materialAssets' in source:validate_materials(plan,source,source['materialAssets'])
        else:
            assets=prepare_materials(plan,source,read_photo)
            if assets:source={**source,'materialAssets':assets}
        value=packet(plan,source)
        with (self.root/'.render.lock').open('a+b') as lock:
            try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
            except BlockingIOError:raise Failure('render_busy','预览正在生成，请稍后再试。') from None
            require(not cancelled() and source_current(),'预览已取消或户型已变化。')
            folder=self.root/str(uuid.uuid4()).upper();folder.mkdir(mode=0o700)
            stage=folder/'staging';stage.mkdir(mode=0o700)
            runtime=folder/'runtime';runtime.mkdir(mode=0o700);(runtime/'tmp').mkdir(mode=0o700)
            atomic(folder/'input.json',canonical(value))
            state={'status':'working','artifactKind':'internal-2d-preview','inputDigest':source['inputDigest'],
                   'planDigest':value['planDigest'],'providerCalls':0,'productionThreeD':False,'adopted':False}
            atomic(folder/'state.json',canonical(state));process=None
            try:
                env={'PATH':'/usr/bin:/bin','HOME':str(runtime),'TMPDIR':str(runtime/'tmp')+'/',
                     'BLENDER_USER_CONFIG':str(runtime/'config'),'BLENDER_USER_SCRIPTS':str(runtime/'scripts'),'LANG':'en_US.UTF-8'}
                with (folder/'blender.log').open('wb') as log:
                    process=subprocess.Popen([str(self.binary),'--background','--factory-startup','--disable-autoexec',
                        '--python-exit-code','1','--python',str(self.script),'--',str(folder/'input.json'),str(stage)],stdin=subprocess.DEVNULL,
                        stdout=log,stderr=log,env=env,start_new_session=True,close_fds=True)
                    state['pid']=process.pid;atomic(folder/'state.json',canonical(state));started=time.monotonic()
                    while process.poll() is None:
                        if cancelled():raise Failure('render_cancelled','预览已取消，原小屋保留。')
                        if not source_current():raise Failure('render_superseded','户型或照片已变化，旧预览不会交付。')
                        if time.monotonic()-started>self.timeout:raise Failure('render_timeout','预览生成超时；没有自动重试。')
                        require(sum(p.stat().st_size for p in folder.rglob('*') if p.is_file())<=self.max_bytes,'预览输出超出上限。')
                        time.sleep(.1)
                require(process.returncode==0,'Blender预览未完成，原资料保留。')
                require(not cancelled() and source_current(),'预览已取消或户型已变化。')
                manifest=self.validate_output(stage,value)
                os.rename(stage,folder/'result')
                state.update(status='done',manifestDigest=sha(canonical(manifest)),seconds=time.monotonic()-started)
                atomic(folder/'state.json',canonical(state))
                from bounded_delivery import freeze_bundle
                return {'directory':folder,'manifest':manifest,'seconds':state['seconds'],'photoAssets':source.get('photoAssets',[]),'materialAssets':source.get('materialAssets',[]),
                        'boundedBundle':freeze_bundle(source,manifest.get('boundedAppearance'))}
            except Exception as error:
                if process is not None:self.stop(process)
                state.update(status='failed',error={'code':error.code if isinstance(error,Failure) else 'render_failed',
                    'message':error.message if isinstance(error,Failure) else '预览未完成，原资料保留。'})
                atomic(folder/'state.json',canonical(state))
                raise

    def validate_output(self, folder, value):
        require(sum(p.stat().st_size for p in folder.rglob('*') if p.is_file())<=self.max_bytes)
        from bounded_delivery import context,validate_audit,validate_fit_record
        allowed_assets={}
        if value['source'].get('boundedAppearance') is not None:
            ctx=context(value['source'])
            allowed_assets={folder/'bounded-assets'/(sha(data)+'.glb'):data for data in ctx['assets'].values()}
        require(not any(p.is_symlink() or (p.is_file() and p.suffix not in ('.png','.json') and p not in allowed_assets) for p in folder.rglob('*')))
        for p,data in allowed_assets.items():require(p.is_file() and p.read_bytes()==data,'暂存家具资产已变化。')
        file=folder/'manifest.json';image=folder/'preview.png'
        require(file.is_file() and file.stat().st_size<=2_000_000 and image.is_file() and 0<image.stat().st_size<=30_000_000)
        result=json.loads(file.read_bytes());source=value['source']
        validate_audit(source,result.get('boundedAppearance'))
        if source.get('boundedAppearance') is not None:
            require(type(result.get('preparedImageCount')) is int and 0<=result['preparedImageCount']<=10000)
        require(result['artifactKind']=='internal-2d-preview' and result['productionThreeD'] is False and
                result['rendererVersion']==renderer_version(value['plan']) and result['inputDigest']==source['inputDigest'] and
                result['planDigest']==value['planDigest'] and result['layoutDigest']==sha(canonical(source['layout'])) and
                result['imageDigest']==sha(image.read_bytes()) and result.get('compilerDigest')==compiler_digest())
        if result['rendererVersion']==OBLIQUE_RENDERER_VERSION:
            from preview_camera import validate as check_presentation
            check_presentation(source,result['camera'],result['cutawayWalls'])
        else:require(result['camera']['projection']=='orthographic' and result['camera']['view']=='top-down' and result['camera']['pixels']==1600)
        expected={(r['id'],o['id']):o for r in source['layout']['rooms'] for o in r['sourceObjects'] if o['kind']=='furniture'}
        require(len(result['objects'])==len(expected) and {(o['roomID'],o['sourceID']) for o in result['objects']}==set(expected),
                '预览没有包括当前全屋的全部家具。')
        for o in result['objects']:
            item=expected[(o['roomID'],o['sourceID'])]
            require(o['sourceTransformYUp']==item['transform'] and o['sourceDimensions']==item['dimensions'],'预览家具的原始位置或尺寸发生变化。')
            from furniture_fit import validate_record
            room=next(r for r in source['layout']['rooms'] if r['id']==o['roomID'])
            definition=next(x for r in value['plan']['rooms'] if r['roomID']==o['roomID'] for x in r['objects'] if x['sourceID']==o['sourceID'])
            if not validate_fit_record(o,result.get('boundedAppearance')):validate_record(o,definition,item,room)
        from scene_recipe import finish_audit
        require(result.get('floorRegions',[])==finish_audit(value['plan'],source),'预览地面配色区域与确认结构不一致。')
        from scene_recipe import wall_finish_audit
        require(result.get('wallFinishes',[])==wall_finish_audit(value['plan'],source),'预览墙面材质与确认方案不同。')
        require(result.get('wallColorEvidence',[])==source.get('wallColorEvidence',[]),'预览实拍墙色与冻结记录不同。')
        require(result['rooms']==[{'roomID':r['id'],'floorY':floor_y(r),'vertices':r['plan']['vertices'],
                                  'openings':r['plan']['openings']} for r in source['layout']['rooms']], '预览户型与已确认版本不一致。')
        require(result['wallCells']==[cell for room in source['layout']['rooms'] for cell in wall_cells(room)],
                '预览遗漏内部隔墙或门窗开口。')
        from scene_photo_assets import audit,validate
        expected_surfaces=audit(source.get('photoAssets',[]))
        require(result.get('photoSurfaces',[])==expected_surfaces,'预览墙画来源与当前照片不一致。')
        for name,data in validate(plan=value['plan'],source=source,assets=source.get('photoAssets',[])):
            require((folder/name).is_file() and (folder/name).read_bytes()==data,'预览墙画资源已变化。')
        from scene_material_assets import audit as material_audit,validate as material_validate
        require(result.get('photoMaterials',[])==material_audit(source.get('materialAssets',[])),'预览材质与冻结照片选区不一致。')
        from opening_appearance import window_records
        require(result.get('windowAppearance',[])==window_records(value['plan'],source),'预览窗帘、窗台与确认方案不一致。')
        for name,data in material_validate(value['plan'],source,source.get('materialAssets',[])):
            require((folder/name).is_file() and (folder/name).read_bytes()==data,'预览实拍材质已变化。')
        with Image.open(image) as im:
            require(im.format=='PNG' and im.size==(1600,1600));im.verify()
        return result
