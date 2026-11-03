"""Export an independently authored visual study, never a user-approved asset."""
import bpy,json,sys,hashlib,time
from pathlib import Path
start=time.monotonic();args=sys.argv[sys.argv.index('--')+1:];folder=Path(args[0]).resolve();out=folder/'assets';out.mkdir(exist_ok=True)
bpy.ops.wm.open_mainfile(filepath=str(folder/'study.blend'))
scene=bpy.context.scene;deps=bpy.context.evaluated_depsgraph_get()
originals=list(scene.objects);export=[];names=[];triangles=0
for old in originals:
    if old.type not in ('MESH','CURVE') or old.hide_render or old.name=='Studio ground':continue
    mesh=bpy.data.meshes.new_from_object(old.evaluated_get(deps),preserve_all_data_layers=True,depsgraph=deps)
    o=bpy.data.objects.new('study_'+old.name,mesh);scene.collection.objects.link(o);o.matrix_world=old.matrix_world.copy()
    parent=old
    while parent:
        for key in ('sourceObjectID','sourceRoomID','structureRole','sourceWallID'):
            if parent.get(key) is not None:o[key]=parent[key]
        parent=parent.parent
    mesh.calc_loop_triangles();triangles+=len(mesh.loop_triangles);export.append(o);names.append(o.name)
for old in originals:old.select_set(False)
for o in export:o.select_set(True)
bpy.context.view_layer.objects.active=export[0]
bpy.ops.wm.usd_export(filepath=str(out/'visual-study.usdz'),selected_objects_only=True,export_materials=True,export_textures=True,export_animation=False,export_custom_properties=True,convert_world_material=False)
bpy.ops.export_scene.gltf(filepath=str(out/'visual-study.glb'),export_format='GLB',use_selection=True,export_animations=False)
report={'version':1,'scope':'visual-study-only','userApproved':False,'adoptable':False,'aiGenerated':False,
 'sourceBlendDigest':hashlib.sha256((folder/'study.blend').read_bytes()).hexdigest(),
 'geometryObjects':len(export),'triangles':triangles,'meshNames':names,
 'files':{p.name:{'bytes':p.stat().st_size,'digest':hashlib.sha256(p.read_bytes()).hexdigest()} for p in out.iterdir() if p.suffix in ('.glb','.usdz')},
 'cutaway':True,'cameraFacingWallsOmitted':True,'homeKitWrites':0,'externalCalls':0,'seconds':time.monotonic()-start}
(out/'export.json').write_text(json.dumps(report,indent=2,ensure_ascii=False));print(json.dumps({k:v for k,v in report.items() if k!='meshNames'}),flush=True)
