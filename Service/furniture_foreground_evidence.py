"""Score local foreground masks against projection and measured depth.

Selection is a proposed analysis region, not semantic identity or permission to
replace furniture. Missing depth/competing masks abstain. No largest-mask rule.
"""
from collections import Counter,defaultdict
import math
from contract import require,sha
from photo_depth_evidence import inspect
from furniture_photo_evidence import depth_observation


def inside(point,poly):
    turns=[(b[0]-a[0])*(point[1]-a[1])-(b[1]-a[1])*(point[0]-a[0]) for a,b in zip(poly,poly[1:]+poly[:1])]
    return all(v>=-1e-8 for v in turns) or all(v<=1e-8 for v in turns)


def score(source,item,observation,read_mask):
    require(all(observation[k]==item[k] for k in ('sourceObjectID','photoID','photoDigest','cropDigest')))
    photo=next(p for p in source['photos'] if p['id']==item['photoID'])
    require(photo['digest']==item['photoDigest'])
    room=next(r for r in source['layout']['rooms'] if r['id']==photo['roomID'])
    obj=next(o for o in room['sourceObjects'] if o['id']==item['sourceObjectID'] and o['kind']=='furniture')
    base={'sourceObjectID':obj['id'],'photoID':photo['id'],'instanceIdentityVerified':False,
          'visibilityVerified':False,'assetSelectionAllowed':False,'selectedInstance':None}
    if observation['status']!='segmented':return {**base,'status':'segmentation-unavailable','candidates':[]}
    mask=observation['mask'];w,h=mask['width'],mask['height']
    require(type(w) is int and type(h) is int and 1<=w<=2048 and 1<=h<=2048)
    raw=read_mask(mask);require(len(raw)==w*h and sha(raw)==mask['digest'])
    counts=Counter(raw);counts.pop(0,None)
    rect=item['uprightCropRect'];size=item['uprightImageSize'];poly=item['projectionPolygon']
    require(len(rect)==4 and len(size)==2 and 0<=rect[0]<rect[2]<=size[0] and 0<=rect[1]<rect[3]<=size[1])
    from furniture_photo_evidence import project_box
    expected,_=project_box(photo,obj)
    require(poly==[list(p) for p in expected] or poly==expected,'Projection differs from measured object.')
    rotation=photo['pose']['displayRotation'];expected_size=[photo['width'],photo['height']]
    if rotation in (90,270):expected_size.reverse()
    require(size==expected_size)
    expected_rect=[max(0,math.floor(min(p[0] for p in poly)*size[0])),max(0,math.floor(min(p[1] for p in poly)*size[1])),
                   min(size[0],math.ceil(max(p[0] for p in poly)*size[0])),min(size[1],math.ceil(max(p[1] for p in poly)*size[1]))]
    require(rect==expected_rect,'Crop is not the automatic measured projection bounds.')
    receipt,depth=inspect(photo,source['layout'])
    tallies=defaultdict(Counter);step=max(1,max(w,h)//48)
    for y in range(step//2,h,step):
        for x in range(step//2,w,step):
            ident=raw[y*w+x]
            if not ident:continue
            count=tallies[ident];count['sampled']+=1
            uv=[(rect[0]+(x+.5)/w*(rect[2]-rect[0]))/size[0],(rect[1]+(y+.5)/h*(rect[3]-rect[1]))/size[1]]
            if not inside(uv,poly):continue
            count['insideProjection']+=1
            status=depth_observation(photo,obj,uv,depth) if depth is not None else 'unknown'
            count[status]+=1
    exported={v['id'] for v in observation['instances'] if v['status']=='exported'}
    candidates=[]
    for ident,pixels in sorted(counts.items()):
        c=tallies[ident];sampled=c['sampled'];overlap=c['insideProjection'];supported=c['within-target-volume']
        containment=overlap/sampled if sampled else 0;support=supported/overlap if overlap else 0
        eligible=overlap>=5 and containment>=.5 and support>=.6 and ident in exported
        candidates.append({'instanceID':ident,'pixelCount':pixels,'counts':dict(c),'projectionContainment':containment,
            'depthSupportFraction':support,'eligible':eligible,'score':.4*containment+.6*support if eligible else 0})
    candidates.sort(key=lambda c:(-c['score'],c['instanceID']))
    eligible=[c for c in candidates if c['eligible']]
    if not eligible:status='insufficient-measured-support'
    elif len(eligible)>1 and eligible[0]['score']-eligible[1]['score']<.15:status='ambiguous-instances'
    else:status='proposed-region';base['selectedInstance']=eligible[0]['instanceID']
    return {**base,'status':status,'depthStatus':receipt['status'],'candidates':candidates,
            'thresholdsCalibrated':False,'meaning':'region-proposal-not-identity-proof'}
