"""Source-bound appearance checks before the fixed-layout preview renderer."""
import io
import copy

from contract import Failure, require, sha

VERSION = 'appearance-preflight-v3'


def optional_furniture(room):
    # A scan-classified toilet has a safe standard ceramic silhouette. Its
    # unseen product styling must not block the rest of an observed room.
    return {o['id'] for o in room['sourceObjects'] if o['kind']=='furniture'
        and (o['category'] in ('toilet','table') or (o['category'] in ('storage','cabinet','nightstand','coffeeTable','stool','shelf')
        and o['dimensions'][0]*o['dimensions'][2]<.35 and o['dimensions'][1]<=1.2))}


def room_checklist(room, photos):
    targets = {'wall': '墙面', 'floor': '地面'}
    for item in room['sourceObjects']:
        if item['kind'] == 'furniture':
            targets[item['id']] = item['category']+' '+item['id'][:8]
    return {'roomID': room['id'], 'targets': targets,'sourceCategories':{o['id']:o['category'] for o in room['sourceObjects'] if o['kind']=='furniture'},'optionalTargets':sorted(optional_furniture(room)),
            'standardToiletIDs':[o['id'] for o in room['sourceObjects'] if o['kind']=='furniture' and o['category']=='toilet'],
            'photos': [{'id': p['id'], 'digest': p['digest']} for p in photos]}


def verify_photo(photo, data):
    from PIL import Image
    require(len(data) == photo['bytes'] and sha(data) == photo['digest'], '出图前发现照片与确认稿不一致。')
    try:
        with Image.open(io.BytesIO(data)) as image:
            require(image.format == 'JPEG' and image.size == (photo['width'], photo['height']),
                    '出图前发现参考照片格式或尺寸不一致。')
            image.verify()
    except OSError:
        raise Failure('invalid_input', '出图前发现参考照片无法读取。') from None


def schema(plan, checklist):
    from scene_recipe import array, obj
    ids = [photo['id'] for photo in checklist['photos']]
    targets = list(checklist['targets'])
    checks = array(obj({
        'target': {'type': 'string', 'enum': targets},
        'status': {'type': 'string', 'enum': ['supported', 'missing', 'different-wall-finishes']},
        'photoIDs': array({'type': 'string', 'enum': ids}, 0, len(ids))
    }), len(targets), len(targets))
    return obj({'checks': checks, 'plan': plan})


INSTRUCTIONS = (
    ' APPEARANCE PREFLIGHT: Before proposing any model, check every supplied target independently against the actual room photos. '
    'For a supported target cite only photos where its finish or recognizable furniture is actually visible. '
    'Measured floor cells are renderer subdivisions, not separate rooms or mandatory evidence targets. '
    'Use optional floorFinishes only where the observed floor can be associated with a supplied cell; never demand extra photos for every small cell. '
    'Use the zone guide and camera cues to associate photos; a pose or a reference image alone is not evidence of visibility. '
    'Mark missing with no photo IDs if the target is too dark, occluded, absent or ambiguous. '
    'Use wallFinishes to represent distinct observed finishes on supplied individual wallIDs; different walls need not share paint or tile. '
    'Only if a finish cannot be represented by the supplied walls, mark the wall target different-wall-finishes and cite the photos. '
    'Always return the complete plan, never null. Flag missing evidence honestly; the coordinator decides what can be approved. '
    'Optional targets are small side pieces and scan-classified toilets. '
    'For a missing optional target still return a plan: preserve its scanned ID/footprint/heading with a conservative category silhouette, '
    'using only the observed main wall or floor material and the union of wall/floor target photo IDs as contextual references. '
    'Do not invent upholstery, patterns or detailed styling for an unsupported side piece. The app will label it simplified, not photo-confirmed. '
    'For a missing standardToiletID keep the object record; the coordinator replaces its uncertain shape with a standard white ceramic template in its measured frame. Reserve one of the 64 material slots for this fallback. '
    'When all targets are supported, the plan must cite the exact same photo IDs for its corresponding wall, floor, '
    'and each supported furniture object. Required failures cannot be replaced by generic substitutes. '
)


def reconcile_checks(response,checklist):
    """Repair only an unambiguous copied ID using identical existing citations.

    This never infers a new photo association or repairs a missing major target.
    """
    response=copy.deepcopy(response);repairs=[]
    if not isinstance(response,dict) or not isinstance(response.get('plan'),dict):return response,repairs
    plan=response['plan'];checks=response.get('checks')
    if not isinstance(checks,list):return response,repairs
    refs={k:plan.get(k,{}).get('referencePhotoIDs',[]) for k in ('wall','floor')}
    refs.update({o['sourceID']:o.get('referencePhotoIDs',[]) for o in plan.get('objects',[])})
    targets=set(checklist['targets']);optional=set(checklist.get('optionalTargets',[]));groups={}
    for c in checks:
        if not isinstance(c,dict) or not isinstance(c.get('target'),str):return response,repairs
        groups.setdefault(c['target'],[]).append(c)
    allowed={p['id'] for p in checklist['photos']}
    for c in checks:
        if c.get('status')=='missing' and isinstance(c.get('photoIDs'),list) and c['photoIDs'] and all(isinstance(p,str) and p in allowed for p in c['photoIDs']):
            repairs.append({'kind':'uncertain-citations-not-treated-as-evidence','target':c['target'],'photoIDs':c['photoIDs']})
            c['photoIDs']=[]
    missing=targets-set(groups)
    for target,group in groups.items():
        if len(group)<=1 or target not in refs:continue
        own=[c for c in group if c.get('status')=='supported' and isinstance(c.get('photoIDs'),list) and set(c['photoIDs'])==set(refs[target])]
        if len(own)!=1:continue
        for c in group:
            if c is own[0] or c.get('status')!='supported' or not isinstance(c.get('photoIDs'),list):continue
            matches=[m for m in missing&optional if m in refs and set(c['photoIDs'])==set(refs[m]) and c['photoIDs']]
            if len(matches)!=1:continue
            destination=matches[0];c['target']=destination;missing.remove(destination)
            repairs.append({'kind':'check-id-reconciled','from':target,'to':destination,'basis':'unique-identical-existing-photo-citations'})
    return response,repairs


def accept(response, checklist, room_name, *, record_audit=None):
    response,repairs=reconcile_checks(response,checklist)
    require(isinstance(response, dict) and set(response) == {'checks', 'plan'}, '出图前缺少外观核对结果。')
    targets = checklist['targets']
    allowed = {p['id'] for p in checklist['photos']}
    seen = {}
    checks = response['checks']
    require(isinstance(checks, list) and len(checks) == len(targets), '出图前核对项不完整。')
    for check in checks:
        require(isinstance(check, dict) and set(check) == {'target', 'status', 'photoIDs'})
        target, status, ids = check['target'], check['status'], check['photoIDs']
        require(isinstance(target, str) and target in targets and target not in seen)
        require(status in ('supported', 'missing') or (target == 'wall' and status == 'different-wall-finishes'))
        require(isinstance(ids, list) and all(isinstance(p, str) for p in ids)
                and len(ids) == len(set(ids)) and set(ids) <= allowed)
        require(bool(ids) == (status != 'missing'))
        seen[target] = check
    optional=set(checklist.get('optionalTargets',[]));require(optional<=set(targets) and not optional&{'wall','floor'})
    simplified=[target for target in targets if seen[target]['status']=='missing' and target in optional]
    missing = [label for target, label in targets.items() if seen[target]['status'] == 'missing' and target not in optional]
    if missing or seen['wall']['status'] == 'different-wall-finishes':
        detail = '这一扫描区域包含不同墙面材质，当前渲染还不能分别呈现。' if seen['wall']['status'] == 'different-wall-finishes' else ''
        if missing:
            detail += '现有照片暂无法确认 '+ '、'.join(missing[:5]) + '。'
        raise Failure('appearance_preflight_required', '「'+room_name+'」出图前未通过外观核对。'+detail+'户型和照片已保留。')
    plan = response['plan']
    require(isinstance(plan, dict), '出图前未收到与外观证据对应的模型。')
    refs = {key: plan[key]['referencePhotoIDs'] for key in ('wall', 'floor')}
    refs.update({obj['sourceID']: obj['referencePhotoIDs'] for obj in plan['objects']})
    context=set(seen['floor']['photoIDs'])|set(seen['wall']['photoIDs'])
    for item in plan['objects']:
        if item['sourceID'] not in simplified:continue
        require(isinstance(item['referencePhotoIDs'],list) and set(item['referencePhotoIDs'])<=allowed)
        if set(item['referencePhotoIDs'])!=context:
            item['referencePhotoIDs']=sorted(context);refs[item['sourceID']]=sorted(context)
            repairs.append({'kind':'simplified-context-references','sourceID':item['sourceID']})
    require(refs.keys() == targets.keys() and
            all(set(ids) == (context if key in simplified else set(seen[key]['photoIDs'])) for key, ids in refs.items()),
            '渲染方案使用的照片与出图前核对结果不同。')
    # Use a deterministic, declared default for an unseen toilet; do not ask
    # the model to invent a photographed brand/style, and do not move its frame.
    toilets=set(checklist.get('standardToiletIDs',[]))&set(simplified)
    if toilets:
        require(len(plan['materials'])<64,'标准洁具材质没有预留空间。')
        used={m['id'] for m in plan['materials']};material=next('hsDefaultPorcelain'+str(i) for i in range(65) if 'hsDefaultPorcelain'+str(i) not in used)
        plan={**plan,'materials':plan['materials']+[{'id':material,'color':'#F0F0EC','roughness':.32,'metallic':0,'texture':'none'}],
              'objects':[dict(o) for o in plan['objects']]}
        for item in plan['objects']:
            if item['sourceID'] not in toilets:continue
            item['fitMode']='scan-bounds'
            item['parts']=[
                {'id':'defaultTank','kind':'box','material':material,'position':[0,.22,.52],'rotation':[0,0,0],'dimensions':[.42,.19,.44],'bevel':.025},
                {'id':'defaultBowl','kind':'ellipsoid','material':material,'position':[0,-.08,.35],'rotation':[0,0,0],'dimensions':[.4,.58,.30]},
                {'id':'defaultPedestal','kind':'ellipsoid','material':material,'position':[0,-.02,.18],'rotation':[0,0,0],'dimensions':[.28,.38,.36]},
                {'id':'defaultLid','kind':'ellipsoid','material':material,'position':[0,-.08,.49],'rotation':[0,0,0],'dimensions':[.41,.59,.055]}]
    for item in plan['objects']:
        if item['sourceID'] not in simplified:continue
        if item['sourceID'] in toilets:continue
        allowed_materials={plan['wall']['material'],plan['floor']['material']}
        declared={m['id'] for m in plan['materials']}
        for part in item['parts']:
            for key in ('material','seamMaterial'):
                if key not in part:continue
                require(part[key] in declared,'未确认的小件引用了未声明材质。')
                if part[key] not in allowed_materials:
                    part[key]=plan['floor']['material'];repairs.append({'kind':'simplified-base-material','sourceID':item['sourceID']})
    if simplified:plan={**plan,'simplifiedObjects':simplified}
    # Cloth is a portable microtexture, rather than an inflated untextured
    # ellipsoid. Its colour still comes from this room's proposed appearance.
    fabric={};definitions={m['id']:m for m in plan['materials']}
    for item in plan['objects']:
        if checklist.get('sourceCategories',{}).get(item['sourceID']) not in ('bed','sofa'):continue
        for part in item['parts']:
            if not any(k in part['id'].lower() for k in ('mattress','pillow','duvet','cushion')):continue
            original=definitions[part['material']]
            if original['texture']!='none':continue
            if original['id'] not in fabric and len(plan['materials'])<64:
                name=next('hsFabric'+str(i) for i in range(65) if 'hsFabric'+str(i) not in definitions)
                material={**original,'id':name,'texture':'fabric','metallic':0,'roughness':max(.8,original['roughness'])}
                plan['materials'].append(material);definitions[name]=material;fabric[original['id']]=name
            if original['id'] in fabric:part['material']=fabric[original['id']]
    used={plan['wall']['material'],plan['floor']['material']}
    used.update(f['material'] for key in ('wallFinishes','floorFinishes') for f in plan.get(key,[]))
    used.update(w[key] for w in plan.get('windowTreatments',[]) for key in ('frameMaterial','glassMaterial','sillMaterial','curtainMaterial'))
    used.update(p[key] for o in plan['objects'] for p in o['parts'] for key in ('material','seamMaterial') if key in p)
    plan['materials']=[m for m in plan['materials'] if m['id'] in used]
    if 'materialPatches' in plan:plan['materialPatches']=[p for p in plan['materialPatches'] if p['materialID'] in used]
    if record_audit is not None:record_audit({'checks':response['checks'],'repairs':repairs})
    return plan
