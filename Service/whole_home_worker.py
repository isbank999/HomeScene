"""Export the frozen, explicitly approved scene. No extra AI modelling pass."""
import base64
import json
from pathlib import Path
from contract import STYLE_DIGEST, canonical, identity, require, sha
from model_recipe import approved_source, MAX_TRIANGLES
from scene_recipe import validate_scene, assemble, compiler_digest, VERSION, RENDERER_VERSION,renderer_version,OBLIQUE_RENDERER_VERSION
from source_geometry import floor_y, wall_cells
from blender_worker import BlenderWorker


def approved_scene(engine, preview_job, approval_id):
    source=approved_source(engine,preview_job,approval_id)
    row=engine.get(preview_job);quote=json.loads(row['quote'])
    require(quote.get('generationMode')=='experimental-geometry-recipe','此二维方案没有冻结的整屋造型参数。')
    design=json.loads((engine.root/'jobs'/row['id']/'design.json').read_bytes())
    require(design.get('geometryRecipeVersion')==VERSION and design.get('rendererVersion') in (RENDERER_VERSION,OBLIQUE_RENDERER_VERSION) and
            design['layout']==source['layout'] and design['styleDigest']==STYLE_DIGEST)
    data=base64.b64decode(design['planData'],validate=True);require(0<len(data)<=2_000_000 and sha(data)==design['planDigest'])
    frozen=engine.root/'jobs'/row['id']/'geometry-plan.json'
    require(frozen.is_file() and not frozen.is_symlink() and frozen.stat().st_size==len(data) and sha(frozen.read_bytes())==sha(data),
            '已确认的造型参数已变化，不能生成另一套三维。')
    plan=json.loads(data);validate_scene(plan,source);require(design['rendererVersion']==renderer_version(plan))
    audit=design['renderAudit']
    require(audit['artifactKind']=='internal-2d-preview' and audit['productionThreeD'] is False and
            audit['inputDigest']==source['inputDigest'] and audit['planDigest']==sha(data) and
            audit['imageDigest']==json.loads(row['result'])['imageDigest'])
    require(audit.get('compilerDigest')==compiler_digest(),'二维方案的编译版本已变化，请保留方案并重新核对本地预览。')
    if design.get('boundedAssetsDigest') is not None:
        from bounded_delivery import restore_bundle
        path=engine.root/'jobs'/row['id']/'geometry-bounded-assets.json'
        require(path.is_file() and not path.is_symlink() and 0<path.stat().st_size<=85_000_000)
        data=path.read_bytes();require(sha(data)==design['boundedAssetsDigest'],'已确认的家具或配色资源已变化。')
        source=restore_bundle(source,json.loads(data),audit.get('boundedAppearance'))
        source['boundedPreviewAudit']=audit['boundedAppearance']
        require(type(audit.get('preparedImageCount')) is int and 0<=audit['preparedImageCount']<=10000)
        source['boundedPreparedImageCount']=audit['preparedImageCount']
    else:require(audit.get('boundedAppearance') is None,'预览缺少冻结家具资产。')
    from scene_photo_assets import validate,audit as surface_audit,specifications
    if design.get('photoAssetsDigest') is not None:
        assets_file=engine.root/'jobs'/row['id']/'geometry-photo-assets.json'
        require(assets_file.is_file() and not assets_file.is_symlink() and assets_file.stat().st_size<=24_000_000)
        data=assets_file.read_bytes();require(sha(data)==design['photoAssetsDigest'],'已确认的墙画资源已变化。')
        assets=json.loads(data);validate(plan,source,assets)
        require(audit.get('photoSurfaces',[])==surface_audit(assets),'二维墙画与冻结资源不一致。')
        if assets:source['photoAssets']=assets
    else:require(not specifications(plan),'已确认方案缺少墙画资源。')
    from scene_material_assets import validate as validate_materials,audit as material_audit,specifications as material_specs
    if design.get('materialAssetsDigest') is not None:
        path=engine.root/'jobs'/row['id']/'geometry-material-assets.json'
        require(path.is_file() and not path.is_symlink() and path.stat().st_size<=12_000_000)
        data=path.read_bytes();require(sha(data)==design['materialAssetsDigest'],'已确认的实拍材质已变化。')
        assets=json.loads(data);validate_materials(plan,source,assets)
        require(audit.get('photoMaterials',[])==material_audit(assets),'二维材质与冻结照片资源不一致。')
        if assets:source['materialAssets']=assets
    else:require(not material_specs(plan),'已确认方案缺少实拍材质资源。')
    if design.get('colorEvidenceDigest') is not None:
        path=engine.root/'jobs'/row['id']/'geometry-color-evidence.json'
        require(path.is_file() and not path.is_symlink() and path.stat().st_size<=6_000_000)
        data=path.read_bytes();require(sha(data)==design['colorEvidenceDigest'],'已确认的实拍颜色证据已变化。')
        evidence=json.loads(data);require(set(evidence)=={'floor','walls'})
        if evidence['walls']:source['wallColorEvidence']=evidence['walls']
        from floor_photometry import validate_wall_evidence
        validate_wall_evidence(source)
        require(audit.get('wallColorEvidence',[])==evidence['walls'],'二维墙面颜色与实拍证据不同。')
    source['displayRefinements']={'builtInRecesses':audit.get('builtInRecesses',[])}
    from opening_appearance import window_records
    require(audit.get('windowAppearance',[])==window_records(plan,source),'二维窗边外观记录与冻结方案不一致。')
    source.update(planDigest=sha(canonical(plan)),compilerDigest=audit['compilerDigest'])
    if audit.get('camera') is not None:
        if design['rendererVersion']==OBLIQUE_RENDERER_VERSION:
            from preview_camera import validate as validate_camera
            validate_camera(source,audit['camera'],audit.get('cutawayWalls',[]))
        source['previewPresentation']={'camera':audit['camera'],'cutawayWalls':audit.get('cutawayWalls',[])}
    require(quote.get('roomAppearanceVersion')!='room-photo-appearance-v3' or source.get('previewPresentation') is not None,
            '当前外观方案缺少已冻结的取景，不能另选视角交付。')
    return source,plan


class WholeHomeWorker(BlenderWorker):
    def __init__(self,*args,**kwargs):
        super().__init__(*args,**kwargs)
        self.script=Path(__file__).resolve().parents[1]/'Scripts/Blender/compile-home.py'
    def source_for(self,preview_job,approval_id):return approved_scene(self.engine,preview_job,approval_id)[0]
    def validate_input(self,plan,source):
        from bounded_delivery import validate_audit
        validate_audit(source,source.get('boundedPreviewAudit'))
        require(sha(canonical(plan))==source['planDigest'] and source['compilerDigest']==compiler_digest())
        return validate_scene(plan,source)
    def create(self,preview_job,approval_id,*,job_id=None):
        source,plan=approved_scene(self.engine,preview_job,approval_id)
        # No public recipe argument: always derive from the approved 2D bytes.
        state=super().create(preview_job,approval_id,plan,job_id=job_id)
        return state
    def check_source(self,state):
        source=super().check_source(state)
        packet=json.loads((self.folder(state['id'])/'input.json').read_bytes())
        require(packet['source']==source,'当前批准的模型来源已变化。')
        return source
    def validate_output(self,job_id):
        folder=self.folder(job_id)/'staging';state=self.state(job_id)
        path=folder/'manifest.json';require(path.is_file() and not path.is_symlink() and path.stat().st_size<=2_000_000)
        result=json.loads(path.read_bytes());packet=json.loads((self.folder(job_id)/'input.json').read_bytes())
        source=packet['source'];plan=packet['recipe'];self.validate_input(plan,source)
        from bounded_delivery import validate_audit,validate_fit_record
        validate_audit(source,result.get('boundedAppearance'))
        require(result.get('boundedAppearance')==source.get('boundedPreviewAudit'),'交付资产与已确认预览不同。')
        require(result['artifactKind']=='whole-home' and result['scope']=='all-rooms' and result['rendererVersion']==renderer_version(plan))
        for key in ('inputDigest','approvalID','previewDigest','planDigest','compilerDigest'):require(result[key]==source[key])
        require(result['recipeDigest']==state['recipeDigest']==source['planDigest'])
        if source.get('previewPresentation'):
            require(result.get('camera')==source['previewPresentation']['camera'] and
                    result.get('cutawayWalls')==source['previewPresentation']['cutawayWalls'],
                    '交付模型的预览取景与已确认版本不同。')
        require(result.get('wallColorEvidence',[])==source.get('wallColorEvidence',[]),'三维实拍墙色与已确认二维不同。')
        from opening_appearance import window_records
        require(result.get('windowAppearance',[])==window_records(plan,source),'三维窗帘、窗台与已确认二维不同。')
        if source.get('displayRefinements'):require(result.get('builtInRecesses',[])==source['displayRefinements']['builtInRecesses'],'三维柜体留空与已确认预览不同。')
        require(type(result['triangles']) is int and 0<result['triangles']<=MAX_TRIANGLES)
        require({'model.usdz','model.glb','source.blend','preview.png'}<=set(result['files']))
        total=0
        for name,record in result['files'].items():
            require(isinstance(name,str) and Path(name).name==name and '\\' not in name and not name.startswith('.') and
                    Path(name).suffix in ('.usdz','.glb','.blend','.png'))
            p=folder/name;require(p.is_file() and not p.is_symlink() and 0<p.stat().st_size==record['bytes']<=self.max_bytes)
            total+=record['bytes'];require(sha(p.read_bytes())==record['digest'])
        require(total<=self.max_bytes and result['files']['model.usdz']['bytes']<=200_000_000)
        recipe,_=assemble(plan,source)
        assets=source.get('photoAssets',[])
        from scene_material_assets import image_count,audit as material_audit,validate as validate_materials
        validate_materials(plan,source,source.get('materialAssets',[]))
        require(result['packedImages']==(source['boundedPreparedImageCount'] if source.get('boundedAppearance') is not None else image_count(plan,source)))
        require(result.get('photoMaterials',[])==material_audit(source.get('materialAssets',[])),'三维实拍材质与已确认二维不一致。')
        from scene_photo_assets import audit as surface_audit
        require(result.get('photoSurfaces',[])==surface_audit(assets),'三维墙画与已确认二维内容不一致。')
        nodes=result.get('photoNodes',[]);expected={(a['receipt']['roomID'],a['receipt']['id']):a['receipt'] for a in assets if a['receipt'].get('placementStatus','placed')=='placed'}
        require(len(nodes)==5*len(expected) and len({n['name'] for n in nodes})==len(nodes))
        for key,receipt in expected.items():
            group=[n for n in nodes if (n['roomID'],n['surfaceID'])==key]
            require(len(group)==5 and all(n['photoID']==receipt['photoID'] and n['wallID']==receipt['wallID'] for n in group))
        rooms=source['layout']['rooms']
        require(result['rooms']==[{'roomID':r['id'],'floorY':floor_y(r),'vertices':r['plan']['vertices'],'openings':r['plan']['openings']} for r in rooms])
        require(result['wallCells']==[c for r in rooms for c in wall_cells(r)],'整屋导出的墙段或门窗开口不完整。')
        nodes=result['structureNodes'];require(isinstance(nodes,list) and len({n['name'] for n in nodes})==len(nodes))
        require(all(n['roomID'] in {r['id'] for r in rooms} and n['role'] in ('floor','wall') for n in nodes))
        for room in rooms:
            require(len([n for n in nodes if n['roomID']==room['id'] and n['role']=='floor'])==1)
            require(len([n for n in nodes if n['roomID']==room['id'] and n['role']=='wall'])==len(wall_cells(room)))
        expected={(r['id'],o['id']):o for r in rooms for o in r['sourceObjects'] if o['kind']=='furniture'}
        require(len(result['objects'])==len(expected) and {(o['roomID'],o['sourceID']) for o in result['objects']}==set(expected))
        for obj in result['objects']:
            item=expected[(obj['roomID'],obj['sourceID'])]
            require(obj['sourceTransformYUp']==item['transform'] and obj['sourceDimensions']==item['dimensions'])
            from furniture_fit import validate_record
            room=next(r for r in rooms if r['id']==obj['roomID'])
            definition=next(o for r in plan['rooms'] if r['roomID']==obj['roomID'] for o in r['objects'] if o['sourceID']==obj['sourceID'])
            if not validate_fit_record(obj,result.get('boundedAppearance')):validate_record(obj,definition,item,room)
        from scene_recipe import finish_audit
        require(result.get('floorRegions',[])==finish_audit(plan,source),'三维地面配色与已确认二维版本不一致。')
        from scene_recipe import wall_finish_audit
        require(result.get('wallFinishes',[])==wall_finish_audit(plan,source),'三维墙面材质与已确认二维版本不同。')
        return result
    def public_status(self,job_id):
        state=self.status(job_id);self.check_source(state)
        return {k:state[k] for k in ('id','previewJob','approvalID','inputDigest','previewDigest','status','stage','result','error','progress') if k in state}
