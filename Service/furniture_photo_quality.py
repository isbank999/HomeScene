"""Object-region image quality and complementary views, diagnostic only.

Textureless upholstery can have low sharpness even in focus. These measurements
do not prove blur, object identity, visibility or complete view coverage.
"""
import math
from PIL import ImageDraw
from photo_materials import display_image
from contract import Failure

VERSION='furniture-reference-ranking-v1'


def region_quality(gray, polygon):
    mask=gray.copy();mask.paste(0,(0,0,*gray.size))
    ImageDraw.Draw(mask).polygon([(u*gray.width,v*gray.height) for u,v in polygon],fill=255)
    pixels=gray.load();inside=mask.load();values=[];laplacians=[]
    # Erode the mask by a pixel: projection/crop edges cannot create sharpness.
    for y in range(1,gray.height-1):
        for x in range(1,gray.width-1):
            if not all(inside[x+dx,y+dy] for dx,dy in ((0,0),(-1,0),(1,0),(0,-1),(0,1))):continue
            value=pixels[x,y];values.append(value)
            laplacians.append(4*value-pixels[x-1,y]-pixels[x+1,y]-pixels[x,y-1]-pixels[x,y+1])
    if len(values)<25:return {'status':'insufficient-pixels','samplePixels':len(values),'score':0}
    dark=sum(v<=12 for v in values)/len(values);bright=sum(v>=244 for v in values)/len(values)
    mean=sum(laplacians)/len(laplacians)
    variance=sum((v-mean)**2 for v in laplacians)/len(laplacians)
    # Fixed log scale: keep low-texture regions usable, prefer more evidence.
    detail=min(1,math.log1p(variance)/math.log1p(1000))
    score=max(0,1-dark-bright)*(.35+.65*detail)
    return {'status':'measured','samplePixels':len(values),'darkFraction':dark,'brightFraction':bright,
            'laplacianVariance':variance,'score':score,'sharpnessIsTextureDependent':True}


def view_distance(photo, other, obj):
    a=photo['pose']['transform'][12:15];b=other['pose']['transform'][12:15];center=obj['transform'][12:15]
    va=[a[i]-center[i] for i in range(3)];vb=[b[i]-center[i] for i in range(3)]
    la=math.sqrt(sum(v*v for v in va));lb=math.sqrt(sum(v*v for v in vb))
    if min(la,lb)<.01:return 0,0
    angle=math.degrees(math.acos(max(-1,min(1,sum(x*y for x,y in zip(va,vb))/(la*lb)))))
    return math.dist(a,b),angle


def enrich(report, source, read_photo):
    photos={p['id']:p for p in source['photos']};objects={o['id']:o for r in source['layout']['rooms'] for o in r['sourceObjects']}
    cache={};errors={}
    for record in report['objects']:
        for c in record['candidates']:
            c['qualityWeightedScore']=0
            if c['grade']=='unusable' or not c['projectionPolygon']:continue
            photo=photos[c['photoID']];ident=photo['id']
            if ident not in cache and ident not in errors:
                try:
                    image=display_image(photo,read_photo(photo)).convert('L');image.thumbnail((256,256))
                    cache[ident]=image
                except (Failure,OSError,ValueError,KeyError):errors[ident]='invalid-or-unreadable-photo'
            if ident in errors:
                c['imageQuality']={'status':errors[ident],'score':0};continue
            q=region_quality(cache[ident],c['projectionPolygon']);c['imageQuality']=q
            c['qualityWeightedScore']=round(c['rankingScore']*q['score'],8)
        candidates=sorted(record['candidates'],key=lambda c:(-int(c['grade']=='partial-spatial-support'),-c['qualityWeightedScore'],c['photoID']))
        selected=[];excluded=[];obj=objects[record['sourceObjectID']]
        for c in candidates:
            if c['qualityWeightedScore']<=0:continue
            photo=photos[c['photoID']]
            duplicate=any(photo['digest']==photos[s['photoID']]['digest'] for s in selected)
            separation=[view_distance(photo,photos[s['photoID']],obj) for s in selected]
            diverse=all(distance>=.25 and angle>=15 for distance,angle in separation)
            if duplicate or not diverse:
                excluded.append({'photoID':photo['id'],'reason':'same-image' if duplicate else 'insufficient-object-view-separation'});continue
            if len(selected)>=3:continue
            selected.append({'photoID':photo['id'],'grade':c['grade'],'score':c['qualityWeightedScore'],
                             'minimumBaselineMeters':min((d for d,_ in separation),default=None),
                             'minimumObjectViewAngleDegrees':min((a for _,a in separation),default=None)})
        record['referenceProposal']={'version':VERSION,'selected':selected,'excludedRedundant':excluded,
            'completeCoverageVerified':False,'semanticConsistencyVerified':False,
            'use':'diagnostic-only','thresholdsCalibrated':False}
    report['referenceRanking']={'version':VERSION,'decodedPhotos':len(cache),'failedPhotos':len(errors),
        'maximumAnalysisDimension':256,'selectionChangesApplied':False,
        'limitations':['projection-region-may-contain-background','sharpness-depends-on-texture',
                      'view-diversity-is-not-semantic-agreement']}
    return report
