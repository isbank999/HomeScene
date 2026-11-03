"""Whole-room/home scene study context, independent of furniture mesh identity.

The provider returns one composite scene. Scan geometry gives approximate
placement and independent light coordinates, not per-furniture size constraints.
No provider request, home adoption, or HomeKit write is performed here.
"""
import math
from contract import require,identity,digest,sha,canonical
from source_geometry import floor_y
from generated_asset import inspect_glb


def scene_context(source,*,scope,room_id=None,reference_kind):
    require(isinstance(source,dict) and digest(source.get('inputDigest')))
    require(scope in ('room','home') and reference_kind in ('room-miniature','home-miniature','corner-study'))
    layout=source.get('layout');require(isinstance(layout,dict));identity(layout.get('id'))
    rooms=layout.get('rooms');require(isinstance(rooms,list) and 1<=len(rooms)<=100)
    if scope=='room':
        identity(room_id);require(reference_kind in ('room-miniature','corner-study'))
        selected=[r for r in rooms if r.get('id')==room_id];require(len(selected)==1,'该房间不属于当前住宅。')
    else:
        require(room_id is None and reference_kind=='home-miniature')
        selected=rooms
    bounds=[];floors=[];room_ids=[]
    for room in selected:
        identity(room.get('id'));room_ids.append(room['id'])
        vertices=room.get('plan',{}).get('vertices');require(isinstance(vertices,list) and 3<=len(vertices)<=500)
        for v in vertices:
            require(isinstance(v,dict) and all(type(v.get(k)) in (int,float) and math.isfinite(v[k]) and abs(v[k])<10000 for k in ('x','z')))
            bounds.append((v['x'],v['z']))
        y=floor_y(room);require(type(y) in (int,float) and math.isfinite(y) and abs(y)<10000)
        floors.append(y)
    require(len(set(room_ids))==len(room_ids),'房间身份重复。')
    low=[min(p[i] for p in bounds) for i in range(2)];high=[max(p[i] for p in bounds) for i in range(2)]
    extent=[b-a for a,b in zip(low,high)];require(all(.2<=v<=200 for v in extent),'户型范围不能用于整体小屋。')
    center=[(a+b)/2 for a,b in zip(low,high)]
    return {'version':'miniature-scene-context-v1','generationUnit':scope,'roomIDs':room_ids,
        'layoutID':layout['id'],'inputDigest':source['inputDigest'],'sourceSnapshotDigest':sha(canonical(source)),
        'referenceKind':reference_kind,'completeRoomReference':reference_kind!='corner-study',
        'anchorYUp':[center[0],min(floors),center[1]],'approximateFootprintXZ':extent,
        'scanFloorYByRoom':dict(zip(room_ids,floors)),
        'requiresSeparateFurnitureMeshes':False,'requiresFurnitureSourceIDs':False,'requiresOneToOneDimensions':False,
        'lightBindingPolicy':'independent-room-and-world-coordinates','placementFidelity':'approximate-miniature',
        'scalePolicy':'uniform-fit-scene-footprint','heightPolicy':'preserve-generated-proportions',
        'adoptable':False,'visualAcceptance':False,'homeKitWrites':0}


def study_packet(source,context,data,*,canonical_yaw=0):
    require(isinstance(context,dict) and context.get('version')=='miniature-scene-context-v1')
    ids=context.get('roomIDs',[])
    expected=scene_context(source,scope=context.get('generationUnit'),room_id=ids[0] if context.get('generationUnit')=='room' and len(ids)==1 else None,reference_kind=context.get('referenceKind'))
    require(context==expected,'场景参考或户型版本已变化。')
    require(type(canonical_yaw) in (int,float) and math.isfinite(canonical_yaw) and abs(canonical_yaw)<=360)
    return {**context,'version':'miniature-scene-study-v1','asset':inspect_glb(data),
        'canonicalYawDegrees':canonical_yaw,'sourceKind':'unverified-composite-scene',
        'geometryAndLayoutFidelityVerified':False,'lightPositionsRequireVisualReview':True}


def independent_light_coordinate(context,room_id,position_y_up):
    """Source-world point relative to the scene root in Blender Z-up metres.

    This retains a binding coordinate independently of mesh names. It cannot
    prove the generated room's lamp is at that position; adoption reviews it.
    """
    require(context.get('version') in ('miniature-scene-context-v1','miniature-scene-study-v1'))
    require(room_id in context.get('roomIDs',[]),'灯位不属于此场景。')
    require(isinstance(position_y_up,(list,tuple)) and len(position_y_up)==3 and all(type(x) in (int,float) and math.isfinite(x) and abs(x)<10000 for x in position_y_up))
    a=context['anchorYUp'];x,y,z=position_y_up
    return [x-a[0],-(z-a[2]),y-a[1]]
