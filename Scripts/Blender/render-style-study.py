"""Visual study from retained scan geometry. Private intermediate scene, PNG only.

Photo-guided authored details are explicitly NOT an automatic AI result. Does not
modify app stores, approve a real preview, deliver a 3D file or call a provider.
"""
import bpy,json,math,sys,time
import numpy as np
from pathlib import Path
from mathutils import Vector,Matrix
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Service'))
sys.path.insert(0,str(Path(__file__).resolve().parent))
from contract import canonical,sha
from source_geometry import floor_y
from scene_recipe import assemble
from scene_geometry import build_scene


def run(packet,output,photo_root=None):
    started=time.monotonic();source=packet['source'];plan=packet['plan'];out=Path(output);out.mkdir(parents=True,exist_ok=True)
    # Photo shows paired vertical cupboard doors, not stacked drawers.
    for r in plan['rooms']:
        for obj in r['objects']:
            if obj['sourceID']=='ED28E74B-3D76-4769-B212-FABCD649E86E':
                w,d,h=.974,.339,1.044
                def part(i,dims,pos,mat='walnut'):
                    return dict(id=i,kind='box',material=mat,position=pos,rotation=[0,0,0],dimensions=dims,bevel=.004)
                obj['parts']=[part('body',[w,d,h],[0,0,h/2]),part('left_door',[w*.485,.018,h*.98],[-w*.25,-d/2-.009,h/2]),
                    part('right_door',[w*.485,.018,h*.98],[w*.25,-d/2-.009,h/2])]
    g,records,roots,mats,_,structure,cells=build_scene(source,plan,out)
    recipe,finishes=assemble(plan,source);scene=g.scene
    definitions={m['id']:m for m in recipe['materials']}
    floor_ids={finishes[r['id']]['floor'] for r in source['layout']['rooms']}
    def baked(m,base,wood=False,floor=False):
        size=1024;y,x=np.mgrid[0:size,0:size];u=x/size;v=y/size
        rng=np.random.default_rng(31);noise=rng.normal(0,.006,(size,size))
        warp=u+.016*np.sin(v*7)+.007*np.sin(v*19+u*6)+.003*np.sin(v*51)
        grain=np.sin(warp*math.pi*178)+.35*np.sin(warp*math.pi*391)
        if wood:
            f=.96+.055*grain+.032*np.sin(u*13+v*2)+noise
            if floor:
                plank=np.floor(u*4);section=np.floor((v+(plank%2)*.5)*2)
                f*=.99+.012*np.sin(plank*7.1+section*3.8)
                joints=(np.minimum(np.mod(u*4,1),1-np.mod(u*4,1))<.004) | (np.minimum(np.mod((v+(plank%2)*.5)*2,1),1-np.mod((v+(plank%2)*.5)*2,1))<.0015)
                f=np.where(joints,f*.72,f)
        else:f=1+noise*1.8+.008*np.sin(x*2.6+y*1.3)*np.sin(y*2.7-x*.8)
        encoded=np.array([int(base[i:i+2],16)/255 for i in (1,3,5)])
        color=np.clip(f[...,None]*encoded,0,1);linear=np.where(color<=.04045,color/12.92,((color+.055)/1.055)**2.4)
        pixels=np.concatenate((linear,np.ones((size,size,1))),axis=2).astype(np.float32)
        image=bpy.data.images.new('study_'+m.name,width=size,height=size,alpha=False);image.pixels.foreach_set(pixels.ravel());image.filepath_raw=str(out/(m.name+'-study.png'));image.file_format='PNG';image.save();image.pack()
        nodes=m.node_tree.nodes;p=nodes.get('Principled BSDF');tex=nodes.new('ShaderNodeTexImage');tex.image=image
        m.node_tree.links.new(tex.outputs['Color'],p.inputs['Base Color'])
        p.inputs['Roughness'].default_value=.42 if wood else .5
    for name,definition in definitions.items():
        m=mats[name]
        if definition['texture'] in ('wood','leather'):baked(m,'#785335' if name in floor_ids else definition['color'],definition['texture']=='wood',name in floor_ids)
    photo_bindings=[]
    if photo_root:
        (out/'photo-material-receipts.json').write_bytes((Path(photo_root)/'receipts.json').read_bytes())
        from photo_surface import apply,timber_uv
        first=source['layout']['rooms'][0]['id']
        selected=lambda identifier:next(k for k,v in definitions.items() if v['id']==identifier)
        wood=next(k for k,v in definitions.items() if v['texture']=='wood' and k not in floor_ids)
        leather_id=next(k for k,v in definitions.items() if v['texture']=='leather')
        photo_bindings=apply(first,{'deskWalnut':wood,'floorWalnut':finishes[first]['floor'],'caramelLeather':leather_id},source,photo_root,mats,list(scene.objects))
        timber_uv(g.furniture,{mats[wood]})
    for o in structure:
        if o.get('structureRole')=='floor':
            for loop in o.data.loops:
                p=o.data.vertices[loop.vertex_index].co
                o.data.uv_layers.active.data[loop.index].uv=((p.x*.861-p.y*.507)/.56,(p.x*.507+p.y*.861)/2.1)
    # Fixed cutaway presentation: hide only the walls facing the camera.
    # Floor plan and furniture transforms remain unchanged.
    camera_source=Vector((.25,0,-1));hidden=[]
    for room in source['layout']['rooms']:
        vertices=room['plan']['vertices'];area=sum(a['x']*b['z']-b['x']*a['z'] for a,b in zip(vertices,vertices[1:]+vertices[:1]))
        for o in structure:
            if o.get('sourceRoomID')!=room['id'] or o.get('structureRole')!='wall':continue
            a,b=next((a,b) for a,b in zip(vertices,vertices[1:]+vertices[:1]) if a['id']==o['sourceWallID'])
            dx,dz=b['x']-a['x'],b['z']-a['z'];normal=Vector((dz,0,-dx))*(1 if area>0 else -1)
            if normal.dot(camera_source)>0:o.hide_render=True;hidden.append(o.name)
    room=source['layout']['rooms'][0];rid=room['id'];floor=floor_y(room)
    # A thin wall facade is not a freestanding four-metre slab. Clip its finish
    # onto accepted parallel wall segments; never draw it through the room.
    facade_id='D18B9102-CAB0-429B-BDB2-2819DB3CAC87'
    facade=next(o for o in room['sourceObjects'] if o['id']==facade_id)
    facade_root=next(r for r in roots if r.get('sourceObjectID')==facade_id)
    for o in list(g.furniture):
        if o.parent==facade_root:g.furniture.remove(o);bpy.data.objects.remove(o,do_unlink=True)
    walnut=next(mats[k] for k,v in definitions.items() if v['texture']=='wood' and k not in floor_ids)
    t=facade['transform'];vx,vz=t[0],t[2];bound_walls=[]
    vs=room['plan']['vertices']
    for a,b in zip(vs,vs[1:]+vs[:1]):
        dx,dz=b['x']-a['x'],b['z']-a['z'];length=math.hypot(dx,dz)
        if abs((dx*vx+dz*vz)/length)>.94 and abs(dx*(t[14]-a['z'])-dz*(t[12]-a['x']))/length<.12:
            bound_walls.append(a['id'])
    for o in structure:
        if o.get('sourceRoomID')==rid and o.get('sourceWallID') in bound_walls:o.data.materials.clear();o.data.materials.append(walnut)
    # This thin scanned front is projected onto the actual wall, including the
    # wardrobe-front area RoomPlan labelled as a very wide door. Local study
    # association only: do not silently change the accepted opening semantics.
    for a,b in zip(vs,vs[1:]+vs[:1]):
        if a['id'] not in bound_walls:continue
        dx,dz=b['x']-a['x'],b['z']-a['z'];length=math.hypot(dx,dz);angle=math.atan2(-dz,dx)
        count=max(1,round(length/.56));h=min(room['height']-.12,facade['dimensions'][1]);width=length/count
        hidden_wall=any(o.get('sourceWallID')==a['id'] and o.hide_render for o in structure)
        for i in range(count):
            q=(i+.5)/count;loc=(a['x']+q*dx,-a['z']-q*dz,floor+h/2)
            panel=g.box('Photo-guided wall front',(width-.004,.034,h),loc,walnut,None,.0025);panel.rotation_euler.z=angle;panel.hide_render=hidden_wall
            panel['sourceRoomID']=rid;panel['sourceObjectID']=facade_id

    # The wide opening and thin storage scan occupy the actual curtain wall.
    # This photo-guided correction is authored for the visual study, not inferred.
    # Select the opening on the wall perpendicular to the observed desk wall,
    # near the chair; the widest opening is on another wall and is not the window.
    opening=next(o for o in room['plan']['openings'] if o['id']=='737C527C-C99A-44D7-88D9-6AA0D793C037')
    vertices=room['plan']['vertices']
    a,b=next((a,b) for a,b in zip(vertices,vertices[1:]+vertices[:1]) if a['id']==opening['wallID'])
    length=math.hypot(b['x']-a['x'],b['z']-a['z']);along=Vector(((b['x']-a['x'])/length,0,(b['z']-a['z'])/length));front=Vector((-.0,0,0))
    # Pick the inward side using the mean room center.
    center=Vector((a['x']+(b['x']-a['x'])*opening['position'],floor,a['z']+(b['z']-a['z'])*opening['position']))
    front=Vector((-along.z,0,along.x));mean=Vector((sum(v['x'] for v in vertices)/len(vertices),floor,sum(v['z'] for v in vertices)/len(vertices)))
    if front.dot(mean-center)<0:front=-front
    def B(p):return Vector((p.x,-p.z,p.y))
    def point(x,h,inset=0):return B(center+along*x+Vector((0,h,0))+front*inset)
    beige=g.material('Curtain beige','#B7A38D',.9);white=g.material('Sheer ivory','#EEE9DF',.95)
    for mat in (beige,white):
        p=mat.node_tree.nodes.get('Principled BSDF')
        if p.inputs.get('Sheen Weight'):p.inputs['Sheen Weight'].default_value=.2
    sill=.53
    def cloth(name,left,right,height,mat,inset,folds):
        nx=160;nz=48;verts=[];faces=[]
        for iz in range(nz+1):
            h=sill+.025+height*iz/nz
            for ix in range(nx+1):
                x=left+(right-left)*ix/nx;wave=.036*math.cos(ix/nx*math.pi*2*folds)+.007*math.sin(h*3+ix/nx*7)
                verts.append(point(x,h,inset+wave))
        for iz in range(nz):
            for ix in range(nx):
                k=iz*(nx+1)+ix;faces.append((k,k+1,k+nx+2,k+nx+1))
        mesh=bpy.data.meshes.new(name);mesh.from_pydata(verts,[],faces);mesh.update()
        uv=mesh.uv_layers.new(name='UVMap')
        for loop in mesh.loops:uv.data[loop.index].uv=((loop.vertex_index%(nx+1))/nx,(loop.vertex_index//(nx+1))/nz)
        o=bpy.data.objects.new(name,mesh);scene.collection.objects.link(o);o.data.materials.append(mat)
        for poly in mesh.polygons:poly.use_smooth=True
        solid=o.modifiers.new('Fabric thickness','SOLIDIFY');solid.thickness=.0015
        return o
    width=opening['width'];height=min(room['height']-.12,opening['height'])-sill
    sill_mat=g.material('Bay window ivory','#E5DFD0',.8)
    seat_mat=g.material('Bay seat linen','#C6B79E',.94)
    for name,dims,loc,mat,bevel in [
        ('Bay window base',(width,.42,sill),point(0,sill/2,.12),sill_mat,.005),
        ('Bay window seat',(width-.025,.43,.055),point(0,sill+.027,.12),seat_mat,.018),
        ('Window upper frame',(width,.045,.045),point(0,sill+height-.02,-.045),sill_mat,.003),
        ('Window lower frame',(width,.045,.045),point(0,sill+.055,-.045),sill_mat,.003)]:
        item=g.box(name,dims,loc,mat,None,bevel);item.rotation_euler.z=math.atan2(-along.z,along.x)
    for x in (-width/2,width/2,0):
        item=g.box('Window upright',(.028,.045,height),point(x,sill+height/2,-.045),sill_mat,None,.002);item.rotation_euler.z=math.atan2(-along.z,along.x)
    cloth('Photo-guided sheer',-width/2,width/2,height,white,.045,24)
    cloth('Photo-guided curtain left',-width/2-.08,-width*.28,height,beige,.11,8)
    cloth('Photo-guided curtain right',width*.28,width/2+.08,height,beige,.11,8)
    beam=g.box('Curtain pelmet',(width+.24,.13,.15),point(0,sill+height+.075,.04),beige,None,.018)
    beam.rotation_euler.z=math.atan2(-along.z,along.x)
    # Light enters from the real opening. No object is moved to match the picture.
    data=bpy.data.lights.new('Window daylight','AREA');data.energy=180;data.shape='RECTANGLE';data.size=width;data.size_y=height
    light=bpy.data.objects.new('Window daylight',data);scene.collection.objects.link(light);light.location=point(0,sill+height*.62,.24)
    target=B(mean+Vector((0,.7,0)));light.rotation_euler=(target-light.location).to_track_quat('-Z','Y').to_euler();data.color=(1,.91,.78)
    # Mirror and fan are present in the retained photos but missing from the scan catalog.
    chrome=g.material('Mirror silver','#C7C7C4',.22,.9);mirror=g.material('Mirror glass','#F0F0EC',.035,1)
    desk=next(o for o in room['sourceObjects'] if o['id']=='E9AEA135-7B12-40CE-96E6-5CE8078E8BD8')
    t=desk['transform'];f=Vector((t[0],0,t[2]));u=Vector((-t[8],0,-t[10]));desk_top=t[13]+desk['dimensions'][1]/2
    mirror_center=Vector((t[12],desk_top+.30,t[14]))-f*.176+u*.33
    panel_mat=next(mats[k] for k,v in definitions.items() if v['id']==finishes[rid]['floor'])
    walnut=next(mats[k] for k,v in definitions.items() if v['texture']=='wood' and k not in floor_ids)
    for i in range(30):
        x=-.575+i*.0395;loc=Vector((t[12],desk_top+.245,t[14]))+u*x-f*.20
        slat=g.box('Desk slat '+str(i),(.024,.018,.47),B(loc),walnut,None,.002)
        slat.rotation_euler.z=math.atan2(-u.z,u.x)
    # Replace the generic dark flat back surface with the same real wood grain
    # on the visible boards. Keep join lines thin enough for miniature scale.
    normal=B(f);basis=normal.to_track_quat('Z','Y')
    def torus(name,loc,radius,thickness,mat,orientation=None):
        bpy.ops.mesh.primitive_torus_add(major_radius=radius,minor_radius=thickness,major_segments=64,minor_segments=8,location=loc)
        o=bpy.context.object;o.name=name;o.data.materials.append(mat)
        if orientation:o.rotation_euler=orientation.to_euler()
        for p in o.data.polygons:p.use_smooth=True
        return o
    torus('Ornate mirror rim',B(mirror_center),.164,.007,chrome,basis)
    bpy.ops.mesh.primitive_cylinder_add(vertices=64,radius=.155,depth=.004,location=B(mirror_center))
    o=bpy.context.object;o.name='Actual round mirror';o.rotation_euler=basis.to_euler();o.data.materials.append(mirror)
    for i in range(44):
        angle=2*math.pi*i/44;loc=B(mirror_center)+B(u)*(.174*math.cos(angle))+Vector((0,0,.174*math.sin(angle)))
        torus('Mirror leaf '+str(i),loc,.008,.002,chrome,basis)
    # Retained intentional desk items: laptop and white fluted orchid vase.
    aluminum=g.material('Laptop dark metal','#282B2C',.42,.65);screen=g.material('Laptop screen','#17212B',.65);keys=g.material('Keyboard','#3D4143',.65)
    laptop=Vector((t[12],desk_top+.012,t[14]))-u*.2+f*.025
    yaw=math.atan2(-u.z,u.x)
    base=g.box('Actual laptop',(.31,.22,.014),B(laptop),aluminum,None,.004);base.rotation_euler.z=yaw
    for row in range(5):
        for col in range(12):
            pos=laptop+u*((col-5.5)*.022)+f*((row-2)*.024)+Vector((0,.009,0))
            key=g.box('Keyboard key',(.017,.016,.0018),B(pos),keys,None,.0005);key.rotation_euler.z=yaw
    lid_pos=laptop-f*.105+Vector((0,.105,0))
    lid=g.box('Laptop lid',(.31,.012,.20),B(lid_pos),aluminum,None,.004);lid.rotation_euler=(math.radians(-12),0,yaw)
    display=g.box('Laptop display',(.287,.002,.176),B(lid_pos+f*.009),screen,None,.001);display.rotation_euler=lid.rotation_euler
    vase=Vector((t[12],desk_top,t[14]))+u*.41-f*.12
    porcelain=g.material('White fluted vase','#F0EBDE',.3)
    verts=[];faces=[];rings=40;segments=64
    for j in range(rings+1):
        h=j/rings*.24;radius=.024+.021*math.sin(j/rings*math.pi*.94)
        for i in range(segments):
            a=i/segments*math.pi*2;r=radius+.004*math.cos(a*9+j/rings*5)
            verts.append(B(vase+Vector((r*math.cos(a),h,r*math.sin(a)))))
    for j in range(rings):
        for i in range(segments):
            a=j*segments+i;b=j*segments+(i+1)%segments;faces.append((a,b,b+segments,a+segments))
    mesh=bpy.data.meshes.new('Fluted vase');mesh.from_pydata(verts,[],faces);mesh.update()
    obj=bpy.data.objects.new('Actual white vase',mesh);scene.collection.objects.link(obj);obj.data.materials.append(porcelain)
    for face in mesh.polygons:face.use_smooth=True
    green=g.material('Orchid stems','#4D6842',.65);petal=g.material('Pale orchid','#DADDA7',.5)
    for branch in range(3):
        end=vase+u*((branch-1)*.06)+Vector((0,.48-branch*.045,0))-f*.018
        g.tube('Orchid stem',[B(vase+Vector((0,.22,0))),B(vase+Vector((0,.37,0))),B(end)],.0017,green,None)
        for i in range(5):
            a=i/5*math.pi*2;pos=B(end)+B(u)*(.019*math.cos(a))+Vector((0,0,.019*math.sin(a)))
            bpy.ops.mesh.primitive_uv_sphere_add(segments=16,ring_count=8,location=pos)
            obj=bpy.context.object;obj.name='Orchid petal';obj.scale=(.018,.006,.022);obj.data.materials.append(petal)
    plastic=g.material('Fan ivory','#E5E2D7',.4);fan_base=center-along*(width*.31)+front*.45
    g.cylinder('Fan foot',.18,.028,B(fan_base+Vector((0,.014,0))),plastic,None)
    g.cylinder('Fan stem',.019,.66,B(fan_base+Vector((0,.35,0))),plastic,None)
    fan_center=fan_base+Vector((0,.94,0));q=B(front).to_track_quat('Z','Y')
    torus('Fan frame',B(fan_center),.22,.012,plastic,q)
    for r in (.07,.12,.17,.205):torus('Fan guard',B(fan_center+front*.045),r,.0018,plastic,q)
    for i in range(36):
        angle=2*math.pi*i/36;v=B(along)*math.cos(angle)+Vector((0,0,math.sin(angle)))
        g.tube('Fan grille',[B(fan_center+front*.045)+v*.04,B(fan_center+front*.035)+v*.215],.0014,plastic,None)
    for i in range(5):
        angle=2*math.pi*i/5;v=B(along)*math.cos(angle)+Vector((0,0,math.sin(angle)))
        bpy.ops.mesh.primitive_uv_sphere_add(segments=20,ring_count=10,location=B(fan_center)+v*.11)
        o=bpy.context.object;o.name='Fan blade';o.rotation_euler=q.to_euler();o.scale=(.052,.12,.008);o.data.materials.append(plastic)
    # A scan may capture only the mattress height. Photo-derived headboard
    # height is appearance geometry, anchored to the unchanged bed base/pose.
    bed_id='DA41020E-7E0B-45E7-A844-A612B068C897';bed=next(o for o in room['sourceObjects'] if o['id']==bed_id)
    bed_root=next(r for r in roots if r.get('sourceObjectID')==bed_id);w,scan_h,d=bed['dimensions']
    dark=g.material('Photo dark bed frame','#292421',.48)
    for old in list(g.furniture):
        if old.parent==bed_root and old.name.startswith('part_p5'):
            g.furniture.remove(old);bpy.data.objects.remove(old,do_unlink=True)
    vs=[];faces=[];n=64
    for side in (-1,1):
        for i in range(n+1):
            x=-w/2+w*i/n;top=1.12+.15*math.cos(x/w*math.pi)
            vs.extend(((x,d*.47+side*.024,.28-scan_h/2),(x,d*.47+side*.024,top-scan_h/2)))
    count=(n+1)*2
    for i in range(n):
        a=2*i;faces.extend([(a,a+2,a+3,a+1),(a+count,a+1+count,a+3+count,a+2+count),(a+1,a+3,a+3+count,a+1+count)])
    faces.extend([(0,count,count+1,1),(2*n,2*n+1,2*n+1+count,2*n+count)])
    mesh=bpy.data.meshes.new('Curved photo headboard');mesh.from_pydata(vs,[],faces);mesh.update()
    o=bpy.data.objects.new(mesh.name,mesh);scene.collection.objects.link(o);g.finish(o,dark,bed_root)
    bevel=o.modifiers.new('Soft edge','BEVEL');bevel.width=.01;bevel.segments=3;o.modifiers.new('Board normals','WEIGHTED_NORMAL')
    for x in (-w/2,w/2):
        g.cylinder('Bed post',.033,1.17,(x,d*.47,.585-scan_h/2),dark,bed_root)
        for z,r,h in ((1.10,.043,.02),(1.14,.037,.018),(1.18,.05,.05)):
            g.cylinder('Turned bed post ring',r,h,(x,d*.47,z-scan_h/2),dark,bed_root)
    # Wrinkles are genuine geometry; they also survive ordinary mesh export.
    for item in g.furniture:
        if item.parent!=bed_root or item.type!='MESH' or not item.name.startswith(('part_p1','part_p2','part_p3','part_p4')):continue
        top=max(v.co.z for v in item.data.vertices);bottom=min(v.co.z for v in item.data.vertices)
        for v in item.data.vertices:
            if v.co.z>bottom+(top-bottom)*.65:
                x,y,z=v.co;edge=max(0,1-(abs(x)/(w/2))**6)
                v.co.z+=.007*edge*(math.sin(x*26+y*8)+.35*math.sin(x*51-y*14))
        item.data.update()
    # Studio ground and path-traced illumination keep the slab grounded.
    minimum=min(floor_y(r) for r in source['layout']['rooms'])
    if photo_root:
        timber_uv([o for o in scene.objects if o.type=='MESH' and o not in structure],{walnut})
    # Small architectural details give a finished edge without inflating rooms.
    for rm in source['layout']['rooms']:
        verts=rm['plan']['vertices'];fy=floor_y(rm)
        for a,b in zip(verts,verts[1:]+verts[:1]):
            if any(w.get('sourceRoomID')==rm['id'] and w.get('sourceWallID')==a['id'] and w.hide_render for w in structure):continue
            # Door/window cuts remain open; never run trim across an opening.
            from source_geometry import wall_cells
            for cell in wall_cells(rm):
                if cell['wallID']!=a['id'] or cell['height'][0]>.001:continue
                lo,hi=cell['along'];length=math.hypot(b['x']-a['x'],b['z']-a['z']);q=(lo+hi)/2/length
                trim=g.box('Ivory skirting',(hi-lo,.015,.075),(a['x']+(b['x']-a['x'])*q,-a['z']-(b['z']-a['z'])*q,fy+.0375),sill_mat,None,.003)
                trim.rotation_euler.z=math.atan2(-(b['z']-a['z']),b['x']-a['x'])
    ground=g.material('Warm studio','#E9DFD0',.88)
    g.box('Studio ground',(200,200,.02),(0,0,minimum-.105),ground,None,0)
    scene.world=bpy.data.worlds.new('Soft studio');scene.world.use_nodes=True
    scene.world.node_tree.nodes['Background'].inputs['Color'].default_value=(1,.94,.84,1);scene.world.node_tree.nodes['Background'].inputs['Strength'].default_value=.35
    d=bpy.data.lights.new('Soft fill','AREA');d.energy=250;d.shape='DISK';d.size=5
    o=bpy.data.objects.new('Soft fill',d);scene.collection.objects.link(o);o.location=(3,4,5);o.rotation_euler=(-o.location).to_track_quat('-Z','Y').to_euler()
    scene.render.engine='CYCLES';scene.cycles.device='CPU';scene.cycles.samples=32;scene.cycles.use_denoising=True;scene.cycles.max_bounces=6
    scene.render.resolution_x=1280;scene.render.resolution_y=960;scene.render.resolution_percentage=100
    scene.render.image_settings.file_format='PNG';scene.view_settings.view_transform='AgX';scene.view_settings.look='AgX - Medium High Contrast';scene.view_settings.exposure=0
    c=bpy.data.cameras.new('Style study');camera=bpy.data.objects.new(c.name,c);scene.collection.objects.link(camera);c.type='ORTHO';scene.camera=camera
    allpoints=[Vector((v['x'],-v['z'],floor_y(r))) for r in source['layout']['rooms'] for v in r['plan']['vertices']]
    low=Vector([min(p[i] for p in allpoints) for i in range(3)]);high=Vector([max(p[i] for p in allpoints) for i in range(3)])
    middle=(low+high)/2;middle.z+=.9;span=max(high.x-low.x,high.y-low.y)
    views=[('whole-home',middle,Vector((.5,1,.95))*span,span*1.18),
           ('reference-corner',Vector((1.05,-1.12,floor+1.14)),Vector((2.8,5.4,3.1)),4.35),
           ('reverse-corner',Vector((1.05,-1.12,floor+1.14)),Vector((-.7,5.8,3.4)),4.35)]
    for name,target,offset,scale in views:
        camera.location=target+offset;camera.rotation_euler=(target-camera.location).to_track_quat('-Z','Y').to_euler();c.ortho_scale=scale
        scene.render.filepath=str(out/(name+'.png'));bpy.ops.render.render(write_still=True)
    for im in bpy.data.images:
        if im.has_data and not im.packed_file:im.pack()
    bpy.ops.wm.save_as_mainfile(filepath=str(out/'study.blend'))
    meshes=[o for o in scene.objects if o.type=='MESH']
    report={'actualBlenderRender':True,'aiGeneratedRecipe':False,'controlledAuthoredDetails':True,'newExternalCalls':0,'adopted':False,
        'sourceRooms':len(source['layout']['rooms']),'sourceFurniture':len(records),'unchangedInputDigest':source['inputDigest'],
        'presentation':'oblique-cutaway','materials':'portable 1024px photo-derived albedo maps' if photo_root else 'portable procedural albedo maps','photoMaterialBindings':photo_bindings,'photoGuidedAdditions':['window opening with curtains; association inferred from photos' ,'ivory fan','round silver mirror','paired cupboard doors','slatted desk backsplash','laptop','white vase and orchid','wall facade clipped to accepted wall segments','photo-guided bay seat and window framing'],
        'knownMissing':['photo-to-opening and facade semantic associations are still authored, not verified AI inference','wall-art mapping','validated bay-window depth','automatic photo-to-feature inference','automatic appearance-height inference'],
        'hiddenCameraFacingWalls':hidden,'meshCount':len(meshes),'seconds':time.monotonic()-started,'outputs':[v[0]+'.png' for v in views]+['study.blend']}
    (out/'study.json').write_bytes(canonical(report));print(json.dumps(report),flush=True)

if __name__=='__main__':
    args=sys.argv[sys.argv.index('--')+1:];run(json.loads(Path(args[0]).read_bytes()),args[1],args[2] if len(args)>2 else None)
