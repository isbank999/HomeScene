"""Local measured surface orientation: rejection evidence, not part recognition.

Callers validate same-frame depth transport before using samples. Coarse OBBs
and surface direction cannot establish semantic identity. No geometry mutation.
"""
import math
from contract import canonical,require,sha
from photo_surfaces import camera_values,displayed

VERSION='measured-furniture-surface-v1'
POLICY={'neighborOffset':2,'minimumNormalAgreement':.8,'minimumSamples':20,
        'minimumCompatibleFraction':.75,'horizontalUpDot':.85,'verticalUpDot':.5}
EXPECTED={'headboard':'vertical','backrest':'vertical','cabinet_front':'vertical','drawer_front':'vertical',
          'seat':'horizontal','tabletop':'horizontal','cabinet_top':'horizontal'}

def dot(a,b):return sum(x*y for x,y in zip(a,b))
def sub(a,b):return [x-y for x,y in zip(a,b)]
def cross(a,b):return [a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]]
def unit(a):
    length=math.sqrt(dot(a,a));return [v/length for v in a] if length>1e-8 else None


def measure(photo,obj,item,depth,provenance):
    """depth=(width,height,axial metres); zero/None means unavailable.

    This low-level adapter also serves retained raw-video diagnostics; it does
    not manufacture App transport receipts from those raw recordings.
    """
    t,k,rotation=camera_values(photo);w,h,values=depth
    require(type(w) is int and type(h) is int and 5<=w<=256 and 5<=h<=256 and len(values)==w*h)
    require(all(v is None or type(v) in (int,float) and (v==0 or math.isfinite(v) and .18<=v<=6) for v in values))
    require(max(abs(k[i]) for i in (1,2,3,5))<1e-6 and abs(k[8]-1)<1e-6)
    require(item['photoID']==photo['id'] and item['photoDigest']==photo['digest'] and item['sourceObjectID']==obj['id'])
    require(isinstance(provenance,dict) and provenance.get('kind') in ('validated-app-depth','retained-raw-video-depth'))
    require(isinstance(provenance.get('depthDigest'),str) and len(provenance['depthDigest'])==64)
    m=obj['transform'];dims=obj['dimensions'];axes=[m[i:i+3] for i in (0,4,8)];up=unit(axes[1])
    if 'geometryDigest' in item:require(item['geometryDigest']==sha(canonical(obj)))
    if 'sourceGeometry' in item:require(item['sourceGeometry']==obj)
    require(up is not None and len(dims)==3 and all(v>0 and math.isfinite(v) for v in dims))
    require(all(abs(dot(a,a)-1)<.001 for a in axes) and all(abs(dot(axes[i],axes[j]))<.001 for i,j in ((0,1),(0,2),(1,2))))
    rect=item['uprightCropRect'];size=item['uprightImageSize'];cw,ch=item['cropImageSize']
    expected_size=[photo['width'],photo['height']]
    if rotation in (90,270):expected_size.reverse()
    require(size==expected_size and len(rect)==4 and 0<=rect[0]<rect[2]<=size[0] and 0<=rect[1]<rect[3]<=size[1])
    require(type(cw) is int and type(ch) is int and 1<=cw<=2048 and 1<=ch<=2048)
    worlds={}
    def point(x,y):
        if not (0<=x<w and 0<=y<h):return None
        if (x,y) not in worlds:
            z=values[y*w+x]
            if not z:worlds[x,y]=None
            else:
                local=[(((x+.5)/w)*photo['width']-k[6])/k[0]*z,
                       -(((y+.5)/h)*photo['height']-k[7])/k[4]*z,-z]
                worlds[x,y]=[t[12+i]+sum(t[j*4+i]*local[j] for j in range(3)) for i in range(3)]
        return worlds[x,y]
    samples=[];offset=POLICY['neighborOffset'];counts={'insideTarget':0,'normalUnavailable':0,'horizontal':0,'vertical':0,'slanted':0}
    for y in range(offset,h-offset):
        for x in range(offset,w-offset):
            center=point(x,y)
            if center is None:continue
            local=[dot(sub(center,m[12:15]),a) for a in axes]
            if any(abs(local[i])>dims[i]/2+.015 for i in range(3)):continue
            uv=displayed(((x+.5)/w,(y+.5)/h),rotation)
            px=math.floor((uv[0]*size[0]-rect[0])*cw/(rect[2]-rect[0]));py=math.floor((uv[1]*size[1]-rect[1])*ch/(rect[3]-rect[1]))
            if not (0<=px<cw and 0<=py<ch):continue
            counts['insideTarget']+=1;z=values[y*w+x];neighbors=[(x-offset,y),(x,y-offset),(x+offset,y),(x,y+offset)]
            normal=None
            if all(point(a,b) is not None and abs(values[b*w+a]-z)<=max(.05,z*.025) for a,b in neighbors):
                vectors=[sub(point(a,b),center) for a,b in neighbors]
                normals=[unit(cross(vectors[i],vectors[(i+1)%4])) for i in range(4)]
                if all(n is not None for n in normals) and all(dot(normals[0],n)>=POLICY['minimumNormalAgreement'] for n in normals[1:]):
                    normal=unit([sum(n[i] for n in normals) for i in range(3)])
            orientation='unknown';up_dot=None
            if normal is not None:
                up_dot=abs(dot(normal,up));orientation='horizontal' if up_dot>=POLICY['horizontalUpDot'] else 'vertical' if up_dot<=POLICY['verticalUpDot'] else 'slanted'
                counts[orientation]+=1
            else:counts['normalUnavailable']+=1
            samples.append({'pixel':[px,py],'depthPixel':[x,y],'orientation':orientation,'absoluteUpDot':up_dot})
    return {'version':VERSION,'sourceObjectID':obj['id'],'photoID':photo['id'],'photoDigest':photo['digest'],
        'cropDigest':item['cropDigest'],'cropImageSize':item['cropImageSize'],'sourceGeometryDigest':sha(canonical(obj)),
        'provenance':provenance,'policy':POLICY.copy(),'counts':counts,'samples':samples,
        'partIdentityVerified':False,'physicalDepthIndependentlyVerified':False,'geometryOverrides':[]}


def support(role,rect,item,surface,mask):
    """Return eligible pixel subset only when local directions agree.

    Absence of a normal or a contradicted part cannot yield a colour proposal.
    Even a passing result means orientation support, never semantic proof.
    """
    expected=EXPECTED.get(role)
    result={'version':VERSION,'expectedOrientation':expected,'status':'surface-evidence-unavailable',
        'partIdentityVerified':False,'thresholdsCalibratedOnUnseenHomes':False,'colourPixelSubset':[]}
    if surface is None:return result
    require(surface['version']==VERSION and surface['policy']==POLICY)
    require(all(surface[k]==item[k] for k in ('sourceObjectID','photoID','photoDigest','cropDigest','cropImageSize')))
    if 'geometryDigest' in item:require(surface['sourceGeometryDigest']==item['geometryDigest'])
    if 'sourceGeometry' in item:require(surface['sourceGeometryDigest']==sha(canonical(item['sourceGeometry'])))
    require(mask.mode=='L' and list(mask.size)==item['cropImageSize'])
    result['surfaceDigest']=sha(canonical(surface))
    if expected is None:return {**result,'status':'unsupported-part-surface-policy'}
    samples=[p for p in surface['samples'] if rect[0]<=p['pixel'][0]<rect[2] and rect[1]<=p['pixel'][1]<rect[3]
             and mask.getpixel(tuple(p['pixel']))>=200 and p['orientation']!='unknown']
    # One sample per source depth pixel; raster expansion is not new evidence.
    require(len({tuple(p['depthPixel']) for p in samples})==len(samples))
    compatible=[p for p in samples if p['orientation']==expected]
    other='horizontal' if expected=='vertical' else 'vertical'
    contrary=[p for p in samples if p['orientation']==other]
    total=len(samples);fraction=len(compatible)/total if total else 0
    status='insufficient-surface-samples' if total<POLICY['minimumSamples'] else (
        'orientation-supported-proposal' if fraction>=POLICY['minimumCompatibleFraction'] else
        'orientation-contradiction' if len(contrary)/total>=POLICY['minimumCompatibleFraction'] else 'mixed-surface-region')
    return {**result,'status':status,'measuredNormalCount':total,'compatibleNormalCount':len(compatible),
        'compatibleFraction':fraction,'contraryNormalCount':len(contrary),
        'colourPixelSubset':sorted({tuple(p['pixel']) for p in compatible}) if status=='orientation-supported-proposal' else []}
