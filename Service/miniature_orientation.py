"""Coarse wall/opening and bed directions, not exact reconstruction targets."""
import math
from source_geometry import interior_walls,floor_y,vertical_extent

VERSION='miniature-orientation-v1'


def distance(point,a,b):
    dx,dz=b[0]-a[0],b[1]-a[1];den=dx*dx+dz*dz
    t=max(0,min(1,((point[0]-a[0])*dx+(point[1]-a[1])*dz)/den)) if den>1e-12 else 0
    return math.hypot(point[0]-a[0]-t*dx,point[1]-a[1]-t*dz)


def room_anchors(room):
    vertices=room['plan']['vertices'];walls=[]
    for i,(a,b) in enumerate(zip(vertices,vertices[1:]+vertices[:1]),1):
        walls.append({'label':'W'+str(i),'sourceWallID':a['id'],'startXZ':[a['x'],a['z']],'endXZ':[b['x'],b['z']]})
    for i,wall in enumerate(interior_walls(room),1):
        walls.append({'label':'I'+str(i),'sourceWallID':wall['id'],'startXZ':wall['startXZ'],'endXZ':wall['endXZ'],'interior':True})
    by_id={w['sourceWallID']:w for w in walls};openings=[]
    for i,opening in enumerate(room['plan'].get('openings',[]),1):
        wall=by_id.get(opening['wallID'])
        if wall is None:continue
        a,b=wall['startXZ'],wall['endXZ'];length=math.dist(a,b)
        if length<1e-6:continue
        center=[a[k]+(b[k]-a[k])*opening['position'] for k in (0,1)]
        delta=[(b[k]-a[k])/length*opening['width']/2 for k in (0,1)]
        openings.append({'label':'A'+str(i),'sourceID':opening['id'],'kind':opening['kind'],'wall':wall['label'],
            'centerXZ':center,'endpointsXZ':[[center[k]+sign*delta[k] for k in (0,1)] for sign in (-1,1)],
            'width':opening['width'],'sill':opening['sill'],
            'personDoor':opening['kind']=='door' and opening['width']<=1.4,
            'wideDoorMayBeBuiltInFacade':opening['kind']=='door' and opening['width']>1.4,
            'unclassifiedOpening':opening['kind']=='opening'})
    parents={p['openingID']:p['wallID'] for p in room.get('internalOpeningWalls',[]) or []}
    for opening in room.get('internalPassages',[]):
        wall=by_id.get(parents.get(opening['id']))
        if wall is None:continue
        t=opening['transform'];half=opening['dimensions'][0]/2;bottom,_=vertical_extent(opening)
        openings.append({'label':'A'+str(len(openings)+1),'sourceID':opening['id'],'kind':opening['kind'],'wall':wall['label'],
            'centerXZ':[t[12],t[14]],'endpointsXZ':[[t[12]+sign*t[0]*half,t[14]+sign*t[2]*half] for sign in (-1,1)],
            'width':opening['dimensions'][0],'sill':max(0,bottom-(floor_y(room) or 0)),
            'personDoor':opening['kind']=='door' and opening['dimensions'][0]<=1.4,
            'wideDoorMayBeBuiltInFacade':opening['kind']=='door' and opening['dimensions'][0]>1.4,
            'unclassifiedOpening':opening['kind']=='opening','interior':True})
    beds=[]
    for item in room['sourceObjects']:
        if item['kind']!='furniture' or item['category']!='bed':continue
        t=item['transform'];dims=item['dimensions'];axis=0 if dims[0]>=dims[2] else 2
        direction=[t[axis*4],t[axis*4+2]];norm=math.hypot(*direction)
        if norm<.1:continue
        direction=[x/norm for x in direction];center=[t[12],t[14]]
        ends=[[center[k]+sign*direction[k]*dims[axis]/2 for k in (0,1)] for sign in (-1,1)]
        nearest=[min(((distance(p,w['startXZ'],w['endXZ']),w['label']) for w in walls),default=(float('inf'),None)) for p in ends]
        near=0 if nearest[0][0]<nearest[1][0] else 1;hint=None
        if nearest[near][0]<.35 and nearest[1-near][0]-nearest[near][0]>.18:
            hint={'wall':nearest[near][1],'atXZ':ends[near],'basis':'nearest-long-axis-end-to-wall','photoVerified':False}
        beds.append({'sourceID':item['id'],'centerXZ':center,'longAxisXZ':direction,'endpointsXZ':ends,'headboardHint':hint})
    return {'version':VERSION,'walls':walls,'openings':openings,'beds':beds,'cameraPosesInferred':False}


def compact(value):
    point=lambda p:[round(x,2) for x in p]
    return {'version':VERSION,
        'walls':[[w['label'],*point(w['startXZ']),*point(w['endXZ'])] for w in value['walls']],
        'openings':[{'label':o['label'],'kind':o['kind'],'wall':o['wall'],'atXZ':point(o['centerXZ']),
            'width':round(o['width'],2),'personDoor':o['personDoor'],'wideDoorMayBeBuiltInFacade':o['wideDoorMayBeBuiltInFacade']} for o in value['openings']],
        'beds':[{'atXZ':point(b['centerXZ']),'longAxisXZ':[round(x,3) for x in b['longAxisXZ']],
            'endsXZ':[point(p) for p in b['endpointsXZ']],
            'headboardHint':None if b['headboardHint'] is None else {**b['headboardHint'],'atXZ':point(b['headboardHint']['atXZ'])}} for b in value['beds']]}
