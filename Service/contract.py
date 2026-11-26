"""Versioned, bounded input. Provider responses never supply structural coordinates."""
import base64
import hashlib
import json
import math
import re
import uuid

STYLE_IMAGE_DIGEST = 'c7bf9160315e96c065e1088abe10e0be4a79dffcd6dcf08a21b4900dd2b3e6c8'
STYLE_VERSION = 'HS-LOOK-001/2026-10-27/v1'
STYLE_DIGEST = hashlib.sha256((STYLE_VERSION+'|'+STYLE_IMAGE_DIGEST+'|soft-comic-clutter-v1').encode()).hexdigest()
LOCKED_LAYOUT_PROMPT = (
    'NON-NEGOTIABLE GEOMETRY: The confirmed layout is the sole authority for the room outlines, adjacency, '
    'walls and partitions, door and window openings (including bay windows), and major furniture placement and heading. '
    'Never add, remove, move, mirror or reinterpret a wall, doorway, window, room or passage. '
    'Do not restore geometry removed during layout correction. Never move or rotate furniture for a prettier view. '
    'A cutaway may change only what the camera reveals, never the underlying footprint or openings. '
)
STYLE_PROMPT = (
    'NON-NEGOTIABLE APPEARANCE: Use this home\'s actual photos for room-specific wall and floor colors and finishes, '
    'furniture silhouettes, materials, and recognizable intentional details. Keep each visible material distinct, '
    'including wood grain, leather seams, fabric folds or tile joints when supported by the photos. '
    'HS-LOOK-001 sets the rendering language only: a refined miniature, restrained stylization, gentle directional daylight, '
    'and soft contact shadows. It supplies neither this home\'s layout nor its palette, furniture or decor. '
    'Keep observed curtains, bay windows and wall art. Remove only loose clutter and temporary cables. '
    'Use a conservative finish for unseen details. Avoid flat generic placeholders, plastic surfaces, toy proportions and heavy outlines.'
)


class Failure(Exception):
    def __init__(self, code, message, status=422, diagnostics=None):
        super().__init__(message)
        self.code, self.message, self.status = code, message, status
        self.diagnostics = diagnostics


def require(condition, message='资料或版本无法验证。'):
    if not condition:
        raise Failure('invalid_input', message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':'), ensure_ascii=False, allow_nan=False).encode()


def identity(value):
    try:
        return str(uuid.UUID(value)).upper()
    except (ValueError, TypeError, AttributeError):
        raise Failure('invalid_input', '资料身份无法验证。') from None


def digest(value):
    return isinstance(value, str) and re.fullmatch('[a-f0-9]{64}', value) is not None


def number(value, limit=1000):
    return type(value) in (float, int) and math.isfinite(value) and abs(value) <= limit


def unpack(encoded, expected, limit=12_000_000):
    try:
        raw = base64.b64decode(encoded, validate=True)
        require(len(raw) <= limit and sha(raw) == expected, '资料摘要不一致。')
        return json.loads(raw, parse_constant=lambda _: (_ for _ in ()).throw(ValueError()))
    except (ValueError, TypeError, KeyError):
        raise Failure('invalid_input', '资料编码无法验证。') from None


def orient(a, b, c):
    return (b['x']-a['x'])*(c['z']-a['z'])-(b['z']-a['z'])*(c['x']-a['x'])


def inside(point, vertices):
    x, z = point['x'], point['z']
    result = False
    for a, b in zip(vertices, vertices[1:]+vertices[:1]):
        if (a['z'] > z) != (b['z'] > z) and x < (b['x']-a['x'])*(z-a['z'])/(b['z']-a['z'])+a['x']:
            result = not result
    return result


def validate_layout(layout):
    require(layout.get('version') == 1 and layout.get('acceptedAt') is not None, '请先确认户型。')
    identity(layout['id']); identity(layout['draftID']); identity(layout['coordinateSessionID'])
    rooms = layout['rooms']; require(isinstance(rooms, list) and 1 <= len(rooms) <= 30)
    room_ids, object_count = set(), 0
    for room in rooms:
        rid = identity(room['id']); require(rid not in room_ids); room_ids.add(rid)
        require(isinstance(room['name'], str) and 0 < len(room['name']) <= 80)
        require(number(room['height'], 8) and room['height'] >= 1 and not room.get('unplacedOpenings'))
        p = room['plan']; vertices = p['vertices']; require(3 <= len(vertices) <= 128)
        require(len({identity(v['id']) for v in vertices}) == len(vertices))
        require(all(number(v['x'], 500) and number(v['z'], 500) for v in vertices))
        edges = list(zip(vertices, vertices[1:]+vertices[:1]))
        require(abs(sum(a['x']*b['z']-a['z']*b['x'] for a, b in edges)/2) > .3)
        for i, (a, b) in enumerate(edges):
            require(math.hypot(a['x']-b['x'], a['z']-b['z']) >= .08)
            for j, (c, d) in enumerate(edges):
                if j <= i or j == (i+1) % len(edges) or i == (j+1) % len(edges):
                    continue
                require(not (orient(a, b, c)*orient(a, b, d) < 0 and orient(c, d, a)*orient(c, d, b) < 0), '户型有交叉。')
        for opening in p.get('openings', []):
            edge = next(((a, b) for a, b in edges if a['id'] == opening['wallID']), None)
            require(edge is not None and all(number(opening[k], 100) for k in ['position', 'width', 'height', 'sill']))
            length = math.dist((edge[0]['x'], edge[0]['z']), (edge[1]['x'], edge[1]['z']))
            require(opening['width'] > .1 and opening['height'] > .1 and opening['sill'] >= 0)
            require(opening['position']*length-opening['width']/2 >= -.025 and opening['position']*length+opening['width']/2 <= length+.025)
        ids = set()
        for item in room['sourceObjects']:
            oid = identity(item['id']); require(oid not in ids); ids.add(oid)
            require(len(item['dimensions']) == 3 and all(number(v, 100) and v >= 0 for v in item['dimensions']))
            require(len(item['transform']) == 16 and all(number(v) for v in item['transform']))
            require(item['transform'][3] == 0 and item['transform'][7] == 0 and item['transform'][11] == 0 and abs(item['transform'][15]-1) < .001)
            if item['kind'] == 'furniture':
                require(item['dimensions'][0] > 0 and item['dimensions'][2] > 0)
                object_count += 1
        observed={o['id']:o for o in room['sourceObjects']}
        passages=room.get('internalPassages',[]);parents=room.get('internalOpeningWalls',[]) or []
        require(isinstance(passages,list) and len(passages)<=100 and isinstance(parents,list) and len(parents)<=100)
        require(all(isinstance(o,dict) for o in passages) and all(isinstance(p,dict) for p in parents))
        require(len({o.get('id') for o in passages})==len(passages))
        for opening in passages:
            require(opening.get('kind') in ('door','window','opening') and observed.get(opening.get('id'))==opening,
                    '内部开口与原扫描不对应。')
        require(len({p.get('openingID') for p in parents})==len(parents))
        passage_ids={o['id'] for o in passages}
        for link in parents:
            require(set(link)=={'openingID','wallID'} and identity(link['openingID']) in passage_ids
                    and observed.get(identity(link['wallID']),{}).get('kind')=='wall','内部开口缺少对应隔墙。')
    require(object_count <= 300, '本次家具数量超出单任务上限，请分区采集。')
    return object_count


def validate_submission(value):
    require(value.get('version') == 1)
    request = value['request']; identity(request['id'])
    inputs = value['inputs']
    require(set(inputs) == {'projectID', 'layoutDigest', 'photosDigest', 'styleDigest'})
    require(all(digest(inputs[k]) for k in ['layoutDigest', 'photosDigest', 'styleDigest']))
    require(inputs['styleDigest'] == STYLE_DIGEST, '风格版本已变化，请更新后重新准备。')
    require(sha(canonical(inputs)) == request['inputDigest'], '输入版本不一致。')
    layout = unpack(value['layoutData'], inputs['layoutDigest'])
    photos = unpack(value['photosData'], inputs['photosDigest'])
    count = validate_layout(layout)
    require(identity(inputs['projectID']) == identity(layout['draftID']))
    require(isinstance(photos, list) and 1 <= len(photos) <= 240, '请先补充房间照片。')
    room_ids = {identity(r['id']) for r in layout['rooms']}; seen = set(); total = 0
    for photo in photos:
        pid = identity(photo['id']); require(pid not in seen); seen.add(pid)
        require(identity(photo['roomID']) in room_ids and identity(photo['layoutID']) == identity(layout['id']))
        require(digest(photo['digest']) and type(photo['bytes']) is int and 0 < photo['bytes'] <= 6_000_000)
        require(all(type(photo[k]) is int and 32 <= photo[k] <= 6000 for k in ['width', 'height']))
        pose = photo.get('pose')
        if pose:
            require(identity(pose['coordinateSessionID']) == identity(layout['coordinateSessionID']))
            require(len(pose['transform']) == 16 and all(number(v) for v in pose['transform']))
            require(len(pose['intrinsics']) == 9 and all(number(v, 100_000) for v in pose['intrinsics']))
            require(pose['displayRotation'] in [0, 90, 180, 270])
        from photo_alignment import validate as validate_photo_alignment
        validate_photo_alignment(photo,layout)
        total += photo['bytes']
    require(total <= 300_000_000)
    require(all(any(identity(p['roomID']) == rid for p in photos) for rid in room_ids), '还有房间没有当前户型的参考。')
    return layout, photos, count


def appearance_schema(room,photo_ids=None,source_context=False):
    color = {'type': 'string', 'pattern': '^#[0-9a-fA-F]{6}$'}
    def obj(properties):
        return {'type': 'object', 'properties': properties, 'required': list(properties), 'additionalProperties': False}
    finish = obj({'color': color, 'material': {'type': 'string', 'enum': ['paint', 'wood', 'tile', 'stone', 'fabric', 'metal', 'other']}})
    ids = [o['id'] for o in room['sourceObjects'] if o['kind'] == 'furniture']
    furniture = obj({'id': {'type': 'string', 'enum': ids or ['none']}, 'color': color,
                     'material': {'type': 'string'}, 'style': {'type': 'string'}})
    if photo_ids is not None:
        furniture['properties']['representation']=obj({'kind':{'type':'string','enum':['floor_furniture','wall_facade','uncertain']+(['elevated_furniture'] if source_context else [])},
            'evidenceSufficient':{'type':'boolean'},'evidencePhotoIDs':{'type':'array','items':{'type':'string','enum':photo_ids}}})
        furniture['required'].append('representation')
    return obj({'wall': finish, 'floor': finish, 'objects': {'type': 'array', 'items': furniture}})


def validate_appearance(room, value):
    require(set(value) == {'wall', 'floor', 'objects'}, 'AI方案字段不完整。')
    for kind in ['wall', 'floor']:
        require(re.fullmatch('#[0-9a-fA-F]{6}', value[kind]['color']) is not None)
        require(value[kind]['material'] in ['paint', 'wood', 'tile', 'stone', 'fabric', 'metal', 'other'])
    objects = {o['id'] for o in room['sourceObjects'] if o['kind'] == 'furniture'}
    require(len(value['objects']) == len(objects) and {o['id'] for o in value['objects']} == objects, 'AI方案遗漏或新增了原布局对象。')
    for item in value['objects']:
        require(re.fullmatch('#[0-9a-fA-F]{6}', item['color']) is not None)
        require(isinstance(item['style'], str) and len(item['style']) <= 1600)
        require(isinstance(item['material'], str) and len(item['material']) <= 300)
    return value
