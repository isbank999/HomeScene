"""Durable task identities and per-call checkpoints. No retry of an unknown outcome."""
import io
import json
import math
import os
import sqlite3
import threading
import time
import uuid
from pathlib import Path

from PIL import Image
from contract import (Failure, STYLE_DIGEST, STYLE_VERSION, canonical, digest,
                      identity, require, sha, validate_submission, validate_appearance)
from provider import render
from room_preview import compose, guide, inspection_issues, normalize_image, validate_inspection
import appearance_atlas as atlas
import photo_selection
import source_context
import appearance_preflight
import analysis_reuse
import scene_recipe
import miniature_preview


def atomic(path, data):
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    temporary = path.with_name(path.name+'.'+uuid.uuid4().hex+'.tmp')
    handle = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(handle, 'wb') as stream:
            stream.write(data); stream.flush(); os.fsync(stream.fileno())
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


class Engine:
    QUOTA_HOLDS = {'provider_quota', 'provider_credit_balance', 'provider_org_spend_limit',
                   'provider_project_spend_limit', 'provider_org_usage_limit'}
    def __init__(self, root, provider, preview_renderer=None):
        self.root, self.provider = Path(root), provider
        self.root.mkdir(parents=True, exist_ok=True, mode=0o700)
        self.database = self.root/'tasks.sqlite3'
        self.lock = threading.RLock()
        self.local_analysis_lock=threading.Lock()
        from local_furniture_analysis import LocalFurnitureAnalysis
        self.local_analysis_worker=LocalFurnitureAnalysis.from_environment(getattr(provider,'env',{}))
        self.preview_renderer=preview_renderer
        if preview_renderer is None and getattr(provider,'env',{}).get('HOMESCENE_GENERATION_POLICY')=='geometry_recipe_pilot':
            from layout_render import LayoutRenderer
            self.preview_renderer=LayoutRenderer(self.root/'layout-renders',provider.env.get('HOMESCENE_BLENDER_BINARY',''))
        with self.db() as db:
            db.execute('pragma journal_mode=WAL')
            db.executescript('''
              create table if not exists jobs(id text primary key,input_digest text not null,
                submission blob not null,quote blob not null,status text not null,project_id text,stage text,
                completed integer default 0,total integer default 0,result blob,error blob,approval blob);
              create table if not exists estimates(id text primary key,data blob not null,used_job text);
              create table if not exists calls(job text,step text,status text,provider_request_id text,
                response_id text,usage blob,primary key(job,step));
              create table if not exists service_state(name text primary key,value blob not null);
            ''')
        os.chmod(self.database, 0o600)
        self.model_worker=None
        if self.preview_renderer is not None and getattr(provider,'env',{}).get('HOMESCENE_GENERATION_POLICY')=='geometry_recipe_pilot' and (
            not getattr(provider,'photographic_room',False) or provider.env.get('HOMESCENE_ENABLE_APPROVED_3D')=='1'):
            from whole_home_worker import WholeHomeWorker
            self.model_worker=WholeHomeWorker(self.root/'whole-home-models',self,provider.env['HOMESCENE_BLENDER_BINARY'])

    def db(self):
        connection = sqlite3.connect(self.database, timeout=10)
        connection.row_factory = sqlite3.Row
        return connection

    def generation_hold(self):
        with self.db() as db:
            row = db.execute("select value from service_state where name='generation_hold'").fetchone()
        if row is None:
            return None
        try:
            value = json.loads(row['value'])
            require(isinstance(value, dict) and value.get('version') == 1 and value.get('code') in self.QUOTA_HOLDS
                    and isinstance(value.get('message'), str) and len(value['message']) <= 400)
            return value
        except (ValueError, TypeError, Failure):
            raise Failure('generation_hold_invalid', '生成服务的恢复状态无法验证，请保留原稿并核对服务记录。', 503) from None

    def capability(self):
        value = dict(self.provider.capability())
        from local_furniture_analysis import VERSION as local_analysis_version
        value['localFurnitureAnalysis']=self.local_analysis_worker.capability() if self.local_analysis_worker else {
            'version':local_analysis_version,'configured':False,'providerRequests':0,'automaticSelectionEnabled':False}
        value['threeDConfigured']=self.model_worker is not None
        if value.get('generationMode') == 'experimental-geometry-recipe' and getattr(self.provider, 'photographic_room', False):
            from scene_photo_assets import VERSION as room_appearance_version
            value['roomAppearanceVersion'] = room_appearance_version
        value.setdefault('configurationComplete', value['configured'])
        try:
            hold = self.generation_hold()
        except Failure as error:
            hold = {'code': error.code, 'message': error.message}
        value['generationHeld'] = hold is not None
        if hold:
            if value['configured']:
                value['message'] = hold['message']
            value.update(configured=False, generationHold=hold)
        return value

    def require_available(self):
        capability = self.provider.capability()
        if capability.get('costPlanStatus') == 'review_required':
            raise Failure('cost_review', capability['message'], 503)
        hold = self.generation_hold()
        if hold:
            raise Failure(hold['code'], hold['message'], 503, diagnostics=hold.get('diagnostics'))
        if not self.provider.ready:
            raise Failure('not_configured', self.provider.capability()['message'], 503)

    def hold_generation(self, error, request_id=None):
        if not isinstance(error, Failure) or error.code not in self.QUOTA_HOLDS:
            return False
        hold = {'version': 1, 'code': error.code, 'message': error.message,
                'createdAt': time.time(), 'diagnostics': error.diagnostics,
                'requestID': request_id if isinstance(request_id, str) and request_id.startswith('req_') and len(request_id) <= 120 else None}
        with self.lock, self.db() as db:
            db.execute('begin immediate')
            db.execute("insert into service_state(name,value) values('generation_hold',?) on conflict(name) do update set value=excluded.value", (canonical(hold),))
            # Other accepted work needs a fresh explicit action after account recovery, never an automatic replay.
            db.execute("update jobs set status='needs_review',error=? where status in ('queued','uploading')",
                       (canonical({'code': error.code, 'message': error.message, 'providerError': error.diagnostics}),))
        return True

    def clear_generation_hold(self, *, confirmed=False):
        require(confirmed is True, '需明确确认账户问题已处理，再恢复准备新任务。')
        with self.lock, self.db() as db:
            changed = db.execute("delete from service_state where name='generation_hold'").rowcount
        return {'cleared': changed > 0, 'resumedJobs': 0, 'providerRequests': 0}

    def check_configuration(self, quote):
        self.require_available()
        mode = self.provider.capability().get('generationMode','experimental-per-object')
        require(self.provider.ready and self.provider.name == quote['provider'] and
                self.provider.vision == quote['visionModel'] and self.provider.image == quote['imageModel'] and
                mode == quote.get('generationMode','experimental-per-object'), '生成服务配置已变化，请重新确认费用。')
        billing=self.provider.capability().get('billingMode','estimated-usd')
        require(quote.get('billingMode','estimated-usd')==billing and quote.get('providerRoute','official')==self.provider.capability().get('providerRoute','official'),
                '生成服务的计费方式或调用线路已变化，请重新确认。')
        if mode==miniature_preview.MODE:
            miniature_preview.validate_quote(self.provider,quote);return
        prices=self.provider.pricing()
        units=quote.get('pricingImageUnits',quote['objectCount'])
        analysis_count=quote['roomCount']
        if quote.get('analysisReuseVersion') is not None:
            reuses=quote.get('analysisReuses')
            require(mode=='experimental-room-atlas' and quote['analysisReuseVersion']==analysis_reuse.VERSION and isinstance(reuses,list))
            analysis_count=quote.get('analysisCallCount')
            require(type(analysis_count) is int and analysis_count==quote['roomCount']-len(reuses) and 0<=analysis_count<=quote['roomCount'])
            require(digest(quote.get('analysisProofDigest')))
        if mode=='experimental-room-atlas':
            require(quote.get('atlasCapacity')==atlas.CAPACITY and quote.get('compositionVersion')=='layout-atlas-v1')
            require(quote.get('atlasGuideVersion')==atlas.GUIDE_VERSION,'外观引导已更新，请重新查看生成范围后确认。')
            require(quote.get('atlasExtractionVersion')==atlas.EXTRACTION_VERSION and quote.get('appearanceRepresentationVersion')==atlas.REPRESENTATION_VERSION,
                    '家具处理方式已更新，请重新查看生成范围。')
            require(quote.get('photoSelectionVersion')==photo_selection.VERSION,'照片优选方式已更新，请重新查看生成范围。')
            require(quote.get('sourceContextVersion')==source_context.VERSION,'物件对应规则已更新，请重新查看生成范围。')
            require(quote.get('atlasCameraVersion')==atlas.CAMERA_VERSION,'绘制视角已更新，请重新查看生成范围后确认。')
            views=quote.get('roomViewCounts')
            require(isinstance(views,list) and len(views)==len(quote['roomObjectCounts']) and
                    all(isinstance(pair,list) and len(pair)==2 and all(type(v) is int and 0<=v<=300 for v in pair) and sum(pair)==count
                        for pair,count in zip(views,quote['roomObjectCounts'])))
            require(units==sum(atlas.page_count(pair) for pair in views)==quote['imageCount'])
            require(quote['maximumProviderCalls']==analysis_count+2*units)
        if mode=='experimental-geometry-recipe':
            from opening_appearance import VERSION as WINDOW_VERSION
            require(quote.get('windowAppearanceVersion') in (None,WINDOW_VERSION),'窗边外观协议已变化，请重新核对生成范围。')
            require(self.preview_renderer is not None and quote.get('geometryRecipeVersion')==scene_recipe.VERSION and
                    quote.get('rendererVersion')==(scene_recipe.OBLIQUE_RENDERER_VERSION if getattr(self.provider,'photographic_room',False) else scene_recipe.RENDERER_VERSION) and quote.get('imageCount')==units==0 and
                    quote.get('maximumProviderCalls')==quote['roomCount'] and quote.get('analysisReuseVersion') is None,
                    '照片建模方式已变化，请重新确认本次范围。')
            from scene_photo_assets import VERSION as PHOTO_VERSION
            require(quote.get('roomAppearanceVersion')==(PHOTO_VERSION if getattr(self.provider,'photographic_room',False) else None),
                    '整房照片处理方式已变化，请重新查看范围。')
            require(quote.get('appearancePreflightVersion')==(appearance_preflight.VERSION if quote.get('roomAppearanceVersion') else None),
                    '出图前核对规则已更新，请重新查看本次范围。')
        if billing=='proxy_unpriced':
            require(mode in ('experimental-room-atlas','experimental-geometry-recipe') and quote['estimatedUSD'] is None and prices is None)
        else:
            require(prices is not None);room,image=prices
            require(round(analysis_count*room+units*image, 4) == quote['estimatedUSD'], '费用估算已变化，请重新确认。')

    def recover(self):
        # Startup is explicit, after obtaining the process lock in server.py.
        with self.db() as db:
            db.execute("update jobs set status='needs_review',error=? where status='working'",
                       (canonical({'code': 'outcome_unknown', 'message': '服务曾中断，旧调用未自动重发；请核对任务和计费。'}),))

    def estimate(self, body):
        self.require_available()
        require(digest(body['inputDigest']))
        for key, maximum in [('roomCount', 30), ('objectCount', 300), ('photoCount', 240), ('photoBytes', 300_000_000)]:
            require(type(body[key]) is int and 0 <= body[key] <= maximum)
        require(body['roomCount'] > 0 and body['photoCount'] >= body['roomCount'])
        mode = self.provider.capability().get('generationMode','experimental-per-object')
        if mode==miniature_preview.MODE:return miniature_preview.estimate(self,body)
        batch = mode == 'experimental-room-batch'
        tiled=mode=='experimental-room-atlas'
        geometry=mode=='experimental-geometry-recipe'
        counts=body.get('roomObjectCounts')
        if geometry:
            require(self.preview_renderer is not None and body.get('supportsGeometryRecipe') is True,'请更新 App 后使用照片造型预览，原资料仍保留。')
            if getattr(self.provider,'photographic_room',False):
                from scene_photo_assets import VERSION as PHOTO_VERSION
                require(body.get('supportsRoomPhotoAppearance')==PHOTO_VERSION,'请更新 App 后继续整房外观，原户型与照片仍保留。')
            require(isinstance(counts,list) and len(counts)==body['roomCount'] and all(type(v) is int and 0<=v<=300 for v in counts)
                    and sum(counts)==body['objectCount'])
        if tiled:
            require(body.get('supportsSurfaceAwareAtlas') is True,'请更新 App 后继续此方案，原户型和照片仍保留。')
            require(body.get('supportsSourceContext') is True,'请更新 App 后使用新的物件对应方式，原资料仍保留。')
            require(isinstance(counts,list) and len(counts)==body['roomCount'] and all(type(v) is int and 0<=v<=300 for v in counts)
                    and sum(counts)==body['objectCount'],'按房数量尚未核对，不能准备批量费用。')
            require(body.get('supportsCameraBatches') is True,'请更新 App 后使用分视角绘制，原户型和照片仍保留。')
            views=body.get('roomViewCounts')
            require(isinstance(views,list) and len(views)==len(counts) and all(isinstance(pair,list) and len(pair)==2 and
                    all(type(v) is int and 0<=v<=300 for v in pair) and sum(pair)==count for pair,count in zip(views,counts)),
                    '按房绘制视角数量尚未核对，不能准备批量费用。')
        images=0 if geometry else sum(atlas.page_count(pair) for pair in views) if tiled else body['roomCount'] if batch else body['objectCount']
        units=images if tiled or geometry else body['objectCount']
        proof=None;reuses=[]
        if tiled and body.get('analysisSource') is not None:
            proof=analysis_reuse.validate_proof(body['analysisSource'],body)
            reuses=analysis_reuse.select(self,proof)
        analysis_count=body['roomCount']-len(reuses)
        billing=self.provider.capability().get('billingMode','estimated-usd')
        if billing=='proxy_unpriced':
            require((tiled or geometry) and body.get('supportsUnpricedProxy') is True,'请更新 App 后明确确认本机代理额度的使用范围。')
            estimate=None
        else:
            room_price, image_price = self.provider.pricing()
            estimate = round(analysis_count*room_price+units*image_price, 4)
            require(math.isfinite(estimate) and (estimate > 0 or (proof is not None and analysis_count+2*images==0)))
        value = {'id': str(uuid.uuid4()).upper(), 'inputDigest': body['inputDigest'],
                 'roomCount': body['roomCount'], 'objectCount': body['objectCount'],
                 'photoCount': body['photoCount'], 'photoBytes': body['photoBytes'],
                 'estimatedUSD': estimate, 'expiresAt': time.time()+1800,
                 'provider': self.provider.name, 'visionModel': self.provider.vision,
                 'imageModel': self.provider.image, 'styleDigest': STYLE_DIGEST,
                 'generationMode':mode,
                 'billingMode':billing,'providerRoute':self.provider.capability().get('providerRoute','official'),
                 'imageCount':images,'pricingImageUnits':units,
                 'maximumProviderCalls':body['roomCount'] if geometry else analysis_count+2*images if tiled else 3*body['roomCount'] if batch else body['roomCount']+body['objectCount'],
                 'disclosure':('每房一次外观理解，俯视家具与柜门正面分开批量绘制，每组最多9件并各核对一次，再按原坐标组合全屋。不会逐件调用出图；有柜门正面或较多家具会增加分组与调用。'
                               if tiled else '按房间估算，含每间一次外观理解、一次整间预览绘制、一次图像核对；家具数量不增加独立出图次数。'
                               if batch else '最多每间一次理解、每件一次家具图生成。')+
                              ('通过本人提供的本机代理调用。实际扣费规则未核实，将消耗代理账户额度，不代表免费，也没有金额封顶；代理可能自行重试。'
                               if billing=='proxy_unpriced' else '预计金额由服务端配置，以提供商实际账单为准；不是费用封顶。')+
                              '每房最多8幅参考：照片较多时，用含全部照片的总览配合优选大图；原照片仍保留。总览和优选不代表覆盖完整。'
                              '核对失败会保留候选，HomeScene不自动重画或重发。取消不保证免计费。'}
        if tiled:value.update(roomObjectCounts=counts,atlasCapacity=atlas.CAPACITY,compositionVersion='layout-atlas-v1',atlasGuideVersion=atlas.GUIDE_VERSION,
                              atlasExtractionVersion=atlas.EXTRACTION_VERSION,appearanceRepresentationVersion=atlas.REPRESENTATION_VERSION,photoSelectionVersion=photo_selection.VERSION,sourceContextVersion=source_context.VERSION,
                              atlasCameraVersion=atlas.CAMERA_VERSION,roomViewCounts=views)
        if geometry:
            value.update(roomObjectCounts=counts,geometryRecipeVersion=scene_recipe.VERSION,
                rendererVersion=scene_recipe.OBLIQUE_RENDERER_VERSION if getattr(self.provider,'photographic_room',False) else scene_recipe.RENDERER_VERSION)
            if getattr(self.provider,'photographic_room',False):
                from scene_photo_assets import VERSION as PHOTO_VERSION
                value['roomAppearanceVersion']=PHOTO_VERSION
                value['appearancePreflightVersion']=appearance_preflight.VERSION
                if body.get('supportsWindowAppearance') is True:
                    from opening_appearance import VERSION as WINDOW_VERSION
                    value['windowAppearanceVersion']=WINDOW_VERSION
            value['disclosure']='本次用途：由现有照片生成完整房间的家具形状、颜色与材质参数，再由本机 Blender 按已确认户型渲染全屋二维预览。每房最多1次参数生成，每房最多24张原照片；不调用图片生成接口。户型、家具位置和扫描尺寸由程序保留。本次不交付三维、不替换小屋；仍需人工查看款式和颜色。'+\
                ('实际费用未核实，将消耗本机代理额度，没有金额封顶；代理可能自行重试。' if billing=='proxy_unpriced' else '估算以提供商实际账单为准，不是费用封顶。')+\
                'HomeScene不自动重试或改用旧图片任务的剩余次数；失败保留资料。'
            if value.get('roomAppearanceVersion'):
                value['disclosure']+='出图前逐房核对墙面、地面、地面分区与家具照片来源，未通过时暂停渲染；照片先转正后理解。已识别墙画保留原照片像素，由程序按实测机位定位。墙画识别和共面定位仍需查看预览核对。'
        if proof is not None:
            value.update(analysisReuseVersion=analysis_reuse.VERSION,analysisReuses=reuses,analysisCallCount=analysis_count,analysisProofDigest=sha(canonical(proof)))
            value['disclosure']=(f'沿用{len(reuses)}个房间已完成的颜色与款式理解，新增照片仍参与绘制和核对。沿用不代表外观已批准。' if reuses else '本次没有符合来源的旧理解，将按确认范围分析。')+\
                '按已确认的户型和现有照片生成全屋二维预览；本次不生成三维或替换原小屋。'+\
                ('实际费用未核实，将消耗本机代理账户额度；没有金额封顶，代理可能自行重试。' if billing=='proxy_unpriced' else '估算以提供商实际账单为准，不是费用封顶。')+\
                '核对失败会保留候选，HomeScene不自动重画或重发；取消仍可能计费。'
        with self.db() as db:
            db.execute('insert into estimates(id,data) values(?,?)', (value['id'], canonical(value)))
        return value

    def get(self, job_id):
        with self.db() as db:
            row = db.execute('select * from jobs where id=?', (identity(job_id),)).fetchone()
        if row is None:
            raise Failure('not_found', '没有找到此任务。', 404)
        return row

    def cached_geometry_reply(self,row,room_id):
        """Read an already completed paid response; this never invokes a provider."""
        step='geometry-recipe/'+room_id
        with self.db() as db:call=db.execute('select status,response_id from calls where job=? and step=?',(row['id'],step)).fetchone()
        if call is None:return None
        require(call['status']=='done' and call['response_id'],'已有调用未确认完成，不能重新发起。')
        path=self.root/'jobs'/row['id']/'provider-results'/(sha(step.encode())+'.json')
        require(path.is_file() and not path.is_symlink() and 0<path.stat().st_size<=30_000_000,'没有可安全续接的完整返回；不会自动重新调用。')
        value=json.loads(path.read_bytes())
        require(value.get('status')=='completed' and value.get('id')==call['response_id'],'已保存返回与完成记录不一致。')
        content=[c for item in value.get('output',[]) for c in item.get('content',[])]
        require(not any(c.get('type')=='refusal' for c in content))
        texts=[c.get('text') for c in content if c.get('type')=='output_text']
        require(len(texts)==1 and isinstance(texts[0],str) and len(texts[0].encode())<=2_000_000)
        result=json.loads(texts[0],parse_constant=lambda _: (_ for _ in ()).throw(ValueError()))
        require(isinstance(result,dict) and isinstance(result.get('plan'),dict),'保存的返回没有完整方案，不会自动重新调用。')
        return result

    def resume_local_render(self,job_id):
        row=self.get(job_id);quote=json.loads(row['quote']);self.check_configuration(quote)
        require(row['status'] in ('failed','needs_review') and row['result'] is None and row['approval'] is None)
        require(quote.get('generationMode')=='experimental-geometry-recipe' and quote.get('appearancePreflightVersion')==appearance_preflight.VERSION)
        value=json.loads(row['submission']);layout,_,_=validate_submission(value)
        for room in layout['rooms']:require(self.cached_geometry_reply(row,room['id']) is not None)
        with self.lock,self.db() as db:
            count=db.execute("update jobs set status='queued',error=null,stage='使用已保存结果继续本地编译' where id=? and status in ('failed','needs_review') and result is null and approval is null",(row['id'],)).rowcount
            require(count==1)
        return self.status(job_id)

    def can_resume_local_render(self,row):
        if row['status'] not in ('failed','needs_review') or row['result'] is not None or row['approval'] is not None:return False
        try:
            quote=json.loads(row['quote']);self.check_configuration(quote)
            if quote.get('generationMode')!='experimental-geometry-recipe' or quote.get('appearancePreflightVersion')!=appearance_preflight.VERSION:return False
            layout,_,_=validate_submission(json.loads(row['submission']))
            return all(self.cached_geometry_reply(row,room['id']) is not None for room in layout['rooms'])
        except (Failure,OSError,ValueError,KeyError,TypeError):return False

    def status(self, job_id):
        row = self.get(job_id)
        try:appearance_review=self.appearance_review_descriptor(row)
        except (Failure,OSError,ValueError):appearance_review=None
        try:photo_review=self.photo_review_descriptor(row)
        except (Failure,OSError,ValueError,KeyError,TypeError):photo_review=None
        result={'id': row['id'], 'inputDigest': row['input_digest'], 'status': row['status'],
                'stage': row['stage'] or '', 'completed': row['completed'], 'total': row['total'],
                'result': json.loads(row['result']) if row['result'] else None,
                'error': json.loads(row['error']) if row['error'] else None,
                'approvalID': json.loads(row['approval'])['id'] if row['approval'] else None,
                'review':self.review_descriptor(row),'appearanceReview':appearance_review,'photoReview':photo_review,
                'canResumeLocalRender':self.can_resume_local_render(row)}
        try:
            analysis=self.local_furniture_summary(row['id'],optional=True)
            if analysis is not None:
                result['localFurnitureAnalysis']={k:analysis[k] for k in ('version','status','inputDigest',
                    'furnitureCount','categoryCoverageCount','visualCandidateObjectCount','selectedAssetCount','providerRequests')}
        except (Failure,OSError,ValueError,KeyError,TypeError):
            result['localFurnitureAnalysis']={'status':'invalid-evidence','automaticSelectionEnabled':False}
        return result

    def local_furniture_summary(self,job_id,*,optional=False):
        """Read a frozen local sidecar; never starts generation or approves assets."""
        from local_furniture_analysis import VERSION
        row=self.get(job_id);folder=self.root/'jobs'/row['id'];path=folder/'local-furniture-analysis.json'
        if optional and not path.exists():return None
        require(path.is_file() and not path.is_symlink(),'此任务尚无本地家具分析。')
        require(0<path.stat().st_size<=8000);record=json.loads(path.read_bytes())
        require(record['version']==VERSION and record['inputDigest']==row['input_digest'])
        run_id=identity(record['runID']);summary=folder/'local-furniture'/run_id/'summary.json'
        require(summary.is_file() and not summary.is_symlink() and 0<summary.stat().st_size<=4_000_000)
        data=summary.read_bytes();require(sha(data)==record['summaryDigest'],'本地家具分析版本已变化。')
        result=json.loads(data);require(result['version']==VERSION and result['inputDigest']==row['input_digest'])
        require(result['providerRequests']==0 and result['selectedAssetCount']==0 and result['geometryOverrides']==[]
                and result['automaticSelectionEnabled'] is False and result['materialApplicationAllowed'] is False)
        return result

    def analyze_local_inputs(self,job_id):
        """Existing uploaded photos only. Independent of provider readiness/billing."""
        from local_furniture_analysis import VERSION
        require(self.local_analysis_worker is not None,'本地家具分析尚未配置；没有发起外部调用。')
        with self.local_analysis_lock:
            row=self.get(job_id);require(row['status'] not in ('cancelled','superseded'),'任务已停止。')
            value=json.loads(row['submission']);layout,photos,_=validate_submission(value)
            folder=self.root/'jobs'/row['id'];photo_folder=folder/'photos'
            for photo in photos:
                path=photo_folder/(identity(photo['id'])+'.jpg')
                require(path.is_file() and not path.is_symlink() and sha(path.read_bytes())==photo['digest'],'照片尚未传齐或内容已变化。')
            fingerprint=self.local_analysis_worker.fingerprint();pointer=folder/'local-furniture-analysis.json'
            if pointer.is_file():
                require(not pointer.is_symlink() and 0<pointer.stat().st_size<=8000)
                record=json.loads(pointer.read_bytes())
                if record.get('workerFingerprint')==fingerprint:
                    return self.local_furniture_summary(job_id)
            source={'inputDigest':row['input_digest'],'layout':layout,'photos':photos}
            run_id=str(uuid.uuid4()).upper();target=folder/'local-furniture'/run_id
            def current():
                state=self.get(job_id)
                return state['input_digest']==row['input_digest'] and state['status'] not in ('cancelled','superseded')
            result=self.local_analysis_worker.run(source,photo_folder,target,current)
            require(result['version']==VERSION and result['inputDigest']==source['inputDigest']
                    and result['layoutDigest']==sha(canonical(layout)) and result['photosDigest']==sha(canonical(photos)))
            require(result['providerRequests']==0 and result['selectedAssetCount']==0 and result['geometryOverrides']==[]
                    and result['automaticSelectionEnabled'] is False and result['materialApplicationAllowed'] is False)
            summary=(target/'summary.json').read_bytes();require(json.loads(summary)==result)
            with self.lock,self.db() as db:
                # Serialize publication with cancellation/supersession updates.
                db.execute('begin immediate')
                state=db.execute('select input_digest,status from jobs where id=?',(job_id,)).fetchone()
                require(state is not None and state['input_digest']==row['input_digest'] and state['status'] not in ('cancelled','superseded'),
                        '任务已停止，本地结果未采用。')
                require(self.local_analysis_worker.fingerprint()==fingerprint,'本地分析组件已变化，结果未采用。')
                atomic(pointer,canonical({'version':VERSION,'inputDigest':row['input_digest'],'runID':run_id,
                    'workerFingerprint':fingerprint,'summaryDigest':sha(summary)}))
            return result

    def photo_review_descriptor(self,row):
        """Return only source-bound places needing clearer photos, never a design."""
        if row['result'] is not None or row['status'] not in ('failed','needs_review','superseded'):return None
        problem=json.loads(row['error']) if row['error'] else {}
        if problem.get('code')!='geometry_review_required':return None
        value=json.loads(row['submission']);layout,photos,_=validate_submission(value);rooms=[]
        for room in layout['rooms']:
            path=self.root/'jobs'/row['id']/'analysis'/(room['id']+'.json')
            if not path.is_file() or path.is_symlink():continue
            require(0<path.stat().st_size<=200_000)
            saved=json.loads(path.read_bytes());refs=saved['referencePhotoIDs']
            require(saved['inputDigest']==row['input_digest'] and saved['roomID']==room['id'])
            require(isinstance(refs,list) and 1<=len(refs)<=240 and len(set(refs))==len(refs) and
                    set(refs)<={p['id'] for p in photos if p['roomID']==room['id']})
            validate_appearance(room,saved['appearance'])
            missing=atlas.representation_issues(room,saved['appearance'],refs,json.loads(row['quote']).get('sourceContextVersion')==source_context.VERSION)
            if missing:rooms.append({'roomID':room['id'],'objectIDs':sorted(missing),'referencePhotoIDs':refs})
        if not rooms:return None
        return {'version':1,'requestID':row['id'],'inputDigest':row['input_digest'],
                'layoutDigest':value['inputs']['layoutDigest'],'rooms':rooms}

    def appearance_review_data(self,row,room_id,index):
        prefix=identity(room_id)+'-atlas-'+str(index);folder=self.root/'jobs'/row['id']/'assets'
        path=folder/(prefix+'.png')
        if path.is_file() and not path.is_symlink():
            require(0<path.stat().st_size<=18_000_000);data=path.read_bytes()
            try:
                with Image.open(io.BytesIO(data)) as image:require(image.format=='PNG' and image.size==(atlas.SIZE,atlas.SIZE))
            except (OSError,ValueError):raise Failure('invalid_input','保留的外观图片无法验证。') from None
            return data,None
        raw=folder/(prefix+'-candidate.bin')
        require(raw.is_file() and not raw.is_symlink() and 0<raw.stat().st_size<=18_000_000)
        return atlas.diagnostic_preview(raw.read_bytes())

    def appearance_review_descriptor(self,row):
        """Recover an already paid-for atlas for viewing, without replaying a
        call or changing the job. Also works for jobs created before this API.
        It is never a full-home result or approval candidate.
        """
        if row['result'] is not None or row['status'] not in ('failed','needs_review','cancelled','superseded'):return None
        quote=json.loads(row['quote'])
        if quote.get('generationMode')!='experimental-room-atlas':return None
        layout,photos,_=validate_submission(json.loads(row['submission']))
        with self.db() as db:
            calls=db.execute("select step from calls where job=? and status='done' order by rowid desc",(row['id'],)).fetchall()
        for call in calls:
            parts=call['step'].split('/')
            if len(parts)!=3 or parts[0]!='atlas-image':continue
            room=next((r for r in layout['rooms'] if r['id']==parts[1]),None)
            if room is None or not parts[2].isdigit():continue
            index=int(parts[2]);groups=atlas.pages(room,quote.get('atlasCameraVersion')==atlas.CAMERA_VERSION)
            if not 0<=index<len(groups):continue
            prefix=room['id']+'-atlas-'+str(index);folder=self.root/'jobs'/row['id']/'assets'
            guide_file=folder/(prefix+'-guide.png')
            if not guide_file.is_file() or guide_file.is_symlink():continue
            require(0<guide_file.stat().st_size<=18_000_000)
            data,diagnostic=self.appearance_review_data(row,room['id'],index)
            try:
                with Image.open(io.BytesIO(data)) as image:
                    require(image.format=='PNG' and image.size==(atlas.SIZE,atlas.SIZE),'保留的外观图片无法验证。')
            except (OSError,ValueError):raise Failure('invalid_input','保留的外观图片无法验证。') from None
            issue='atlas_unchecked'
            try:
                if diagnostic is not None:raise Failure('atlas_unchecked','原始候选画布不符合要求，仅供查看。')
                views=None
                if quote.get('atlasExtractionVersion')==atlas.EXTRACTION_VERSION:
                    atlas.isolated_candidates(data,groups[index])
                    analysis=self.root/'jobs'/row['id']/'analysis'/(room['id']+'.json')
                    if analysis.is_file() and not analysis.is_symlink() and analysis.stat().st_size<=200_000:
                        saved=json.loads(analysis.read_bytes());refs=saved['referencePhotoIDs']
                        require(saved['inputDigest']==row['input_digest'] and saved['roomID']==room['id'] and set(refs)<={p['id'] for p in photos if p['roomID']==room['id']})
                        require(not atlas.representation_issues(room,saved['appearance'],refs,quote.get('sourceContextVersion')==source_context.VERSION))
                        representations={a['id']:a['representation']['kind'] for a in saved['appearance']['objects']}
                        views={i['id']:'front_elevation' if representations[i['id']]=='wall_facade' else 'overhead' for i in groups[index]}
                else:atlas.extract(data,groups[index])
                report=folder/(prefix+'-inspection.json')
                if report.is_file() and not report.is_symlink() and report.stat().st_size<=100_000:
                    atlas.validate_inspection(groups[index],json.loads(report.read_bytes()),views);issue='atlas_incomplete'
            except Failure as error:
                issue=error.code if error.code in atlas.REVIEW_ISSUES else 'atlas_unchecked'
            result={'version':1,'requestID':row['id'],'inputDigest':row['input_digest'],'layoutDigest':json.loads(row['submission'])['inputs']['layoutDigest'],
                    'roomID':room['id'],'pageIndex':index,'objectIDs':[i['id'] for i in groups[index]],'imageDigest':sha(data),
                    'guideDigest':sha(guide_file.read_bytes()),'size':atlas.SIZE,'issues':[issue],
                    'atlasCameraVersion':quote.get('atlasCameraVersion')}
            if diagnostic is not None:result['previewOnlySource']=diagnostic
            return result
        return None

    def review_descriptor(self,row):
        # A rejected/unfinished room is never exposed as an approvable result.
        if row['result'] is not None or row['status'] not in ('failed','needs_review','cancelled','superseded'):return None
        path=self.root/'jobs'/row['id']/'review.json'
        if not path.is_file():return None
        data=path.read_bytes();require(len(data)<=40_000)
        value=json.loads(data)
        require(value['version']==1 and identity(value['requestID'])==row['id'] and value['inputDigest']==row['input_digest'])
        rid=identity(value['roomID'])
        image=self.root/'jobs'/row['id']/'assets'/(rid+'-room.png')
        require(image.is_file() and sha(image.read_bytes())==value['imageDigest'],'保留候选的摘要无法验证。')
        return value

    def create(self, value):
        layout, photos, count = validate_submission(value)
        job_id = identity(value['request']['id']); signature = sha(canonical(value))
        require(isinstance(value.get('consent'),dict) and value['consent'].get('upload') is True and value['consent'].get('providerProcessing') is True,
                '请先确认素材与费用范围。')
        with self.lock, self.db() as db:
            db.execute('begin immediate')
            old = db.execute('select submission from jobs where id=?', (job_id,)).fetchone()
            if old:
                require(sha(old['submission']) == signature, '同一任务身份对应了不同资料。')
                return self.status(job_id)
            quote_row = db.execute('select data,used_job from estimates where id=?', (identity(value['estimateID']),)).fetchone()
            require(quote_row is not None and quote_row['used_job'] is None, '费用确认已使用，请重新准备。')
            quote = json.loads(quote_row['data'])
            consent={'upload':True,'providerProcessing':True,'estimatedUSD':quote['estimatedUSD']}
            if quote.get('billingMode')=='proxy_unpriced':consent['acknowledgeUnpricedProxy']=True
            require(value.get('consent')==consent and 'acceptedEstimateUSD' in value,'请先确认素材与费用范围。')
            require(quote['expiresAt'] > time.time() and quote['inputDigest'] == value['request']['inputDigest'], '费用确认已过期。')
            require(quote['roomCount'] == len(layout['rooms']) and quote['objectCount'] == count and
                    quote['photoCount'] == len(photos) and quote['photoBytes'] == sum(p['bytes'] for p in photos))
            if quote.get('generationMode')=='experimental-room-atlas':
                require(quote['roomObjectCounts']==[len(atlas.furniture(room)) for room in layout['rooms']],
                        '房间内家具数量与费用确认不一致。')
                require(quote.get('roomViewCounts')==[atlas.view_counts(room) for room in layout['rooms']],
                        '家具绘制视角与费用确认不一致，请重新准备。')
            if quote.get('generationMode')=='experimental-geometry-recipe':
                require(quote['roomObjectCounts']==[len(atlas.furniture(room)) for room in layout['rooms']])
            require(value['acceptedEstimateUSD'] == quote['estimatedUSD'])
            self.check_configuration(quote)
            analysis_reuse.verify(self,quote,value)
            project_id = identity(value['inputs']['projectID'])
            db.execute("update jobs set status='superseded',approval=null where project_id=? and status not in ('cancelled','superseded')", (project_id,))
            db.execute('insert into jobs(id,input_digest,submission,quote,status,total,project_id) values(?,?,?,?,?,?,?)',
                       (job_id, value['request']['inputDigest'], canonical(value), canonical(quote), 'uploading',
                        quote.get('maximumProviderCalls',len(layout['rooms'])+count), project_id))
            db.execute('update estimates set used_job=? where id=?', (job_id, quote['id']))
        return self.status(job_id)

    def put_photo(self, job_id, photo_id, data):
        with self.lock:
            row = self.get(job_id); require(row['status'] == 'uploading', '当前任务已结束素材上传。')
            _, photos, _ = validate_submission(json.loads(row['submission']))
            descriptor = next((p for p in photos if identity(p['id']) == identity(photo_id)), None)
            require(descriptor is not None and len(data) == descriptor['bytes'] and sha(data) == descriptor['digest'], '照片摘要不一致。')
            with Image.open(io.BytesIO(data)) as image:
                require(image.format == 'JPEG' and image.size == (descriptor['width'], descriptor['height']))
                image.verify()
            atomic(self.root/'jobs'/row['id']/'photos'/(identity(photo_id)+'.jpg'), data)
        return {'stored': True}

    def commit(self, job_id):
        with self.lock:
            row = self.get(job_id)
            if row['status'] != 'uploading':
                return self.status(job_id)
            self.check_configuration(json.loads(row['quote']))
            _, photos, _ = validate_submission(json.loads(row['submission']))
            for photo in photos:
                path = self.root/'jobs'/row['id']/'photos'/(identity(photo['id'])+'.jpg')
                require(path.is_file() and sha(path.read_bytes()) == photo['digest'], '照片尚未传齐。')
            with self.db() as db:
                db.execute("update jobs set status='queued',stage='准备生成' where id=? and status='uploading'", (row['id'],))
        return self.status(job_id)

    def cancel(self, job_id):
        row = self.get(job_id)
        with self.db() as db:
            db.execute("update jobs set status='cancelled',stage='已停止后续步骤' where id=?", (row['id'],))
        return self.status(job_id)

    def call(self, job_id, step, operation):
        self.require_available()
        require(self.get(job_id)['status'] == 'working', '任务已停止。')
        started = time.time()
        with self.lock,self.db() as db:
            db.execute('begin immediate')
            current=db.execute('select status,total from jobs where id=?',(job_id,)).fetchone()
            count=db.execute('select count(*) from calls where job=?',(job_id,)).fetchone()[0]
            require(current['status']=='working' and count<current['total'],'本次调用已达确认上限，没有增加请求。')
            db.execute('insert into calls(job,step,status,usage) values(?,?,?,?)', (job_id, step, 'started', canonical({'startedAt': started})))
        last_request_id = None
        def record(request_id):
            nonlocal last_request_id
            last_request_id = request_id
            with self.db() as db:
                db.execute('update calls set provider_request_id=? where job=? and step=?', (request_id, job_id, step))
        # A paid image result must survive even if its JSON/image shape differs
        # from the requested format. This is private task storage, never logs.
        record.archive_image_result=lambda payload:atomic(self.root/'jobs'/job_id/'provider-results'/(sha(step.encode())+'.json'),canonical(payload))
        record.archive_request_contract=lambda payload:atomic(self.root/'jobs'/job_id/'request-contracts'/(sha(step.encode())+'.json'),canonical(payload))
        try:
            result, usage, response_id = operation(record)
        except Exception as error:
            state = 'unknown' if isinstance(error, Failure) and error.code == 'outcome_unknown' else 'failed'
            details = {'startedAt': started, 'finishedAt': time.time()}
            if isinstance(error, Failure) and error.diagnostics:
                details['providerError'] = error.diagnostics
            with self.db() as db:
                db.execute('update calls set status=?,usage=? where job=? and step=?', (state, canonical(details), job_id, step))
            self.hold_generation(error, request_id=last_request_id)
            raise
        with self.db() as db:
            db.execute("update calls set status='done',response_id=?,usage=? where job=? and step=?", (response_id, canonical({'provider': usage, 'startedAt': started, 'finishedAt': time.time()}), job_id, step))
            db.execute("update jobs set completed=completed+1 where id=? and status='working'", (job_id,))
        return result

    def run_next(self):
        with self.lock, self.db() as db:
            try:
                held = self.generation_hold() is not None
            except Failure:
                held = True
            if held:
                return False
            db.execute('begin immediate')
            row = db.execute("select * from jobs where status='queued' order by rowid limit 1").fetchone()
            if row is None:
                return False
            db.execute("update jobs set status='working' where id=?", (row['id'],))
        job_id = row['id']
        try:
            quote = json.loads(row['quote'])
            self.check_configuration(quote)
            batch = quote.get('generationMode') == 'experimental-room-batch'
            tiled=quote.get('generationMode')=='experimental-room-atlas'
            value = json.loads(row['submission']); layout, photos, _ = validate_submission(value)
            if self.local_analysis_worker is not None:
                with self.db() as db:db.execute("update jobs set stage='分析本地家具参考' where id=? and status='working'",(job_id,))
                self.analyze_local_inputs(job_id)
            if quote.get('generationMode')==miniature_preview.MODE:
                miniature_preview.run(self,row,quote,value,layout,photos);return True
            if quote.get('generationMode')=='experimental-geometry-recipe':
                self.run_geometry_preview(row,quote,value,layout,photos)
                return True
            reuses=analysis_reuse.verify(self,quote,value)
            appearances, sprites, references = {}, {}, {}
            room_images, room_assets, inspections = {}, {}, {}
            atlas_pages={}
            # Validate every room guide before the first provider request.
            guides = {room['id']:guide(room) for room in layout['rooms']} if batch else {}
            composition=atlas.composition(layout) if tiled else None
            contexts={room['id']:source_context.context(room) for room in layout['rooms']} if tiled else {}
            for room in layout['rooms']:
                group = [p for p in photos if p['roomID'] == room['id']]
                album=None
                # Prefer different real camera positions, then distribute remaining views.
                if tiled:
                    context=contexts[room['id']];context_guide=source_context.diagram(room,context)
                    context_folder=self.root/'jobs'/job_id/'source-context'
                    atomic(context_folder/(room['id']+'.json'),canonical({**context,'inputDigest':row['input_digest']}))
                    atomic(context_folder/(room['id']+'.png'),context_guide)
                    group,album,selection=photo_selection.bundle(group,lambda p:(self.root/'jobs'/job_id/'photos'/(identity(p['id'])+'.jpg')).read_bytes())
                    atomic(self.root/'jobs'/job_id/'reference-selection'/(room['id']+'.json'),canonical({
                        **selection,'inputDigest':row['input_digest'],'roomID':room['id']}))
                    if album:atomic(self.root/'jobs'/job_id/'reference-selection'/(room['id']+'-overview.jpg'),album['data'])
                else:group=self.select_views(group)
                images = []
                for p in group:
                    data = (self.root/'jobs'/job_id/'photos'/(identity(p['id'])+'.jpg')).read_bytes()
                    require(sha(data) == p['digest'])
                    with Image.open(io.BytesIO(data)) as source:
                        rotation = (p.get('pose') or {}).get('displayRotation', 0)
                        image = source.rotate(-rotation, expand=True) if rotation else source.copy()
                        image.thumbnail((2560, 2560)); buffer = io.BytesIO(); image.save(buffer, format='JPEG', quality=92)
                    images.append((p, buffer.getvalue()))
                references[room['id']] = [p['id'] for p in album['photos']] if album else [p['id'] for p in group]
                with self.db() as db:
                    db.execute('update jobs set stage=? where id=?', ('理解房间颜色与款式', job_id))
                reused=reuses.get(room['id'])
                if reused:
                    appearance,receipt=reused
                    with self.db() as db:db.execute('update jobs set stage=? where id=?',('沿用已完成的房间理解',job_id))
                else:
                    appearance = self.call(job_id, 'room/'+room['id'], lambda record:
                        self.provider.analyze(room,images,record,album) if tiled else self.provider.analyze(room,images,record))
                atomic(self.root/'jobs'/job_id/'analysis'/(room['id']+'.json'),canonical({
                    'inputDigest':row['input_digest'],'roomID':room['id'],
                    'analysisProtocolVersion':analysis_reuse.ANALYSIS_VERSION,
                    'referencePhotoIDs':receipt['referencePhotoIDs'] if reused else references[room['id']],
                    'drawingReferencePhotoIDs':references[room['id']],'reusedFrom':receipt if reused else None,'appearance':appearance}))
                validate_appearance(room, appearance)
                if tiled:atlas.validate_representations(room,appearance,references[room['id']])
                appearances[room['id']] = appearance
                if tiled:
                    for index,items in enumerate(atlas.pages(room,True)):
                        guide_data,spec=atlas.guide(items,appearance)
                        spec['sourceContext']=context;spec['sourceContextGuide']=context_guide
                        prefix=room['id']+'-atlas-'+str(index);folder=self.root/'jobs'/job_id/'assets'
                        atomic(folder/(prefix+'-guide.png'),guide_data)
                        with self.db() as db:db.execute('update jobs set stage=? where id=?',('批量绘制房间家具外观',job_id))
                        raw=self.call(job_id,'atlas-image/'+room['id']+'/'+str(index),lambda record:
                            self.provider.atlas_image(items,appearance,images,guide_data,spec,record,album))
                        atomic(folder/(prefix+'-candidate.bin'),raw)
                        candidate,source=atlas.normalize(raw);atomic(folder/(prefix+'.png'),candidate)
                        cutouts,extraction=atlas.isolated_candidates(candidate,items)
                        bounds={key:value['bounds'] for key,value in extraction['objects'].items()}
                        spec['observedBounds']=bounds
                        atomic(folder/(prefix+'-extraction.json'),canonical(extraction))
                        with self.db() as db:db.execute('update jobs set stage=? where id=?',('核对家具款式与方向',job_id))
                        report=self.call(job_id,'atlas-check/'+room['id']+'/'+str(index),lambda record:
                            self.provider.inspect_atlas(items,images,candidate,spec,record,album))
                        atomic(folder/(prefix+'-inspection.json'),canonical(report));atlas.validate_inspection(items,report,{s['id']:s['expectedView'] for s in spec['slots']})
                        extraction={**extraction,'inspectionComplete':True,'canPublish':True}
                        atomic(folder/(prefix+'-extraction.json'),canonical(extraction))
                        for item,data in cutouts.items():
                            sprites[(room['id'],item)]=data
                            atomic(folder/(room['id']+'-'+item+'.png'),data)
                        atlas_pages[room['id']+'/'+str(index)]={'roomID':room['id'],'index':index,'gridSide':spec['gridSide'],
                            'cameraView':spec['cameraView'],
                            'objectIDs':[item['id'] for item in items],'file':prefix+'.png','digest':sha(candidate),
                            'guideDigest':sha(guide_data),'guideVersion':atlas.GUIDE_VERSION,'sourceImage':source,'bounds':bounds,'inspection':report,
                            'extractionVersion':atlas.EXTRACTION_VERSION,'extraction':extraction}
                    continue
                if batch:
                    guide_data,mapping,expected = guide(room,appearance)
                    require((mapping,expected)==guides[room['id']][1:],'外观引导改变了原布局。')
                    folder = self.root/'jobs'/job_id/'assets'
                    atomic(folder/(room['id']+'-guide.png'),guide_data)
                    with self.db() as db:
                        db.execute('update jobs set stage=? where id=?',('绘制整间房间预览',job_id))
                    raw_candidate = self.call(job_id,'room-image/'+room['id'],lambda record:
                        self.provider.room_image(room,appearance,images,guide_data,mapping,expected,record))
                    atomic(folder/(room['id']+'-candidate.bin'),raw_candidate)
                    candidate,source_image = normalize_image(raw_candidate,mapping['size'])
                    atomic(folder/(room['id']+'-room.png'),candidate)
                    review={'version':1,'requestID':job_id,'inputDigest':row['input_digest'],
                            'layoutDigest':value['inputs']['layoutDigest'],'roomID':room['id'],
                            'imageDigest':sha(candidate),'guideDigest':sha(guide_data),'frame':mapping,
                            'issues':[{'code':'unchecked','objectID':None}]}
                    atomic(self.root/'jobs'/job_id/'review.json',canonical(review))
                    with self.db() as db:
                        db.execute('update jobs set stage=? where id=?',('核对主要家具与布局',job_id))
                    report = self.call(job_id,'room-check/'+room['id'],lambda record:
                        self.provider.inspect_room(room,images,guide_data,candidate,expected,record))
                    atomic(folder/(room['id']+'-inspection.json'),canonical(report))
                    review['issues']=inspection_issues(expected,report) or [{'code':'incomplete','objectID':None}]
                    atomic(self.root/'jobs'/job_id/'review.json',canonical(review))
                    validate_inspection(room,expected,report)
                    inspections[room['id']] = report
                    room_images[room['id']] = (candidate,mapping)
                    room_assets[room['id']] = {'file':room['id']+'-room.png','digest':sha(candidate),
                                              'guideDigest':sha(guide_data),'frame':mapping,'sourceImage':source_image}
                    continue
                for item in room['sourceObjects']:
                    if item['kind'] != 'furniture':
                        continue
                    app = next(a for a in appearance['objects'] if a['id'] == item['id'])
                    with self.db() as db:
                        db.execute('update jobs set stage=? where id=?', ('绘制家具外观', job_id))
                    data = self.call(job_id, room['id']+'/'+item['id'], lambda record: self.provider.sprite(item, app, images, record))
                    sprites[(room['id'], item['id'])] = data
                    atomic(self.root/'jobs'/job_id/'assets'/(room['id']+'-'+item['id']+'.png'), data)
            require(self.get(job_id)['status'] == 'working', '任务已停止。')
            png = compose(layout,appearances,room_images) if batch else render(layout, appearances, sprites,refined=tiled)
            if tiled:composition=atlas.composition(layout,appearances)
            design = {'version': 1, 'layoutDigest': value['inputs']['layoutDigest'], 'photosDigest': value['inputs']['photosDigest'],
                      'styleDigest': STYLE_DIGEST, 'styleVersion': STYLE_VERSION,
                      'layout': layout, 'appearances': appearances, 'referencePhotoIDs': references,
                      'assets': {room+'/'+item: {'file': room+'-'+item+'.png', 'digest': sha(data)} for (room,item),data in sprites.items()},
                      'generationMode':quote.get('generationMode','experimental-per-object'),
                      'roomPreviews':room_assets,'roomInspections':inspections,
                      'atlasPages':atlas_pages,'compositionVersion':'layout-atlas-v1' if tiled else 'legacy-v1',
                      'composition':composition,
                      'appearanceRepresentationVersion':atlas.REPRESENTATION_VERSION if tiled else None,
                      'atlasCameraVersion':atlas.CAMERA_VERSION if tiled else None,
                      'photoSelectionVersion':photo_selection.VERSION if tiled else None,
                      'sourceContextVersion':source_context.VERSION if tiled else None,
                      'provider': self.provider.name, 'visionModel': self.provider.vision, 'imageModel': self.provider.image}
            if quote.get('analysisReuseVersion') is not None:
                design.update({k:quote[k] for k in ('analysisReuseVersion','analysisReuses','analysisCallCount','analysisProofDigest')})
            encoded = canonical(design)
            atomic(self.root/'jobs'/job_id/'design.json', encoded); atomic(self.root/'jobs'/job_id/'preview.png', png)
            result = {'id': str(uuid.uuid4()).upper(), 'imageDigest': sha(png), 'designDigest': sha(encoded),
                      'inputDigest': row['input_digest'], 'provider': self.provider.name}
            with self.db() as db:
                db.execute("update jobs set status='done',stage='二维方案已生成',result=? where id=? and status='working'", (canonical(result), job_id))
        except Exception as error:
            problem = error if isinstance(error, Failure) else Failure('generation_failed', '方案处理未完成，请保留任务记录后核对；没有自动重发。')
            state = 'needs_review' if problem.code in ('outcome_unknown','appearance_preflight_required') else 'failed'
            report = {'code': problem.code, 'message': problem.message}
            if problem.diagnostics:
                report['providerError'] = problem.diagnostics
            with self.db() as db:
                db.execute("update jobs set status=?,error=? where id=? and status not in ('cancelled','superseded')", (state, canonical(report), job_id))
        return True

    def run_geometry_preview(self,row,quote,value,layout,photos):
        """No 2D approval is fabricated for intermediate render geometry."""
        import base64
        from source_geometry import floor_y
        require(self.preview_renderer is not None)
        for room in layout['rooms']:
            require(floor_y(room) is not None and not room['plan'].get('partitions'), '当前户型包含尚未支持的墙段或地面基准，未开始调用。')
        source={'inputDigest':row['input_digest'],'layout':layout,'photos':photos};plans=[]
        if quote.get('windowAppearanceVersion'):source['windowAppearanceVersion']=quote['windowAppearanceVersion']
        folder=self.root/'jobs'/row['id']
        strict=quote.get('appearancePreflightVersion')==appearance_preflight.VERSION
        # Diagnostic-only: never treat projected boxes as verified photo evidence.
        from furniture_photo_evidence import build_report
        groups={room['id']:self.select_views([p for p in photos if p['roomID']==room['id']],limit=24)
                for room in layout['rooms']}
        def read_photo(photo):
            data=(folder/'photos'/(identity(photo['id'])+'.jpg')).read_bytes()
            require(sha(data)==photo['digest']);return data
        from furniture_photo_quality import enrich
        atomic(folder/'furniture-photo-evidence.json',canonical(enrich(build_report(source),source,read_photo)))
        from furniture_asset_retrieval import shortlist_standard_recipes
        atomic(folder/'standard-furniture-candidates.json',canonical(shortlist_standard_recipes(source)))
        checks={}
        if strict:
            receipt={'version':appearance_preflight.VERSION,'inputDigest':source['inputDigest'],
                     'layoutDigest':value['inputs']['layoutDigest'],'photosDigest':value['inputs']['photosDigest'],
                     'styleDigest':STYLE_DIGEST,'rooms':[]}
            for room in layout['rooms']:
                group=groups[room['id']]
                require(group,'有房间没有可用于出图核对的照片。')
                for photo in group:
                    appearance_preflight.verify_photo(photo,read_photo(photo))
                checks[room['id']]=appearance_preflight.room_checklist(room,group)
                receipt['rooms'].append(checks[room['id']])
            atomic(folder/'appearance-preflight.json',canonical(receipt))
        for room in layout['rooms']:
            group=groups[room['id']]
            images=[(photo,read_photo(photo)) for photo in group]
            with self.db() as db:db.execute('update jobs set stage=? where id=?',
                ('核对本房实拍与外观' if strict else '根据照片建立房间造型',row['id']))
            provider_source={**source,'appearanceChecklist':checks[room['id']]} if strict else source
            response=self.cached_geometry_reply(row,room['id'])
            if response is None:response=self.call(row['id'],'geometry-recipe/'+room['id'],lambda record:self.provider.geometry_recipe(room,images,provider_source,record))
            plan=response
            if strict:
                if isinstance(response,dict) and 'checks' in response:
                    atomic(folder/'appearance-checks'/(room['id']+'.json'),canonical(response['checks']))
                accepted={}
                plan=appearance_preflight.accept(response,checks[room['id']],room['name'],record_audit=accepted.update)
                checks[room['id']]['confirmedChecks']=accepted['checks']
                if accepted['repairs']:atomic(folder/'appearance-repairs'/(room['id']+'.json'),canonical(accepted['repairs']))
            require(('windowTreatments' in plan)==bool(quote.get('windowAppearanceVersion')),'窗边外观与本次确认的生成范围不一致。')
            scene_recipe.validate_room(plan,source,room['id']);plans.append(plan)
            require(quote.get('roomAppearanceVersion') is None or 'wallArt' in plan,'本次整房外观缺少墙面装饰记录。')
            if quote.get('roomAppearanceVersion'):
                require('floorFinishes' in plan and all('fitMode' in o for o in plan['objects']),'本次整房外观缺少配色区域或造型比例记录。')
            else:require('floorFinishes' not in plan and all(o.get('fitMode','scan-bounds')=='scan-bounds' for o in plan['objects']))
            atomic(self.root/'jobs'/row['id']/'geometry-recipes'/(room['id']+'.json'),canonical(plan))
        plan={'version':scene_recipe.VERSION,'inputDigest':source['inputDigest'],'styleDigest':STYLE_DIGEST,'rooms':plans}
        from photo_surfaces import reconcile_art_walls
        art_repairs=reconcile_art_walls(plan,source)
        if art_repairs:atomic(folder/'observed-art-wall-repairs.json',canonical(art_repairs))
        color_evidence={'floor':[],'walls':[]}
        if strict:
            from floor_photometry import estimate,wall_estimate
            color_evidence={'floor':estimate(plan,source,read_photo),'walls':wall_estimate(source,read_photo)}
            if color_evidence['walls']:source['wallColorEvidence']=color_evidence['walls']
        atomic(folder/'geometry-color-evidence.json',canonical(color_evidence))
        scene_recipe.validate_scene(plan,source);encoded_plan=canonical(plan)
        atomic(self.root/'jobs'/row['id']/'geometry-plan.json',encoded_plan)
        with self.db() as db:db.execute('update jobs set stage=? where id=?',('按原户型渲染二维方案',row['id']))
        if strict:
            atomic(folder/'appearance-preflight.json',canonical(receipt))
        rendered=self.preview_renderer.run(plan,source,source_current=lambda:self.get(row['id'])['status']=='working',read_photo=read_photo)
        png=(rendered['directory']/'result/preview.png').read_bytes();audit=rendered['manifest']
        require(sha(png)==audit['imageDigest'])
        photo_assets=rendered.get('photoAssets',[])
        atomic(self.root/'jobs'/row['id']/'geometry-photo-assets.json',canonical(photo_assets))
        material_assets=rendered.get('materialAssets',[])
        from scene_material_assets import validate as validate_materials
        validate_materials(plan,source,material_assets)
        atomic(folder/'geometry-material-assets.json',canonical(material_assets))
        design={'version':1,'generationMode':'experimental-geometry-recipe','layout':layout,
                'layoutDigest':value['inputs']['layoutDigest'],'photosDigest':value['inputs']['photosDigest'],'styleDigest':STYLE_DIGEST,
                'geometryRecipeVersion':scene_recipe.VERSION,'rendererVersion':scene_recipe.renderer_version(plan),
                'planDigest':sha(encoded_plan),'planData':base64.b64encode(encoded_plan).decode(),'renderAudit':audit,
                'photoAssetsDigest':sha(canonical(photo_assets)),
                'materialAssetsDigest':sha(canonical(material_assets)),
                'colorEvidenceDigest':sha(canonical(color_evidence)),
                'provider':self.provider.name,'visionModel':self.provider.vision,'imageModel':self.provider.image}
        if strict:design['appearancePreflight']=receipt
        if rendered.get('boundedBundle') is not None:
            from bounded_delivery import restore_bundle
            restore_bundle(source,rendered['boundedBundle'],audit.get('boundedAppearance'))
            frozen_bounded=canonical(rendered['boundedBundle'])
            atomic(folder/'geometry-bounded-assets.json',frozen_bounded)
            design['boundedAssetsDigest']=sha(frozen_bounded)
        else:
            require(audit.get('boundedAppearance') is None,'预览资产未冻结，不能交付确认。')
        encoded=canonical(design)
        with self.lock,self.db() as db:
            require(self.get(row['id'])['status']=='working','任务已停止，旧预览不会交付。')
            atomic(self.root/'jobs'/row['id']/'design.json',encoded);atomic(self.root/'jobs'/row['id']/'preview.png',png)
            result={'id':str(uuid.uuid4()).upper(),'imageDigest':sha(png),'designDigest':sha(encoded),'inputDigest':source['inputDigest'],'provider':self.provider.name}
            db.execute("update jobs set status='done',stage='二维方案已生成',result=? where id=? and status='working'",(canonical(result),row['id']))

    @staticmethod
    def select_views(photos,limit=8):
        selected, left = [], list(photos)
        while left and len(selected) < limit:
            def distance(p):
                t = (p.get('pose') or {}).get('transform')
                if not t:
                    return 0 if selected else 1
                known = [(q.get('pose') or {}).get('transform') for q in selected]
                known = [q for q in known if q]
                return min((math.dist([t[12], t[13], t[14]], [q[12], q[13], q[14]])+
                            .5*math.dist(t[8:11], q[8:11]) for q in known), default=1000)
            photo = max(left, key=distance); selected.append(photo); left.remove(photo)
        return selected

    def approve(self, job_id, body):
        with self.lock, self.db() as db:
            db.execute('begin immediate'); row = db.execute('select * from jobs where id=?', (identity(job_id),)).fetchone()
            require(row is not None and row['status'] == 'done', '请先查看完整二维结果。')
            result = json.loads(row['result'])
            require(body.get('explicitConfirmation') is True and all(body.get(k) == result[k] for k in ['id', 'imageDigest', 'designDigest', 'inputDigest']), '确认版本与当前方案不一致。')
            quote=json.loads(row['quote'])
            if quote.get('generationMode')==miniature_preview.MODE and row['approval'] is None:
                require(quote.get('sceneReferenceVersion')==miniature_preview.REFERENCE_VERSION,
                    '这张小屋图已保留作参考；请先核对新的方位方案。')
            if quote.get('roomAppearanceVersion') and row['approval'] is None:
                require(quote.get('appearancePreflightVersion')==appearance_preflight.VERSION,
                        '旧效果图已保留，请按当前出图前核对规则准备新方案。')
                path=self.root/'jobs'/row['id']/'design.json'
                require(path.is_file() and not path.is_symlink() and 0<path.stat().st_size<=20_000_000)
                data=path.read_bytes()
                require(sha(data)==result['designDigest'])
                receipt=json.loads(data).get('appearancePreflight') or {}
                require(receipt.get('version')==appearance_preflight.VERSION and receipt.get('inputDigest')==row['input_digest'],
                        '此效果图缺少当前户型的出图核对结果。')
            approval = json.loads(row['approval']) if row['approval'] else {'id': str(uuid.uuid4()).upper(), 'preview': result}
            db.execute('update jobs set approval=? where id=?', (canonical(approval), row['id']))
        return {'approvalID': approval['id'], 'threeDConfigured': self.model_worker is not None and json.loads(row['quote']).get('generationMode')=='experimental-geometry-recipe'}

    def artifact(self, job_id, name):
        require(name in ['preview.png', 'design.json','review.png','appearance-review.png'])
        row = self.get(job_id)
        if name=='appearance-review.png':
            review=self.appearance_review_descriptor(row);require(review is not None,'没有可供查看的家具候选。')
            return self.appearance_review_data(row,review['roomID'],review['pageIndex'])[0]
        if name=='review.png':
            review=self.review_descriptor(row);require(review is not None,'没有可供查看的保留候选。')
            return (self.root/'jobs'/row['id']/'assets'/(identity(review['roomID'])+'-room.png')).read_bytes()
        require(row['result'] is not None and row['status'] in ['done','superseded'], '二维结果尚未准备好。')
        return (self.root/'jobs'/row['id']/name).read_bytes()

    def plan_preview(self, job_id):
        """Render a programmatic floor plan with scan-derived colors. No AI call.

        Available as soon as all photos are uploaded (status=uploading or later).
        Returns a PNG showing the confirmed layout with real colors from photos.
        This is the zero-cost layout-confirmation step before any AI generation.
        """
        row = self.get(job_id)
        require(row['status'] in ('uploading', 'queued', 'working', 'done', 'failed',
                                   'cancelled', 'needs_review', 'superseded'),
                '任务尚不存在或照片未上传。')
        submission = json.loads(row['submission'])
        layout, photos, _ = validate_submission(submission)

        def load_photo(photo):
            path = self.root / 'jobs' / row['id'] / 'photos' / (identity(photo['id']) + '.jpg')
            require(path.is_file(), '照片尚未上传，请先完成上传再查看平面预览。')
            return path.read_bytes()

        from photo_color_sampler import extract_appearance
        from room_preview import guide, compose

        appearances = {}
        room_images = {}
        for room in layout['rooms']:
            appearance = extract_appearance(room, photos, load_photo)
            appearances[room['id']] = appearance
            image_data, mapping, _ = guide(room, appearance)
            room_images[room['id']] = (image_data, mapping)

        return compose(layout, appearances, room_images)
