"""Migrate a retained model's tall partition tops to its accepted room ceiling.

No photographs, inference, floor-plan edits or furniture changes. Legacy mesh
names are accepted only with a known room index; new exports use source tags.
"""
import json,re,sys
from pathlib import Path
import bpy,bmesh
from mathutils import Vector,Matrix
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Service'))
from contract import require,canonical,sha
from source_geometry import floor_y


def migrate(source,layout_file,output):
    layout=json.loads(layout_file.read_bytes());rooms=layout['rooms'];by_id={r['id']:r for r in rooms}
    output.mkdir(parents=True,exist_ok=False)
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.ops.wm.usd_import(filepath=str(source),import_textures_mode='IMPORT_PACK')
    bpy.context.view_layer.update();changed=[]
    for obj in list(bpy.context.scene.objects):
        if obj.type!='MESH':continue
        room=None
        if obj.get('structureRole')=='wall':room=by_id.get(obj.get('sourceRoomID'))
        match=re.fullmatch(r'R([0-9]+)_Partition[0-9]+',obj.name)
        if match and int(match[1])<len(rooms):room=rooms[int(match[1])]
        if len(rooms)==1 and re.fullmatch(r'Wall[0-9]+',obj.name):room=rooms[0]
        if room is None:continue
        floor=floor_y(room);require(floor is not None)
        ceiling=floor+room['height'];matrix=obj.matrix_world.copy();inverse=matrix.inverted()
        points=[matrix@v.co for v in obj.data.vertices]
        low=min(p.z for p in points);high=max(p.z for p in points)
        if high<=ceiling+.002:continue
        require(low<ceiling-.001,'墙体基部高于确认层高，不能自动修剪。')
        mesh=bmesh.new();mesh.from_mesh(obj.data)
        for v in mesh.verts:v.co=matrix@v.co
        cut=bmesh.ops.bisect_plane(mesh,geom=list(mesh.verts)+list(mesh.edges)+list(mesh.faces),dist=.00001,
            plane_co=Vector((0,0,ceiling)),plane_no=Vector((0,0,1)),clear_outer=True,clear_inner=False)
        edges=[e for e in cut['geom_cut'] if isinstance(e,bmesh.types.BMEdge) and e.is_boundary and all(abs(v.co.z-ceiling)<.0001 for v in e.verts)]
        if edges:bmesh.ops.holes_fill(mesh,edges=edges,sides=0)
        bmesh.ops.recalc_face_normals(mesh,faces=list(mesh.faces))
        for v in mesh.verts:v.co=inverse@v.co
        mesh.to_mesh(obj.data);mesh.free();obj.data.update()
        after=[matrix@v.co for v in obj.data.vertices]
        require(abs(max(v.z for v in after)-ceiling)<.0001)
        require(all(abs(min(p[i] for p in after)-min(p[i] for p in points))<.0001 and abs(max(p[i] for p in after)-max(p[i] for p in points))<.0001 for i in (0,1)))
        require(abs(min(p.z for p in after)-low)<.0001)
        changed.append({'name':obj.name,'roomID':room['id'],'oldTopY':high,'newTopY':ceiling,'heightRemoved':high-ceiling,'footprintUnchanged':True,'baseUnchanged':True})
    require(changed,'模型中没有超出确认层高的墙。')
    # Retained exporters can add wrapper nodes on round-trip. Explicit wall
    # groups keep cutaway linked to the accepted IDs, including window frames.
    if len(rooms)==1:
        room=rooms[0]
        for i,vertex in enumerate(room['plan']['vertices']):
            wall=bpy.data.objects.get('Wall'+str(i));require(wall is not None)
            group=bpy.data.objects.new('HSWall_'+room['id'].replace('-','')[:16]+'_'+vertex['id'].replace('-',''),None)
            bpy.context.scene.collection.objects.link(group);group.parent=wall.parent;group.matrix_world=Matrix.Identity(4)
            world=wall.matrix_world.copy();wall.parent=group;wall.matrix_world=world
    for obj in bpy.context.selected_objects:obj.select_set(False)
    for obj in bpy.context.scene.objects:
        if obj.type in ('MESH','EMPTY'):obj.select_set(True)
    model=output/'model.usdz'
    bpy.ops.wm.usd_export(filepath=str(model),selected_objects_only=True,export_materials=True,export_textures=True,export_animation=False,export_custom_properties=True,convert_world_material=False)
    for image in bpy.data.images:
        if image.has_data:image.pack()
    bpy.ops.wm.save_as_mainfile(filepath=str(output/'source.blend'))
    (output/'normalization.json').write_bytes(canonical({'version':'confirmed-wall-height-v1','sourceDigest':sha(source.read_bytes()),'modelDigest':sha(model.read_bytes()),
        'layoutFileDigest':sha(layout_file.read_bytes()),'changedWalls':changed,'providerCalls':0,'floorPlanChanged':False,'furnitureChanged':False}))


if __name__=='__main__':
    source,layout,output=map(Path,sys.argv[sys.argv.index('--')+1:]);migrate(source,layout,output)
