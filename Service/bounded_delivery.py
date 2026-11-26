"""Freeze and restore bounded assets through the existing design approval."""
import base64
import copy
import json
from pathlib import Path
from contract import require, sha, canonical, number
from bounded_appearance import freeze_task, verify_task
from bounded_fit import envelope


def context(source):
    payload = source['boundedAppearance']
    require(type(payload) is dict and set(payload) == {'selection', 'assets'})
    require(type(payload['assets']) is dict and sum(len(x) for x in payload['assets'].values() if isinstance(x,str)) <= 80_000_000)
    assets = {}
    for name, encoded in payload['assets'].items():
        require(type(encoded) is str and len(encoded) <= 40_000_000)
        try:
            assets[name] = base64.b64decode(encoded, validate=True)
        except (ValueError, TypeError):
            require(False, '冻结资产编码损坏。')
    catalog = json.loads((Path(__file__).resolve().parents[1] / 'Assets/MiniatureLibrary/bounded-catalog-v1.json').read_bytes())
    return dict(structure_revision=sha(canonical(source['layout'])),
                source_objects=[o for r in source['layout']['rooms'] for o in r['sourceObjects']],
                catalog=catalog, photo_ids=[p['id'] for p in source['photos']], assets=assets)


def validate_audit(source, audit):
    if source.get('boundedAppearance') is None:
        require(audit is None, '输出包含未请求的家具资产。')
        return None
    ctx = context(source)
    frozen = freeze_task(source['boundedAppearance']['selection'], **ctx)
    require(type(audit) is dict)
    for key in ('taskDigest', 'catalogDigest'):
        require(audit.get(key) == frozen[key], '输出资产或材质版本不一致。')
    require(audit.get('bindingDigest') == frozen['binding']['bindingDigest'] and
            audit.get('structureRevision') == ctx['structure_revision'] and
            audit.get('selectionDigest') == sha(canonical(frozen['selection'])))
    expected = {o['sourceObjectID']: o for o in frozen['binding']['objects']}
    reports = audit.get('assetReports')
    require(type(reports) is list and len(reports) == len(expected))
    require(all(type(r) is dict and type(r.get('sourceObjectID')) is str for r in reports))
    require({r['sourceObjectID'] for r in reports} == set(expected))
    for report in reports:
        item = expected[report['sourceObjectID']]; limits = envelope(source,item)
        require(report.get('assetSHA256') == item['assetSHA256'] and report.get('localEnvelope') == limits)
        require(report.get('fitCenterOffsetZ',0)==(limits[2]-item['dimensions'][1])/2)
        require(report.get('anchorUnchanged') is True and report.get('protectedGeometryUnchanged') is True)
        bounds = report.get('fittedBounds')
        require(type(bounds) is list and len(bounds)==2 and all(type(row) is list and len(row)==3 for row in bounds))
        require(all(number(x) for row in bounds for x in row))
        for i in range(3):
            require(-limits[i]/2-1e-5 <= bounds[0][i] < bounds[1][i] <= limits[i]/2+1e-5)
        preserve=item['fitPolicy'].get('preserveSourcePlacement',False)
        require(report.get('preservedSourcePlacement',False)==preserve)
        if preserve:
            wanted=item['fitPolicy']['assetBoundsZUp']
            require(report.get('uniformScale')==1)
            require(all(abs(bounds[j][i]-(wanted[j][i]-(limits[2]/2 if i==2 else 0)))<1e-5 for j in range(2) for i in range(3)))
        else:require(abs(bounds[0][2]+limits[2]/2)<1e-5)
        require(number(report.get('uniformScale')) and report['uniformScale']>0)
        require(report.get('yawRadians') == item['fitPolicy']['assetYawRadians'])
        require(report.get('preservedHorizontalAllocation',False)==item['fitPolicy'].get('preserveHorizontalAllocation',False))
        finishes = report.get('finishes', [])
        require(type(finishes) is list and len(finishes)==len(item['finishes']))
        require(all(type(f) is dict and type(f.get('slot')) is str for f in finishes))
        require({f['slot'] for f in finishes}==set(item['finishes']))
        for finish in finishes:
            selected=item['finishes'][finish['slot']]
            require(finish.get('color')==selected['color'].upper() and finish.get('material')==selected['material'])
    return frozen


def freeze_bundle(source, audit):
    frozen=validate_audit(source,audit)
    if frozen is None:return None
    return {'version':1,'payload':copy.deepcopy(source['boundedAppearance']),'snapshot':frozen}


def restore_bundle(source,bundle,audit):
    require(type(bundle) is dict and set(bundle)=={'version','payload','snapshot'} and bundle['version']==1)
    restored={**source,'boundedAppearance':copy.deepcopy(bundle['payload'])}
    verify_task(bundle['snapshot'],**context(restored))
    require(validate_audit(restored,audit)==bundle['snapshot'])
    return restored


def validate_fit_record(record, audit):
    report=next((r for r in audit['assetReports'] if r['sourceObjectID']==record['sourceID']),None) if audit else None
    if report is None:return False
    require(record.get('fitMode')=='bounded-uniform' and record.get('appearanceAssetSHA256')==report['assetSHA256'])
    low,high=report['fittedBounds']
    for key,expected in [('localExtentsZUp',[high[i]-low[i] for i in range(3)]),
                         ('localCenterZUp',[(high[i]+low[i])/2+(report.get('fitCenterOffsetZ',0) if i==2 else 0) for i in range(3)])]:
        value=record.get(key)
        require(type(value) is list and len(value)==3 and all(number(a) and abs(a-b)<1e-7 for a,b in zip(value,expected)))
    return True
