"""Place the authored chair into the retained room study; no app-store writes."""
import bpy,json,sys,math,time,hashlib
from pathlib import Path
from mathutils import Vector,Matrix

args=sys.argv[sys.argv.index('--')+1:]
room_file,chair_file,packet_file,out=map(lambda x:Path(x).resolve(),args[:4])
out.mkdir(parents=True,exist_ok=False);start=time.monotonic()
packet=json.loads(packet_file.read_bytes());source=packet['source']
rid='B1C2C987-AF74-4C53-9DEC-1083F7526092';sid='AEABBD74-8215-4177-8A28-D73071F476B0'
room=next(r for r in source['layout']['rooms'] if r['id']==rid)
source_object=next(o for o in room['sourceObjects'] if o['id']==sid)
definition=next(o for r in packet['plan']['rooms'] if r['roomID']==rid for o in r['objects'] if o['sourceID']==sid)
bpy.ops.wm.open_mainfile(filepath=str(room_file));scene=bpy.context.scene
root=next(o for o in scene.objects if o.get('sourceObjectID')==sid and o.type=='EMPTY')
def plain_properties(ob):
    return {k:v.to_list() if hasattr(v,'to_list') else v.to_dict() if hasattr(v,'to_dict') else v for k,v in ob.items()}
old_root_matrix=root.matrix_world.copy();old_properties=plain_properties(root)
for child in list(root.children_recursive):bpy.data.objects.remove(child,do_unlink=True)
before=set(scene.objects)
bpy.ops.import_scene.gltf(filepath=str(chair_file),import_pack_images=True)
imported=[o for o in scene.objects if o not in before]
deps=bpy.context.evaluated_depsgraph_get()
yaw=(-math.pi/2 if definition['sourceLongAxis']=='z' else 0)+(math.pi if definition['frontSign']==-1 else 0)
R=Matrix.Rotation(yaw,4,'Z');meshes=[];low=Vector((float('inf'),)*3);high=-low
for ob in imported:
    if ob.type!='MESH':continue
    mesh=bpy.data.meshes.new_from_object(ob.evaluated_get(deps),preserve_all_data_layers=True,depsgraph=deps)
    mesh.transform(R@ob.matrix_world)
    for v in mesh.vertices:
        for i in range(3):low[i]=min(low[i],v.co[i]);high[i]=max(high[i],v.co[i])
    meshes.append((ob.name,mesh))
extent=high-low;dims=source_object['dimensions']
scale=min(dims[0]/extent.x,dims[2]/extent.y)
N=Matrix.Translation((0,0,-dims[1]/2))@Matrix.Diagonal((scale,scale,scale,1))@Matrix.Translation((-(high.x+low.x)/2,-(high.y+low.y)/2,-low.z))
for ob in imported:bpy.data.objects.remove(ob,do_unlink=True)
count=0;triangles=0
for name,mesh in meshes:
    mesh.transform(N);mesh.update();mesh.calc_loop_triangles();triangles+=len(mesh.loop_triangles)
    ob=bpy.data.objects.new('Appearance chair '+name,mesh);scene.collection.objects.link(ob);ob.parent=root;count+=1
assert all(abs(root.matrix_world[r][c]-old_root_matrix[r][c])<1e-7 for r in range(4) for c in range(4))
assert plain_properties(root)==old_properties
for image in bpy.data.images:
    if image.has_data and not image.packed_file:image.pack()
scene.render.engine='CYCLES';scene.cycles.device='CPU';scene.cycles.samples=32;scene.cycles.use_denoising=True
scene.render.threads_mode='FIXED';scene.render.threads=6
scene.render.resolution_x=1200;scene.render.resolution_y=900;scene.render.resolution_percentage=100
floor=root.matrix_world.translation.z-dims[1]/2
target=Vector((1.05,-1.12,floor+1.14));camera=scene.camera
for name,offset in [('reference-corner',(2.8,5.4,3.1)),('reverse-corner',(-.7,5.8,3.4))]:
    camera.location=target+Vector(offset);camera.rotation_euler=(target-camera.location).to_track_quat('-Z','Y').to_euler();camera.data.ortho_scale=4.35
    scene.render.filepath=str(out/(name+'.png'));bpy.ops.render.render(write_still=True)
bpy.ops.wm.save_as_mainfile(filepath=str(out/'room-study.blend'))
report=dict(scope='authored-appearance-in-retained-room-study',actualBlenderRender=True,automaticPhotoTo3D=False,
    adopted=False,userApproved=False,visualAcceptance=False,homeKitWrites=0,externalCalls=0,
    sourceInputDigest=source['inputDigest'],sourceObjectID=sid,sourceRootUnchanged=True,
    chairGeometryObjects=count,chairTriangles=triangles,uniformScale=scale,heightCompressedToScan=False,
    sourceRoomStudySHA256=hashlib.sha256(room_file.read_bytes()).hexdigest(),
    chairGLBSHA256=hashlib.sha256(chair_file.read_bytes()).hexdigest(),seconds=time.monotonic()-start,
    remaining=['automatic photo-to-3D trial','same-room automatic reference/feature mapping','full-home appearance','iPhone rendering and adoption'])
(out/'study.json').write_text(json.dumps(report,indent=2));print(json.dumps(report),flush=True)
