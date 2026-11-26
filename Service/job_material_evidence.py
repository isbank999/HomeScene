"""Ordinary uploaded-photo descriptors -> frozen observed material profiles.

Uses the App's actual alignment/depth transport protocol, not raw-video test
receipts. Native segmentation proposes regions; it cannot verify furniture
identity, complete silhouettes or remove accessories semantically.
"""
import io
import json
import math
from pathlib import Path
from PIL import Image
from contract import canonical,require,sha
from photo_materials import display_image
from photo_depth_evidence import inspect
from photo_surfaces import displayed
from furniture_photo_evidence import build_report,depth_observation
from furniture_photo_quality import enrich
from furniture_foreground_evidence import inside,score
from furniture_colour_regions import extract,png
from room_material_evidence import build as build_profile,verify
from furniture_reference_context import build as build_context,verify as verify_context,VERSION as CONTEXT_VERSION
from furniture_surface_support import measure as measure_surface

VERSION='uploaded-room-material-evidence-v1'


def save(path,data):
    path.parent.mkdir(parents=True,exist_ok=True);path.write_bytes(data)


def prepare(source,read_photo,folder,current=lambda:True):
    folder=Path(folder).resolve();folder.mkdir(parents=True,exist_ok=False)
    report=enrich(build_report(source),source,read_photo)
    save(folder/'photo-evidence.json',canonical(report))
    photos={p['id']:p for p in source['photos']}
    objects={o['id']:o for r in source['layout']['rooms'] for o in r['sourceObjects']}
    lists=[]
    for record in report['objects']:
        by_id={c['photoID']:c for c in record['candidates']}
        eligible=[by_id[p['photoID']] for p in record['referenceProposal']['selected']
                  if by_id[p['photoID']]['grade']=='partial-spatial-support'
                  and by_id[p['photoID']].get('inFrameFraction',0)>=.55]
        lists.append((record,eligible))
    items=[];chosen=set()
    # All furniture gets its first usable view before any gets a second/third.
    for level in range(3):
        for record,options in lists:
            if level>=len(options) or len(items)>=64:continue
            require(current(),'本地分析已停止。')
            c=options[level];photo=photos[c['photoID']];raw_photo=read_photo(photo)
            require(sha(raw_photo)==photo['digest']);image=display_image(photo,raw_photo)
            obj=objects[record['sourceObjectID']]
            context,data=build_context(photo,obj,image);context_file='context/'+context['contextDigest']+'.jpg'
            save(folder/context_file,data)
            poly=c['projectionPolygon'];w,h=image.size
            rect=[max(0,math.floor(min(p[0] for p in poly)*w)),max(0,math.floor(min(p[1] for p in poly)*h)),
                  min(w,math.ceil(max(p[0] for p in poly)*w)),min(h,math.ceil(max(p[1] for p in poly)*h))]
            if rect[2]-rect[0]<24 or rect[3]-rect[1]<24:continue
            crop=image.crop(rect);crop.thumbnail((768,768));out=io.BytesIO();crop.save(out,format='JPEG',quality=95);data=out.getvalue()
            path=folder/'crops'/f'{len(items):04d}.jpg';save(path,data)
            item={'sourceObjectID':record['sourceObjectID'],'roomID':record['roomID'],
                'sourceCategory':objects[record['sourceObjectID']]['category'],'photoID':photo['id'],
                'photoDigest':photo['digest'],'cropDigest':sha(data),'path':str(path),
                'uprightCropRect':rect,'uprightImageSize':[w,h],'cropImageSize':list(crop.size),
                'projectionPolygon':poly,'depthReceipt':c['depthEvidence'],
                'referenceContext':context,'contextFile':context_file,
                'geometryDigest':sha(canonical(objects[record['sourceObjectID']]))}
            items.append(item);chosen.add((record['sourceObjectID'],photo['id']))
    packet={'version':1,'reportDigest':sha(canonical(report)),'items':items,'inputDigest':source['inputDigest'],
        'layoutDigest':sha(canonical(source['layout'])),'photosDigest':sha(canonical(source['photos'])),
        'evidenceVersion':VERSION,'referenceContextVersion':CONTEXT_VERSION,
        'automaticCropsOnly':True,'manualAssetIDs':False,'maximumCrops':64,
        'omittedEligibleViews':sum(len(options) for _,options in lists)-len(chosen)}
    save(folder/'segmentation-input.json',canonical(packet));return packet


def supported_pixels(source,item):
    photo=next(p for p in source['photos'] if p['id']==item['photoID'])
    obj=next(o for r in source['layout']['rooms'] if r['id']==item['roomID'] for o in r['sourceObjects'] if o['id']==item['sourceObjectID'])
    receipt,depth=inspect(photo,source['layout']);require(receipt['status']=='validated-transport' and depth is not None)
    require(item['depthReceipt']['depthDigest']==receipt['depthDigest'])
    w,h,_=depth;rect=item['uprightCropRect'];size=item['uprightImageSize'];cw,ch=item['cropImageSize'];points=set()
    for y in range(1,h-1):
        for x in range(1,w-1):
            uv=displayed(((x+.5)/w,(y+.5)/h),photo['pose']['displayRotation'])
            if not inside(uv,item['projectionPolygon']) or depth_observation(photo,obj,uv,depth)!='within-target-volume':continue
            px=(uv[0]*size[0]-rect[0])*cw/(rect[2]-rect[0]);py=(uv[1]*size[1]-rect[1])*ch/(rect[3]-rect[1])
            if 0<=px<cw and 0<=py<ch:points.add((int(px),int(py)))
    return [list(p) for p in sorted(points)]


def consume(source,packet,segmentation,read_segmentation,read_photo,folder,current=lambda:True,*,detections=None):
    """Freeze all evidence; refuse stale or foreign masks instead of rebinding."""
    folder=Path(folder).resolve()
    context_version=packet.get('referenceContextVersion')
    require(context_version in (None,CONTEXT_VERSION))
    require(all(('referenceContext' in i and 'contextFile' in i) if context_version else
                ('referenceContext' not in i and 'contextFile' not in i) for i in packet['items']))
    require(packet['inputDigest']==source['inputDigest'] and packet['layoutDigest']==sha(canonical(source['layout']))
            and packet['photosDigest']==sha(canonical(source['photos'])))
    require(segmentation['packetDigest']==sha(canonical(packet)) and segmentation['reportDigest']==packet['reportDigest'])
    require(segmentation['provider']=='AppleVisionForeground' and segmentation['requestRevision']==1)
    expected={(i['sourceObjectID'],i['photoID']):i for i in packet['items']};require(len(expected)==len(packet['items']))
    photos={p['id']:p for p in source['photos']};observations={r['id']:[] for r in source['layout']['rooms']}
    from furniture_part_evidence import validate as validate_parts,joint_region,accessory_exclusions,measure_parts,summarize
    detector_rows=validate_parts(packet,detections) if detections is not None else None
    assets={};records=[];seen=set();part_measurements=[]
    def put(data,suffix):
        value=sha(data);name='assets/'+value+'.'+suffix;save(folder/name,data)
        assets[value]={'path':name,'bytes':len(data)};return value
    for observation in segmentation['observations']:
        require(current(),'本地分析已停止。')
        key=(observation['sourceObjectID'],observation['photoID']);require(key in expected and key not in seen);seen.add(key)
        item=expected[key];photo=photos[item['photoID']]
        obj=next(o for r in source['layout']['rooms'] for o in r['sourceObjects'] if o['id']==item['sourceObjectID'])
        if packet.get('referenceContextVersion')==CONTEXT_VERSION:
            raw=read_photo(photo);require(sha(raw)==photo['digest'])
            require(item['contextFile']=='context/'+item['referenceContext']['contextDigest']+'.jpg')
            context_path=(folder/item['contextFile']).resolve()
            require(context_path.is_relative_to(folder/'context') and not context_path.is_symlink())
            verify_context(item['referenceContext'],photo,obj,display_image(photo,raw),context_path.read_bytes())
        result=score(source,item,observation,read_segmentation)
        record={**result,'roomID':item['roomID'],'materialObservationCreated':False}
        masks={}
        eligible={v['instanceID'] for v in result['candidates'] if v['eligible']}
        for instance in observation.get('instances',[]):
            if instance['id'] not in eligible or instance['status']!='exported':continue
            data=read_segmentation(instance);require(sha(data)==instance['digest'])
            with Image.open(io.BytesIO(data)) as image:
                require(image.mode=='RGBA' and list(image.size)==item['cropImageSize']);masks[instance['id']]=image.getchannel('A').copy()
        exclusions=[];parts=[]
        if detector_rows is not None:
            joint,foreground=joint_region(item,result,masks,detector_rows[key]);record['jointCategoryEvidence']=joint
            if foreground is None:records.append(record);continue
            exclusions=accessory_exclusions(item,detector_rows[key],foreground)
        else:
            if result['status']!='proposed-region':records.append(record);continue
            foreground=masks[result['selectedInstance']]
        mask=png(foreground)
        crop_path=Path(item['path']).resolve();require(crop_path.is_relative_to(folder/'crops'))
        crop=crop_path.read_bytes();require(sha(crop)==item['cropDigest'])
        points=supported_pixels(source,item)
        colour,artifacts=extract(crop,mask,points,exclusions,source_digest=item['cropDigest'],mask_source_digest=item['cropDigest'])
        record['colourStatus']=colour['status'];record['supportedPixels']=len(points)
        if colour['status']!='colour-region-proposal':records.append(record);continue
        raw_photo=read_photo(photo);require(sha(raw_photo)==photo['digest'])
        if detector_rows is not None:
            receipt,depth=inspect(photo,source['layout']);surface=None
            if receipt['status']=='validated-transport' and depth is not None and min(depth[:2])>=5:
                dw,dh,values=depth
                surface=measure_surface(photo,obj,item,(dw,dh,[v/1000 if v else 0 for v in values]),
                    {'kind':'validated-app-depth','depthDigest':receipt['depthDigest'],'frameID':receipt['frameID']})
                put(canonical(surface),'json')
            with Image.open(io.BytesIO(crop)) as image,Image.open(io.BytesIO(artifacts['colour-mask.png'])) as sampling:
                parts=measure_parts(item,detector_rows[key],image.convert('RGB'),foreground,sampling.copy(),points,surface=surface)
        for name,data in artifacts.items():
            require(put(data,'png')==colour['artifactDigests'][name])
        evidence={'proposal':colour,'spatialCandidate':result,'depthTransport':item['depthReceipt'],
            'semanticCategoryVerified':False,'accessoryExclusionPerformed':detector_rows is not None,
            'transportReductionIndependentlyVerified':item['depthReceipt']['sourceReductionIndependentlyVerified'],
            'physicalCaptureIndependentlyVerified':False}
        if detector_rows is not None:evidence.update(categoryAndParts=detector_rows[key],jointCategoryEvidence=record['jointCategoryEvidence'],partMeasurements=parts)
        if packet.get('referenceContextVersion')==CONTEXT_VERSION:
            context=item['referenceContext'];require(put(context_path.read_bytes(),'jpg')==context['contextDigest'])
            evidence['referenceContext']=context
        room=next(r for r in source['layout']['rooms'] if r['id']==item['roomID'])
        geometry_digest=sha(canonical(room['sourceObjects']));ident=sha(canonical([item['sourceObjectID'],item['photoID']]))
        if parts:part_measurements.append({'observationID':ident,'sourceObjectID':item['sourceObjectID'],
            'imageDigest':item['cropDigest'],'sourcePhotoDigest':photo['digest'],'parts':parts})
        observations[room['id']].append({'id':ident,'roomID':room['id'],
            'coordinateSessionID':source['layout']['coordinateSessionID'],'geometryDigest':geometry_digest,
            'sourceObjectID':item['sourceObjectID'],'frameKey':str(photo['depthEvidence']['coordinateSessionID'])+':'+photo['depthEvidence']['frameID'],
            'photoID':photo['id'],'sourcePhotoDigest':put(raw_photo,'jpg'),'evidenceDigest':put(canonical(evidence),'json'),
            'cameraTransform':photo['pose']['transform'],'observedColour':colour['primaryColour'],
            'colourRegions':colour['regions'],'imageSize':item['cropImageSize'],'imageDigest':put(crop,'jpg'),
            'maskDigest':colour['artifactDigests']['colour-mask.png'],
            'regionMapDigest':colour['artifactDigests']['observed-colour-regions.png'],'supportedPixels':points,
            'method':'native-joint-category-proposal' if detector_rows is not None else 'native-single-spatial-proposal','semanticIdentityVerified':False,
            'quality':{'accessoryExclusionPerformed':detector_rows is not None,'categoryDetectorUsed':detector_rows is not None,'completeSilhouetteVerified':False}})
        record['materialObservationCreated']=True;records.append(record)
        if parts:record['partSurfaceStatuses']=[p['status'] for p in parts]
    require(seen==set(expected),'分割结果没有覆盖本次请求。')
    profiles=[]
    def reader(value):return (folder/assets[value]['path']).read_bytes()
    for room in source['layout']['rooms']:
        session=source['layout'].get('coordinateSessionID')
        if not 0<len(room['sourceObjects'])<=512:
            profiles.append({'roomID':room['id'],'status':'source-object-budget-unavailable','profileDigest':None});continue
        if not isinstance(session,str):
            profiles.append({'roomID':room['id'],'status':'coordinate-session-unavailable','profileDigest':None});continue
        profile,patches=build_profile(room['id'],session,room['sourceObjects'],observations[room['id']],reader)
        for value,data in patches.items():require(put(data,'png')==value)
        profile.update(sourcePlanConfirmed=source['layout'].get('acceptedAt') is not None,
            sourceGeometry=room['sourceObjects'],evidenceAdapterVersion=VERSION,
            accessoryExclusionPerformed=detector_rows is not None,semanticCategoryDetectorUsed=detector_rows is not None)
        value=sha(canonical(profile));verify(profile,room['sourceObjects'],value,reader)
        name='profiles/'+room['id']+'.json';save(folder/name,canonical(profile))
        part_report=summarize(profile,[m for m in part_measurements if m['observationID'] in {v['id'] for o in profile['objects'] for v in o['observations']}])
        part_name='profiles/'+room['id']+'-parts.json';save(folder/part_name,canonical(part_report))
        profiles.append({'roomID':room['id'],'path':name,'profileDigest':value,'geometryDigest':profile['geometryDigest'],
            'partsPath':part_name,'partsDigest':sha(canonical(part_report)),
            'furnitureWithObservations':sum(o['kind']=='furniture' and bool(o['observations']) for o in profile['objects']),
            'status':'observed-evidence-only'})
    save(folder/'asset-index.json',canonical(assets));save(folder/'profile-manifest.json',canonical({'rooms':profiles}))
    save(folder/'foreground-analysis.json',canonical({'observations':records,'semanticIdentityVerified':False}))
    return {'version':VERSION,'inputDigest':source['inputDigest'],'layoutDigest':packet['layoutDigest'],
        'photosDigest':packet['photosDigest'],'profiles':profiles,'cropCount':len(packet['items']),
        'materialObservationCount':sum(r['materialObservationCreated'] for r in records),
        'resourceCount':len(assets),'omittedEligibleViews':packet['omittedEligibleViews'],
        'referenceContextCount':sum('referenceContext' in i for i in packet['items']),
        'surfaceSupportedPartProposals':sum(status=='observed-region-proposal' for r in records for status in r.get('partSurfaceStatuses',[])),
        'surfaceRejectedOrUnknownParts':sum(status!='observed-region-proposal' for r in records for status in r.get('partSurfaceStatuses',[])),
        'semanticCategoryVerified':False,'categoryDetectorUsed':detector_rows is not None,
        'accessoryExclusionPerformed':detector_rows is not None,'assetSelectionAllowed':False,
        'geometryOverrides':[],'materialApplicationAllowed':False,'providerRequests':0,
        'limitations':['spatial-support-is-not-semantic-identity',
            'accessory-exclusion-is-a-model-hypothesis' if detector_rows is not None else 'accessories-not-semantically-excluded',
            'transport-digest-is-not-independent-physical-provenance','partial-masks-can-omit-furniture-parts',
            'context-outside-obb-not-attributed','surface-orientation-is-not-part-identity']}
