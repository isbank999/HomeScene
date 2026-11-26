"""Replace a furniture subtree, never its source anchor or surrounding scene.

Blender-only. Asset coordinates are Z-up; yaw is an explicitly curated mapping,
not inferred from a camera. Uniform fitting preserves the authored proportions.
This is an offline assembly primitive, not automatic photo-to-3D inference.
"""
import hashlib
import json
import math
from pathlib import Path

import bpy
from mathutils import Matrix, Vector


def mesh_snapshot(objects):
    """Fingerprint evaluated geometry in world space, including visibility."""
    bpy.context.view_layer.update()
    deps = bpy.context.evaluated_depsgraph_get()
    result = {}
    for obj in sorted(objects, key=lambda x: x.name):
        if obj.type != 'MESH':
            continue
        evaluated = obj.evaluated_get(deps)
        mesh = evaluated.to_mesh()
        try:
            payload = {
                'vertices': [list(obj.matrix_world @ v.co) for v in mesh.vertices],
                'faces': [list(p.vertices) for p in mesh.polygons],
                'hidden': obj.hide_render,
            }
            result[obj.name] = hashlib.sha256(json.dumps(payload, separators=(',', ':')).encode()).hexdigest()
        finally:
            evaluated.to_mesh_clear()
    return result


def bounds(objects, inverse=None):
    inverse = inverse if inverse is not None else Matrix.Identity(4)
    deps = bpy.context.evaluated_depsgraph_get()
    low, high = Vector((math.inf,) * 3), Vector((-math.inf,) * 3)
    count = 0
    for obj in objects:
        if obj.type != 'MESH':
            continue
        evaluated = obj.evaluated_get(deps)
        mesh = evaluated.to_mesh()
        try:
            matrix = inverse @ obj.matrix_world
            for vertex in mesh.vertices:
                point = matrix @ vertex.co
                if not all(math.isfinite(x) for x in point):
                    raise ValueError('Non-finite asset vertex')
                for axis in range(3):
                    low[axis] = min(low[axis], point[axis])
                    high[axis] = max(high[axis], point[axis])
                count += 1
        finally:
            evaluated.to_mesh_clear()
    if not count:
        raise ValueError('Asset has no mesh vertices')
    return low, high


def replace_furniture(root, asset_path, *, dimensions_xyz, yaw_radians,
                      expected_sha256, source_object_id, fit_frame=None, prepare_materials=None,
                      preserve_horizontal_allocation=False, preserve_source_placement=False):
    """Stage, validate, then replace children of a confirmed furniture anchor.

    dimensions_xyz is a validated Z-up envelope centred on fit_frame. fit_frame
    maps physical asset metres into the anchor's local coordinate system; this
    explicitly supports legacy normalized Y-up, floor-origin anchors.
    Failures before commit leave the old subtree present. Caller writes a new
    candidate file only; never overwrite the adopted source blend.
    """
    path = Path(asset_path)
    if path.suffix.lower() != '.glb':
        raise ValueError('Only self-contained GLB assets are accepted')
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    if digest != expected_sha256:
        raise ValueError('Asset digest mismatch')
    dims = tuple(float(x) for x in dimensions_xyz)
    if len(dims) != 3 or not all(math.isfinite(x) and x > 0 for x in dims):
        raise ValueError('Invalid local envelope')
    if not math.isfinite(yaw_radians):
        raise ValueError('Invalid asset heading')
    if root.type != 'EMPTY' or root.get('sourceObjectID') != source_object_id:
        raise ValueError('Source furniture anchor identity mismatch')
    bpy.context.view_layer.update()
    anchor = root.matrix_world.copy()
    fit_frame = fit_frame.copy() if fit_frame is not None else Matrix.Identity(4)
    if not all(math.isfinite(x) for row in fit_frame for x in row) or abs(fit_frame.determinant()) < 1e-12:
        raise ValueError('Invalid fitting coordinate frame')
    old_children = set(root.children_recursive)
    protected = [o for o in bpy.context.scene.objects if o not in old_children]
    before = mesh_snapshot(protected)
    original_objects = set(bpy.data.objects)
    staged = []
    imported = set()
    try:
        bpy.ops.import_scene.gltf(filepath=str(path), import_pack_images=True)
        imported = set(bpy.data.objects) - original_objects
        bpy.context.view_layer.update()
        deps = bpy.context.evaluated_depsgraph_get()
        rotation = Matrix.Rotation(yaw_radians, 4, 'Z')
        for obj in sorted(imported, key=lambda x: x.name):
            if obj.type != 'MESH':
                continue
            mesh = bpy.data.meshes.new_from_object(obj.evaluated_get(deps), preserve_all_data_layers=True, depsgraph=deps)
            mesh.transform(rotation @ obj.matrix_world)
            new = bpy.data.objects.new('HSAsset_' + obj.name, mesh)
            bpy.context.scene.collection.objects.link(new)
            staged.append(new)
        low, high = bounds(staged)
        extent = high - low
        if min(extent) <= 1e-8:
            raise ValueError('Degenerate asset bounds')
        scale = min(dims[i] / extent[i] for i in range(3))
        horizontal_center = (-(low.x + high.x) / 2, -(low.y + high.y) / 2)
        if preserve_horizontal_allocation:
            # Registered, source-scoped built-in allocation: don't recenter a
            # cupboard that deliberately leaves part of its scan box for a desk.
            scale=min(1, dims[0]/(2*max(abs(low.x),abs(high.x))),
                      dims[1]/(2*max(abs(low.y),abs(high.y))),dims[2]/extent.z)
            horizontal_center=(0,0)
        transform = (Matrix.Translation((0, 0, -dims[2] / 2))
                     @ Matrix.Diagonal((scale, scale, scale, 1))
                     @ Matrix.Translation((*horizontal_center, -low.z)))
        if preserve_source_placement:
            if preserve_horizontal_allocation or yaw_radians != 0:
                raise ValueError('Conflicting source placement policy')
            scale=1
            transform=Matrix.Translation((0,0,-dims[2]/2))
        for obj in staged:
            obj.data.transform(fit_frame @ transform)
            obj.parent = root
            obj.matrix_parent_inverse = Matrix.Identity(4)
            obj.matrix_basis = Matrix.Identity(4)
            obj['sourceObjectID'] = source_object_id
            obj['appearanceAssetDigest'] = digest
        bpy.context.view_layer.update()
        fitted_low, fitted_high = bounds(staged, (anchor @ fit_frame).inverted())
        tolerance = 1e-5
        if any(fitted_low[i] < -dims[i] / 2 - tolerance or fitted_high[i] > dims[i] / 2 + tolerance for i in range(3)):
            raise ValueError('Asset exceeded confirmed envelope')
        if not preserve_source_placement and abs(fitted_low.z + dims[2] / 2) > tolerance:
            raise ValueError('Asset lost floor contact')
        if root.matrix_world != anchor or mesh_snapshot(protected) != before:
            raise ValueError('Assembly changed protected scene geometry')
        if prepare_materials is not None:
            prepare_materials(staged)
            if root.matrix_world != anchor or mesh_snapshot(protected) != before:
                raise ValueError('Material preparation changed protected geometry')
    except Exception:
        for obj in set(staged) | (set(bpy.data.objects) - original_objects):
            if obj.name in bpy.data.objects:
                bpy.data.objects.remove(obj, do_unlink=True)
        raise
    removed_mesh_count = sum(o.type == 'MESH' for o in old_children)
    for obj in imported | old_children:
        bpy.data.objects.remove(obj, do_unlink=True)
    bpy.context.view_layer.update()
    assert mesh_snapshot(protected) == before
    return {
        'sourceObjectID': source_object_id, 'assetSHA256': digest,
        'uniformScale': scale, 'yawRadians': yaw_radians,
        'localEnvelope': list(dims), 'fittedBounds': [list(fitted_low), list(fitted_high)],
        'protectedMeshCount': len(before), 'protectedGeometryUnchanged': True,
        'anchorUnchanged': True, 'newMeshCount': len(staged),
        'removedMeshCount': removed_mesh_count,
        'automaticStyleSelection': False,
        'preservedHorizontalAllocation': preserve_horizontal_allocation,
        'preservedSourcePlacement': preserve_source_placement,
    }
