"""Approved whole-home export. No provider calls or supplied executable code."""
import hashlib,json,math,sys,time
from pathlib import Path
import bpy
from mathutils import Vector
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Service'))
sys.path.insert(0,str(Path(__file__).resolve().parent))
from contract import canonical,require,sha
from scene_recipe import compiler_digest,validate_scene,renderer_version,finish_audit
from source_geometry import floor_y
from scene_geometry import build_scene
from model_recipe import MAX_TRIANGLES
from photo_surface_geometry import add_scene_surfaces


def compile_home(packet,output):
    started=time.monotonic();source=packet['source'];plan=packet['recipe']
    validate_scene(plan,source)
    require(source['compilerDigest']==compiler_digest() and source['planDigest']==sha(canonical(plan)))
    require(source['approvalID'] and source['previewDigest'])
    geometry,records,roots,mats,_,structure,cells=build_scene(source,plan,output)
    photo_nodes,photo_audit=add_scene_surfaces(source,plan,geometry,output)
    out=geometry.OUT;scene=geometry.scene
    # Include evaluated slabs as real mesh geometry, just like furniture bevels.
    deps=bpy.context.evaluated_depsgraph_get()
    for o in structure+photo_nodes:
        mesh=bpy.data.meshes.new_from_object(o.evaluated_get(deps),preserve_all_data_layers=True,depsgraph=deps)
        o.modifiers.clear();o.data=mesh
    meshes=geometry.furniture+structure+photo_nodes
    triangles=0
    for o in meshes:o.data.calc_loop_triangles();triangles+=len(o.data.loop_triangles)
    require(0<triangles<=MAX_TRIANGLES,'整屋三角面超过交付上限。')
    geometry.progress('export',.55)
    for o in bpy.context.selected_objects:o.select_set(False)
    for o in meshes+roots:o.select_set(True)
    bpy.ops.wm.usd_export(filepath=str(out/'model.usdz'),selected_objects_only=True,export_materials=True,
        export_textures=True,export_animation=False,export_custom_properties=True,convert_world_material=False)
    bpy.ops.export_scene.gltf(filepath=str(out/'model.glb'),export_format='GLB',use_selection=True)
    for image in bpy.data.images:
        if image.has_data:image.pack()
    geometry.progress('render',.8)
    scene.render.engine='BLENDER_EEVEE_NEXT';scene.render.resolution_x=1400;scene.render.resolution_y=1100;scene.render.resolution_percentage=100
    scene.render.image_settings.file_format='PNG';scene.view_settings.view_transform='AgX'
    scene.world=bpy.data.worlds.new('Gentle daylight');scene.world.use_nodes=True
    scene.world.node_tree.nodes['Background'].inputs['Color'].default_value=(.82,.8,.76,1)
    scene.world.node_tree.nodes['Background'].inputs['Strength'].default_value=.65
    vertices=[Vector((p['x'],-p['z'],floor_y(r))) for r in source['layout']['rooms'] for p in r['plan']['vertices']]
    low=Vector([min(v[i] for v in vertices) for i in range(3)]);high=Vector([max(v[i] for v in vertices) for i in range(3)])
    center=(low+high)/2;span=max(high.x-low.x,high.y-low.y,1)
    for name,offset,power in [('Key',(-.35,-.45,1),span*span*65),('Fill',(.5,.2,.9),span*span*30)]:
        data=bpy.data.lights.new(name,'AREA');data.energy=power;data.shape='DISK';data.size=span
        light=bpy.data.objects.new(name,data);scene.collection.objects.link(light);light.location=center+Vector(offset)*span
        light.rotation_euler=(center-light.location).to_track_quat('-Z','Y').to_euler()
    c=bpy.data.cameras.new('Whole-home preview');camera=bpy.data.objects.new(c.name,c);scene.collection.objects.link(camera)
    camera.location=center+Vector((.25,-.65,1.4))*span
    camera.rotation_euler=(center-camera.location).to_track_quat('-Z','Y').to_euler()
    c.type='ORTHO';c.ortho_scale=span*1.35;scene.camera=camera
    scene.render.filepath=str(out/'preview.png');bpy.ops.render.render(write_still=True)
    bpy.ops.wm.save_as_mainfile(filepath=str(out/'source.blend'))
    files={p.name:{'bytes':p.stat().st_size,'digest':sha(p.read_bytes())} for p in out.iterdir() if p.suffix in ('.usdz','.glb','.blend','.png')}
    manifest={'version':1,'artifactKind':'whole-home','scope':'all-rooms','rendererVersion':renderer_version(plan),
        'compilerDigest':source['compilerDigest'],'planDigest':source['planDigest'],'recipeDigest':sha(canonical(plan)),
        'inputDigest':source['inputDigest'],'approvalID':source['approvalID'],'previewDigest':source['previewDigest'],
        'geometryObjects':len(meshes),'triangles':triangles,'packedImages':sum(i.packed_file is not None for i in bpy.data.images),
        'objects':records,'wallCells':cells,'floorRegions':finish_audit(plan,source),'structureNodes':[{'name':o.name,'roomID':o['sourceRoomID'],'role':o['structureRole']} for o in structure],
        'photoSurfaces':photo_audit,'photoNodes':[{'name':o.name,'roomID':o['sourceRoomID'],'surfaceID':o['sourceSurfaceID'],'photoID':o['sourcePhotoID'],'wallID':o['sourceWallID']} for o in photo_nodes],
        'rooms':[{'roomID':r['id'],'floorY':floor_y(r),'vertices':r['plan']['vertices'],'openings':r['plan']['openings']} for r in source['layout']['rooms']],
        'files':files,'blender':bpy.app.version_string,'seconds':time.monotonic()-started}
    (out/'manifest.json').write_bytes(canonical(manifest));geometry.progress('done',1)

if __name__=='__main__':
    args=sys.argv[sys.argv.index('--')+1:];compile_home(json.loads(Path(args[0]).read_bytes()),args[1])
