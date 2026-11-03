"""Review a real embedded GLB asset in its source frame. No user-store writes."""
import bpy,json,sys,math,time,hashlib
from pathlib import Path
from mathutils import Vector,Matrix
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Service'))
from contract import canonical,require,sha
from generated_asset import inspect_glb

start=time.monotonic();args=sys.argv[sys.argv.index('--')+1:];root=Path(args[0]).resolve();out=Path(args[1]).resolve();out.mkdir(exist_ok=False)
p=json.loads((root/'placement.json').read_bytes());data=(root/'asset.glb').read_bytes();audit=inspect_glb(data)
require(p['version']=='generated-asset-study-v1' and p['asset']==audit and p['adoptable'] is False)
require(p['scalePolicy']=='uniform-fit-footprint' and p['heightPolicy']=='preserve-generated-proportions')
bpy.ops.wm.read_factory_settings(use_empty=True);scene=bpy.context.scene;scene.unit_settings.system='METRIC'
bpy.ops.import_scene.gltf(filepath=str(root/'asset.glb'),import_pack_images=True)
originals=list(scene.objects);deps=bpy.context.evaluated_depsgraph_get();R=Matrix.Rotation(math.radians(p['canonicalYawDegrees']),4,'Z')
lo=Vector((float('inf'),)*3);hi=-lo;meshes=[];triangles=0
for o in originals:
    if o.type!='MESH':continue
    mesh=bpy.data.meshes.new_from_object(o.evaluated_get(deps),preserve_all_data_layers=True,depsgraph=deps)
    mesh.transform(R@o.matrix_world)
    mesh.calc_loop_triangles();triangles+=len(mesh.loop_triangles);meshes.append((o.name,mesh))
    for v in mesh.vertices:
        require(all(math.isfinite(x) for x in v.co),'生成模型顶点无效。')
        for i in range(3):lo[i]=min(lo[i],v.co[i]);hi[i]=max(hi[i],v.co[i])
require(meshes and 1<=triangles<=1_000_000 and min(hi-lo)>.001,'生成模型没有可用的立体几何。')
target=Vector((p['sourceDimensions'][0],p['sourceDimensions'][2],p['sourceDimensions'][1]));extent=hi-lo
scale=min(target.x/extent.x,target.y/extent.y)
require(math.isfinite(scale) and .00001<scale<10000)
N=Matrix.Translation((0,0,-target.z/2))@Matrix.Diagonal((scale,scale,scale,1))@Matrix.Translation((-(lo.x+hi.x)/2,-(lo.y+hi.y)/2,-lo.z))
for o in originals:bpy.data.objects.remove(o,do_unlink=True)
B=Matrix(((1,0,0,0),(0,0,-1,0),(0,1,0,0),(0,0,0,1)));t=p['sourceTransformYUp'];T=Matrix([[t[c*4+r] for c in range(4)] for r in range(4)])
parent=bpy.data.objects.new('source_'+p['roomID'].replace('-','')+'_'+p['sourceID'].replace('-',''),None);scene.collection.objects.link(parent);parent.matrix_world=B@T@B.transposed()
parent['sourceObjectID']=p['sourceID'];parent['sourceRoomID']=p['roomID'];parent['sourceTransformYUp']=t;parent['studyOnly']=True
objects=[]
for name,mesh in meshes:
    mesh.transform(N);mesh.update();o=bpy.data.objects.new('generated_'+name,mesh);scene.collection.objects.link(o);o.parent=parent;objects.append(o)
bpy.context.view_layer.update()
for o in objects+[parent]:o.select_set(True)
bpy.context.view_layer.objects.active=objects[0]
bpy.ops.wm.usd_export(filepath=str(out/'model.usdz'),selected_objects_only=True,export_materials=True,export_textures=True,export_animation=False,export_custom_properties=True)
bpy.ops.export_scene.gltf(filepath=str(out/'model.glb'),export_format='GLB',use_selection=True,export_animations=False)
for image in bpy.data.images:
    if image.has_data and not image.packed_file:image.pack()
# Studio support is only for review renders, never part of the exported asset.
points=[o.matrix_world@v.co for o in objects for v in o.data.vertices]
low=Vector([min(v[i] for v in points) for i in range(3)]);high=Vector([max(v[i] for v in points) for i in range(3)]);center=(low+high)/2;span=max(high-low)
bpy.ops.mesh.primitive_plane_add(size=200,location=(center.x,center.y,low.z-.003));floor=bpy.context.object
material=bpy.data.materials.new('Cream studio');material.diffuse_color=(.72,.68,.61,1);floor.data.materials.append(material)
scene.world=bpy.data.worlds.new('Studio world');scene.world.use_nodes=True;scene.world.node_tree.nodes['Background'].inputs[0].default_value=(.8,.83,.88,1);scene.world.node_tree.nodes['Background'].inputs[1].default_value=.35
for name,offset,energy,size in [('Key',(-3,-4,5),550,4),('Fill',(3,-1,3),250,4),('Rim',(0,4,4),350,3)]:
    light=bpy.data.lights.new(name,'AREA');light.energy=energy;light.shape='DISK';light.size=size;o=bpy.data.objects.new(name,light);scene.collection.objects.link(o);o.location=center+Vector(offset);o.rotation_euler=(center-o.location).to_track_quat('-Z','Y').to_euler()
scene.render.engine='CYCLES';scene.cycles.samples=24;scene.cycles.use_denoising=True;scene.render.resolution_x=900;scene.render.resolution_y=900;scene.render.resolution_percentage=100;scene.render.image_settings.file_format='PNG';scene.view_settings.view_transform='AgX'
camdata=bpy.data.cameras.new('Review');cam=bpy.data.objects.new('Review',camdata);scene.collection.objects.link(cam);scene.camera=cam;camdata.type='ORTHO';camdata.ortho_scale=span*1.35
if '--skip-render' not in args:
    for name,offset in [('front',(3,-5,2.5)),('side',(-5,-1,2.5)),('back',(-3,5,2.5))]:
        cam.location=center+Vector(offset)*max(span,1)/2;cam.rotation_euler=(center-cam.location).to_track_quat('-Z','Y').to_euler();scene.render.filepath=str(out/(name+'.png'));bpy.ops.render.render(write_still=True)
bpy.ops.wm.save_as_mainfile(filepath=str(out/'source.blend'))
manifest={**p,'rootName':parent.name,'geometryObjects':len(objects),'triangles':triangles,'actualGeometryEvaluated':True,'uniformScale':scale,
          'localExtentsZUp':list(extent*scale),'worldMinimumZUp':list(low),'worldMaximumZUp':list(high),
          'packedImages':sum(i.packed_file is not None for i in bpy.data.images),'seconds':time.monotonic()-start,
          'files':{f.name:{'bytes':f.stat().st_size,'digest':sha(f.read_bytes())} for f in out.iterdir() if f.suffix in ('.glb','.usdz','.png','.blend')}}
(out/'manifest.json').write_bytes(canonical(manifest));print(json.dumps({k:v for k,v in manifest.items() if k not in ('asset','files')}),flush=True)
