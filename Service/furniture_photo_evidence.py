"""Measured furniture/photo candidates. No AI, image edits or geometry mutation.

Automatic-frame depth transport is validated separately. Depth inside a target
volume provides partial spatial support, never identity proof. OBB blockers are
estimates, not solid furniture surfaces. Scores are not probabilities.
"""
import itertools
import math

from contract import Failure, canonical, require, sha
from photo_alignment import validate as validate_alignment
from photo_surfaces import camera_values, displayed, ray
from floor_photometry import blockers, hit_box
from photo_depth_evidence import inspect as inspect_depth

VERSION = 'furniture-photo-candidates-v2'
NEAR = .18


def hull(points):
    points = sorted(set(points))
    def cross(a, b, c):
        return (b[0]-a[0])*(c[1]-a[1])-(b[1]-a[1])*(c[0]-a[0])
    def half(seq):
        result = []
        for p in seq:
            while len(result) > 1 and cross(result[-2], result[-1], p) <= 0:
                result.pop()
            result.append(p)
        return result
    return half(points)[:-1] + half(points[::-1])[:-1] if len(points)>1 else points


def clip_frame(poly):
    for axis, edge, sign in ((0, 0, 1), (0, 1, -1), (1, 0, 1), (1, 1, -1)):
        result = []
        for a, b in zip(poly, poly[1:]+poly[:1]):
            da, db = sign*(a[axis]-edge), sign*(b[axis]-edge)
            if da >= 0:
                result.append(a)
            if (da >= 0) != (db >= 0):
                t = da/(da-db)
                result.append(tuple(a[i]+t*(b[i]-a[i]) for i in range(2)))
        poly = result
    return poly


def area(poly):
    return abs(sum(a[0]*b[1]-b[0]*a[1] for a,b in zip(poly,poly[1:]+poly[:1])))/2


def project_box(photo, obj):
    t, k, rotation = camera_values(photo)
    # Existing ray helper assumes zero skew. Refuse unsupported calibration.
    require(max(abs(k[i]) for i in (1,2,3,5)) < 1e-6 and abs(k[8]-1)<1e-6)
    m, dims = obj['transform'], obj['dimensions']
    require(len(m)==16 and len(dims)==3 and all(math.isfinite(v) and v>0 for v in dims))
    axes = [m[i:i+3] for i in (0,4,8)]
    require(all(abs(sum(v*v for v in a)-1)<.001 for a in axes)
            and all(abs(sum(a*b for a,b in zip(axes[i],axes[j])))<.001 for i,j in ((0,1),(0,2),(1,2))))
    signs = list(itertools.product((-1,1), repeat=3))
    corners = []
    for s in signs:
        world = [m[12+i]+sum(axes[j][i]*dims[j]*s[j]/2 for j in range(3)) for i in range(3)]
        delta = [world[i]-t[12+i] for i in range(3)]
        corners.append(tuple(sum(t[j*4+i]*delta[i] for i in range(3)) for j in range(3)))
    points = [p for p in corners if -p[2]>=NEAR]
    for i,a in enumerate(corners):
        for j,b in enumerate(corners[i+1:],i+1):
            if sum(x!=y for x,y in zip(signs[i],signs[j]))!=1:
                continue
            if (-a[2]>=NEAR) != (-b[2]>=NEAR):
                u=(-NEAR-a[2])/(b[2]-a[2])
                points.append(tuple(a[n]+u*(b[n]-a[n]) for n in range(3)))
    raw = hull([displayed(((k[0]*p[0]/-p[2]+k[6])/photo['width'],
                          (-k[4]*p[1]/-p[2]+k[7])/photo['height']), rotation) for p in points])
    clipped = clip_frame(raw)
    return clipped, area(clipped)/area(raw) if area(raw)>1e-12 else 0


def interval(origin, direction, obj):
    m=obj['transform'];lo,hi=0.0,float('inf')
    for axis in range(3):
        a=m[axis*4:axis*4+3];half=obj['dimensions'][axis]/2
        o=sum((origin[i]-m[12+i])*a[i] for i in range(3))
        d=sum(direction[i]*a[i] for i in range(3))
        if abs(d)<1e-10:
            if abs(o)>half:return None
        else:
            first,last=sorted(((-half-o)/d,(half-o)/d));lo=max(lo,first);hi=min(hi,last)
            if lo>hi:return None
    return (lo,hi) if hi>0 else None


def entry(origin, direction, obj):
    value=interval(origin,direction,obj)
    return value[0] if value is not None else None


def depth_observation(photo, obj, uv, depth):
    """Compare axial sensor Z with the entire target OBB interval, not its face.

    Inside-box depth supports only spatial association, never object identity.
    Unknown samples and discontinuities abstain rather than fill missing depth.
    """
    w,h,values=depth
    raw=displayed(uv,(360-photo['pose']['displayRotation'])%360)
    x,y=int(raw[0]*w),int(raw[1]*h)
    samples=[]
    for dx,dy in ((0,0),(-1,0),(1,0),(0,-1),(0,1)):
        xx,yy=x+dx,y+dy
        if not (0<=xx<w and 0<=yy<h):return 'unknown'
        value=values[yy*w+xx]
        if not value:return 'unknown'
        samples.append(value/1000)
    observed=samples[0];tolerance=max(.035,observed*.015)
    if max(samples)-min(samples)>2*tolerance:return 'depth-edge'
    origin,direction=ray(photo,uv);bounds=interval(origin,direction,obj)
    if bounds is None:return 'outside-target'
    matrix=photo['pose']['transform']
    axial=-sum(direction[i]*matrix[8+i] for i in range(3))
    if axial<=0:return 'unknown'
    near,far=[v*axial for v in bounds]
    # Do not inflate the interval to hide large registration residuals.
    if photo['poseAlignment']['rmsResidual']>.04:return 'alignment-uncertain'
    tolerance+=photo['poseAlignment']['rmsResidual']
    if observed<near-tolerance:return 'foreground'
    if observed>far+tolerance:return 'background'
    return 'within-target-volume'


def candidate(layout, room, photo, obj):
    result={'photoID':photo['id'],'photoDigest':photo.get('digest'),
            'grade':'unusable','reason':None,'projectionPolygon':[],
            'rankingScore':0.0,'visibilityVerified':False,'semanticIdentityVerified':False,
            'depthStatus':'not-validated-by-service','occlusionEstimate':None}
    if photo.get('poseAlignmentStatus')!='matched-source-objects':
        result['reason']='missing-measured-alignment';return result
    depth,depth_data=inspect_depth(photo,layout)
    result['depthStatus']=depth['status']
    result['depthEvidence']=depth
    try:
        validate_alignment(photo,layout)
        pose=photo['pose']
        require(pose.get('coordinateSessionID')==layout.get('coordinateSessionID')
                and layout.get('coordinateSessionID') is not None)
        poly, retained=project_box(photo,obj)
        if area(poly)<1e-8:
            result['reason']='outside-view-or-near-plane';return result
        result.update(grade='projection-candidate',reason='depth-and-identity-not-verified',
                      projectionPolygon=poly,inFrameFraction=retained,frameAreaFraction=area(poly))
        # Exclude the target itself. Other OBBs may contain empty space; report
        # only potential occlusion and never use it as positive visibility proof.
        other={**room,'sourceObjects':[o for o in room['sourceObjects'] if o['id']!=obj['id']]}
        occluders=blockers(other)
        if len(occluders)>256:
            result['reason']='occlusion-budget-exceeded';return result
        low=[min(p[i] for p in poly) for i in (0,1)];high=[max(p[i] for p in poly) for i in (0,1)]
        total=blocked=0;depth_counts={}
        for x,y in itertools.product(range(7),repeat=2):
            uv=[low[0]+(x+.5)/7*(high[0]-low[0]),low[1]+(y+.5)/7*(high[1]-low[1])]
            origin,direction=ray(photo,uv);distance=entry(origin,direction,obj)
            if distance is None or distance<NEAR:continue
            target=[origin[i]+distance*direction[i] for i in range(3)];total+=1
            blocked+=any(hit_box(origin,target,*box) for box in occluders)
            if depth_data is not None:
                status=depth_observation(photo,obj,uv,depth_data)
                depth_counts[status]=depth_counts.get(status,0)+1
        ratio=blocked/total if total else None
        result['occlusionEstimate']={'basis':'sampled-wall-and-object-boxes','samples':total,'potentiallyBlockedFraction':ratio}
        result['rankingScore']=round(area(poly)*retained*(1-ratio),8) if ratio is not None else 0
        if ratio==1:result['reason']='potentially-fully-occluded'
        if depth_data is not None:
            supported=depth_counts.get('within-target-volume',0)
            result['depthComparison']={'basis':'axial-depth-vs-target-obb-interval','counts':depth_counts,
                'sampleCount':total,'supportFraction':supported/total if total else 0,
                'identityProven':False,'thresholdsCalibratedOnRealRooms':False}
            if total>=5 and supported/total>=.6 and ratio is not None and ratio<.5:
                result.update(grade='partial-spatial-support',reason='depth-in-target-volume-identity-unverified')
        return result
    except (Failure,ValueError,KeyError,TypeError,IndexError,ZeroDivisionError):
        result.update(grade='unusable',reason='invalid-projection-evidence',projectionPolygon=[],rankingScore=0.0)
        return result


def build_report(source):
    layout=source['layout'];objects=[];skipped=0
    # Share the pair budget across objects. Previously the first furniture item
    # could consume all 240 photos, leaving later rooms entirely unevaluated.
    pairs=[]
    for room in layout['rooms']:
        photos=sorted((p for p in source['photos'] if p['roomID']==room['id']),key=lambda p:p['id'])
        for obj in sorted((o for o in room['sourceObjects'] if o['kind']=='furniture'),key=lambda o:o['id']):
            pairs.append((room,obj,photos))
    allocations=[0]*len(pairs);remaining=512
    while remaining:
        advanced=False
        for i,(_,_,photos) in enumerate(pairs):
            if allocations[i]<len(photos) and remaining:
                allocations[i]+=1;remaining-=1;advanced=True
        if not advanced:break
    for (room,obj,photos),count in zip(pairs,allocations):
        chosen=photos[:count];skipped+=len(photos)-count
        candidates=[candidate(layout,room,p,obj) for p in chosen]
        candidates.sort(key=lambda c:(-c['rankingScore'],c['photoID']))
        objects.append({'roomID':room['id'],'sourceObjectID':obj['id'],'candidates':candidates,
                        'unevaluatedPhotos':len(photos)-count})
    return {'version':VERSION,'layoutDigest':sha(canonical(layout)),
            'photosDigest':sha(canonical(source['photos'])),'objects':objects,
            'mode':'diagnostic-only','changesSelection':False,
            'unevaluatedPairs':skipped,'pairBudget':512,
            'limitations':['depth-inside-box-does-not-prove-identity','no-semantic-verification',
                          'box-occlusion-is-conservative','ranking-is-not-calibrated-confidence']}
