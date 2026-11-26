"""Source-bound photographic surfaces shared by preview and approved export.

Only the coordinator extracts pixels from its verified uploaded photos. The
frozen assets are embedded in the internal packet; AI cannot supply paths,
image bytes or world positions. Blender needs no Pillow installation.
"""
import base64
import struct
from contract import canonical,digest,require,sha
from photo_surfaces import placement

VERSION='room-photo-appearance-v3'
MAX_SURFACES=32
MAX_ASSET_BYTES=12_000_000


def specifications(plan):
    return [(r['roomID'],s) for r in plan['rooms'] for s in r.get('wallArt',[])]


def same(a,b):
    import math
    if type(a) in (int,float) and type(b) in (int,float):return math.isclose(a,b,rel_tol=1e-10,abs_tol=1e-10)
    if isinstance(a,list) and isinstance(b,list):return len(a)==len(b) and all(same(x,y) for x,y in zip(a,b))
    return a==b


def filename(room_id,surface_id):
    # Both IDs have already been checked against the current plan/resolver.
    return 'photo_'+room_id.replace('-','')+'_'+surface_id+'.png'


def validate(plan,source,assets):
    specs=specifications(plan);require(isinstance(assets,list) and len(assets)==len(specs)<=MAX_SURFACES)
    expected={(rid,s['id']):(rid,s) for rid,s in specs};require(len(expected)==len(specs))
    seen=set();total=0;result=[]
    for asset in assets:
        require(isinstance(asset,dict) and set(asset)=={'spec','receipt','png'})
        receipt=asset['receipt'];require(isinstance(receipt,dict))
        key=(receipt.get('roomID'),receipt.get('id'));require(key in expected and key not in seen);seen.add(key)
        rid,spec=expected[key];require(asset['spec']==spec)
        resolved=placement(spec,source,rid)
        require(all(k in receipt and same(v,receipt[k]) for k,v in resolved.items()),'照片表面与当前户型或机位不一致。')
        require(receipt.get('contentTreatment')=='observed-photo-pixels' and digest(receipt.get('textureDigest')))
        require(isinstance(asset['png'],str) and len(asset['png'])<=4_000_000)
        try:data=base64.b64decode(asset['png'],validate=True)
        except (ValueError,TypeError):require(False,'照片表面资源无法读取。')
        require(0<len(data)<=3_000_000 and sha(data)==receipt['textureDigest'] and receipt.get('textureBytes')==len(data))
        require(data[:8]==b'\x89PNG\r\n\x1a\n' and data[12:16]==b'IHDR' and len(data)>=24 and struct.unpack('>II',data[16:24])==(512,512))
        total+=len(data);require(total<=MAX_ASSET_BYTES)
        result.append((filename(rid,spec['id']),data))
    return result


def prepare(plan,source,read_photo):
    from photo_surfaces import prepare as extract
    specs=specifications(plan);require(len(specs)<=MAX_SURFACES)
    require(not specs or callable(read_photo),'当前任务缺少已验证的照片，未开始渲染。')
    assets=[]
    for rid,spec in specs:
        png,receipt=extract(spec,source,rid,read_photo)
        assets.append({'spec':spec,'receipt':receipt,'png':base64.b64encode(png).decode()})
    validate(plan,source,assets)
    require(len(canonical(assets))<=MAX_ASSET_BYTES*2)
    return assets


def audit(assets):
    return [{'spec':a['spec'],'receipt':a['receipt']} for a in assets]
