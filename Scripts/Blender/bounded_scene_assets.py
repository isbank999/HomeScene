"""Opt-in shared preview/export assembly; legacy jobs remain unchanged."""
import base64
import json
from pathlib import Path
import bpy
from mathutils import Matrix
from contract import require, canonical, sha
from bounded_appearance import bind_selection, freeze_task
from bounded_asset import replace_furniture
from asset_finishes import apply_finishes
from bounded_fit import envelope


def apply(source, geometry, roots, output):
    payload = source.get('boundedAppearance')
    if payload is None:
        return None
    require(type(payload) is dict and set(payload) == {'selection', 'assets'}, '受控资产任务字段不完整。')
    catalog = json.loads((Path(__file__).resolve().parents[2] / 'Assets/MiniatureLibrary/bounded-catalog-v1.json').read_bytes())
    objects = [o for r in source['layout']['rooms'] for o in r['sourceObjects']]
    binding = bind_selection(payload['selection'], structure_revision=sha(canonical(source['layout'])),
                             source_objects=objects, catalog=catalog, photo_ids=[p['id'] for p in source['photos']])
    require(type(payload['assets']) is dict and set(payload['assets']) == {x['assetID'] for x in binding['objects']})
    # Validate ALL assets and roots before mutating any furniture.
    prepared = []
    for item in binding['objects']:
        require(set(item['finishes']) <= set(catalog[item['assetID']].get('finishBindings', {})),
                '资产缺少已选材质区域的映射。')
        encoded = payload['assets'][item['assetID']]
        require(type(encoded) is str and 0 < len(encoded) <= 40_000_000)
        try:
            data = base64.b64decode(encoded, validate=True)
        except (ValueError, TypeError) as exc:
            raise ValueError('Invalid asset encoding') from exc
        require(0 < len(data) <= 30_000_000 and data[:4] == b'glTF' and sha(data) == item['assetSHA256'], '家具资产内容或摘要不匹配。')
        matches = [r for r in roots if r.get('sourceObjectID') == item['sourceObjectID']]
        require(len(matches) == 1, '无法唯一定位家具锚点。')
        prepared.append((item, matches[0], data))
    snapshot = freeze_task(payload['selection'], structure_revision=sha(canonical(source['layout'])),
                           source_objects=objects, catalog=catalog, photo_ids=[p['id'] for p in source['photos']],
                           assets={item['assetID']: data for item, _, data in prepared})
    folder = Path(output) / 'bounded-assets'
    folder.mkdir(parents=True, exist_ok=True)
    reports = []
    for item, root, data in prepared:
        path = folder / (item['assetSHA256'] + '.glb')
        require(not path.is_symlink())
        path.write_bytes(data)
        t = item['transform']; d = item['dimensions']
        fitted_envelope=envelope(source,item)
        world = Matrix(((t[0], -t[8], t[4], t[12]), (-t[2], t[10], -t[6], -t[14]),
                        (t[1], -t[9], t[5], t[13]), (0, 0, 0, 1)))
        world=world @ Matrix.Translation((0,0,(fitted_envelope[2]-d[1])/2))
        old_names = {o.name for o in root.children_recursive}
        remaining = [o for o in geometry.furniture if o.name not in old_names]
        finish_report = []
        def prepare_materials(objects):
            finish_report.extend(apply_finishes(objects, item['finishes'],
                                 catalog[item['assetID']].get('finishBindings', {}), item['sourceObjectID']))
        report = replace_furniture(root, path, dimensions_xyz=fitted_envelope,
                                   yaw_radians=item['fitPolicy']['assetYawRadians'],
                                   expected_sha256=item['assetSHA256'], source_object_id=item['sourceObjectID'],
                                   fit_frame=root.matrix_world.inverted() @ world,
                                   preserve_horizontal_allocation=item['fitPolicy'].get('preserveHorizontalAllocation',False),
                                   preserve_source_placement=item['fitPolicy'].get('preserveSourcePlacement',False),
                                   prepare_materials=prepare_materials)
        report['finishes'] = finish_report
        report['fitCenterOffsetZ'] = (fitted_envelope[2]-d[1])/2
        geometry.furniture[:] = remaining + [o for o in root.children_recursive if o.type == 'MESH']
        reports.append(report)
    return {'bindingDigest': binding['bindingDigest'], 'structureRevision': binding['structureRevision'],
            'taskDigest': snapshot['taskDigest'],
            'assetReports': reports, 'catalogDigest': sha(canonical(catalog)),
            'selectionDigest': sha(canonical(payload['selection']))}
