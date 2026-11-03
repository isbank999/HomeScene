"""Photo-derived room recipes; coordinates remain the accepted layout's authority.

This protocol is used for internal 2D rendering. It never grants 3D approval.
No caller-provided scripts, file names, asset URLs or world transforms are accepted.
"""
import copy
from contract import STYLE_DIGEST, canonical, digest, require, sha, validate_layout
from model_recipe import VERSION as RECIPE_VERSION, MAX_PARTS, MAX_TRIANGLES, exact, validate_recipe
from source_geometry import floor_y

VERSION='blender-room-plan-v1'
RENDERER_VERSION='fixed-layout-preview-v1'
from preview_camera import VERSION as OBLIQUE_RENDERER_VERSION


def renderer_version(plan):
    return OBLIQUE_RENDERER_VERSION if any('wallArt' in r for r in plan['rooms']) else RENDERER_VERSION


def obj(properties):
    return {'type':'object','properties':properties,'required':list(properties),'additionalProperties':False}


def array(items, minimum=0, maximum=256):
    return {'type':'array','items':items,'minItems':minimum,'maxItems':maximum}


def room_schema(room, photo_ids, *, photographic=False):
    """Supported strict JSON Schema subset; local validation is still mandatory."""
    number={'type':'number'}
    vector=array(number,3,3)
    identifier={'type':'string','pattern':'^[a-zA-Z][a-zA-Z0-9_]{0,39}$'}
    refs=array({'type':'string','enum':photo_ids},1,24)
    common={'id':identifier,'material':identifier,'position':vector,'rotation':vector}
    variants=[]
    for kind,fields in {
        'box':{'dimensions':vector,'bevel':number},
        'cylinder':{'radius':number,'depth':number},
        'ellipsoid':{'dimensions':vector},
        'cushion':{'dimensions':vector,'buttons':{'type':'boolean'},'seamMaterial':identifier,'cornerExponent':{'type':'integer','enum':list(range(2,9))}},
        'tube':{'points':array(vector,2,128),'radius':number},
    }.items():
        variants.append(obj({**common,'kind':{'type':'string','enum':[kind]},**fields}))
    ids=[o['id'] for o in room['sourceObjects'] if o['kind']=='furniture']
    furniture=obj({'roomID':{'type':'string','enum':[room['id']]},
        'sourceID':{'type':'string','enum':ids or ['no-furniture']},
        'sourceLongAxis':{'type':'string','enum':['x','z']},'frontSign':{'type':'integer','enum':[-1,1]},
        'referencePhotoIDs':refs,'parts':array({'anyOf':variants},1,256)})
    finish=obj({'material':identifier,'referencePhotoIDs':refs})
    fields={'roomID':{'type':'string','enum':[room['id']]},
        'materials':array(obj({'id':identifier,'color':{'type':'string','pattern':'^#[a-fA-F0-9]{6}$'},
            'roughness':number,'metallic':number,'texture':{'type':'string','enum':['none','wood','leather']}}),1,64),
        'wall':finish,'floor':finish,'objects':array(furniture,len(ids),len(ids))}
    if photographic:
        from floor_regions import regions
        from miniature_orientation import room_anchors
        wall_ids=[w['sourceWallID'] for w in room_anchors(room)['walls']]
        furniture['properties']['fitMode']={'type':'string','enum':['scan-bounds','photo-proportions']}
        furniture['required'].append('fitMode')
        fields['floorFinishes']=array(obj({'zoneID':{'type':'string','enum':[z['zoneID'] for z in regions(room)]},
            'material':identifier,'referencePhotoIDs':refs}),0,64)
        fields['wallArt']=array(obj({'id':identifier,'photoID':{'type':'string','enum':photo_ids},
            'wallID':{'type':'string','enum':wall_ids},'quad':array(array(number,2,2),4,4),
            'frameColor':{'type':'string','pattern':'^#[a-fA-F0-9]{6}$'},'border':number,'depth':number}),0,16)
    return obj(fields)


def room_recipe(plan, source):
    return {'version':RECIPE_VERSION,'inputDigest':source['inputDigest'],'styleDigest':STYLE_DIGEST,
            'scope':'all-furniture','materials':plan['materials'],'objects':plan['objects']}


def validate_room(plan, source, room_id):
    keys={'roomID','materials','wall','floor','objects'}
    require(isinstance(plan,dict) and keys<=set(plan)<=keys|{'wallArt','floorFinishes'})
    require(plan['roomID']==room_id,'造型参数与房间不对应。')
    room=next((r for r in source['layout']['rooms'] if r['id']==room_id),None)
    require(room is not None)
    partial={**source,'layout':{**source['layout'],'rooms':[room]}}
    statistics=validate_recipe(room_recipe(plan,partial),partial)
    allowed={p['id'] for p in source['photos'] if p['roomID']==room_id}
    mids={m['id'] for m in plan['materials']}
    for key in ('wall','floor'):
        finish=plan[key];exact(finish,['material','referencePhotoIDs'])
        require(isinstance(finish['material'],str) and finish['material'] in mids)
        refs=finish['referencePhotoIDs']
        require(isinstance(refs,list) and 1<=len(refs)<=24 and all(isinstance(p,str) for p in refs)
                and len(set(refs))==len(refs) and set(refs)<=allowed,'墙面或地板缺少对应照片来源。')
    require(floor_y(room) is not None,'当前扫描缺少可验证的地面高度；不能自行推测整屋基准。')
    if 'floorFinishes' in plan:
        from floor_regions import regions
        zones={z['zoneID'] for z in regions(room)};seen=set();finishes=plan['floorFinishes']
        require(isinstance(finishes,list) and len(finishes)<=64)
        for f in finishes:
            exact(f,['zoneID','material','referencePhotoIDs'])
            require(isinstance(f['zoneID'],str) and f['zoneID'] in zones and f['zoneID'] not in seen);seen.add(f['zoneID'])
            require(isinstance(f['material'],str) and f['material'] in mids)
            refs=f['referencePhotoIDs']
            require(isinstance(refs,list) and 1<=len(refs)<=24 and all(isinstance(p,str) for p in refs) and len(set(refs))==len(refs) and set(refs)<=allowed)
    if 'wallArt' in plan:
        from photo_surfaces import validate_spec
        surfaces=plan['wallArt'];require(isinstance(surfaces,list) and len(surfaces)<=16)
        seen=set()
        for spec in surfaces:
            validate_spec(spec,source,room_id)
            require(spec['id'] not in seen,'同一房间墙画ID重复。');seen.add(spec['id'])
    return statistics


def validate_scene(plan, source):
    exact(plan,['version','inputDigest','styleDigest','rooms'])
    require(digest(source['inputDigest']) and plan['inputDigest']==source['inputDigest']
            and plan['version']==VERSION and plan['styleDigest']==STYLE_DIGEST)
    validate_layout(source['layout'])
    require(isinstance(plan['rooms'],list) and len(plan['rooms'])==len(source['layout']['rooms']))
    allowed={r['id'] for r in source['layout']['rooms']};seen=set();statistics=[]
    for room in plan['rooms']:
        require(isinstance(room,dict) and isinstance(room.get('roomID'),str) and room['roomID'] in allowed and room['roomID'] not in seen)
        seen.add(room['roomID']);statistics.append(validate_room(room,source,room['roomID']))
    require(sum(s['parts'] for s in statistics)<=MAX_PARTS and sum(s['triangleEstimate'] for s in statistics)<=MAX_TRIANGLES,
            '全屋模型复杂度超过本次预览上限。')
    from scene_photo_assets import MAX_SURFACES,specifications
    require(len(specifications(plan))<=MAX_SURFACES)
    require(sum(m['texture']!='none' for r in plan['rooms'] for m in r['materials'])+len(specifications(plan))<=64,
            '全屋纹理数量超过本次交付上限。')
    require(len(canonical(plan))<=2_000_000)
    return {'rooms':len(seen),'objects':sum(s['objects'] for s in statistics),'parts':sum(s['parts'] for s in statistics)}


def assemble(plan, source):
    """Deduplicate finishes; namespace per-room material names without changing IDs."""
    validate_scene(plan,source)
    materials=[];objects=[];finishes={};by_definition={}
    for room in plan['rooms']:
        names={}
        for m in room['materials']:
            key=canonical({k:v for k,v in m.items() if k!='id'})
            if key not in by_definition:
                name='m'+str(len(materials));by_definition[key]=name
                materials.append({**m,'id':name})
            names[m['id']]=by_definition[key]
        finishes[room['roomID']]={key:names[room[key]['material']] for key in ('wall','floor')}
        if 'floorFinishes' in room:finishes[room['roomID']]['floorFinishes']={f['zoneID']:names[f['material']] for f in room['floorFinishes']}
        for o in room['objects']:
            o=copy.deepcopy(o)
            for p in o['parts']:
                p['material']=names[p['material']]
                if 'seamMaterial' in p:p['seamMaterial']=names[p['seamMaterial']]
            objects.append(o)
    recipe={'version':RECIPE_VERSION,'inputDigest':source['inputDigest'],'styleDigest':STYLE_DIGEST,
            'scope':'all-furniture','materials':materials,'objects':objects}
    validate_recipe(recipe,source)
    return recipe,finishes


def finish_audit(plan,source):
    from floor_regions import regions
    result=[]
    for r in plan['rooms']:
        if 'floorFinishes' not in r:continue
        room=next(x for x in source['layout']['rooms'] if x['id']==r['roomID'])
        overrides={f['zoneID']:f for f in r['floorFinishes']}
        for zone in regions(room):
            finish=overrides.get(zone['zoneID'],r['floor'])
            result.append({'roomID':room['id'],**zone,'material':finish['material'],'referencePhotoIDs':finish['referencePhotoIDs']})
    return result


def packet(plan, source):
    validate_scene(plan,source)
    return {'version':1,'purpose':'internal-2d-preview','rendererVersion':renderer_version(plan),
            'source':source,'plan':plan,'planDigest':sha(canonical(plan))}


def compiler_digest():
    """Freeze geometry/material code, not an inference model's mutable label."""
    from pathlib import Path
    root=Path(__file__).resolve().parents[1]
    names=['Scripts/Blender/compile-recipe.py','Scripts/Blender/scene_geometry.py',
           'Scripts/Blender/compile-home.py','Scripts/Blender/render-layout-preview.py',
           'Service/model_recipe.py','Service/source_geometry.py','Service/scene_recipe.py',
           'Service/photo_surfaces.py','Service/photo_materials.py','Service/scene_photo_assets.py','Scripts/Blender/photo_surface_geometry.py',
           'Service/preview_camera.py','Scripts/Blender/preview_presentation.py','Service/furniture_fit.py','Service/floor_regions.py']
    return sha(canonical({name:sha((root/name).read_bytes()) for name in names}))
