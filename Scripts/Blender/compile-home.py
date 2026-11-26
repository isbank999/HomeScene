"""Approved whole-home export. No provider calls or supplied executable code."""
import hashlib,json,math,sys,time
from pathlib import Path
import bpy
from mathutils import Vector
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Service'))
sys.path.insert(0,str(Path(__file__).resolve().parent))
from contract import canonical,require,sha
from scene_recipe import compiler_digest,validate_scene,renderer_version,finish_audit,wall_finish_audit
from source_geometry import floor_y
from scene_geometry import build_scene
from model_recipe import MAX_TRIANGLES
from photo_surface_geometry import add_scene_surfaces
from scene_material_assets import audit as material_audit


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
    meshes=geometry.furniture+structure+photo_nodes+getattr(geometry,'displayFixtures',[])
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
    from scene_look import prepare
    camera_record,cuts,selection,hidden,caps=prepare(source,plan,geometry,records,roots,structure,cells,photo_nodes)
    scene.render.filepath=str(out/'preview.png');bpy.ops.render.render(write_still=True)
    if hidden or caps:
        from preview_presentation import restore
        restore(hidden,caps)
    bpy.ops.wm.save_as_mainfile(filepath=str(out/'source.blend'))
    files={p.name:{'bytes':p.stat().st_size,'digest':sha(p.read_bytes())} for p in out.iterdir() if p.suffix in ('.usdz','.glb','.blend','.png')}
    manifest={'version':1,'artifactKind':'whole-home','scope':'all-rooms','rendererVersion':renderer_version(plan),
        'compilerDigest':source['compilerDigest'],'planDigest':source['planDigest'],'recipeDigest':sha(canonical(plan)),
        'inputDigest':source['inputDigest'],'approvalID':source['approvalID'],'previewDigest':source['previewDigest'],
        'geometryObjects':len(meshes),'triangles':triangles,'packedImages':sum(i.packed_file is not None for i in bpy.data.images),
        'camera':camera_record,'cutawayWalls':cuts,'objects':records,'wallCells':cells,'floorRegions':finish_audit(plan,source),'structureNodes':[{'name':o.name,'roomID':o['sourceRoomID'],'role':o['structureRole']} for o in structure],
        'photoSurfaces':photo_audit,'photoMaterials':material_audit(source.get('materialAssets',[])),
        'wallFinishes':wall_finish_audit(plan,source),
        'builtInRecesses':getattr(geometry,'builtInRecesses',[]),
        'boundedAppearance':getattr(geometry,'boundedAppearance',None),
        'wallColorEvidence':source.get('wallColorEvidence',[]),
        'windowAppearance':getattr(geometry,'windowAppearance',[]),
        'photoNodes':[{'name':o.name,'roomID':o['sourceRoomID'],'surfaceID':o['sourceSurfaceID'],'photoID':o['sourcePhotoID'],'wallID':o['sourceWallID']} for o in photo_nodes],
        'windowFixtures':[{'name':o.name,'roomID':o['sourceRoomID'],'wallID':o['sourceWallID'],'openingID':o['sourceOpeningID']} for o in getattr(geometry,'displayFixtures',[])],
        'rooms':[{'roomID':r['id'],'floorY':floor_y(r),'vertices':r['plan']['vertices'],'openings':r['plan']['openings']} for r in source['layout']['rooms']],
        'files':files,'blender':bpy.app.version_string,'seconds':time.monotonic()-started}
    (out/'manifest.json').write_bytes(canonical(manifest));geometry.progress('done',1)

if __name__=='__main__':
    args=sys.argv[sys.argv.index('--')+1:];compile_home(json.loads(Path(args[0]).read_bytes()),args[1])
