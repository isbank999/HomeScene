#!/usr/bin/env python3
"""Frozen small-set retrieval experiment with held-out views and absent assets.

Exact asset identity is the controlled target. Render-domain results and the
two retained real-room references are reported separately.
"""
import argparse
import hashlib
import json
import math
from pathlib import Path
from PIL import Image, ImageEnhance, ImageFilter


def encoded(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':'), ensure_ascii=False).encode()


def digest(data):
    return hashlib.sha256(data).hexdigest()


def prepare(root, pilot):
    output = root / 'experiment'
    output.mkdir(exist_ok=False)
    catalog = json.loads((pilot / 'adapted-input/library/bounded-catalog-v1.json').read_bytes())
    gallery = json.loads((pilot / 'abo-views/index.json').read_bytes())
    heldout = json.loads((root / 'heldout-views/index.json').read_bytes())
    assert gallery['catalogDigest'] == heldout['catalogDigest']
    assert not ({v['yawDegrees'] for v in gallery['views']} & {v['yawDegrees'] for v in heldout['views']})
    calibration = sorted(catalog)[::2]
    assets = []
    asset_map = {}
    for view in gallery['views']:
        identifier = view['assetID'] + ':' + str(view['viewIndex'])
        path = pilot / 'abo-views' / view['file']
        assert digest(path.read_bytes()) == view['digest']
        assets.append({'id':identifier, 'path':str(path.resolve()), 'digest':view['digest']})
        asset_map[identifier] = view['assetID']
    queries = []
    cases = []
    for view in heldout['views']:
        source = root / 'heldout-views' / view['file']
        assert digest(source.read_bytes()) == view['digest']
        with Image.open(source) as image:
            variants = {'clean':image.copy(), 'dim':ImageEnhance.Brightness(image).enhance(.55),
                        'blur':image.filter(ImageFilter.GaussianBlur(3))}
            for treatment, variant in variants.items():
                identifier = f"render-{len(queries):03d}"
                path = output / (identifier + '.png')
                variant.save(path)
                queries.append({'id':identifier, 'path':str(path.resolve()), 'digest':digest(path.read_bytes())})
                asset = view['assetID']
                cases.append({'queryID':identifier, 'domain':'render', 'expectedAssetID':asset,
                    'category':catalog[asset]['categories'][0], 'treatment':treatment,
                    'split':'calibration' if asset in calibration else 'test'})
    previous = json.loads((pilot / 'retrieval/features-input.json').read_bytes())
    source = json.loads((pilot.parent/'p0-real-evidence-20261106/export-v3/photo-evidence-source.json').read_bytes())
    categories = {o['id']:o['category'] for r in source['layout']['rooms'] for o in r['sourceObjects']}
    for query in previous['queries']:
        identifier = 'real-' + str(len(queries))
        assert digest(Path(query['path']).read_bytes()) == query['digest']
        queries.append({**query, 'id':identifier})
        cases.append({'queryID':identifier, 'domain':'retained-real-room', 'expectedAssetID':None,
            'category':categories[query['sourceObjectID']],
            'split':'test', 'treatment':'automatic-region',
            'labelBasis':'reviewed-six-gallery-assets-no-equivalent-lounge-chair-or-full-wall-wardrobe'})
    protocol = {'version':1, 'assetCategories':{k:v['categories'][0] for k,v in catalog.items()},
        'assetMap':asset_map, 'cases':cases, 'calibrationAssets':calibration,
        'distanceThresholds':[.2,.4,.6,.8,1.0,1.2,1.4], 'marginThresholds':[0,.05,.1,.15],
        'wrongAcceptanceCost':10, 'falseRejectionCost':1,
        'scope':'render controls plus two existing real-room references'}
    packet = {'assets':assets, 'queries':queries, 'protocolDigest':digest(encoded(protocol))}
    (output/'protocol.json').write_bytes(encoded(protocol))
    (output/'features-input.json').write_bytes(encoded(packet))
    print(json.dumps({'queries':len(queries), 'assets':len(catalog), 'views':len(assets),
                      'calibrationAssetCount':len(calibration), 'testAssetCount':len(catalog)-len(calibration)}))


def predictions(protocol, features):
    output = []
    rows = {row['queryID']:row for row in features['rows']}
    assert len(rows) == len(protocol['cases'])
    for case in protocol['cases']:
        row = rows[case['queryID']]
        assert row['status'] == 'compared'
        assert len(row['distances'])==len(protocol['assetMap'])
        assert {d['assetViewID'] for d in row['distances']}==set(protocol['assetMap'])
        assert all(math.isfinite(d['distance']) and d['distance']>=0 for d in row['distances'])
        scores = {}
        for observation in row['distances']:
            asset = protocol['assetMap'][observation['assetViewID']]
            if protocol['assetCategories'][asset] != case['category']:
                continue
            scores[asset] = min(scores.get(asset, float('inf')), observation['distance'])
        for mode in ('present', 'absent') if case['expectedAssetID'] else ('absent',):
            candidates = sorted((distance, asset) for asset, distance in scores.items()
                                if mode != 'absent' or asset != case['expectedAssetID'])
            best = candidates[0] if candidates else None
            margin = candidates[1][0]-best[0] if len(candidates)>1 else 0
            output.append({**case, 'mode':mode, 'nearestAssetID':best[1] if best else None,
                'distance':best[0] if best else None, 'margin':margin,
                'candidateCount':len(candidates),
                'expectedAssetID':case['expectedAssetID'] if mode=='present' else None})
    return output


def evaluate(rows, distance, margin):
    results = []
    for row in rows:
        accepted = row['candidateCount']>=2 and row['distance']<=distance and row['margin']>=margin
        correct = accepted and row['nearestAssetID']==row['expectedAssetID']
        results.append({**row, 'accepted':accepted, 'correctAccepted':correct})
    return results


def counts(rows):
    return {'cases':len(rows), 'correctAccepted':sum(r['correctAccepted'] for r in rows),
        'wrongAccepted':sum(r['accepted'] and not r['correctAccepted'] for r in rows),
        'rejected':sum(not r['accepted'] for r in rows),
        'knownPresent':sum(r['expectedAssetID'] is not None for r in rows),
        'top1CorrectWhenPresent':sum(r['expectedAssetID'] is not None and r['nearestAssetID']==r['expectedAssetID'] for r in rows),
        'emptyOrSingleCandidateCases':sum(r['candidateCount']<2 for r in rows)}


def report(root):
    output = root/'experiment'
    protocol_bytes = (output/'protocol.json').read_bytes()
    protocol = json.loads(protocol_bytes)
    packet_bytes = (output/'features-input.json').read_bytes()
    packet = json.loads(packet_bytes)
    features = json.loads((output/'features-output.json').read_bytes())
    assert packet['protocolDigest']==digest(protocol_bytes)
    assert features['inputDigest']==digest(packet_bytes) and not features['failedAssetViews']
    query_digests = {q['id']:q['digest'] for q in packet['queries']}
    assert all(r['queryDigest']==query_digests[r['queryID']] for r in features['rows'])
    rows = predictions(protocol, features)
    calibration = [r for r in rows if r['split']=='calibration']
    choices = []
    for distance in protocol['distanceThresholds']:
        for margin in protocol['marginThresholds']:
            results = evaluate(calibration, distance, margin)
            wrong = sum(r['accepted'] and not r['correctAccepted'] for r in results)
            rejected_present = sum(not r['accepted'] and r['expectedAssetID'] is not None for r in results)
            cost = protocol['wrongAcceptanceCost']*wrong+protocol['falseRejectionCost']*rejected_present
            choices.append((cost, distance, -margin))
    _, distance, negative_margin = min(choices)
    margin = -negative_margin
    results = evaluate(rows, distance, margin)
    repeat = json.loads((output/'features-repeat.json').read_bytes())
    assert repeat['inputDigest']==features['inputDigest'] and not repeat['failedAssetViews']
    first = {(r['queryID'], d['assetViewID']):d['distance'] for r in features['rows'] for d in r['distances']}
    second = {(r['queryID'], d['assetViewID']):d['distance'] for r in repeat['rows'] for d in r['distances']}
    assert first.keys()==second.keys()
    def decisions(values):
        return [(r['queryID'],r['mode'],r['nearestAssetID'],r['accepted']) for r in values]
    summary = {'thresholds':{'maximumDistance':distance,'minimumMargin':margin,'minimumCandidates':2},
        'calibration':counts([r for r in results if r['split']=='calibration']),
        'heldoutRenderTest':counts([r for r in results if r['split']=='test' and r['domain']=='render']),
        'retainedRealTest':counts([r for r in results if r['domain']=='retained-real-room']),
        'maxRepeatedDistanceDelta':max(abs(first[k]-second[k]) for k in first),
        'repeatDecisionsIdentical':decisions(evaluate(predictions(protocol,repeat),distance,margin))==decisions(results),
        'automaticSelectionEnabled':False, 'unseenHomesTested':False,
        'limitations':['six underlying assets','correlated rendered variants','exact asset identity target',
                       'two previously-used real references','category assumed known']}
    (output/'results.json').write_bytes(encoded(results))
    (output/'summary.json').write_bytes(encoded(summary))
    curve = []
    for threshold in protocol['distanceThresholds']:
        for separation in protocol['marginThresholds']:
            diagnostic = evaluate(rows, threshold, separation)
            curve.append({'distance':threshold, 'margin':separation,
                'calibration':counts([r for r in diagnostic if r['split']=='calibration']),
                'heldoutRenderTest':counts([r for r in diagnostic if r['split']=='test' and r['domain']=='render']),
                'retainedRealTest':counts([r for r in diagnostic if r['domain']=='retained-real-room'])})
    (output/'threshold-curve.json').write_bytes(encoded(curve))
    print(json.dumps(summary))


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mode',choices=('prepare','report'))
    parser.add_argument('--root',type=Path,required=True)
    parser.add_argument('--pilot',type=Path)
    args=parser.parse_args()
    if args.mode=='prepare':prepare(args.root,args.pilot)
    else:report(args.root)
