"""Explainable retrieval diagnostics. No calibrated automatic adoption yet."""
import math
import json
from pathlib import Path
from contract import canonical,digest,require,sha


def aspect_penalty(source_dimensions, asset_extents):
    target=[source_dimensions[i] for i in (0,2,1)]
    require(len(asset_extents)==3 and all(type(v) in (float,int) and math.isfinite(v) and v>0 for v in target+asset_extents))
    logs=[math.log(a/b) for a,b in zip(target,asset_extents)];mean=sum(logs)/3
    return math.sqrt(sum((v-mean)**2 for v in logs)/3)


def exclusions(asset,category,object_id,layout_digest):
    reasons=[]
    if category not in asset['categories']:reasons.append('category-mismatch')
    if asset.get('approvalScope')!='general-library':reasons.append('not-approved-for-general-rooms')
    if asset.get('sourceScope') and asset['sourceScope']!={'sourceObjectID':object_id,'structureRevision':layout_digest}:
        reasons.append('source-scope-mismatch')
    if asset.get('mobileBudgetVerified') is not True:reasons.append('mobile-budget-unverified')
    return reasons


STANDARD_LIBRARY = Path(__file__).resolve().parents[1] / 'Assets' / 'GeneralFurnitureLibrary'


def shortlist_standard_recipes(source, library=STANDARD_LIBRARY):
    """Category/size shortlist for normal jobs. Visual matching is a later stage."""
    layout_digest = sha(canonical(source['layout']))
    try:
        catalog_bytes = (library / 'bounded-catalog-v1.json').read_bytes()
        entries = json.loads(catalog_bytes)
        catalog = {}
        for asset_id, asset in entries.items() if isinstance(entries, dict) else ():
            if not isinstance(asset, dict) or not digest(asset.get('sha256')):
                continue
            dimensions = asset.get('recipeDimensions')
            if not isinstance(dimensions, list) or len(dimensions)!=3 or not all(type(v) in (int,float) and math.isfinite(v) and v>0 for v in dimensions):
                continue
            if not isinstance(asset.get('categories'),list) or not isinstance(asset.get('revision'),str):
                continue
            model = library / 'Models' / (asset['sha256']+'.glb')
            if model.is_symlink() or not model.is_file() or model.stat().st_size>2_000_000:
                continue
            data = model.read_bytes()
            if data[:4]==b'glTF' and sha(data)==asset['sha256']:
                catalog[asset_id] = asset
    except (OSError, ValueError):
        catalog_bytes, catalog = b'', {}
    result = []
    for room in source['layout']['rooms']:
        for item in room['sourceObjects']:
            if item['kind'] != 'furniture':
                continue
            candidates = []
            for asset_id, asset in catalog.items():
                if item['category'] not in asset['categories'] or asset.get('approvalScope') != 'general-library' or asset.get('sourceScope'):
                    continue
                width, height, depth = asset['recipeDimensions']
                candidates.append({'assetID':asset_id, 'assetRevision':asset['revision'], 'assetSHA256':asset['sha256'],
                    'aspectPenalty':aspect_penalty(item['dimensions'], [width,depth,height]),
                    'mobileBudgetVerified':asset.get('mobileBudgetVerified') is True,
                    'adoptionBlockers':[reason for flag,reason in (
                        ('mobileBudgetVerified','mobile-budget-unverified'),
                        ('deviceLoadVerified','device-load-unverified'),
                        ('automaticUseApproved','automatic-use-unapproved')) if asset.get(flag) is not True]})
            candidates.sort(key=lambda c:(c['aspectPenalty'],c['assetID']))
            result.append({'sourceObjectID':item['id'],'category':item['category'],'candidates':candidates,
                'categoryCovered':bool(candidates),'visualMatchingPerformed':False,
                'adoptionBlockers':['visual-matching-not-performed','visual-threshold-uncalibrated'],
                'basis':'category-and-proportions','decision':'retain-source-representation','selectedAssetID':None})
    return {'version':1,'layoutDigest':layout_digest,'catalogDigest':sha(catalog_bytes) if catalog_bytes else None,
            'catalogAvailable':bool(catalog),'objects':result,'automaticSelectionEnabled':False,
            'categoryCoverageCount':sum(o['categoryCovered'] for o in result),'furnitureCount':len(result)}


def rank(source,catalog,index,packet,features):
    require(packet['layoutDigest']==sha(canonical(source['layout']))
            and packet['photosDigest']==sha(canonical(source['photos'])))
    require(features['inputDigest']==sha(canonical(packet)))
    require(features['provider']=='AppleVisionFeaturePrint' and features['requestRevision']==2)
    views={f"{v['assetID']}:{v['viewIndex']}":v for v in index['views']}
    require(len(views)==len(index['views']))
    for view in views.values():
        asset=catalog[view['assetID']]
        require(view['assetSHA256']==asset['sha256'] and view['assetRevision']==asset['revision'])
    expected={a['id']:a for a in packet['assets']};queries={q['id']:q for q in packet['queries']}
    require(set(expected)==set(views) and len(queries)==len(packet['queries']))
    require(all(expected[k]['digest']==v['digest'] for k,v in views.items()))
    rows={}
    for row in features['rows']:
        ident=row['queryID'];require(ident in queries and ident not in rows and row['queryDigest']==queries[ident]['digest'])
        require(row['status'] in ('compared','unavailable'))
        distances={v['assetViewID']:v['distance'] for v in row['distances']}
        require(len(distances)==len(row['distances']) and set(distances)<=set(views))
        require(all(type(v) in (float,int) and math.isfinite(v) and v>=0 for v in distances.values()))
        rows[ident]=distances if row['status']=='compared' else {}
    require(set(rows)==set(queries))
    layout_digest=sha(canonical(source['layout']));results=[]
    source_ids={o['id'] for r in source['layout']['rooms'] for o in r['sourceObjects'] if o['kind']=='furniture'}
    require(all(q['sourceObjectID'] in source_ids for q in queries.values()))
    for room in source['layout']['rooms']:
        for obj in room['sourceObjects']:
            if obj['kind']!='furniture':continue
            relevant=[q for q in queries if queries[q]['sourceObjectID']==obj['id']];candidates=[];excluded=[]
            for asset_id,asset in sorted(catalog.items()):
                reasons=exclusions(asset,obj['category'],obj['id'],layout_digest)
                if reasons:excluded.append({'assetID':asset_id,'reasons':reasons})
                if obj['category'] not in asset['categories']:continue
                asset_views=[(key,v) for key,v in views.items() if v['assetID']==asset_id]
                if not asset_views:continue
                values=[]
                for q in relevant:
                    found=[(rows[q][key],key) for key,_ in asset_views if key in rows[q]]
                    if found:
                        distance,view=min(found);values.append({'queryID':q,'distance':distance,'nearestViewID':view})
                penalty=aspect_penalty(obj['dimensions'],asset_views[0][1]['extentsZUp'])
                distance=sum(v['distance'] for v in values)/len(values) if values else None
                candidates.append({'assetID':asset_id,'assetRevision':asset['revision'],'assetSHA256':asset['sha256'],
                    'exclusionReasons':reasons,'aspectPenalty':penalty,'visualDistance':distance,'viewEvidence':values,
                    'diagnosticCost':distance+.25*penalty if distance is not None else None})
            candidates.sort(key=lambda c:(c['diagnosticCost'] is None,c['diagnosticCost'] or 0,c['assetID']))
            eligible=[c for c in candidates if not c['exclusionReasons']]
            reason='no-approved-compatible-assets' if not eligible else 'no-measured-visual-reference' if not relevant else 'uncalibrated-retrieval'
            results.append({'sourceObjectID':obj['id'],'category':obj['category'],'status':'fallback-required',
                'reason':reason,'selectedAssetID':None,'fallback':'retain-source-representation',
                'candidates':candidates,'excludedAssets':excluded})
    return {'version':'asset-retrieval-diagnostic-v1','layoutDigest':layout_digest,'objects':results,
        'automaticSelectionEnabled':False,'thresholdsCalibrated':False,
        'limitations':['feature-distance-is-not-identity','same-sample-assets-do-not-prove-generalization',
                      'scan-box-proportions-may-be-incomplete','four-standard-views-not-full-shape-reconstruction']}
