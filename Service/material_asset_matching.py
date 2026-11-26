"""Frozen material evidence -> explainable asset retrieval, never scene edits.

The primary visual score uses greyscale *full* foreground masks. Colour sampling
masks may deliberately exclude cushions/cloth and must not define object shape.
Observed colours and texture references remain unassigned evidence; neither CLIP
nor this module verifies semantic identity, hidden geometry or PBR materials.
"""
import copy
import io
import json
import math
from PIL import Image, ImageOps
from contract import canonical, digest, require, sha
from room_material_evidence import independent, load_image, verify
from furniture_asset_retrieval import aspect_penalty

VERSION = 'material-asset-retrieval-v1'
VISUAL_PROFILE = 'full-foreground-grey-and-context-colour-v1'
CLIP_REVISION = '3d74acf9a28c67741b2f4f2ea7635f0aaf6f0268'


def encode(image):
    out = io.BytesIO(); image.save(out, format='PNG'); return out.getvalue()


def visual(image, mask=None, *, grey=False):
    """Deterministic automatic framing; no manual crop or generated pixels."""
    image = image.convert('RGB')
    if mask is not None:
        require(mask.mode == 'L' and mask.size == image.size)
        mask = mask.point(lambda p: 255 if p >= 128 else 0)
        box = mask.getbbox(); require(box is not None, '家具前景为空。')
        image = Image.composite(image, Image.new('RGB', image.size, (128,128,128)), mask)
        image = image.crop(box)
    if grey: image = ImageOps.grayscale(image).convert('RGB')
    image = ImageOps.contain(image, (310,310), Image.Resampling.LANCZOS)
    canvas = Image.new('RGB', (384,384), (128,128,128))
    canvas.paste(image, ((384-image.width)//2, (384-image.height)//2))
    return encode(canvas)


def candidate_blockers(asset):
    reasons = []
    if asset.get('approvalScope') != 'general-library': reasons.append('not-general-library')
    if asset.get('sourceScope'): reasons.append('source-scoped-asset')
    if asset.get('mobileBudgetVerified') is not True: reasons.append('mobile-budget-unverified')
    if asset.get('deviceLoadVerified') is not True: reasons.append('device-load-unverified')
    if asset.get('automaticUseApproved') is not True: reasons.append('automatic-use-unapproved')
    return reasons


def build(profile, geometry, expected_profile_digest, reader, catalog_bytes, index,
          view_reader, model_reader):
    """Build reproducible model inputs from a caller-frozen material profile.

    reader(digest) resolves archived source evidence including full masks;
    view_reader(record) and model_reader(digest) resolve trusted server assets.
    All returned image bytes are content addressed. No asset ID is supplied by AI.
    """
    receipt = verify(profile, geometry, expected_profile_digest, reader)
    catalog = json.loads(catalog_bytes)
    require(isinstance(catalog,dict) and 0 < len(catalog) <= 512)
    require(index['catalogDigest'] == sha(catalog_bytes))
    require(index['profile'] == 'neutral-asset-retrieval-alpha-v2' and index.get('transparentBackground') is True)
    require(isinstance(index['views'],list) and 0 < len(index['views']) <= 8192)
    resources = {}; assets = []; queries = []; observations = []; seen = set()
    for asset_id, asset in catalog.items():
        require(isinstance(asset_id,str) and isinstance(asset,dict))
        require(digest(asset.get('sha256')) and isinstance(asset.get('revision'),str))
        require(isinstance(asset.get('categories'),list) and all(isinstance(c,str) for c in asset['categories']))
        data = model_reader(asset['sha256'])
        require(isinstance(data,bytes) and 0 < len(data) <= 2_000_000 and data[:4] == b'glTF' and sha(data) == asset['sha256'])
    for view in index['views']:
        asset = catalog[view['assetID']]
        require(view['assetSHA256'] == asset['sha256'] and view['assetRevision'] == asset['revision'])
        key = f"{view['assetID']}:{view['viewIndex']}"; require(key not in seen); seen.add(key)
        extents = view['extentsZUp']
        require(isinstance(extents,list) and len(extents)==3 and all(type(v) in (int,float) and math.isfinite(v) and v>0 for v in extents))
        data = view_reader(view); require(isinstance(data,bytes) and sha(data) == view['digest'])
        with Image.open(io.BytesIO(data)) as raw:
            require(raw.mode == 'RGBA' and raw.size == (384,384))
            image = raw.copy()
        mask = image.getchannel('A'); require(mask.getextrema()[0] == 0 and mask.getextrema()[1] >= 128)
        for treatment, grey in [('shape',True), ('colour',False)]:
            rendered = visual(image,mask,grey=grey); value = sha(rendered); resources[value] = rendered
            assets.append({'id':key+':'+treatment, 'assetViewID':key, 'assetID':view['assetID'],
                'assetRevision':asset['revision'], 'assetSHA256':asset['sha256'],
                'treatment':treatment, 'digest':value, 'sourceImageDigest':view['digest'],
                'extentsZUp':list(extents), 'yawDegrees':view['yawDegrees']})
    require({v['assetID'] for v in assets} == set(catalog), '家具标准视图不完整。')
    for obj in profile['objects']:
        if obj['kind'] != 'furniture': continue
        for view in sorted(obj['observations'], key=lambda v:v['id']):
            evidence = json.loads(reader(view['evidenceDigest']))
            proposal = evidence['proposal']
            require(proposal.get('sourceDigest') == view['imageDigest'])
            artifacts = proposal['artifactDigests']
            require(artifacts.get('colour-mask.png') == view['maskDigest'])
            full_mask_digest = artifacts.get('foreground-mask.png'); require(digest(full_mask_digest))
            mask = load_image(full_mask_digest, view['imageSize'], reader)
            image = load_image(view['imageDigest'], view['imageSize'], reader).convert('RGB')
            require(mask.mode == 'L')
            key = view['id']; require(key not in {v['id'] for v in observations})
            observations.append({'id':key,'sourceObjectID':obj['sourceObjectID'],
                'photoID':view['photoID'], 'frameKey':view['frameKey'],
                'sourcePhotoDigest':view['sourcePhotoDigest'], 'imageDigest':view['imageDigest'],
                'fullForegroundMaskDigest':full_mask_digest,'colourSamplingMaskDigest':view['maskDigest'],
                'evidenceDigest':view['evidenceDigest'], 'cameraTransform':copy.deepcopy(view['cameraTransform']),
                'completeSilhouetteVerified':False,'semanticIdentityVerified':False})
            for treatment in ('shape','colour'):
                data = visual(image,mask,grey=True) if treatment=='shape' else visual(image)
                value = sha(data); resources[value] = data
                queries.append({'id':key+':'+treatment,'observationID':key,'treatment':treatment,
                    'sourceObjectID':obj['sourceObjectID'],'digest':value})
    packet = {'version':VERSION,'visualProfile':VISUAL_PROFILE,
        'profileDigest':expected_profile_digest,'geometryDigest':profile['geometryDigest'],
        'roomID':profile['roomID'],'coordinateSessionID':profile['coordinateSessionID'],
        'catalogDigest':sha(catalog_bytes),'assetIndexDigest':sha(canonical(index)),
        'queries':queries,'assets':assets,'observations':observations,
        'materialVerification':receipt, 'sourcePlanConfirmed':profile.get('sourcePlanConfirmed') is True,
        'manualAssetIDs':False,'manualPhotoCrops':False,'shapeUsesColourSamplingMask':False,
        'automaticSelectionEnabled':False}
    return packet, resources


def rank(profile, geometry, expected_profile_digest, catalog_bytes, packet, features,
         expected_packet_digest):
    """Rank candidates without treating distance as calibrated match confidence.

    expected_packet_digest belongs to the server job record, not request JSON.
    Feature provenance is supplied by the trusted local inference adapter; hashes
    bind content/version but are not cryptographic attestations of inference.
    """
    require(sha(canonical(packet)) == expected_packet_digest and digest(expected_packet_digest))
    require(packet['version']==VERSION and packet['visualProfile']==VISUAL_PROFILE)
    require(packet['profileDigest']==expected_profile_digest==sha(canonical(profile)))
    require(packet['geometryDigest']==profile['geometryDigest']==sha(canonical(geometry)))
    require(packet['roomID']==profile['roomID'] and packet['coordinateSessionID']==profile['coordinateSessionID'])
    require(packet['catalogDigest']==sha(catalog_bytes) and packet['automaticSelectionEnabled'] is False)
    require(packet['sourcePlanConfirmed']==(profile.get('sourcePlanConfirmed') is True))
    require(features['inputDigest']==expected_packet_digest and features['provider']=='LocalCLIP')
    require(features['modelRepository']=='openai/clip-vit-base-patch32' and features['modelRevision']==CLIP_REVISION)
    require(features['visualProfile']==VISUAL_PROFILE and features['distanceMetric']=='normalised-embedding-L2')
    catalog=json.loads(catalog_bytes); sources={o['id']:o for o in geometry if o['kind']=='furniture'}
    queries={q['id']:q for q in packet['queries']}; assets={a['id']:a for a in packet['assets']}
    observations={o['id']:o for o in packet['observations']}
    require(len(queries)==len(packet['queries']) and len(assets)==len(packet['assets']) and len(observations)==len(packet['observations']))
    pairs={}
    profile_views={v['id']:v for obj in profile['objects'] if obj['kind']=='furniture' for v in obj['observations']}
    require(set(observations)==set(profile_views))
    for key, obs in observations.items():
        view=profile_views[key]
        require(obs['sourceObjectID']==view['sourceObjectID'] and obs['cameraTransform']==view['cameraTransform']
            and obs['frameKey']==view['frameKey'] and obs['photoID']==view['photoID'])
        require(obs['imageDigest']==view['imageDigest'] and obs['sourcePhotoDigest']==view['sourcePhotoDigest']
            and obs['evidenceDigest']==view['evidenceDigest'])
    for q in queries.values():
        require(q['treatment'] in ('shape','colour') and q['observationID'] in observations)
        require(q['sourceObjectID']==observations[q['observationID']]['sourceObjectID'])
        key=(q['observationID'],q['treatment']);require(key not in pairs);pairs[key]=q['id']
    require(set(pairs)=={(key,role) for key in observations for role in ('shape','colour')})
    for a in assets.values():
        asset=catalog[a['assetID']]
        require(a['assetRevision']==asset['revision'] and a['assetSHA256']==asset['sha256'] and a['treatment'] in ('shape','colour'))
    rows={}
    for row in features['rows']:
        key=row['queryID'];require(key in queries and key not in rows and row['queryDigest']==queries[key]['digest'])
        require(row['status'] in ('compared','unavailable'))
        expected={k for k,a in assets.items() if a['treatment']==queries[key]['treatment']}
        distances={d['assetViewID']:d['distance'] for d in row['distances']}
        require(len(distances)==len(row['distances']) and set(distances)==(expected if row['status']=='compared' else set()))
        require(all(type(v) in (int,float) and math.isfinite(v) and 0<=v<=2.00001 for v in distances.values()))
        rows[key]=distances
    require(set(rows)==set(queries)); results=[]
    for material in profile['objects']:
        if material['kind']!='furniture':continue
        obj=sources[material['sourceObjectID']]
        views=[v for v in observations.values() if v['sourceObjectID']==obj['id']]
        distinct=[]
        for view in sorted(views,key=lambda v:v['id']):
            if all(independent(view,other) for other in distinct):distinct.append(view)
        candidates=[];excluded=[]
        for asset_id,asset in sorted(catalog.items()):
            blockers=candidate_blockers(asset)
            if obj['category'] not in asset['categories']:
                excluded.append({'assetID':asset_id,'reasons':['category-mismatch']+blockers});continue
            if asset.get('approvalScope')!='general-library' or asset.get('sourceScope'):
                excluded.append({'assetID':asset_id,'reasons':blockers});continue
            model_views=[a for a in assets.values() if a['assetID']==asset_id]
            require(bool(model_views)); measured=[]
            for view in distinct:
                values={}
                for role in ('shape','colour'):
                    q=queries[pairs[(view['id'],role)]]
                    found=[(rows[q['id']][a['id']],a['assetViewID']) for a in model_views
                           if a['treatment']==role and a['id'] in rows[q['id']]]
                    values[role]=min(found) if found else None
                measured.append({'observationID':view['id'],'shapeDistance':values['shape'][0] if values['shape'] else None,
                    'nearestShapeView':values['shape'][1] if values['shape'] else None,
                    'contextColourDistance':values['colour'][0] if values['colour'] else None})
            available=[v['shapeDistance'] for v in measured if v['shapeDistance'] is not None]
            distance=sum(available)/len(available) if available else None
            penalty=aspect_penalty(obj['dimensions'],model_views[0]['extentsZUp'])
            candidates.append({'assetID':asset_id,'assetRevision':asset['revision'],'assetSHA256':asset['sha256'],
                'adoptionBlockers':blockers,'aspectPenalty':penalty,'meanForegroundShapeDistance':distance,
                'diagnosticCost':distance+.25*penalty if distance is not None else None,
                'viewEvidence':measured,'partialViews':len(available)!=len(distinct),
                'materialSlots':list(asset.get('finishSlots',{})), 'photoToMaterialSlotAssignmentVerified':False})
        candidates.sort(key=lambda c:(c['diagnosticCost'] is None,c['diagnosticCost'] or 0,c['assetID']))
        blockers=['visual-rejection-threshold-uncalibrated','semantic-instance-identity-unverified']
        if not packet['sourcePlanConfirmed']:blockers.append('source-layout-unconfirmed')
        if not views:blockers.append('no-observed-foreground')
        elif len(distinct)<2:blockers.append('single-independent-view')
        if not candidates:blockers.append('category-not-covered-by-general-library')
        if candidates and all(c['meanForegroundShapeDistance'] is None for c in candidates):blockers.append('visual-features-unavailable')
        results.append({'sourceObjectID':obj['id'],'category':obj['category'],
            'sourceGeometryDigest':sha(canonical(obj)), 'status':'candidate-only' if candidates and views else 'fallback-required',
            'independentViewCount':len(distinct),'availableViewCount':len(views),
            'selectedAssetID':None,'fallback':'retain-source-representation','adoptionBlockers':blockers,
            'candidates':candidates,'excludedAssets':excluded,
            'materialEvidence':{'observedColour':material['observedColour'],'status':material['status'],
                'textureCandidates':copy.deepcopy(material['textureCandidates']), 'materialType':None,
                'roughness':None,'metalness':None,'slotAssignments':[], 'applicationAllowed':False}})
    return {'version':VERSION,'roomID':profile['roomID'],'geometryDigest':profile['geometryDigest'],
        'profileDigest':expected_profile_digest,'packetDigest':expected_packet_digest,
        'catalogDigest':packet['catalogDigest'],'assetIndexDigest':packet['assetIndexDigest'],
        'objects':results,'automaticSelectionEnabled':False,'geometryOverrides':[],
        'materialApplicationEnabled':False,'thresholdsCalibrated':False,
        'scoring':'mean independent-view greyscale foreground L2 + 0.25 log-aspect RMS; context colour diagnostic only',
        'limitations':['candidate-order-is-not-match-confidence','foreground-can-include-clutter-or-occlusion',
            'greyscale-CLIP-is-an-unvalidated-retrieval-transform','observed-colour-is-not-albedo',
            'partial-scan-bounds-may-omit-headboards','four-standard-views-are-not-full-shape-reconstruction']}
