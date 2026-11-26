"""Window frames from the accepted openings, never a bedroom-specific wall id."""
import math
import bpy
from mathutils import Vector
from source_geometry import floor_y
from opening_appearance import catalog,window_records
from scene_recipe import material_bindings


def build_windows(source,plan,geometry,wall_groups,mats):
    result=[]
    records=window_records(plan,source);lookup={(w['roomID'],w['openingID']):w for w in records};bindings=material_bindings(plan)
    frame=geometry.material('portable_window_frame','#D8D9D8',.45)
    glass=geometry.material('portable_window_glass','#B7CED5',.14)
    shader=glass.node_tree.nodes['Principled BSDF']
    shader.inputs['Alpha'].default_value=.18;shader.inputs['Transmission Weight'].default_value=.65
    for room in source['layout']['rooms']:
        for anchor in catalog(room):
            opening={'id':anchor['openingID'],'wallID':anchor['wallID']};record=lookup.get((room['id'],opening['id']))
            def zup(p):return Vector((p[0],-p[2],p[1]))
            tangent=zup(anchor['horizontalAxisYUp']);normal=zup(anchor['inwardNormalYUp']);up=Vector((0,0,1));center=zup(anchor['centerYUp'])
            width,height=anchor['width'],anchor['height'];rim=min(.035,width*.08,height*.08)
            current_frame=mats[bindings[room['id']][record['frameMaterial']]] if record else frame
            current_glass=glass
            if record:
                current_glass=mats[bindings[room['id']][record['glassMaterial']]].copy()
                p=current_glass.node_tree.nodes['Principled BSDF'];p.inputs['Alpha'].default_value=.18;p.inputs['Transmission Weight'].default_value=.65
            def register(obj,role):
                obj.name='HSFixture_'+opening['id'].replace('-','')+'_'+role
                obj.parent=wall_groups.get((room['id'],opening['wallID']))
                obj['sourceRoomID']=room['id'];obj['sourceWallID']=opening['wallID'];obj['sourceOpeningID']=opening['id'];obj['fixtureRole']=role
                result.append(obj)
                return obj
            def box(role,dims,offset,material):
                obj=geometry.box('window_'+role,dims,center+offset,material,None,0);obj.rotation_euler.z=math.atan2(tangent.y,tangent.x)
                return register(obj,role)
            for role,dims,offset,mat in [
                ('top',(width,.035,rim),up*(height-rim)/2,current_frame),
                ('bottom',(width,.035,rim),-up*(height-rim)/2,current_frame),
                ('left',(rim,.035,height),-tangent*(width-rim)/2,current_frame),
                ('right',(rim,.035,height),tangent*(width-rim)/2,current_frame),
                ('glass',(max(.01,width-rim*2),.008,max(.01,height-rim*2)),Vector(),current_glass)]:box(role,dims,offset,mat)
            if record is None:continue
            for i in range(record['mullions']):
                box('mullion'+str(i),(rim,.03,height-rim*2),tangent*width*((i+1)/(record['mullions']+1)-.5),current_frame)
            if record['sillDepth']>0:
                box('sill',(width,record['sillDepth'],.05),normal*record['sillDepth']/2-up*(height/2+.025),mats[bindings[room['id']][record['sillMaterial']]])
            if record['curtain']=='none':continue
            floor=floor_y(room);top=min(floor+room['height']-.10,center.z+height/2+.15)
            bottom=floor+.08 if record['curtain']=='open-long' else center.z-height/2+.02
            if record['curtain']=='roller':bottom=top-min(height*.5,.65)
            fabric=mats[bindings[room['id']][record['curtainMaterial']]]
            box('rail',(width+.04,.025,.025),normal*.12+up*(top-center.z),current_frame)
            if record['curtain']=='roller':
                box('curtain0',(width,.012,max(.02,top-bottom)),normal*.12+up*((top+bottom)/2-center.z),fabric);continue
            panel=min(.42,max(.1,width*.21));nx,ny=40,12
            for index,lo in enumerate((-width/2,width/2-panel)):
                points=[];faces=[]
                for y in range(ny+1):
                    v=y/ny
                    for x in range(nx+1):
                        u=x/nx;wave=math.cos(u*math.pi*8);depth=.13+min(.028,panel/7)*wave+.012*math.sin(v*math.pi)
                        points.append(center+tangent*(lo+panel*u)+normal*depth+up*(bottom+v*(top-bottom)-center.z+.006*math.sin(u*math.pi*8)*(1-v)))
                for y in range(ny):
                    for x in range(nx):
                        a=y*(nx+1)+x;b=a+1;c=a+nx+1;d=c+1;faces.extend(((a,b,c),(b,d,c)))
                # Coincident reversed triangles cause dark z-fighting. Export
                # a thin closed cloth shell so both Apple and Blender see it.
                count=len(points);points.extend([p-normal*.002 for p in points])
                if tangent.cross(up).dot(normal)<0:faces=[tuple(reversed(f)) for f in faces]
                faces+= [tuple(i+count for i in reversed(f)) for f in list(faces)]
                edge=list(range(nx+1))+[y*(nx+1)+nx for y in range(1,ny+1)]+list(range(ny*(nx+1)+nx-1,ny*(nx+1)-1,-1))+[y*(nx+1) for y in range(ny-1,0,-1)]
                for a,b in zip(edge,edge[1:]+edge[:1]):faces.extend(((a,b,b+count),(a,b+count,a+count)))
                mesh=bpy.data.meshes.new('drapery');mesh.from_pydata(points,[],faces);mesh.update();mesh.materials.append(fabric)
                obj=bpy.data.objects.new('drapery',mesh);geometry.scene.collection.objects.link(obj);register(obj,'curtain'+str(index))
                uv=mesh.uv_layers.new(name='UVMap')
                for loop in mesh.loops:
                    i=loop.vertex_index%count;uv.data[loop.index].uv=((i%(nx+1))/nx,(i//(nx+1))/ny)
                for polygon in mesh.polygons:polygon.use_smooth=True
    geometry.windowAppearance=records
    return result
