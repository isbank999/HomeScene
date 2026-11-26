"""V1 appearance-selection boundary: geometry is always rebound from source.

Initial integration building block. Not yet the default provider/job route.
Catalog and source are trusted server inputs; selection is untrusted AI output.
"""
import copy
import re
from contract import require, digest, canonical, sha

VERSION = 'bounded-appearance-v1'


def exact(value, keys):
    require(type(value) is dict and set(value) == set(keys), '外观方案包含未允许或缺少的字段。')


def bind_selection(selection, *, structure_revision, source_objects, catalog, photo_ids):
    """Validate an appearance-only selection, then add trusted source geometry.

    Returns only selected objects. Others retain their original appearance.
    Unknown assets, cross-category assets and ungrounded selections fail closed.
    """
    exact(selection, ('version', 'structureRevision', 'objects'))
    require(selection['version'] == VERSION, '外观协议版本不匹配。')
    require(digest(structure_revision) and selection['structureRevision'] == structure_revision,
            '外观方案对应的确认户型已变化。')
    require(type(selection['objects']) is list and len(selection['objects']) <= 512)
    require(len({o['id'] for o in source_objects}) == len(source_objects), '源设施身份重复。')
    source_by_id = {o['id']: o for o in source_objects}
    allowed_photos = set(photo_ids)
    seen = set()
    bound = []
    for item in selection['objects']:
        exact(item, ('sourceObjectID', 'assetID', 'assetRevision', 'evidencePhotoIDs', 'finishes'))
        object_id = item['sourceObjectID']
        require(type(object_id) is str and object_id in source_by_id and object_id not in seen,
                '外观方案引用了未知或重复设施。')
        seen.add(object_id)
        source = source_by_id[object_id]
        require(source.get('kind') == 'furniture', '外观选型不能替换建筑结构。')
        asset_id = item['assetID']
        require(type(asset_id) is str and asset_id in catalog, '外观方案引用了未登记资产。')
        asset = catalog[asset_id]
        if asset['fitPolicy'].get('preserveSourcePlacement'):
            require(bool(asset.get('sourceScope')) and asset['fitPolicy'].get('heightMode')=='source-placement' and asset['fitPolicy'].get('assetYawRadians')==0,
                    '原部件配合模式必须绑定原户型和物件。')
        if asset.get('sourceScope'):
            require(asset['sourceScope']=={'sourceObjectID':object_id,'structureRevision':structure_revision},
                    '此内嵌家具仅适用于已确认的原房间，不能套到其他户型。')
        require(item['assetRevision'] == asset['revision'], '资产版本已变化。')
        require(source['category'] in asset['categories'], '家具类别和资产不匹配。')
        evidence = item['evidencePhotoIDs']
        require(type(evidence) is list and 0 < len(evidence) <= 24
                and all(type(x) is str for x in evidence)
                and len(set(evidence)) == len(evidence) and set(evidence) <= allowed_photos,
                '外观选型缺少当前采集包中的有效照片证据。')
        finishes = item['finishes']
        require(type(finishes) is dict and set(finishes) <= set(asset['finishSlots']),
                '外观方案引用了未知材质区域。')
        for slot, finish in finishes.items():
            exact(finish, ('color', 'material'))
            require(type(finish['color']) is str and re.fullmatch(r'#[0-9A-Fa-f]{6}', finish['color']) is not None)
            require(type(finish['material']) is str and finish['material'] in asset['finishSlots'][slot],
                    '材质不在该区域允许的类型内。')
        bound.append({
            'sourceObjectID': object_id,
            'category': source['category'],
            'dimensions': copy.deepcopy(source['dimensions']),
            'transform': copy.deepcopy(source['transform']),
            'assetID': asset_id,
            'assetRevision': asset['revision'],
            'assetSHA256': asset['sha256'],
            'fitPolicy': copy.deepcopy(asset['fitPolicy']),
            'evidencePhotoIDs': list(evidence),
            'finishes': copy.deepcopy(finishes),
        })
    result = {'version': VERSION, 'structureRevision': structure_revision, 'objects': bound,
              'unselectedPolicy': 'retain-original',
              'evidenceStatus': 'references-validated-visibility-not-proven'}
    result['bindingDigest'] = sha(canonical(result))
    return result


def freeze_task(selection, *, structure_revision, source_objects, catalog, photo_ids, assets):
    """Content snapshot for a job; this does not constitute user approval."""
    binding = bind_selection(selection, structure_revision=structure_revision,
                             source_objects=source_objects, catalog=catalog, photo_ids=photo_ids)
    expected = {o['assetID']: o['assetSHA256'] for o in binding['objects']}
    require(type(assets) is dict and set(assets) == set(expected), '任务资产集合已变化。')
    receipts = {}
    for name, expected_digest in expected.items():
        data = assets[name]
        require(type(data) is bytes and 0 < len(data) <= 30_000_000 and sha(data) == expected_digest,
                '任务资产内容与登记版本不符。')
        receipts[name] = {'sha256': expected_digest, 'bytes': len(data)}
    value = {'version': 'bounded-task-snapshot-v1', 'selection': copy.deepcopy(selection),
             'binding': binding, 'catalogDigest': sha(canonical(catalog)), 'assets': receipts}
    value['taskDigest'] = sha(canonical(value))
    return value


def verify_task(snapshot, **context):
    exact(snapshot, ('version', 'selection', 'binding', 'catalogDigest', 'assets', 'taskDigest'))
    expected = freeze_task(snapshot['selection'], **context)
    require(canonical(snapshot) == canonical(expected), '选型、材质、户型或资产版本已变化，请重新生成候选。')
    return expected
