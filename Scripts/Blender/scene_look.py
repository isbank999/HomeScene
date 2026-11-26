"""One presentation setup for both the approved image and exported model image."""
import bpy
from mathutils import Vector
from contract import require
from scene_recipe import renderer_version,OBLIQUE_RENDERER_VERSION
from source_geometry import floor_y


def prepare(source,plan,geometry,records,roots,structure,cells,photo_nodes):
    scene=geometry.scene
    bounded = getattr(geometry,'boundedAppearance',None) is not None
    scene.render.engine='CYCLES' if bounded else 'BLENDER_EEVEE_NEXT'
    if bounded:
        scene.cycles.samples=24;scene.cycles.use_denoising=True
        scene.render.threads_mode='FIXED';scene.render.threads=6
    scene.render.resolution_x=1600;scene.render.resolution_y=1600;scene.render.resolution_percentage=100
    scene.render.image_settings.file_format='PNG';scene.render.image_settings.color_mode='RGBA'
    scene.render.film_transparent=False;scene.view_settings.view_transform='AgX'
    scene.world=bpy.data.worlds.new('Soft daylight');scene.world.use_nodes=True
    scene.world.node_tree.nodes['Background'].inputs['Color'].default_value=(.82,.80,.76,1)
    scene.world.node_tree.nodes['Background'].inputs['Strength'].default_value=.22 if bounded else .65
    points=[Vector((p['x'],-p['z'],floor_y(r))) for r in source['layout']['rooms'] for p in r['plan']['vertices']]
    low=Vector([min(p[i] for p in points) for i in range(3)]);high=Vector([max(p[i] for p in points) for i in range(3)])
    center=(low+high)/2;span=max(high.x-low.x,high.y-low.y,1)
    lights=[('Key',(-.35,-.45,1),span*span*65,span),('Fill',(.5,.2,.9),span*span*30,span)]
    if bounded:
        # Scale the approved soft-light setup with room extent; no palette,
        # room-specific camera or HomeKit on/off state is encoded here.
        for obj in scene.objects:
            if obj.type=='LIGHT':obj.hide_render=True
        lights=[('Key',(-4/6,-3/6,7/6),1100*(span/6)**2,4*span/6),
                ('Fill',(4/6,1/6,1),350*(span/6)**2,5*span/6)]
    for name,offset,power,size in lights:
        data=bpy.data.lights.new(name,'AREA');data.energy=power;data.shape='DISK';data.size=size
        light=bpy.data.objects.new(name,data);scene.collection.objects.link(light);light.location=center+Vector(offset)*span
        light.rotation_euler=(center-light.location).to_track_quat('-Z','Y').to_euler()
    c=bpy.data.cameras.new('Confirmed miniature view');camera=bpy.data.objects.new(c.name,c);scene.collection.objects.link(camera)
    ceiling=max(floor_y(r)+r['height'] for r in source['layout']['rooms'])
    camera.location=(center.x,center.y,ceiling+max(10,span*2));camera.rotation_euler=(0,0,0)
    c.type='ORTHO';c.ortho_scale=span*1.13;c.clip_end=max(1000,span*10)
    record={'projection':'orthographic','view':'top-down','x':center.x,'z':-center.y,'span':c.ortho_scale,'pixels':1600}
    cuts=[];selection=None;hidden=[];caps=[];frozen=source.get('previewPresentation')
    if renderer_version(plan)==OBLIQUE_RENDERER_VERSION:
        from preview_presentation import select_view,zup
        index=frozen['camera']['candidateIndex'] if frozen else None
        record,cuts,selection,hidden,caps=select_view(source,geometry,records,roots,structure,cells,photo_nodes,selected_index=index)
        camera.location=zup(record['positionYUp']);target=zup(record['targetYUp'])
        camera.rotation_euler=(target-camera.location).to_track_quat('-Z','Y').to_euler();c.ortho_scale=record['span']
        geometry.box('preview_only_ground',(200,200,.02),(center.x,center.y,low.z-.10),geometry.material('preview_ground','#E8E5DD',.95),None,0)
    if frozen:require(record==frozen['camera'] and cuts==frozen['cutawayWalls'],'三维交付取景与已确认预览不一致。')
    scene.camera=camera
    return record,cuts,selection,hidden,caps
