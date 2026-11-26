from pathlib import Path
import sys,json,os
config=json.loads(Path(os.environ['HS_INTERIOR_RUN']).read_bytes())
out=Path(config['output']); r=Path(__file__).resolve().parents[2];sys.path.insert(0,str(r/'Service'));sys.path.insert(0,str(r/'Scripts/Blender'))
lib=Path(config['library']);vdir=Path(config['views']);modeldir=Path(config['model'])
read=lambda p:json.loads(Path(p).read_bytes())
import bpy
from mathutils import Vector
bpy.ops.wm.open_mainfile(filepath=str(out/'assembled.blend'))
from bounded_asset import mesh_snapshot
before=mesh_snapshot(bpy.context.scene.objects);changed=[]
for rec in json.loads((out/'atlas.json').read_bytes()):
 if 'tileMetres' not in rec:continue
 o=rec['object']; t=o['transform']; ax=Vector((t[0],-t[2],t[1]));up=Vector((t[4],-t[6],t[5]));sx,sy=rec['tileMetres']
 image=bpy.data.images.load(str(out/(rec['key']+'-grain.png')));image.pack();mats={}
 for obj in bpy.context.scene.objects:
  if obj.type!='MESH' or obj.get('sourceObjectID')!=o['id']:continue
  for slot in obj.material_slots:
   m=slot.material
   if not m or not m.name.startswith('HSPart_cabinet_front_'):continue
   if m.name not in mats:
    mat=m.copy();node=mat.node_tree.nodes.new('ShaderNodeTexImage');node.image=image;mat.node_tree.links.new(node.outputs['Color'],mat.node_tree.nodes['Principled BSDF'].inputs['Base Color']);mats[m.name]=mat
   slot.material=mats[m.name];uv=obj.data.uv_layers.active or obj.data.uv_layers.new()
   for loop in obj.data.loops:
    p=obj.matrix_world@obj.data.vertices[loop.vertex_index].co;uv.data[loop.index].uv=(p.dot(ax)/sx,p.dot(up)/sy)
   changed.append(obj.name)
for rec in json.loads((out/'atlas.json').read_bytes()):
 for obj in bpy.context.scene.objects:
  if obj.type!='MESH' or obj.get('sourceObjectID')!=rec['object']['id']:continue
  for slot in obj.material_slots:
   if not slot.material or not slot.material.name.startswith('HSPart_frame_'):continue
   mat=slot.material.copy();mat.name='DisplayOnly_Unobserved_Carcass';mat['appearanceSource']='coordinated-with-door-not-observed'
   col=tuple(((c/255+.055)/1.055)**2.4 if c/255>.04045 else c/255/12.92 for c in rec['rgb'])+(1,)
   node=mat.node_tree.nodes['Principled BSDF'];assert not node.inputs['Base Color'].is_linked
   node.inputs['Base Color'].default_value=col;mat.diffuse_color=col;slot.material=mat;changed.append(obj.name)
assert before==mesh_snapshot(bpy.context.scene.objects)
(out/'check.json').write_text(json.dumps(dict(changed=changed,meshes=len(before),observedShellMaterial=False,source='display-only coordination'),indent=2))
bpy.ops.wm.save_as_mainfile(filepath=str(out/'automatic.blend'))
bpy.ops.object.select_all(action='DESELECT')
for ob in bpy.context.scene.objects:
 if ob.type=='MESH' and not ob.hide_render:ob.select_set(True)
bpy.ops.export_scene.gltf(filepath=str(out/'automatic.glb'),export_format='GLB',use_selection=True,export_apply=True,export_cameras=False,export_lights=False)
