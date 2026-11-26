"""Source-bound category/part hypotheses and measured regional colour proposals.

Detection boxes never prove visibility or semantic identity. They must intersect
an independently measured object foreground; low support and competing objects
abstain. Nothing here edits geometry, infers PBR material or adopts an asset.
"""
import copy
import json
import math
import statistics
from pathlib import Path
from PIL import Image,ImageChops
from contract import canonical,require,sha
from room_material_evidence import independent
from furniture_surface_support import support as surface_support

PROTOCOL_PATH=Path(__file__).with_name('furniture_part_protocol.json')
PROTOCOL_BYTES=PROTOCOL_PATH.read_bytes();PROTOCOL=json.loads(PROTOCOL_BYTES)
VERSION='furniture-part-colour-proposals-v2'
SINGLE_PASS_PROFILE='single-pass-800-span-v1'
SINGLE_PASS_VERSION='furniture-parts-single-pass-experimental-v1'
SINGLE_PASS_PARAMETERS={'passesPerImage':1,'pixels':800,'captionGroupsCombined':True,
                        'decoder':'content-token-span-min-v1','ambiguityMargin':.05}
CACHED_GROUP_PROFILE='three-pass-800-span-v1'
CACHED_GROUP_VERSION='furniture-parts-cached-experimental-v1'
CACHED_GROUP_PARAMETERS={**SINGLE_PASS_PARAMETERS,'passesPerImage':3,'captionGroupsCombined':False}


def label(value):
    value=value.strip().lower().strip('.')
    for prefix in ('a ','an '):
        if value.startswith(prefix):return value[len(prefix):]
    return value


def validate(packet,observed,*,inference_profile=None):
    """Experimental output requires an explicit server-side profile opt-in.

    Registered labels and complete rows are still required. Neither decoder
    profile proves part identity, and this opt-in does not approve application.
    """
    require(inference_profile in (None,SINGLE_PASS_PROFILE,CACHED_GROUP_PROFILE))
    experimental=inference_profile is not None
    version=SINGLE_PASS_VERSION if inference_profile==SINGLE_PASS_PROFILE else CACHED_GROUP_VERSION
    require(observed['version']==(version if experimental else PROTOCOL['version'])
            and observed['protocolDigest']==sha(PROTOCOL_BYTES))
    if experimental:
        parameters=SINGLE_PASS_PARAMETERS if inference_profile==SINGLE_PASS_PROFILE else CACHED_GROUP_PARAMETERS
        require(observed.get('inferenceProfile')==parameters)
        require(observed.get('networkCalls')==0 and observed.get('semanticIdentityVerified') is False
                and observed.get('automaticApplicationAllowed') is False
                and observed.get('thresholdsCalibratedOnUnseenHomes') is False)
    require(observed['provider']=='LocalGroundingDINO' and observed['packetDigest']==sha(canonical(packet)))
    require(observed['modelID']==PROTOCOL['modelID'] and observed['modelRevision']==PROTOCOL['modelRevision'])
    expected={(v['sourceObjectID'],v['photoID']):v for v in packet['items']};require(len(expected)==len(packet['items']))
    budget=observed.get('maximumImages',64);require(type(budget) is int and 1<=budget<=64)
    indices={key:i for i,key in enumerate(expected)}
    rows={}
    for row in observed['observations']:
        key=(row['sourceObjectID'],row['photoID']);require(key in expected and key not in rows);item=expected[key]
        require(all(row[k]==item[k] for k in ('sourceObjectID','photoID','photoDigest','cropDigest','sourceCategory')))
        require(row['cropImageSize']==item['cropImageSize'])
        spec=PROTOCOL['categories'].get(item['sourceCategory'])
        if indices[key]>=budget:require(row['status']=='not-evaluated-budget' and row['groups']==[])
        elif not spec:require(row['status']=='unsupported-category' and row['groups']==[])
        else:
            require(row['status']=='detected' and [g['name'] for g in row['groups']]==['category','parts','accessories'])
            for group in row['groups']:
                require(group['labels']==spec[group['name']] and len(group['detections'])<=300)
                for detection in group['detections']:
                    value=detection['score'];box=detection['box']
                    require(type(value) in (int,float) and math.isfinite(value) and 0<=value<=1)
                    require(isinstance(detection['label'],str) and set(box)=={'xmin','ymin','xmax','ymax'})
                    if experimental:
                        require(detection['label'] in group['labels'])
                        require(detection.get('minimumContentScore')==value)
                        mean=detection.get('meanContentScore');margin=detection.get('phraseMargin')
                        require(type(mean) in (int,float) and math.isfinite(mean) and value-1e-12<=mean<=1)
                        require(margin is None or type(margin) in (int,float) and math.isfinite(margin) and .05<=margin<=1)
                        require(type(detection.get('queryIndex')) is int and 0<=detection['queryIndex']<2000)
                        token_indices=detection.get('contentTokenIndices')
                        require(isinstance(token_indices,list) and len(token_indices)>0
                                and all(type(i) is int and 0<=i<256 for i in token_indices)
                                and len(token_indices)==len(set(token_indices)))
                    w,h=item['cropImageSize']
                    require(all(type(box[k]) in (int,float) and math.isfinite(box[k]) and -2*max(w,h)<=box[k]<=2*max(w,h) for k in box))
                    require(box['xmin']<box['xmax'] and box['ymin']<box['ymax'])
        rows[key]=copy.deepcopy(row)
    require(set(rows)==set(expected),'类别/部件检测未覆盖本次输入。');return rows


def box(detection,size):
    b=detection['box'];w,h=size
    return [max(0,min(w,math.floor(b['xmin']))),max(0,min(h,math.floor(b['ymin']))),
            max(0,min(w,math.ceil(b['xmax']))),max(0,min(h,math.ceil(b['ymax'])))]


def overlap(a,b):
    intersection=max(0,min(a[2],b[2])-max(a[0],b[0]))*max(0,min(a[3],b[3])-max(a[1],b[1]))
    aa=max(0,a[2]-a[0])*max(0,a[3]-a[1]);bb=max(0,b[2]-b[0])*max(0,b[3]-b[1])
    return intersection/max(1,aa+bb-intersection),intersection/max(1,aa)


def joint_region(item,spatial,masks,row):
    """masks maps measured native instance IDs to source-sized L images."""
    size=tuple(item['cropImageSize']);eligible={c['instanceID']:c for c in spatial['candidates'] if c['eligible']}
    require(set(masks)==set(eligible))
    require(all(m.mode=='L' and m.size==size for m in masks.values()))
    base={'semanticIdentityVerified':False,'visibilityVerified':False,'categoryDetectorUsed':True,
          'selectedInstances':[],'targetGroups':[],'thresholdsCalibrated':False}
    if row['status']!='detected':return {**base,'status':'category-detector-unavailable'},None
    allowed={label(v) for v in PROTOCOL['categories'][item['sourceCategory']]['category']}
    detections=next(g['detections'] for g in row['groups'] if g['name']=='category');targets=[]
    for detection in sorted(detections,key=lambda d:-d['score']):
        if label(detection['label']) not in allowed or detection['score']<PROTOCOL['objectEligibilityThreshold']:continue
        bounds=box(detection,size)
        if any(overlap(bounds,t['box'])[0]>.6 for t in targets):continue
        ids=[ident for ident,mask in masks.items() if mask.getbbox() and overlap(mask.getbbox(),bounds)[1]>=.6]
        if not ids:continue
        united=Image.new('L',size)
        for ident in ids:united=ImageChops.lighter(united,masks[ident])
        agreement=overlap(united.getbbox(),bounds)[0]
        if agreement<.4:continue
        support=min(eligible[i]['depthSupportFraction'] for i in ids)
        targets.append({'box':bounds,'instanceIDs':ids,'boxIoU':agreement,'detectorScore':detection['score'],
            'score':.4*support+.3*agreement+.3*detection['score'],'mask':united})
    targets.sort(key=lambda t:-t['score']);base['targetGroups']=[{k:v for k,v in t.items() if k!='mask'} for t in targets]
    if not targets:return {**base,'status':'insufficient-joint-support'},None
    if len(targets)>1 and targets[0]['score']-targets[1]['score']<.15:
        return {**base,'status':'ambiguous-category-targets'},None
    return {**base,'status':'joint-region-proposal','selectedInstances':targets[0]['instanceIDs']},targets[0]['mask']


def accessory_exclusions(item,row,foreground):
    if row['status']!='detected':return []
    allowed={label(v) for v in PROTOCOL['categories'][item['sourceCategory']]['accessories']}
    size=item['cropImageSize'];bounds=foreground.getbbox();result=[]
    for detection in next(g['detections'] for g in row['groups'] if g['name']=='accessories'):
        if label(detection['label']) not in allowed or detection['score']<PROTOCOL['accessoryEligibilityThreshold']:continue
        rect=box(detection,size)
        if rect[0]>=rect[2] or rect[1]>=rect[3] or not bounds or overlap(rect,bounds)[1]<.5:continue
        result.append({'label':label(detection['label']),'score':detection['score'],
            'boxUV':[rect[0]/size[0],rect[1]/size[1],rect[2]/size[0],rect[3]/size[1]]})
    return result


def measure_parts(item,row,image,foreground,sampling_mask,points,*,surface=None):
    require(image.mode=='RGB' and list(image.size)==item['cropImageSize'])
    require(foreground.mode==sampling_mask.mode=='L' and foreground.size==sampling_mask.size==image.size)
    if row['status']!='detected':return []
    roles=PROTOCOL['partLabels'];results=[]
    effective_mask=ImageChops.darker(foreground,sampling_mask)
    expected={label(v) for v in PROTOCOL['categories'][item['sourceCategory']]['parts']}
    for index,detection in enumerate(next(g['detections'] for g in row['groups'] if g['name']=='parts')):
        name=label(detection['label'])
        if name not in expected or name not in roles or detection['score']<PROTOCOL['partEligibilityThreshold']:continue
        rect=box(detection,image.size);area=(rect[2]-rect[0])*(rect[3]-rect[1])
        if area<=0:continue
        covered=sum(foreground.crop(rect).histogram()[200:])/area
        inside=[p for p in points if rect[0]<=p[0]<rect[2] and rect[1]<=p[1]<rect[3] and effective_mask.getpixel(tuple(p))>=200]
        measured=surface_support(roles[name],rect,item,surface,effective_mask)
        allowed=set(map(tuple,measured.pop('colourPixelSubset')))
        inside=[p for p in inside if tuple(p) in allowed]
        status=measured['status'] if measured['status']!='orientation-supported-proposal' else (
            'observed-region-proposal' if len(inside)>=40 and covered>=.5 else 'insufficient-part-support')
        pixels=[image.getpixel(tuple(p)) for p in inside]
        colour='#'+''.join(f'{round(statistics.median(v[c] for v in pixels)):02X}' for c in range(3)) if status=='observed-region-proposal' else None
        results.append({'detectionIndex':index,'role':roles[name],'label':name,'boxPixels':rect,
            'detectionScore':detection['score'],'foregroundBoxFraction':covered,'measuredPixelCount':len(inside),
            'surfaceSupport':measured,
            'imagePixelDigest':sha(f'{image.width}x{image.height}:RGB:'.encode()+image.tobytes()),
            'samplingMaskPixelDigest':sha(f'{image.width}x{image.height}:L:'.encode()+sampling_mask.tobytes()),
            'effectivePartMaskPixelDigest':sha(f'{image.width}x{image.height}:L:'.encode()+effective_mask.tobytes()),
            'foregroundMaskPixelDigest':sha(f'{image.width}x{image.height}:L:'.encode()+foreground.tobytes()),
            'status':status,'observedColour':colour,'partIdentityVerified':False,'albedoVerified':False})
    return results


def summarize(profile,measurements):
    views={v['id']:v for obj in profile['objects'] for v in obj['observations']};objects=[]
    for obj in profile['objects']:
        if obj['kind']!='furniture':continue
        relevant=[m for m in measurements if m['sourceObjectID']==obj['sourceObjectID']];per_role={}
        for measurement in relevant:
            require(measurement['observationID'] in views);view=views[measurement['observationID']]
            require(view['sourceObjectID']==obj['sourceObjectID'] and view['imageDigest']==measurement['imageDigest'])
            require(view['sourcePhotoDigest']==measurement['sourcePhotoDigest'])
            for part in measurement['parts']:
                if part['status']=='observed-region-proposal':
                    support=part.get('surfaceSupport',{})
                    require(support.get('status')=='orientation-supported-proposal'
                            and isinstance(support.get('surfaceDigest'),str) and len(support['surfaceDigest'])==64)
                    per_role.setdefault(part['role'],[]).append((view,part))
        roles=[]
        for role,entries in sorted(per_role.items()):
            distinct=[];used=set();used_photos=set()
            for view,part in sorted(entries,key=lambda e:(e[0]['id'],e[1]['detectionIndex'])):
                if view['frameKey'] in used or view['sourcePhotoDigest'] in used_photos:continue
                if all(independent(view,old) for old,_ in distinct):
                    distinct.append((view,part));used.add(view['frameKey']);used_photos.add(view['sourcePhotoDigest'])
            colours=[[int(part['observedColour'][i:i+2],16) for i in (1,3,5)] for _,part in distinct]
            median=[round(statistics.median(c[i] for c in colours)) for i in range(3)]
            all_colours=[[int(part['observedColour'][i:i+2],16) for i in (1,3,5)] for _,part in entries]
            spread=max(math.dist(c,median) for c in all_colours)
            status='conflicting-observations' if spread>65 else 'single-view-only' if len(distinct)<2 else 'multi-view-colour-proposal'
            roles.append({'role':role,'status':status,'independentViewCount':len(distinct),
                'observedColour':'#'+''.join(f'{v:02X}' for v in median),'maximumColourDeviation':spread,
                'evidencePhotoIDs':sorted({v['photoID'] for v,_ in entries}),'observationIDs':sorted({v['id'] for v,_ in entries}),
                'detections':[{'observationID':v['id'],**part} for v,part in entries],
                'partIdentityVerified':False,'colourThresholdCalibrated':False,'materialType':None})
        objects.append({'sourceObjectID':obj['sourceObjectID'],'category':obj['category'],'roles':roles})
    return {'version':VERSION,'profileDigest':sha(canonical(profile)),'geometryDigest':profile['geometryDigest'],
        'roomID':profile['roomID'],'protocolDigest':sha(PROTOCOL_BYTES),'objects':objects,
        'assetSelectionAllowed':False,'materialApplicationAllowed':False,'semanticIdentityVerified':False}


def slot_proposals(profile,parts,catalog_bytes,expected_profile_digest,expected_parts_digest):
    require(parts['version']==VERSION and parts['profileDigest']==expected_profile_digest==sha(canonical(profile)))
    require(sha(canonical(parts))==expected_parts_digest and parts['protocolDigest']==sha(PROTOCOL_BYTES))
    require(parts['materialApplicationAllowed'] is False and parts['assetSelectionAllowed'] is False)
    require(parts['geometryDigest']==profile['geometryDigest'] and parts['roomID']==profile['roomID'])
    sources={o['sourceObjectID']:o for o in profile['objects'] if o['kind']=='furniture'}
    require({o['sourceObjectID'] for o in parts['objects']}==set(sources))
    catalog=json.loads(catalog_bytes);results=[]
    for obj in parts['objects']:
        require(obj['category']==sources[obj['sourceObjectID']]['category']);candidates=[]
        for asset_id,asset in sorted(catalog.items()):
            if obj['category'] not in asset['categories'] or asset.get('approvalScope')!='general-library' or asset.get('sourceScope'):continue
            proposals=[];missing=[]
            for role in obj['roles']:
                name=role['role']
                if name not in asset.get('partBindings',{}):missing.append(name);continue
                if role['status']!='multi-view-colour-proposal':continue
                require(bool(asset.get('finishBindings',{}).get(name)) and name in asset['finishSlots'])
                proposals.append({'slot':name,'observedColour':role['observedColour'],'materialType':None,
                    'evidencePhotoIDs':role['evidencePhotoIDs'],'observationIDs':role['observationIDs'],
                    'partIdentityVerified':False,'applicationAllowed':False})
            candidates.append({'assetID':asset_id,'assetRevision':asset['revision'],'assetSHA256':asset['sha256'],
                'proposedSlots':proposals,'unrepresentedObservedPartHypotheses':missing,
                'automaticSelectionAllowed':False,'materialApplicationAllowed':False})
        results.append({'sourceObjectID':obj['sourceObjectID'],'candidates':candidates})
    return {'version':VERSION,'profileDigest':expected_profile_digest,'partsDigest':sha(canonical(parts)),
        'catalogDigest':sha(catalog_bytes),'objects':results,'geometryOverrides':[],
        'materialApplicationAllowed':False,'limitations':['detector-parts-are-hypotheses','measured-pixels-do-not-prove-part-semantics',
            'observed-srgb-is-not-calibrated-albedo','slot-proposal-is-not-an-approved-finish']}
