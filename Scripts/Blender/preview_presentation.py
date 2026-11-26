"""Choose a readable dollhouse view. Full source geometry remains untouched."""
import math
import bpy
from mathutils import Vector
from mathutils.bvhtree import BVHTree
from preview_camera import camera as definition,cut_walls,CUT_HEIGHT
from source_geometry import floor_y


def zup(v):return Vector((v[0],-v[2],v[1]))


def select_view(source,geometry,records,roots,structure,cells,photo_nodes,selected_index=None):
    scene=geometry.scene;rooms={r['id']:r for r in source['layout']['rooms']}
    fixtures=getattr(geometry,'displayFixtures',[])
    walls=[o for o in structure if o.get('structureRole')=='wall'];all_meshes=geometry.furniture+structure+photo_nodes+fixtures
    objects={(r['id'],o['id']):o for r in source['layout']['rooms'] for o in r['sourceObjects'] if o['kind']=='furniture'}
    targets=[]
    for record,root in zip(records,roots):
        item=objects[(record['roomID'],record['sourceID'])];x,y,z=item['dimensions']
        points=[root.matrix_world@Vector(p) for p in ((0,0,0),(-x*.3,0,0),(x*.3,0,0),(0,-z*.3,0),(0,z*.3,0),(0,0,y*.4))]
        key=record['roomID']+'/'+record['sourceID'];weight={'bed':3,'chair':2,'table':1.5}.get(item['category'],1)
        targets.append((key,points,weight,max(x,y,z)))
        if item['category'] in ('storage','cabinet'):
            if record.get('fitMode')=='bounded-uniform':
                # Use authored door/drawer surfaces, not the replaced recipe's
                # canonicalAxis/frontSign. Imported geometry already carries
                # the confirmed source heading and must never be rotated here.
                front=[]
                for obj in geometry.furniture:
                    if obj.parent!=root or not any(word in obj.name.lower() for word in ('door','front','drawer')):continue
                    if not obj.data.vertices:continue
                    center=sum((obj.matrix_world@v.co for v in obj.data.vertices),Vector())/len(obj.data.vertices)
                    front.append(center)
                if front:targets.append((key,front,2.0,max(x,y,z),'front-surface'))
                continue
            appearance=next(d for d in geometry.recipe['objects'] if d['roomID']==record['roomID'] and d['sourceID']==record['sourceID'])
            if any(any(word in p['id'].lower() for word in ('door','front','drawer')) for p in appearance['parts']):
                extent=record['localExtentsZUp'];center=Vector(record['localCenterZUp']);axis=0 if record['canonicalAxis']=='z' else 1
                points=[]
                for height in (-.25,0,.25):
                    p=center.copy();p[axis]-=record['frontSign']*extent[axis]/2;p.z+=height*extent[2];points.append(root.matrix_world@p)
                targets.append((key,points,2.0,max(x,y,z),'front-surface'))
    for o in photo_nodes:
        if o.get('appearanceRole')=='observed-wall-art' and len(o.data.polygons)==1:
            targets.append(('art/'+o['sourceRoomID']+'/'+o['sourceSurfaceID'],[sum((o.matrix_world@v.co for v in o.data.vertices),Vector())/len(o.data.vertices)],2,.1))
    for room in source['layout']['rooms']:
        vertices=room['plan']['vertices']
        for opening in room['plan']['openings']:
            if opening['kind']!='window':continue
            pair=next(((a,b) for a,b in zip(vertices,vertices[1:]+vertices[:1]) if a['id']==opening['wallID']),None)
            if pair is None:continue
            a,b=pair;t=opening['position']
            center=Vector((a['x']+(b['x']-a['x'])*t,-a['z']-(b['z']-a['z'])*t,floor_y(room)+opening['sill']+opening['height']/2))
            targets.append(('opening/'+room['id']+'/'+opening['id'],[center],1.5,.1))
    def owner(o):
        if o.get('sourceOpeningID'):return 'opening/'+o['sourceRoomID']+'/'+o['sourceOpeningID']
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
        hidden += [o for o in photo_nodes+fixtures if (o['sourceRoomID'],o['sourceWallID']) in keys]
        return cuts,hidden,caps
    def score(index):
        cuts,hidden,caps=section(index);exclude=set(o.name for o in hidden);vertices=[];triangles=[];owners=[]
        bpy.context.view_layer.update()
        for o in all_meshes+caps:
            if o.name in exclude:continue
            o.data.calc_loop_triangles();offset=len(vertices);vertices.extend(o.matrix_world@v.co for v in o.data.vertices)
            for t in o.data.loop_triangles:triangles.append([offset+i for i in t.vertices]);owners.append(owner(o))
        tree=BVHTree.FromPolygons(vertices,triangles,all_triangles=True);eye=zup(definition(source,index)['positionYUp']);total=0;possible=0
        for target in targets:
            key,points,weight,size=target[:4];strict=len(target)>4
            visible=0
            for p in points:
                delta=p-eye;_,_,hit,distance=tree.ray_cast(eye,delta.normalized(),delta.length+size*.6)
                if hit is not None and owners[hit]==key and (not strict or abs(delta.length-distance)<.10):visible+=1
            total+=weight*visible/len(points);possible+=weight
        for o in caps:bpy.data.objects.remove(o,do_unlink=True)
        return total/max(1,possible)
    if selected_index is None:
        scores=[score(i) for i in range(8)];selected=max(range(8),key=lambda i:(scores[i],-i))
    else:
        from contract import require
        require(type(selected_index) is int and 0<=selected_index<8)
        scores=[];selected=selected_index
    cuts,hidden,caps=section(selected)
    for o in hidden:o.hide_render=True
    bpy.context.view_layer.update()
    return definition(source,selected),cuts,{'candidateScores':scores,'selectedIndex':selected,'basis':'weighted-geometry-visibility'},hidden,caps


def restore(hidden,caps):
    for o in hidden:o.hide_render=False
    for o in caps:bpy.data.objects.remove(o,do_unlink=True)
