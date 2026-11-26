"""Source-bound window details and wall finishes; no supplied world poses."""
import math
from contract import inside,require
from model_recipe import exact
from miniature_orientation import room_anchors
from source_geometry import floor_y,vertical_extent

CURTAINS=('none','open-long','open-short','roller')
SILLS=('none','thin','bay-sill')
VERSION='accepted-window-appearance-v1'


def schema(room,photo_ids):
    from scene_recipe import obj,array
    ids=[w['openingID'] for w in catalog(room)]
    material={'type':'string','pattern':'^[a-zA-Z][a-zA-Z0-9_]{0,39}$'}
    return array(obj({'openingID':{'type':'string','enum':ids or ['no-window']},
        **{key:material for key in ('frameMaterial','glassMaterial','sillMaterial','curtainMaterial')},
        'curtain':{'type':'string','enum':list(CURTAINS)},'sillStyle':{'type':'string','enum':list(SILLS)},
        'mullions':{'type':'integer','minimum':0,'maximum':3},
        'referencePhotoIDs':array({'type':'string','enum':photo_ids},1,24)}),0,min(16,len(ids)))


def confirmed_bay_depth(room,window):
    """A sill can use a measured polygon recess; never enlarge the floor plan."""
    vertices=room['plan']['vertices'];n=len(vertices)
    index=next((i for i,v in enumerate(vertices) if v['id']==window['wallID']),None)
    if index is None or n<6:return 0
    axis=window['horizontalAxisYUp'];normal=window['inwardNormalYUp'];center=window['centerYUp']
    def local(v):
        delta=[v['x']-center[0],0,v['z']-center[2]]
        return [sum(delta[i]*a[i] for i in range(3)) for a in (axis,normal)]
    a,b,left,right,previous,following=[local(vertices[i%n]) for i in (index,index+1,index-1,index+2,index-2,index+3)]
    if not (.18<=left[1]<=1.2 and .18<=right[1]<=1.2 and abs(left[1]-right[1])<=.08 and
            left[0]<=a[0]+.035 and right[0]>=b[0]-.035 and a[0]-left[0]<=.5 and right[0]-b[0]<=.5 and
            abs(previous[1]-left[1])<=.06 and abs(following[1]-right[1])<=.06 and previous[0]<left[0]-.12 and following[0]>right[0]+.12):return 0
    return min(left[1],right[1])


def catalog(room):
    walls={w['sourceWallID']:w for w in room_anchors(room)['walls']};floor=floor_y(room);result=[]
    if floor is None:return result
    openings=[]
    for o in room['plan'].get('openings',[]):
        if o['kind']=='window':openings.append((o['id'],o['wallID'],o['position'],o['width'],o['height'],o['sill']))
    parents={x['openingID']:x['wallID'] for x in room.get('internalOpeningWalls',[]) or []}
    for o in room.get('internalPassages',[]):
        if o['kind']!='window' or o['id'] not in parents:continue
        wall=walls.get(parents[o['id']])
        if wall is None:continue
        a,b=wall['startXZ'],wall['endXZ'];t=o['transform'];length=math.dist(a,b)
        position=((t[12]-a[0])*(b[0]-a[0])+(t[14]-a[1])*(b[1]-a[1]))/(length*length)
        low,high=vertical_extent(o);openings.append((o['id'],parents[o['id']],position,o['dimensions'][0],high-low,low-floor))
    for ident,wid,position,width,height,sill in openings:
        wall=walls[wid];a,b=wall['startXZ'],wall['endXZ'];length=math.dist(a,b)
        axis=[(b[0]-a[0])/length,0,(b[1]-a[1])/length];normal=[-axis[2],0,axis[0]]
        x,z=a[0]+(b[0]-a[0])*position,a[1]+(b[1]-a[1])*position
        if not inside({'x':x+normal[0]*.04,'z':z+normal[2]*.04},room['plan']['vertices']):normal=[-v for v in normal]
        result.append({'openingID':ident,'wallID':wid,'centerYUp':[x,floor+sill+height/2,z],
            'horizontalAxisYUp':axis,'inwardNormalYUp':normal,'width':width,'height':height,'sill':sill,'floorY':floor})
    return result


def validate(room,plan,photo_ids):
    materials={m['id'] for m in plan['materials']};walls={w['sourceWallID'] for w in room_anchors(room)['walls']}
    def refs(value):
        require(isinstance(value,list) and 1<=len(value)<=24 and all(isinstance(v,str) for v in value) and len(set(value))==len(value) and set(value)<=photo_ids)
    finishes=plan.get('wallFinishes',[]);require(isinstance(finishes,list) and len(finishes)<=256);seen=set()
    for f in finishes:
        exact(f,['wallID','side','material','referencePhotoIDs'])
        require(isinstance(f['wallID'],str) and f['wallID'] in walls and f['side'] in ('positive','negative') and isinstance(f['side'],str))
        key=(f['wallID'],f['side']);require(key not in seen);seen.add(key)
        require(isinstance(f['material'],str) and f['material'] in materials);refs(f['referencePhotoIDs'])
    windows=plan.get('windowTreatments',[]);require(isinstance(windows,list) and len(windows)<=16);seen=set();allowed={w['openingID'] for w in catalog(room)}
    for w in windows:
        exact(w,['openingID','frameMaterial','glassMaterial','sillMaterial','curtainMaterial','curtain','sillStyle','mullions','referencePhotoIDs'])
        require(isinstance(w['openingID'],str) and w['openingID'] in allowed and w['openingID'] not in seen);seen.add(w['openingID'])
        require(isinstance(w['curtain'],str) and w['curtain'] in CURTAINS and isinstance(w['sillStyle'],str) and w['sillStyle'] in SILLS)
        require(type(w['mullions']) is int and 0<=w['mullions']<=3)
        require(all(isinstance(w[k],str) and w[k] in materials for k in ('frameMaterial','glassMaterial','sillMaterial','curtainMaterial')));refs(w['referencePhotoIDs'])


def window_records(plan,source):
    result=[]
    for r in plan['rooms']:
        room=next(x for x in source['layout']['rooms'] if x['id']==r['roomID']);windows={w['openingID']:w for w in catalog(room)}
        for spec in r.get('windowTreatments',[]):
            value=windows[spec['openingID']];width=value['width'];bay=confirmed_bay_depth(room,value)
            depth={'none':0,'thin':.06,'bay-sill':bay or .06}[spec['sillStyle']]
            # Keep the stylized ledge inside the accepted room, even in a bay
            # corner or a narrow return. It never extends the floor plan.
            center,axis,normal=(value[k] for k in ('centerYUp','horizontalAxisYUp','inwardNormalYUp'))
            while depth>.005 and not all(inside({'x':center[0]+axis[0]*x+normal[0]*depth,'z':center[2]+axis[2]*x+normal[2]*depth},room['plan']['vertices']) for x in (-width/2,0,width/2)):
                depth/=2
            if depth<=.005:depth=0
            result.append({'roomID':room['id'],**value,**spec,'sillDepth':depth,'glassOpacity':.18,
                'positionBasis':'accepted-window-opening','sillDepthBasis':'accepted-contour-recess' if spec['sillStyle']=='bay-sill' and bay else 'standard-thin-ledge-not-measured',
                'appearanceBasis':'same-room-photo-reference-standard-treatment-not-exact-product',
                'curtainShapeBasis':'standard-drapery-not-measured'})
    return result


def wall_records(plan):
    return [{'roomID':r['roomID'],**f} for r in plan['rooms'] for f in r.get('wallFinishes',[])]


def roles(record):
    result=['frame']*4+['glass']+['mullion']*record['mullions']
    if record['sillDepth']>0:result+=['sill']
    if record['curtain']=='roller':result+=['curtain','rail']
    elif record['curtain']!='none':result+=['curtain','curtain','rail']
    return result
