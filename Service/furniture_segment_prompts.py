"""Automatic segmentation hints from caller-validated same-frame geometry.

No model inference, hand points, semantic identity claim, or geometry mutation.
Training, candidate selection and final diagnostic samples remain disjoint.
"""
import math
import random
import statistics
from contract import require

VERSION='measured-segmentation-prompts-v1'


def split(depth_pixel):
    return (depth_pixel[0]*17+depth_pixel[1]*31)%5


def plane_support(points):
    if len(points)<12:return points,{'status':'insufficient-plane-points'}
    rng=random.Random(0);best=None
    for _ in range(64):
        a,b,c=(points[i]['world'] for i in rng.sample(range(len(points)),3))
        u=[b[i]-a[i] for i in range(3)];v=[c[i]-a[i] for i in range(3)]
        n=[u[1]*v[2]-u[2]*v[1],u[2]*v[0]-u[0]*v[2],u[0]*v[1]-u[1]*v[0]]
        length=math.sqrt(sum(x*x for x in n))
        if length<1e-5:continue
        n=[x/length for x in n];offset=sum(n[i]*a[i] for i in range(3))
        residuals=[abs(sum(n[i]*p['world'][i] for i in range(3))-offset) for p in points]
        ids=[i for i,r in enumerate(residuals) if r<=.025]
        score=(len(ids),-sum(residuals[i] for i in ids)/max(1,len(ids)))
        if best is None or score>best[0]:best=(score,ids,n,offset)
    if best is None or len(best[1])<max(12,len(points)*.25):return points,{'status':'no-dominant-plane'}
    return [points[i] for i in best[1]],{'status':'dominant-measured-plane','normal':best[2],
        'offset':best[3],'toleranceMetres':.025,'supportedPoints':len(best[1]),'inputPoints':len(points),
        'semanticSurfaceVerified':False}


def spread(points,size,limit):
    if not points:return []
    median=[statistics.median(p['cropPixel'][i]/size[i] for p in points) for i in (0,1)]
    distance=lambda a,b:sum(((a['cropPixel'][i]-b['cropPixel'][i])/size[i])**2 for i in (0,1))
    first=min(points,key=lambda p:(sum((p['cropPixel'][i]/size[i]-median[i])**2 for i in (0,1)),p['depthPixel']))
    chosen=[first]
    while len(chosen)<limit:
        candidates=[p for p in points if p not in chosen]
        if not candidates:break
        next_point=max(candidates,key=lambda p:(min(distance(p,q) for q in chosen),tuple(-v for v in p['depthPixel'])))
        if min(distance(next_point,q) for q in chosen)<.0064:break
        chosen.append(next_point)
    return chosen


def build(samples,size):
    require(isinstance(size,list) and len(size)==2 and all(type(v) is int and 1<=v<=2048 for v in size))
    require(isinstance(samples,list) and len(samples)<=50000)
    seen=set();usable=[]
    for point in samples:
        require(isinstance(point,dict) and point.get('relation') in ('inside-target','outside-target','unknown'))
        require(type(point.get('floorLike')) is bool)
        pixel=point.get('depthPixel');crop=point.get('cropPixel');world=point.get('world')
        require(isinstance(pixel,list) and len(pixel)==2 and all(type(v) is int and 0<=v<6000 for v in pixel))
        require(tuple(pixel) not in seen);seen.add(tuple(pixel))
        require(isinstance(crop,list) and len(crop)==2 and all(type(v) is int and 0<=v<size[i] for i,v in enumerate(crop)))
        require(isinstance(world,list) and len(world)==3 and all(type(v) in (int,float) and math.isfinite(v) for v in world))
        if point['relation']!='unknown':usable.append(point)
    groups={'prompt':[p for p in usable if split(p['depthPixel'])>=2],
        'selection':[p for p in usable if split(p['depthPixel'])==1],
        'heldout':[p for p in usable if split(p['depthPixel'])==0]}
    positives=[p for p in groups['prompt'] if p['relation']=='inside-target' and not p['floorLike']]
    negatives=[p for p in groups['prompt'] if p['relation']=='outside-target' or p['floorLike']]
    report={'version':VERSION,'status':'insufficient-measured-points','points':[],'labels':[],
        'sourceDepthPixels':[],'splitCounts':{k:len(v) for k,v in groups.items()},
        'splitRule':'(depthX*17+depthY*31)%5; 0 heldout, 1 selection, 2..4 prompt',
        'semanticIdentityVerified':False,'callerMustValidateDepthProvenance':True,
        'meaning':'spatial hints only; target OBBs may contain clutter or empty space'}
    if len(positives)<12 or len(negatives)<6:return report
    candidate,plane=plane_support(sorted(positives,key=lambda p:p['depthPixel']))
    positive=spread(candidate,size,5);negative=spread(negatives,size,6)
    if len(positive)<2 or not negative:return report
    chosen=positive+negative
    report.update(status='measured-prompt-proposal',points=[p['cropPixel'] for p in chosen],
        labels=[1]*len(positive)+[0]*len(negative),sourceDepthPixels=[p['depthPixel'] for p in chosen],
        plane=plane,positivePoints=len(positive),negativePoints=len(negative))
    return report


def measure(mask,size,samples,group):
    """Measure spatial support on selection/heldout depth, not semantic IoU."""
    require(group in ('selection','heldout'))
    require(isinstance(size,list) and len(size)==2 and all(type(v) is int and 1<=v<=2048 for v in size))
    require(isinstance(mask,bytes) and len(mask)==size[0]*size[1] and all(v in (0,255) for v in mask))
    require(isinstance(samples,list) and len(samples)<=50000)
    counts={k:0 for k in ('tp','fp','tn','fn','unknown','floorSampled','floorSelected')}
    for point in samples:
        if split(point['depthPixel'])!=(1 if group=='selection' else 0):continue
        x,y=point['cropPixel'];require(type(x) is int and type(y) is int and 0<=x<size[0] and 0<=y<size[1])
        hit=bool(mask[y*size[0]+x])
        if point['floorLike']:
            counts['floorSampled']+=1;counts['floorSelected']+=hit
        if point['relation']=='unknown':counts['unknown']+=1;continue
        positive=point['relation']=='inside-target' and not point['floorLike']
        counts['tp' if positive and hit else 'fn' if positive else 'fp' if hit else 'tn']+=1
    tp,fp,tn,fn=(counts[k] for k in ('tp','fp','tn','fn'))
    precision=tp/(tp+fp) if tp+fp else 0;recall=tp/(tp+fn) if tp+fn else 0
    rejection=tn/(tn+fp) if tn+fp else 0;f1=2*precision*recall/(precision+recall) if precision+recall else 0
    eligible=tp+fn>=8 and tn+fp>=12 and precision>=.6 and recall>=.3 and rejection>=.8
    return {'group':group,'counts':counts,'spatialPrecision':precision,'targetDepthRecall':recall,
        'backgroundRejection':rejection,'score':.8*f1+.2*rejection,'passesDiagnosticGate':eligible,
        'semanticIdentityVerified':False,'semanticMaskIoUMeasured':False,
        'thresholdsCalibratedOnUnseenRooms':False,'meaning':'same-sensor spatial consistency, not ground-truth segmentation accuracy'}
