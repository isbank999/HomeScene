"""Keep complete automatic photos separate from measured object crops.

Context can show parts outside a scan's coarse OBB. It never extends that OBB,
proves ownership of the extra pixels or licenses material sampling outside it.
"""
import io
from PIL import Image
from contract import canonical,require,sha
from furniture_photo_evidence import project_box

VERSION='furniture-reference-context-v1'


def build(photo,obj,upright):
    size=[photo['width'],photo['height']]
    if photo['pose']['displayRotation'] in (90,270):size.reverse()
    require(upright.mode=='RGB' and list(upright.size)==size)
    polygon,retained=project_box(photo,obj)
    require(len(polygon)>=3)
    frame=upright.copy();frame.thumbnail((1024,1024));out=io.BytesIO();frame.save(out,format='JPEG',quality=95)
    data=out.getvalue()
    with Image.open(io.BytesIO(data)) as encoded:decoded=encoded.convert('RGB')
    return {'version':VERSION,'sourceObjectID':obj['id'],'photoID':photo['id'],'photoDigest':photo['digest'],
        'coordinateSessionID':photo['pose'].get('coordinateSessionID'),
        'sourceGeometryDigest':sha(canonical(obj)),'uprightImageSize':size,'contextImageSize':list(frame.size),
        'projectionPolygon':[list(p) for p in polygon],'inFrameOBBFraction':retained,
        'contextDigest':sha(data),'contextPixelDigest':sha(f'{decoded.width}x{decoded.height}:RGB:'.encode()+decoded.tobytes()),
        'purpose':'complete-frame-context-only','pixelsOutsideTargetAttributed':False,
        'materialSamplingAllowed':False,'semanticIdentityVerified':False},data


def verify(record,photo,obj,upright,data):
    expected,encoded=build(photo,obj,upright)
    require(record==expected and data==encoded,'完整参考图与本次照片、机位或物件不一致。')
    return expected
