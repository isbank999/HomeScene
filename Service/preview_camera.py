"""Deterministic preview-only camera/section rules; no scene edits or AI poses."""
import math
from contract import canonical,require,sha,inside
from source_geometry import floor_y,wall_cells

VERSION='fixed-room-cutaway-v1'
CUT_HEIGHT=.32


def dot(a,b):return sum(x*y for x,y in zip(a,b))
def unit(v):
    length=math.sqrt(dot(v,v));require(length>.000001);return [x/length for x in v]
def cross(a,b):return [a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]]


def camera(source,index):
    require(type(index) is int and 0<=index<8)
    rooms=source['layout']['rooms'];points=[[v['x'],floor_y(r)+h,v['z']] for r in rooms for v in r['plan']['vertices'] for h in (0,r['height'])]
    low=[min(p[i] for p in points) for i in range(3)];high=[max(p[i] for p in points) for i in range(3)]
    span=max(high[0]-low[0],high[2]-low[2],1);angle=index*math.pi/4
    target=[(low[0]+high[0])/2,low[1]+.5,(low[2]+high[2])/2]
    delta=[math.cos(angle)*span*2,span*3.2,math.sin(angle)*span*2]
    eye=[a+b for a,b in zip(target,delta)];forward=unit([-v for v in delta]);right=unit(cross(forward,[0,1,0]));up=unit(cross(right,forward))
    projected=[[dot([p[i]-target[i] for i in range(3)],basis) for basis in (right,up)] for p in points]
    lo=[min(p[i] for p in projected) for i in range(2)];hi=[max(p[i] for p in projected) for i in range(2)]
    shift=[right[i]*(lo[0]+hi[0])/2+up[i]*(lo[1]+hi[1])/2 for i in range(3)]
    target=[a+b for a,b in zip(target,shift)];eye=[a+b for a,b in zip(eye,shift)]
    return {'projection':'orthographic','view':'oblique-cutaway','candidateIndex':index,'positionYUp':eye,'targetYUp':target,
            'x':target[0],'z':target[2],'span':max(hi[0]-lo[0],hi[1]-lo[1])*1.12,'pixels':1600}


def cut_walls(source,index):
    eye=camera(source,index)['positionYUp'];result=[]
    for room in source['layout']['rooms']:
        vs=room['plan']['vertices'];seen=set()
        for cell in wall_cells(room):
            if cell['wallID'] in seen:continue
            seen.add(cell['wallID'])
            if cell.get('interior'):cut=True
            else:
                a,b=next((a,b) for a,b in zip(vs,vs[1:]+vs[:1]) if a['id']==cell['wallID'])
                dx,dz=b['x']-a['x'],b['z']-a['z'];length=math.hypot(dx,dz);nx,nz=-dz/length,dx/length
                x,z=(a['x']+b['x'])/2,(a['z']+b['z'])/2
                if not inside({'x':x+nx*.04,'z':z+nz*.04},vs):nx,nz=-nx,-nz
                cut=nx*(eye[0]-x)+nz*(eye[2]-z)<0
            if cut:result.append({'roomID':room['id'],'wallID':cell['wallID'],'visibleHeight':CUT_HEIGHT})
    return result


def validate(source,value,cuts):
    require(isinstance(value,dict) and type(value.get('candidateIndex')) is int)
    expected=camera(source,value['candidateIndex'])
    def same(a,b):
        if type(a) in (int,float) and type(b) in (int,float):return math.isclose(a,b,rel_tol=1e-9,abs_tol=1e-9)
        if isinstance(a,list) and isinstance(b,list):return len(a)==len(b) and all(same(x,y) for x,y in zip(a,b))
        return a==b
    require(set(value)==set(expected) and all(same(value[k],v) for k,v in expected.items()),'预览相机与固定布局不一致。')
    require(cuts==cut_walls(source,value['candidateIndex']),'预览剖切修改了非展示结构。')
