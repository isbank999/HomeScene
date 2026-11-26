"""Freeze same-room photo textures once for both preview and approved export."""
import base64
import struct
from contract import canonical,require,sha
from photo_materials import extract,normalize_illuminant,validate as validate_crop

VERSION='frozen-room-materials-v2'
MAX_ASSETS=32
MAX_BYTES=8_000_000


def specifications(plan):
    return [(r['roomID'],p) for r in plan['rooms'] for p in r.get('materialPatches',[])]


def crop_spec(spec):
    return {k:spec[k] for k in ('materialID','photoID','quad','quarterTurns','lighting')}


def check_spec(spec,room,photos):
    require(isinstance(spec,dict) and set(spec)=={'materialID','photoID','quad','quarterTurns','lighting','repeatMeters'})
    require(spec['materialID'] in {m['id'] for m in room['materials']})
    validate_crop(crop_spec(spec),room['roomID'],photos)
    repeat=spec['repeatMeters']
    require(isinstance(repeat,list) and len(repeat)==2 and all(type(x) in (int,float) and .05<=x<=10 for x in repeat))
    references=[]
    for key in ('wall','floor'):
        if room[key]['material']==spec['materialID']:references.append(set(room[key]['referencePhotoIDs']))
    for finish in room.get('floorFinishes',[]):
        if finish['material']==spec['materialID']:references.append(set(finish['referencePhotoIDs']))
    for finish in room.get('wallFinishes',[]):
        if finish['material']==spec['materialID']:references.append(set(finish['referencePhotoIDs']))
    for obj in room['objects']:
        if any(spec['materialID'] in (p['material'],p.get('seamMaterial')) for p in obj['parts']):references.append(set(obj['referencePhotoIDs']))
    for w in room.get('windowTreatments',[]):
        if spec['materialID'] in (w[k] for k in ('frameMaterial','glassMaterial','sillMaterial','curtainMaterial')):references.append(set(w['referencePhotoIDs']))
    require(references and any(spec['photoID'] in ids for ids in references),'材质照片必须包含在至少一处对应表面或家具的参考记录中。')


def filename(room_id,material_id):
    return 'material_'+room_id.replace('-','')+'_'+material_id+'.png'


def validate(plan,source,assets):
    specs=specifications(plan)
    require(isinstance(assets,list) and len(assets)==len(specs)<=MAX_ASSETS)
    expected={(rid,s['materialID']):s for rid,s in specs};require(len(expected)==len(specs))
    seen=set();total=0;files=[]
    for asset in assets:
        require(isinstance(asset,dict) and set(asset)=={'spec','receipt','png'})
        receipt=asset['receipt'];require(isinstance(receipt,dict))
        key=(receipt.get('roomID'),receipt.get('materialID'));require(key in expected and key not in seen);seen.add(key)
        spec=asset['spec'];require(spec==expected[key])
        room=next(r for r in plan['rooms'] if r['roomID']==key[0]);check_spec(spec,room,source['photos'])
        photo=next(p for p in source['photos'] if p['id']==spec['photoID'] and p['roomID']==key[0])
        require(receipt.get('version')==VERSION and receipt.get('photoID')==photo['id'] and
                receipt.get('sourceDigest')==photo['digest'] and receipt.get('specDigest')==sha(canonical(spec)))
        material=next(m for m in room['materials'] if m['id']==key[1])
        require(receipt.get('appearanceColor')==material['color'] and receipt.get('repeatMeters')==spec['repeatMeters'])
        require(isinstance(asset['png'],str) and len(asset['png'])<=4_000_000)
        try:data=base64.b64decode(asset['png'],validate=True)
        except (ValueError,TypeError):require(False,'照片材质资源无法读取。')
        require(0<len(data)<=3_000_000 and receipt.get('textureBytes')==len(data) and sha(data)==receipt.get('textureDigest'))
        require(data[:8]==b'\x89PNG\r\n\x1a\n' and data[12:16]==b'IHDR' and struct.unpack('>II',data[16:24])==(512,512))
        total+=len(data);require(total<=MAX_BYTES)
        files.append((filename(*key),data))
    return files


def prepare(plan,source,read_photo):
    specs=specifications(plan);require(len(specs)<=MAX_ASSETS and (not specs or callable(read_photo)))
    assets=[]
    for rid,spec in specs:
        room=next(r for r in plan['rooms'] if r['roomID']==rid);check_spec(spec,room,source['photos'])
        image,extraction=extract(crop_spec(spec),rid,source['photos'],read_photo,size=512)
        material=next(m for m in room['materials'] if m['id']==spec['materialID'])
        png,correction=normalize_illuminant(image,material['color'])
        if material['texture']=='leather':
            from photo_materials import fine_leather_grain
            previous=sha(png);png=fine_leather_grain(png,material['color'])
            correction.update(normalizedPatchDigest=previous,digest=sha(png),textureTreatment='photo-derived-fine-leather-grain')
        elif material['texture']=='wood':
            from photo_materials import fine_surface_grain
            previous=sha(png);png=fine_surface_grain(png,material['color'])
            correction.update(normalizedPatchDigest=previous,digest=sha(png),textureTreatment='photo-derived-fine-wood-grain')
        elif material['texture']=='tile':
            from photo_materials import tile_grout
            previous=sha(png);png=tile_grout(png)
            correction.update(normalizedPatchDigest=previous,digest=sha(png),textureTreatment='photo-derived-tile-with-portable-grout')
        receipt={'version':VERSION,'roomID':rid,'materialID':spec['materialID'],'photoID':spec['photoID'],
                 'sourceDigest':extraction['sourceDigest'],'specDigest':sha(canonical(spec)),
                 'textureDigest':sha(png),'textureBytes':len(png),'appearanceColor':material['color'],
                 'repeatMeters':spec['repeatMeters'],'extraction':extraction,'correction':correction}
        assets.append({'spec':spec,'receipt':receipt,'png':base64.b64encode(png).decode()})
    validate(plan,source,assets)
    return assets


def audit(assets):
    return [{'spec':a['spec'],'receipt':a['receipt']} for a in assets]


def image_count(plan,source):
    from scene_recipe import assemble,material_bindings
    recipe,_=assemble(plan,source)
    bindings=material_bindings(plan)
    patched={bindings[rid][spec['materialID']] for rid,spec in specifications(plan)}
    return sum(m['texture']!='none' and m['id'] not in patched for m in recipe['materials'])+len(patched)+len(source.get('photoAssets',[]))
