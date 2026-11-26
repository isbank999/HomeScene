"""Blender integration test: --python test-bounded-asset.py -- OUTPUT_DIRECTORY."""
import hashlib
import json
import sys
from pathlib import Path
import bpy
from mathutils import Matrix

sys.path.insert(0, str(Path(__file__).resolve().parent))
import bounded_asset as assembly
from portable_material import tinted_copy

out = Path(sys.argv[sys.argv.index('--') + 1]).resolve()
out.mkdir(parents=True, exist_ok=True)
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.mesh.primitive_cube_add()
asset = out / 'fixture.glb'
bpy.ops.export_scene.gltf(filepath=str(asset), export_format='GLB')
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.mesh.primitive_cube_add(location=(4, 2, 1))
wall = bpy.context.object
wall.name = 'Protected curved-or-straight mesh'
root = bpy.data.objects.new('Legacy anchor', None)
bpy.context.scene.collection.objects.link(root)
root['sourceObjectID'] = 'test-chair'
root.matrix_world = Matrix.Translation((1, 2, 3)) @ Matrix.Rotation(.7, 4, 'Z') @ Matrix.Diagonal((2, 3, 4, 1))
bpy.ops.mesh.primitive_cube_add()
old = bpy.context.object
old.parent = root
before = assembly.mesh_snapshot(bpy.context.scene.objects)
settings = dict(dimensions_xyz=(.8, .6, 1.2), yaw_radians=.3,
                expected_sha256=hashlib.sha256(asset.read_bytes()).hexdigest(),
                source_object_id='test-chair', fit_frame=Matrix.Diagonal((.5, 1/3, .25, 1)))
checks = []
for label, changes in [('digest', {'expected_sha256': 'bad'}),
                       ('envelope', {'dimensions_xyz': (1, 0, 1)}),
                       ('identity', {'source_object_id': 'other'}),
                       ('singular-frame', {'fit_frame': Matrix.Diagonal((0, 1, 1, 1))})]:
    try:
        assembly.replace_furniture(root, asset, **(settings | changes))
        raise AssertionError('Invalid input accepted: ' + label)
    except ValueError:
        pass
    assert assembly.mesh_snapshot(bpy.context.scene.objects) == before
    checks.append(label)
real_bounds = assembly.bounds
def fail_after_import(*args, **kwargs):
    raise ValueError('Injected staging failure')
assembly.bounds = fail_after_import
try:
    assembly.replace_furniture(root, asset, **settings)
    raise AssertionError('Staging failure ignored')
except ValueError:
    pass
finally:
    assembly.bounds = real_bounds
assert assembly.mesh_snapshot(bpy.context.scene.objects) == before
assert old in root.children[:]
checks.append('staging-rollback')
def fail_materials(objects):
    raise ValueError('Injected unsupported material slot')
try:
    assembly.replace_furniture(root, asset, **settings, prepare_materials=fail_materials)
    raise AssertionError('Material failure ignored')
except ValueError:
    pass
assert assembly.mesh_snapshot(bpy.context.scene.objects) == before
assert old in root.children[:]
checks.append('material-preparation-rollback')
result = assembly.replace_furniture(root, asset, **settings)
assert result['anchorUnchanged'] and result['protectedGeometryUnchanged']
assert result['removedMeshCount'] == 1 and result['newMeshCount'] == 1
checks.append('scaled-rotated-anchor-fit')

# Bake legacy multiply/add to a portable texture without mutating its input.
material = bpy.data.materials.new('Test'); material.use_nodes = True
nodes = material.node_tree.nodes
image = bpy.data.images.new('Original', width=2, height=2, float_buffer=True)
image.pixels[:] = [.4, .5, .6, 1] * 4
node = nodes.new('ShaderNodeTexImage'); node.image = image
math_node = nodes.new('ShaderNodeVectorMath'); math_node.operation = 'MULTIPLY_ADD'
math_node.inputs[1].default_value = (.5, .5, .5)
math_node.inputs[2].default_value = (.1, .1, .1)
material.node_tree.links.new(node.outputs['Color'], math_node.inputs[0])
material.node_tree.links.new(math_node.outputs[0], nodes['Principled BSDF'].inputs['Base Color'])
copy = tinted_copy(material, (.5, .5, .5), 'Portable')
color = copy.node_tree.nodes['Principled BSDF'].inputs['Base Color']
assert color.links[0].from_node.type == 'TEX_IMAGE'
pixels = color.links[0].from_node.image.pixels[:4]
assert max(abs(a-b) for a,b in zip(pixels, (.15, .175, .2, 1))) < .006, pixels
assert abs(image.pixels[0] - .4) < 1e-5
checks.append('portable-material-and-source-preservation')
(out / 'checks.json').write_text(json.dumps({'passed': checks, 'result': result}, indent=2))
print('BOUNDED_ASSET_CHECKS_PASSED', len(checks), flush=True)
