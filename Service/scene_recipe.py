"""Photo-derived room recipes; coordinates remain the accepted layout's authority.

This protocol is used for internal 2D rendering. It never grants 3D approval.
No caller-provided scripts, file names, asset URLs or world transforms are accepted.
"""
import copy
import math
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


def room_schema(room, photo_ids, *, photographic=False,window_treatments=False):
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
            'roughness':number,'metallic':number,'texture':{'type':'string','enum':['none','wood','leather','fabric','tile']}}),1,64),
        'wall':finish,'floor':finish,'objects':array(furniture,len(ids),len(ids))}
    if photographic:
        from floor_regions import regions
        from miniature_orientation import room_anchors
        wall_ids=[w['sourceWallID'] for w in room_anchors(room)['walls']]
        furniture['properties']['fitMode']={'type':'string','enum':['scan-bounds','photo-proportions']}
        furniture['required'].append('fitMode')
        fields['floorFinishes']=array(obj({'zoneID':{'type':'string','enum':[z['zoneID'] for z in regions(room)]},
            'material':identifier,'referencePhotoIDs':refs}),0,64)
        fields['wallFinishes']=array(obj({'wallID':{'type':'string','enum':wall_ids},
            'material':identifier,'referencePhotoIDs':refs}),0,256)
        fields['wallArt']=array(obj({'id':identifier,'photoID':{'type':'string','enum':photo_ids},
            'wallID':{'type':'string','enum':wall_ids},'quad':array(array(number,2,2),4,4),
            'frameColor':{'type':'string','pattern':'^#[a-fA-F0-9]{6}$'},'border':number,'depth':number}),0,16)
        fields['materialPatches']=array(obj({'materialID':identifier,'photoID':{'type':'string','enum':photo_ids},
            'quad':array(array(number,2,2),4,4),'quarterTurns':{'type':'integer','enum':[0,1,2,3]},
            'lighting':{'type':'string','enum':['flatten-broad-shading']},'repeatMeters':array(number,2,2)}),0,32)
    if window_treatments:
        from opening_appearance import schema as window_schema
        fields['windowTreatments']=window_schema(room,photo_ids)
    return obj(fields)


def room_recipe(plan, source):
    return {'version':RECIPE_VERSION,'inputDigest':source['inputDigest'],'styleDigest':STYLE_DIGEST,
            'scope':'all-furniture','materials':plan['materials'],'objects':plan['objects']}


def validate_room(plan, source, room_id):
    keys={'roomID','materials','wall','floor','objects'}
    require(isinstance(plan,dict) and keys<=set(plan)<=keys|{'wallArt','floorFinishes','wallFinishes','materialPatches','simplifiedObjects','windowTreatments'})
    require(plan['roomID']==room_id,'造型参数与房间不对应。')
    room=next((r for r in source['layout']['rooms'] if r['id']==room_id),None)
    require(room is not None)
    if 'simplifiedObjects' in plan:
        from appearance_preflight import optional_furniture
        values=plan['simplifiedObjects'];require(isinstance(values,list) and len(values)==len(set(values)) and set(values)<=optional_furniture(room),
            '不能把主要家具或异房对象降为未确认的小件。')
    partial={**source,'layout':{**source['layout'],'rooms':[room]}}
    statistics=validate_recipe(room_recipe(plan,partial),partial)
    allowed={p['id'] for p in source['photos'] if p['roomID']==room_id}
    if 'windowTreatments' in plan:
        from opening_appearance import validate as validate_windows
        validate_windows(room,{'materials':plan['materials'],'windowTreatments':plan['windowTreatments']},allowed)
    mids={m['id'] for m in plan['materials']}
    for key in ('wall','floor'):
        finish=plan[key];exact(finish,['material','referencePhotoIDs'])
        require(isinstance(finish['material'],str) and finish['material'] in mids)
        refs=finish['referencePhotoIDs']
        require(isinstance(refs,list) and 1<=len(refs)<=24 and all(isinstance(p,str) for p in refs)
                and len(set(refs))==len(refs) and set(refs)<=allowed,'墙面或地板缺少对应照片来源。')
    require(floor_y(room) is not None,'当前扫描缺少可验证的地面高度；不能自行推测整屋基准。')
    if 'wallFinishes' in plan:
        from source_geometry import wall_cells
        walls={c['wallID'] for c in wall_cells(room)};seen=set();finishes=plan['wallFinishes']
        require(isinstance(finishes,list) and len(finishes)<=256)
        for f in finishes:
            require(isinstance(f,dict) and set(f) in ({'wallID','material','referencePhotoIDs'}, {'wallID','side','material','referencePhotoIDs'}, {'wallID','side','coverage','material','referencePhotoIDs'}))
            if 'coverage' in f:
                coverage=f['coverage']
                require(isinstance(coverage,list) and len(coverage)==2 and
                        all(type(v) in (int,float) and math.isfinite(v) and 0<=v<=1 for v in coverage) and coverage[1]-coverage[0]>=1e-5,
                        '墙面饰面区间无效。')
            side=f.get('side','both');require(side in ('both','positive','negative'))
            require('side' not in f or side!='both')
            require(isinstance(f['wallID'],str) and f['wallID'] in walls)
            key=(f['wallID'],side)
            require(key not in seen and (f['wallID'],'both') not in seen and
                    (side!='both' or not any(w==f['wallID'] for w,s in seen)))
            seen.add(key)
            require(f['material'] in mids)
            refs=f['referencePhotoIDs']
            require(isinstance(refs,list) and 1<=len(refs)<=24 and len(set(refs))==len(refs) and all(isinstance(p,str) for p in refs) and set(refs)<=allowed)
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
    if 'materialPatches' in plan:
        from scene_material_assets import check_spec
        require(isinstance(plan['materialPatches'],list) and len(plan['materialPatches'])<=32)
        seen=set()
        for spec in plan['materialPatches']:
            check_spec(spec,plan,source['photos'])
            require(spec['materialID'] not in seen,'同一房间材质不能重复指定照片选区。');seen.add(spec['materialID'])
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
    from scene_material_assets import specifications as material_specs
    require(len(material_specs(plan))<=32)
    require(sum(m['texture']!='none' for r in plan['rooms'] for m in r['materials'])+len(specifications(plan))+len(material_specs(plan))<=64,
            '全屋纹理数量超过本次交付上限。')
    require(len(canonical(plan))<=2_000_000)
    return {'rooms':len(seen),'objects':sum(s['objects'] for s in statistics),'parts':sum(s['parts'] for s in statistics)}


def _material_tables(plan):
    materials=[];by_definition={};bindings={}
    for room in plan['rooms']:
        patches={p['materialID']:p for p in room.get('materialPatches',[])};names={}
        for m in room['materials']:
            definition={k:v for k,v in m.items() if k!='id'}
            # Matching colors do not make veneers from two rooms interchangeable.
            key=canonical({'material':definition,'room':room['roomID'],'patch':patches[m['id']]}) if m['id'] in patches else canonical(definition)
            if key not in by_definition:
                name='m'+str(len(materials));by_definition[key]=name;materials.append({**m,'id':name})
            names[m['id']]=by_definition[key]
        bindings[room['roomID']]=names
    return materials,bindings


def material_bindings(plan):return _material_tables(plan)[1]


def assemble(plan, source):
    """Deduplicate finishes; namespace per-room material names without changing IDs."""
    validate_scene(plan,source)
    materials,bindings=_material_tables(plan);objects=[];finishes={}
    for room in plan['rooms']:
        names=bindings[room['roomID']]
        finishes[room['roomID']]={key:names[room[key]['material']] for key in ('wall','floor')}
        if 'floorFinishes' in room:finishes[room['roomID']]['floorFinishes']={f['zoneID']:names[f['material']] for f in room['floorFinishes']}
        if 'wallFinishes' in room:finishes[room['roomID']]['wallFinishes']={f['wallID']:names[f['material']] for f in room['wallFinishes'] if 'side' not in f}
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


def wall_finish_audit(plan,source):
    from source_geometry import wall_cells
    result=[]
    for r in plan['rooms']:
        if 'wallFinishes' not in r:continue
        room=next(x for x in source['layout']['rooms'] if x['id']==r['roomID'])
        overrides={f['wallID']:f for f in r['wallFinishes'] if 'side' not in f}
        for wid in sorted({c['wallID'] for c in wall_cells(room)}):
            f=overrides.get(wid,r['wall'])
            result.append({'roomID':room['id'],'wallID':wid,'material':f['material'],'referencePhotoIDs':f['referencePhotoIDs']})
        result.extend({'roomID':room['id'],**f} for f in r['wallFinishes'] if 'side' in f)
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
           'Scripts/Blender/bounded_scene_assets.py','Scripts/Blender/bounded_asset.py',
           'Scripts/Blender/asset_finishes.py',
           'Service/bounded_appearance.py','Assets/MiniatureLibrary/bounded-catalog-v1.json',
           'Service/bounded_fit.py',
           'Scripts/Blender/compile-home.py','Scripts/Blender/render-layout-preview.py',
           'Service/model_recipe.py','Service/source_geometry.py','Service/scene_recipe.py','Service/appearance_preflight.py',
           'Service/photo_surfaces.py','Service/photo_materials.py','Service/scene_photo_assets.py','Scripts/Blender/photo_surface_geometry.py',
           'Service/scene_material_assets.py','Scripts/Blender/photo_material_geometry.py',
           'Scripts/Blender/repeating_surface.py',
           'Scripts/Blender/surface_finishes.py',
           'Scripts/Blender/scene_look.py',
           'Scripts/Blender/window_fixtures.py','Service/opening_appearance.py',
           'Scripts/Blender/furniture_finish.py',
           'Scripts/Blender/built_in_recesses.py',
           'Service/floor_photometry.py','Scripts/Blender/wall_finishes.py',
           'Service/preview_camera.py','Scripts/Blender/preview_presentation.py','Service/furniture_fit.py','Service/floor_regions.py']
    return sha(canonical({name:sha((root/name).read_bytes()) for name in names}))
