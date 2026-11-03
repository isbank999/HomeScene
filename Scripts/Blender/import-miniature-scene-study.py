"""Import one composite room/home GLB; no furniture identity or adoption gate."""
import bpy,json,sys,math,time,hashlib
from pathlib import Path
from mathutils import Vector,Matrix
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Service'))
from contract import require
from generated_asset import inspect_glb

args=sys.argv[sys.argv.index('--')+1:];input_dir=Path(args[0]).resolve();out=Path(args[1]).resolve()
out.mkdir(parents=True,exist_ok=False);start=time.monotonic()
packet=json.loads((input_dir/'placement.json').read_bytes());data=(input_dir/'asset.glb').read_bytes()
require(packet.get('version')=='miniature-scene-study-v1' and packet.get('adoptable') is False)
require(packet['asset']==inspect_glb(data) and packet['generationUnit'] in ('room','home'))
require(packet['requiresSeparateFurnitureMeshes'] is False and packet['requiresFurnitureSourceIDs'] is False)
require(packet['scalePolicy']=='uniform-fit-scene-footprint' and packet['heightPolicy']=='preserve-generated-proportions')
bpy.ops.wm.read_factory_settings(use_empty=True);scene=bpy.context.scene;scene.unit_settings.system='METRIC'
bpy.ops.import_scene.gltf(filepath=str(input_dir/'asset.glb'),import_pack_images=True)
original=list(scene.objects);deps=bpy.context.evaluated_depsgraph_get()
R=Matrix.Rotation(math.radians(packet['canonicalYawDegrees']),4,'Z')
low=Vector((float('inf'),)*3);high=-low;meshes=[];triangles=0
for ob in original:
    if ob.type!='MESH':continue
    mesh=bpy.data.meshes.new_from_object(ob.evaluated_get(deps),preserve_all_data_layers=True,depsgraph=deps)
    mesh.transform(R@ob.matrix_world);mesh.calc_loop_triangles();triangles+=len(mesh.loop_triangles)
    for v in mesh.vertices:
        require(all(math.isfinite(x) for x in v.co))
        for i in range(3):low[i]=min(low[i],v.co[i]);high[i]=max(high[i],v.co[i])
    meshes.append((ob.name,mesh))
extent=high-low;require(meshes and min(extent)>.001 and triangles<=1_000_000)
footprint=packet['approximateFootprintXZ'];scale=min(footprint[0]/extent.x,footprint[1]/extent.y)
require(math.isfinite(scale) and .00001<scale<10000)
N=Matrix.Diagonal((scale,scale,scale,1))@Matrix.Translation((-(low.x+high.x)/2,-(low.y+high.y)/2,-low.z))
for ob in original:bpy.data.objects.remove(ob,do_unlink=True)
root_name=('room_scene_'+packet['roomIDs'][0] if packet['generationUnit']=='room' else 'home_scene_'+packet['layoutID']).replace('-','')
root=bpy.data.objects.new(root_name,None);scene.collection.objects.link(root)
x,y,z=packet['anchorYUp'];root.location=(x,-z,y)
root['generationUnit']=packet['generationUnit'];root['sourceLayoutID']=packet['layoutID']
root['sourceRoomIDs']=json.dumps(packet['roomIDs']);root['independentLightBindings']=True;root['studyOnly']=True
objects=[]
for name,mesh in meshes:
    mesh.transform(N);mesh.update();ob=bpy.data.objects.new('scene_mesh_'+name,mesh);scene.collection.objects.link(ob);ob.parent=root;objects.append(ob)
bpy.context.view_layer.update()
for ob in objects+[root]:ob.select_set(True)
bpy.context.view_layer.objects.active=objects[0]
bpy.ops.wm.usd_export(filepath=str(out/'model.usdz'),selected_objects_only=True,export_materials=True,export_textures=True,export_animation=False,export_custom_properties=True)
bpy.ops.export_scene.gltf(filepath=str(out/'model.glb'),export_format='GLB',use_selection=True,export_animations=False)
for image in bpy.data.images:
    if image.has_data and not image.packed_file:image.pack()
bpy.ops.wm.save_as_mainfile(filepath=str(out/'scene-study.blend'))
report={**packet,'rootName':root_name,'geometryObjects':len(objects),'triangles':triangles,
    'actualGeometryEvaluated':True,'uniformScale':scale,'localExtentsZUp':list(extent*scale),
    'sourceFurnitureCountNotUsedAsImportGate':True,'separateFurnitureFilesRequired':False,
    'geometryAndLayoutFidelityVerified':False,'wholeHomeComplete':False,
    'exportSHA256':{f.name:hashlib.sha256(f.read_bytes()).hexdigest() for f in out.iterdir() if f.suffix in ('.glb','.usdz')},
    'seconds':time.monotonic()-start}
(out/'manifest.json').write_text(json.dumps(report,indent=2));print(json.dumps({k:v for k,v in report.items() if k not in ('asset','scanFloorYByRoom')}),flush=True)
