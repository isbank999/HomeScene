"""Validate retained automatic-frame depth transport; no visibility inference.

Digest checks bind submitted bytes, not independent physical truth. Legacy and
manual photos without automatic-frame provenance remain usable RGB references.
"""
import base64
import math
import struct
from contract import Failure, require, sha, identity, digest
from photo_alignment import validate as validate_alignment
from photo_surfaces import camera_values

VERSION = 'automatic-frame-depth-v2'


def inspect(photo, layout):
    receipt=photo.get('depthEvidence');pose=photo.get('pose') or {}
    if receipt is None:
        return {'status':'unverified-legacy-depth' if pose.get('depth') else 'unavailable',
                'visibilityVerified':False},None
    try:
        require(isinstance(receipt,dict) and set(receipt)=={'version','frameID','photoDigest','depthDigest',
            'timestamp','coordinateSessionID','imageWidth','imageHeight','orientation',
            'sourceDepthDigest','sourceWidth','sourceHeight','reduction'})
        require(receipt['version']==VERSION and receipt['orientation']=='raw-sensor')
        identity(receipt['frameID'])
        require(photo.get('poseAlignmentStatus')=='matched-source-objects')
        validate_alignment(photo,layout);camera_values(photo)
        require(receipt['photoDigest']==photo['digest'] and receipt['depthDigest']==photo.get('depthDigest'))
        require(receipt['coordinateSessionID']==pose['coordinateSessionID']==layout['coordinateSessionID'])
        require(type(receipt['timestamp']) in (float,int) and math.isfinite(receipt['timestamp'])
                and receipt['timestamp']>=0 and receipt['timestamp']==pose['timestamp'])
        require(all(type(receipt[k]) is int and receipt[k]==photo[p] for k,p in
                    (('imageWidth','width'),('imageHeight','height'))))
        depth=pose['depth'];require(isinstance(depth,dict) and set(depth)=={'width','height','millimeters'})
        w,h=depth['width'],depth['height']
        require(type(w) is int and type(h) is int and 1<=w<=96 and 1<=h<=96)
        sw,sh=receipt['sourceWidth'],receipt['sourceHeight']
        require(type(sw) is int and type(sh) is int and w<=sw<=256 and h<=sh<=256)
        require(digest(receipt['sourceDepthDigest']))
        if receipt['reduction']=='none':
            require((sw,sh)==(w,h) and receipt['sourceDepthDigest']==receipt['depthDigest'])
        else:
            require(receipt['reduction']=='conservative-cell-center-v1' and max(sw,sh)>96
                    and w==max(1,math.floor(sw*96/max(sw,sh)+.5))
                    and h==max(1,math.floor(sh*96/max(sw,sh)+.5)))
        require(abs(w/h-photo['width']/photo['height'])<=2/h)
        encoded=depth['millimeters'];require(isinstance(encoded,str) and len(encoded)<=24576)
        data=base64.b64decode(encoded,validate=True)
        require(len(data)==w*h*2 and sha(f'{w}x{h}:'.encode()+data)==receipt['depthDigest'])
        values=struct.unpack('<'+'H'*(w*h),data)
        require(all(v==0 or 180<=v<=6000 for v in values))
        valid=sum(v!=0 for v in values)
        return {'status':'validated-transport' if valid else 'no-valid-samples',
                'version':VERSION,'frameID':receipt['frameID'],'depthDigest':receipt['depthDigest'],
                'width':w,'height':h,'validSampleFraction':valid/(w*h),
                'sourceDepthDigest':receipt['sourceDepthDigest'],'reduction':receipt['reduction'],
                'sourceReductionIndependentlyVerified':receipt['reduction']=='none',
                'provenance':'retained-automatic-frame-record','visibilityVerified':False},(w,h,values)
    except (Failure,ValueError,KeyError,TypeError,IndexError,OverflowError):
        return {'status':'invalid-depth-evidence','visibilityVerified':False},None
