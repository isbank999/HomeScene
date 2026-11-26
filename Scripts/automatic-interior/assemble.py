from pathlib import Path
import sys,json,os
config=json.loads(Path(os.environ['HS_INTERIOR_RUN']).read_bytes())
out=Path(config['output']); r=Path(__file__).resolve().parents[2];sys.path.insert(0,str(r/'Service'));sys.path.insert(0,str(r/'Scripts/Blender'))
lib=Path(config['library']);vdir=Path(config['views']);modeldir=Path(config['model'])
read=lambda p:json.loads(Path(p).read_bytes())
import bpy,base64
from mathutils import Matrix
from bounded_asset import replace_furniture
data=read(out/'selected.json');catalog=read(lib/'bounded-catalog-v1.json')
layout=json.loads(base64.b64decode(read(config['submission'])['layoutData']));rooms={o['id']:room['id'] for room in layout['rooms'] for o in room['sourceObjects']}
import runpy
derive=runpy.run_path(str(r/'Scripts/Blender/fit-general-furniture.py'))['derive']
objs=[v['object'] for v in data['rows']]
derived={}
for idx,row in enumerate(data['rows']):
 if 'selected' not in row:continue
 o_id=row['object']['id'];a=catalog[row['selected']]; dest=out/f'fit-{idx}.glb'
 info=derive(row['object'],[v for v in objs if rooms[v['id']]==rooms[o_id]],lib/'Models'/(a['sha256']+'.glb'),a,dest)
 if info:derived[idx]=info
(out/'derived.json').write_text(json.dumps(derived,indent=2))
bpy.ops.wm.open_mainfile(filepath=str(Path(config['shell'])))
reports=[]
for i,row in enumerate(data['rows']):
 if 'selected' not in row:continue
 o=row['object'];asset=catalog[row['selected']];d=o['dimensions'];t=o['transform'];root=bpy.data.objects.get(config['anchors'].get(o['id'],''))
 if root is None:
  reports.append(dict(sourceObjectID=o['id'],status='no-separate-source-anchor-kept-unchanged'));continue
 world=Matrix(((t[0],-t[8],t[4],t[12]),(-t[2],t[10],-t[6],-t[14]),(t[1],-t[9],t[5],t[13]),(0,0,0,1)))
 assert root.get("sourceObjectID") in (None,o["id"]) and root.type=="EMPTY"
 root["sourceObjectID"]=o["id"]
 rep=replace_furniture(root,(out/f'fit-{i}.glb') if i in derived else lib/'Models'/(asset['sha256']+'.glb'),dimensions_xyz=(d[0],d[2],d[1]),yaw_radians=0,expected_sha256=derived.get(i,asset)['sha256'],preserve_source_placement=i in derived,source_object_id=o['id'],fit_frame=root.matrix_world.inverted()@world)
 rgb=row['approxRGB']
 if rgb:
  # Body only; preserve secondary authored parts. Projected colour is a hypothesis.
  role={'bed':'bedding','storage':'cabinet_front','chair':'seat','table':'tabletop'}[o['category']]
  mats=asset['finishBindings'].get(role,[]);changed={}
  for child in root.children_recursive:
   for slot in child.material_slots:
    m=slot.material
    if m and any(m.name==n or m.name.startswith(n+'.') for n in mats):
     if m.name not in changed:
      m2=m.copy();m2.node_tree.nodes.get('Principled BSDF').inputs['Base Color'].default_value=tuple((v/255)**2.2 for v in rgb)+(1,);changed[m.name]=m2
     slot.material=changed[m.name]
  rep['tintedSlots']=list(changed)
 reports.append(rep)
(out/'assembly.json').write_text(json.dumps(reports,indent=2))
bpy.ops.wm.save_as_mainfile(filepath=str(out/'assembled.blend'))
