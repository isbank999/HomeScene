"""Blender check: two finishes on a rotated shared wall keep the same mesh."""
import sys,math
from pathlib import Path
import bpy
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Service'))
sys.path.insert(0,str(Path(__file__).parent))
from scene_recipe import material_bindings
from surface_finishes import apply_wall_sides
bpy.ops.wm.read_factory_settings(use_empty=True)
r={'roomID':'test-room','materials':[]};plan={'rooms':[r]};wid='test-wall';photo={'id':'test-photo'}
r['materials'] += [dict(id='bathWall',color='#55575C',roughness=.49,metallic=0,texture='tile'),dict(id='paintSide',color='#EEEEEE',roughness=.8,metallic=0,texture='none')]
r['wallFinishes']=[dict(wallID=wid,side=s,material=m,referencePhotoIDs=[photo['id']]) for s,m in [('positive','bathWall'),('negative','paintSide')]]
bindings=material_bindings(plan)[r['roomID']];mats={name:bpy.data.materials.new(mid) for mid,name in bindings.items()}
bpy.ops.mesh.primitive_cube_add();wall=bpy.context.object;wall.rotation_euler.z=.73
wall['sourceRoomID']=r['roomID'];wall['sourceWallID']=wid
base=bpy.data.materials.new('original');wall.data.materials.append(base)
before=[tuple(v.co) for v in wall.data.vertices];rotation=tuple(wall.rotation_euler)
apply_wall_sides(plan,[wall],mats)
assert before==[tuple(v.co) for v in wall.data.vertices] and rotation==tuple(wall.rotation_euler)
counts={'bathWall':0,'paintSide':0,'original':0}
for face in wall.data.polygons:
 name=wall.data.materials[face.material_index].name;counts[name]+=1
 if face.normal.y<-.9:assert name=='bathWall'
 elif face.normal.y>.9:assert name=='paintSide'
 else:assert name=='original'
assert counts=={'bathWall':1,'paintSide':1,'original':4},counts
print('PASS: rotated wall opposite finishes, end/top faces unchanged, original mesh and transform retained')
import bmesh
for face in wall.data.polygons:face.material_index=0
wall['sourceAlongRange']=[0,2];wall['sourceWallLength']=2
r['wallFinishes']=r['wallFinishes'][:1];r['wallFinishes'][0]['coverage']=[.25,.75]
apply_wall_sides(plan,[wall],mats)
painted=0
for face in wall.data.polygons:
    name=wall.data.materials[face.material_index].name
    if face.normal.y<-.9 and -.5<face.center.x<.5:
        assert name=='bathWall';painted+=1
    else:assert name=='original'
assert painted>0
bm=bmesh.new();bm.from_mesh(wall.data)
assert abs(bm.calc_volume()-8)<1e-6 and all(e.is_manifold for e in bm.edges)
bm.free()
assert tuple(wall.rotation_euler)==rotation
for axis in range(3):
    assert min(v.co[axis] for v in wall.data.vertices)==-1 and max(v.co[axis] for v in wall.data.vertices)==1
assert wall.data.uv_layers.active is not None
print('PASS: bounded finish stops at both boundaries, closed volume and bounds retained, no paint on opposite/top/end faces')
