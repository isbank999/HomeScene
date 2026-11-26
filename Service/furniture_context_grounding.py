"""Map full-frame model hypotheses to the original measured crop, explicitly.

This affine conversion never attributes outside-OBB pixels, repairs source
geometry or certifies semantic identity. Callers first validate the detector's
fixed profile against the full-frame input packet, then retain this provenance.
"""
import math
from contract import canonical,require,sha
from furniture_part_evidence import PROTOCOL
from furniture_photo_evidence import area,clip_frame
from furniture_reference_context import VERSION as CONTEXT_VERSION

VERSION='context-projected-part-hypotheses-v1'


def context_item(original,context,path):
    require(context['version']==CONTEXT_VERSION)
    require(all(context[k]==original[k] for k in ('sourceObjectID','photoID','photoDigest','uprightImageSize')))
    a,b=context['projectionPolygon'],original['projectionPolygon']
    # Python runtime summation changes can differ by a few ULPs. Source photo
    # and geometry hashes stay exact; this tolerance is far below one pixel.
    require(len(a)==len(b) and all(len(x)==len(y)==2 and
        all(type(u) in (int,float) and type(v) in (int,float) and math.isclose(u,v,rel_tol=0,abs_tol=1e-12)
            for u,v in zip(x,y)) for x,y in zip(a,b)))
    if 'geometryDigest' in original:require(context['sourceGeometryDigest']==original['geometryDigest'])
    if 'sourceGeometry' in original:require(context['sourceGeometryDigest']==sha(canonical(original['sourceGeometry'])))
    require(context['materialSamplingAllowed'] is False and context['pixelsOutsideTargetAttributed'] is False)
    require(isinstance(path,str) and bool(path))
    return {**{k:original[k] for k in ('sourceObjectID','photoID','photoDigest','sourceCategory')},
        'path':path,'cropDigest':context['contextDigest'],'cropImageSize':context['contextImageSize']}


def project(original,context,derived,row,*,detector_digest):
    require(derived==context_item(original,context,derived['path']))
    require(all(row[k]==derived[k] for k in ('sourceObjectID','photoID','photoDigest','cropDigest','cropImageSize','sourceCategory')))
    require(row['status'] in ('detected','not-evaluated-budget','unsupported-category'))
    require(isinstance(detector_digest,str) and len(detector_digest)==64)
    size=original['uprightImageSize'];rect=original['uprightCropRect'];crop=original['cropImageSize'];cw,ch=derived['cropImageSize']
    require(len(size)==len(crop)==2 and all(type(v) is int and 0<v<=6000 for v in size+crop+[cw,ch]))
    require(len(rect)==4 and 0<=rect[0]<rect[2]<=size[0] and 0<=rect[1]<rect[3]<=size[1])
    base={'version':VERSION,**{k:original[k] for k in ('sourceObjectID','photoID','photoDigest','cropDigest','cropImageSize','sourceCategory')},
        'status':row['status'],'groups':[],'outsideOrEmptyRegions':[],
        'sourceContextDigest':context['contextDigest'],'contextItemDigest':sha(canonical(derived)),
        'detectorOutputDigest':detector_digest,'sourceGeometryDigest':context['sourceGeometryDigest'],
        'partIdentityVerified':False,'pixelsOutsideTargetAttributed':False,'automaticApplicationAllowed':False,
        'geometryOverrides':[]}
    if row['status']!='detected':
        require(row['groups']==[]);return base
    require([g['name'] for g in row['groups']]==['category','parts','accessories'])
    for group in row['groups']:
        require(group['labels']==PROTOCOL['categories'][original['sourceCategory']][group['name']])
        mapped=[]
        for index,d in enumerate(group['detections']):
            b=d['box'];require(set(b)=={'xmin','ymin','xmax','ymax'})
            require(all(type(v) in (int,float) and math.isfinite(v) for v in b.values()))
            require(b['xmin']<b['xmax'] and b['ymin']<b['ymax'] and d['label'] in group['labels'])
            uv=[max(0,min(1,b['xmin']/cw)),max(0,min(1,b['ymin']/ch)),
                max(0,min(1,b['xmax']/cw)),max(0,min(1,b['ymax']/ch))]
            if uv[0]>=uv[2] or uv[1]>=uv[3]:
                base['outsideOrEmptyRegions'].append({'group':group['name'],'index':index,'label':d['label'],
                    'score':d['score'],'status':'outside-context-frame'});continue
            # Polygon overlap is diagnostic only; no box overlap proves visibility.
            normalized=[[(p[0]-uv[0])/(uv[2]-uv[0]),(p[1]-uv[1])/(uv[3]-uv[1])] for p in original['projectionPolygon']]
            projected_fraction=min(1,area(clip_frame(normalized)))
            unbounded=[(uv[0]*size[0]-rect[0])*crop[0]/(rect[2]-rect[0]),
                (uv[1]*size[1]-rect[1])*crop[1]/(rect[3]-rect[1]),
                (uv[2]*size[0]-rect[0])*crop[0]/(rect[2]-rect[0]),
                (uv[3]*size[1]-rect[1])*crop[1]/(rect[3]-rect[1])]
            bounds=[max(0,min(crop[i%2],math.floor(v) if i<2 else math.ceil(v))) for i,v in enumerate(unbounded)]
            provenance={'contextDetectionIndex':index,'contextBoxPixels':b,'contextBoxUV':uv,
                'targetProjectionFraction':projected_fraction,'projectedOverlapProvesVisibility':False,
                'requiresSameFrameMeasuredSupport':True}
            if bounds[0]>=bounds[2] or bounds[1]>=bounds[3]:
                base['outsideOrEmptyRegions'].append({'group':group['name'],'index':index,'label':d['label'],
                    'score':d['score'],'status':'outside-measured-crop-unknown-attribution',**provenance});continue
            clipped_area=max(0,min(crop[0],unbounded[2])-max(0,unbounded[0]))*max(0,min(crop[1],unbounded[3])-max(0,unbounded[1]))
            crop_fraction=clipped_area/((unbounded[2]-unbounded[0])*(unbounded[3]-unbounded[1]))
            mapped.append({**d,'box':dict(zip(('xmin','ymin','xmax','ymax'),bounds)),
                'contextProjection':{**provenance,'retainedInMeasuredCropFraction':crop_fraction}})
        base['groups'].append({'name':group['name'],'labels':group['labels'],'detections':mapped})
    return base
