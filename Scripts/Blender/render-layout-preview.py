"""Fixed-layout 2D render, separate from the approved 3D delivery worker.

Only PNG + audit JSON leave this entry point. No USDZ/GLB/blend export is called.
"""
import importlib.util
import json
import math
import sys
from pathlib import Path

import bpy
from mathutils import Vector

sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Service'))
sys.path.insert(0,str(Path(__file__).resolve().parent))
from contract import canonical, require, sha
from scene_recipe import packet as checked_packet, OBLIQUE_RENDERER_VERSION, compiler_digest,finish_audit
from scene_geometry import build_scene
from source_geometry import floor_y
from photo_surface_geometry import add_scene_surfaces


def render(packet, output):
    require(packet==checked_packet(packet['plan'],packet['source']))
    source=packet['source'];plan=packet['plan']
    geometry,records,roots,mats,triangles,structure,wall_cells=build_scene(source,plan,output)
    photo_nodes,photo_audit=add_scene_surfaces(source,plan,geometry,output)
    scene=geometry.scene;out=geometry.OUT
    scene.render.engine='BLENDER_EEVEE_NEXT'
    scene.render.resolution_x=1600;scene.render.resolution_y=1600;scene.render.resolution_percentage=100
    scene.render.image_settings.file_format='PNG';scene.render.image_settings.color_mode='RGBA'
    scene.render.film_transparent=False;scene.view_settings.view_transform='AgX'
    scene.world=bpy.data.worlds.new('Soft daylight');scene.world.use_nodes=True
    scene.world.node_tree.nodes['Background'].inputs['Color'].default_value=(.82,.80,.76,1)
    scene.world.node_tree.nodes['Background'].inputs['Strength'].default_value=.65
    all_points=[Vector((p['x'],-p['z'],floor_y(r))) for r in source['layout']['rooms'] for p in r['plan']['vertices']]
    low=Vector([min(p[i] for p in all_points) for i in range(3)]);high=Vector([max(p[i] for p in all_points) for i in range(3)])
    center=(low+high)/2;span=max(high.x-low.x,high.y-low.y,1)
    ceiling=max(floor_y(r)+r['height'] for r in source['layout']['rooms'])
    for name,offset,power in [('Key',(-.35,-.45,1),span*span*65),('Fill',(.5,.2,.9),span*span*30)]:
        data=bpy.data.lights.new(name,'AREA');data.energy=power;data.shape='DISK';data.size=span
        light=bpy.data.objects.new(name,data);scene.collection.objects.link(light);light.location=center+Vector(offset)*span
        light.rotation_euler=(center-light.location).to_track_quat('-Z','Y').to_euler()
    c=bpy.data.cameras.new('Fixed top-down');camera=bpy.data.objects.new(c.name,c);scene.collection.objects.link(camera)
    camera.location=(center.x,center.y,ceiling+max(10,span*2));camera.rotation_euler=(0,0,0)
    c.type='ORTHO';c.ortho_scale=span*1.13;c.clip_end=max(1000,span*10)
    camera_record={'projection':'orthographic','view':'top-down','x':center.x,'z':-center.y,'span':c.ortho_scale,'pixels':1600}
    cuts=[];selection=None;hidden=[];caps=[]
    if packet['rendererVersion']==OBLIQUE_RENDERER_VERSION:
        from preview_presentation import select_view,zup
        camera_record,cuts,selection,hidden,caps=select_view(source,geometry,records,roots,structure,wall_cells,photo_nodes)
        camera.location=zup(camera_record['positionYUp']);target=zup(camera_record['targetYUp'])
        camera.rotation_euler=(target-camera.location).to_track_quat('-Z','Y').to_euler();c.ortho_scale=camera_record['span']
        geometry.box('preview_only_ground',(200,200,.02),(center.x,center.y,low.z-.10),geometry.material('preview_ground','#E8E5DD',.95),None,0)
    scene.camera=camera;scene.render.filepath=str(out/'preview.png');bpy.ops.render.render(write_still=True)
    if hidden or caps:
        from preview_presentation import restore
        restore(hidden,caps)
    # Audit bounds are evaluated vertices in world space, not Blender's cached
    # object boxes; this catches lost parent scale/shear and displaced meshes.
    bounds=[]
    for record,root in zip(records,roots):
        points=[o.matrix_world@v.co for o in geometry.furniture if o.parent==root for v in o.data.vertices]
        bounds.append({'roomID':record['roomID'],'sourceID':record['sourceID'],
            'lowZUp':[min(v[i] for v in points) for i in range(3)],'highZUp':[max(v[i] for v in points) for i in range(3)]})
    manifest={'version':1,'artifactKind':'internal-2d-preview','productionThreeD':False,
        'rendererVersion':packet['rendererVersion'],'compilerDigest':compiler_digest(),'inputDigest':source['inputDigest'],'planDigest':sha(canonical(plan)),
        'layoutDigest':sha(canonical(source['layout'])),'imageDigest':sha((out/'preview.png').read_bytes()),
        'rooms':[{'roomID':r['id'],'floorY':floor_y(r),'vertices':r['plan']['vertices'],'openings':r['plan']['openings']} for r in source['layout']['rooms']],
        'objects':records,'actualVertexBounds':bounds,'wallCells':wall_cells,'triangles':triangles,'photoSurfaces':photo_audit,'floorRegions':finish_audit(plan,source),
        'camera':camera_record,'cutawayWalls':cuts,'cameraSelection':selection,
        'blender':bpy.app.version_string}
    (out/'manifest.json').write_bytes(canonical(manifest))
    # Reject accidental delivery exports if the shared compiler is changed.
    require(not any(p.suffix in ('.usdz','.glb','.blend') for p in out.iterdir()))
    geometry.progress('done',1)


if __name__=='__main__':
    args=sys.argv[sys.argv.index('--')+1:]
    render(json.loads(Path(args[0]).read_bytes()),args[1])
