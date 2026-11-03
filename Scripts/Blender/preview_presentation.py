"""Choose a readable dollhouse view. Full source geometry remains untouched."""
import math
import bpy
from mathutils import Vector
from mathutils.bvhtree import BVHTree
from preview_camera import camera as definition,cut_walls,CUT_HEIGHT
from source_geometry import floor_y


def zup(v):return Vector((v[0],-v[2],v[1]))


def select_view(source,geometry,records,roots,structure,cells,photo_nodes):
    scene=geometry.scene;rooms={r['id']:r for r in source['layout']['rooms']}
    walls=[o for o in structure if o.get('structureRole')=='wall'];all_meshes=geometry.furniture+structure+photo_nodes
    objects={(r['id'],o['id']):o for r in source['layout']['rooms'] for o in r['sourceObjects'] if o['kind']=='furniture'}
    targets=[]
    for record,root in zip(records,roots):
        item=objects[(record['roomID'],record['sourceID'])];x,y,z=item['dimensions']
        points=[root.matrix_world@Vector(p) for p in ((0,0,0),(-x*.3,0,0),(x*.3,0,0),(0,-z*.3,0),(0,z*.3,0),(0,0,y*.4))]
        key=record['roomID']+'/'+record['sourceID'];weight={'bed':3,'chair':2,'table':1.5}.get(item['category'],1)
        targets.append((key,points,weight,max(x,y,z)))
    for o in photo_nodes:
        if o.get('appearanceRole')=='observed-wall-art' and len(o.data.polygons)==1:
            targets.append(('art/'+o['sourceRoomID']+'/'+o['sourceSurfaceID'],[sum((o.matrix_world@v.co for v in o.data.vertices),Vector())/len(o.data.vertices)],2,.1))
    def owner(o):
        if o.parent and o.parent.get('sourceObjectID'):return o.parent['sourceRoomID']+'/'+o.parent['sourceObjectID']
        if o.get('sourceSurfaceID'):return 'art/'+o['sourceRoomID']+'/'+o['sourceSurfaceID']
        return 'structure'
    def section(index):
        cuts=cut_walls(source,index);keys={(c['roomID'],c['wallID']) for c in cuts};hidden=[];caps=[]
        for o,cell in zip(walls,cells):
            if (cell['roomID'],cell['wallID']) not in keys:continue
            hidden.append(o);room=rooms[cell['roomID']];floor=floor_y(room);bottom=cell.get('floorOffset',0)+cell['height'][0]
            height=min(cell.get('floorOffset',0)+cell['height'][1],CUT_HEIGHT)-bottom
            if height>.001:
                cap=geometry.box('preview_only_section',tuple([cell['along'][1]-cell['along'][0],room['plan']['thickness'],height]),
                    (o.location.x,o.location.y,floor+bottom+height/2),o.data.materials[0],None,0)
                cap.rotation_euler=o.rotation_euler.copy();caps.append(cap)
        hidden += [o for o in photo_nodes if (o['sourceRoomID'],o['sourceWallID']) in keys]
        return cuts,hidden,caps
    def score(index):
        cuts,hidden,caps=section(index);exclude=set(o.name for o in hidden);vertices=[];triangles=[];owners=[]
        bpy.context.view_layer.update()
        for o in all_meshes+caps:
            if o.name in exclude:continue
            o.data.calc_loop_triangles();offset=len(vertices);vertices.extend(o.matrix_world@v.co for v in o.data.vertices)
            for t in o.data.loop_triangles:triangles.append([offset+i for i in t.vertices]);owners.append(owner(o))
        tree=BVHTree.FromPolygons(vertices,triangles,all_triangles=True);eye=zup(definition(source,index)['positionYUp']);total=0;possible=0
        for key,points,weight,size in targets:
            visible=0
            for p in points:
                delta=p-eye;_,_,hit,_=tree.ray_cast(eye,delta.normalized(),delta.length+size*.6)
                if hit is not None and owners[hit]==key:visible+=1
            total+=weight*visible/len(points);possible+=weight
        for o in caps:bpy.data.objects.remove(o,do_unlink=True)
        return total/max(1,possible)
    scores=[score(i) for i in range(8)];selected=max(range(8),key=lambda i:(scores[i],-i))
    cuts,hidden,caps=section(selected)
    for o in hidden:o.hide_render=True
    bpy.context.view_layer.update()
    return definition(source,selected),cuts,{'candidateScores':scores,'selectedIndex':selected,'basis':'weighted-geometry-visibility'},hidden,caps


def restore(hidden,caps):
    for o in hidden:o.hide_render=False
    for o in caps:bpy.data.objects.remove(o,do_unlink=True)
