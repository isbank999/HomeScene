"""Run with Blender --background --python; no household data or API calls."""
import sys
from pathlib import Path
import bpy
import numpy as np
sys.path.insert(0, str(Path(__file__).parent))
from repeating_surface import floor_repeat

bpy.ops.wm.read_factory_settings(use_empty=True)
image = bpy.data.images.new('asymmetric-photo', width=32, height=32, alpha=True)
source = np.random.default_rng(12).uniform(.1, .8, (32, 32, 4)).astype(np.float32)
source[:, :, 3] = 1
image.pixels.foreach_set(source.ravel())
original_pixels = np.array(image.pixels[:])
mat = bpy.data.materials.new('shared'); mat.use_nodes = True
node = mat.node_tree.nodes.new('ShaderNodeTexImage'); node.image = image
mat.node_tree.links.new(node.outputs['Color'], mat.node_tree.nodes['Principled BSDF'].inputs['Base Color'])
objects = []
for role in ('floor', 'furniture'):
    mesh = bpy.data.meshes.new(role)
    mesh.from_pydata([(0,0,0),(2,0,0),(2,2,0),(0,2,0)], [], [(0,1,2),(0,2,3)])
    mesh.update(); uv = mesh.uv_layers.new()
    for loop in mesh.loops:
        v = mesh.vertices[loop.vertex_index].co
        uv.data[loop.index].uv = (v.x, v.y)
    obj = bpy.data.objects.new(role, mesh); bpy.context.collection.objects.link(obj)
    obj['structureRole'] = role; mesh.materials.append(mat); objects.append(obj)
positions = [[tuple(v.co) for v in o.data.vertices] for o in objects]
result = floor_repeat(mat, image, objects)
actual = np.array(result.pixels[:]).reshape(64, 64, 4)
assert np.max(np.abs(actual[:32,:32] - source)) < .005
assert np.array_equal(actual[0], actual[-1])
assert np.array_equal(actual[:,0], actual[:,-1])
assert np.array_equal(actual[31], actual[32])
assert np.array_equal(actual[:,31], actual[:,32])
assert np.array_equal(np.array(image.pixels[:]), original_pixels)
assert objects[1].data.materials[0] == mat and node.image == image
assert positions == [[tuple(v.co) for v in o.data.vertices] for o in objects]
for floor_loop, furniture_loop in zip(objects[0].data.uv_layers.active.data, objects[1].data.uv_layers.active.data):
    assert (floor_loop.uv * 2 - furniture_loop.uv).length < 1e-7
assert result.packed_file is not None
print('PASS: continuous outer/internal edges, original pixels, furniture isolation, geometry, physical UV scale, packed image')
