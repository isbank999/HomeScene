"""Offline Blender regression: declared slot isolation and GLB color survival."""
import json
import sys
from pathlib import Path
import bpy
import numpy as np
sys.path.insert(0, str(Path(__file__).resolve().parent))
from asset_finishes import apply_finishes, linear_color
from bounded_asset import mesh_snapshot

out = Path(sys.argv[sys.argv.index('--') + 1]).resolve()
out.mkdir(parents=True, exist_ok=True)
bpy.ops.wm.read_factory_settings(use_empty=True)
material = bpy.data.materials.new('Leather'); material.use_nodes = True
shader = material.node_tree.nodes['Principled BSDF']; shader.inputs['Roughness'].default_value = .63
image = bpy.data.images.new('Grain', width=2, height=2, float_buffer=True)
image.pixels[:] = [.2,.2,.2,1, .4,.4,.4,1, .6,.6,.6,1, .8,.8,.8,1]
node = material.node_tree.nodes.new('ShaderNodeTexImage'); node.image = image
material.node_tree.links.new(node.outputs['Color'], shader.inputs['Base Color'])
bpy.ops.mesh.primitive_cube_add(); chair = bpy.context.object; chair.name = 'Chair'
chair.data.materials.append(material)
bpy.ops.mesh.primitive_cube_add(location=(3,0,0)); other = bpy.context.object; other.name = 'Unchanged'
other.data.materials.append(material)
before = mesh_snapshot(bpy.context.scene.objects); pixels_before = list(image.pixels)
report = apply_finishes([chair], {'seat':{'color':'#A36532','material':'leather'}}, {'seat':['Leather']}, 'fixture')
assert mesh_snapshot(bpy.context.scene.objects) == before
assert other.data.materials[0] == material and list(image.pixels) == pixels_before
new = chair.data.materials[0]; shader = new.node_tree.nodes['Principled BSDF']
assert abs(shader.inputs['Roughness'].default_value - .63) < 1e-6
texture = shader.inputs['Base Color'].links[0].from_node.image
expected = np.array(texture.pixels[:]).reshape((-1,4))
assert expected[:,0].std() > .01
assert np.max(abs(expected[:,:3].mean(0)-linear_color('#A36532'))) < .006
try:
    apply_finishes([chair], {'seat':{'color':'#000000','material':'leather'}}, {'seat':['Missing']}, 'fixture')
    raise AssertionError('Missing material accepted')
except ValueError:
    pass
assert chair.data.materials[0] == new
bpy.ops.object.select_all(action='DESELECT'); chair.select_set(True)
bpy.ops.export_scene.gltf(filepath=str(out/'fixture.glb'), export_format='GLB', use_selection=True)
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=str(out/'fixture.glb'))
loaded = next(o for o in bpy.context.scene.objects if o.type == 'MESH')
shader = loaded.data.materials[0].node_tree.nodes['Principled BSDF']
image = shader.inputs['Base Color'].links[0].from_node.image
actual = np.array(image.pixels[:]).reshape((-1,4))
error = float(np.max(abs(actual-expected)))
assert error < .012, error
assert abs(shader.inputs['Roughness'].default_value - .63) < 1e-6
(out/'result.json').write_text(json.dumps({'geometryPreserved':True,'unselectedMaterialPreserved':True,
    'textureDetailPreserved':True,'roughnessPreserved':True,'missingSlotRejected':True,
    'GLBReimportColorMaxError':error,'finishes':report},indent=2))
print('ASSET_FINISH_CHECKS_PASSED', flush=True)
