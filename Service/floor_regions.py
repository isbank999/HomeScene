"""Finish regions derived only from accepted outline and observed partitions.

Extending partition lines divides materials, never adds or moves walls. Adjacent
regions may share a finish. Complex scans fall back to one original floor.
"""
from contract import require,sha
from source_geometry import interior_walls


def orient(a,b,c):return (b[0]-a[0])*(c[1]-a[1])-(b[1]-a[1])*(c[0]-a[0])
def area(p):return sum(a[0]*b[1]-b[0]*a[1] for a,b in zip(p,p[1:]+p[:1]))/2


def triangles(vertices):
    sign=1 if area(vertices)>0 else -1;left=list(range(len(vertices)));result=[]
    changed=True
    while changed and len(left)>3:
        changed=False
        for i,b in enumerate(left):
            a,c=left[i-1],left[(i+1)%len(left)]
            if abs(orient(vertices[a],vertices[b],vertices[c]))<1e-8:
                left.pop(i);changed=True;break
    while len(left)>3:
        for i,b in enumerate(left):
            a,c=left[i-1],left[(i+1)%len(left)]
            if orient(vertices[a],vertices[b],vertices[c])*sign<=1e-8:continue
            if any(p not in (a,b,c) and all(orient(vertices[x],vertices[y],vertices[p])*sign>=-1e-8 for x,y in ((a,b),(b,c),(c,a))) for p in left):continue
            result.append([vertices[j] for j in (a,b,c)]);left.pop(i);break
        else:require(False,'地面轮廓无法整理。')
    require(len(left)==3 and abs(orient(*[vertices[j] for j in left]))>1e-8)
    return result+[[vertices[j] for j in left]]


def clip(polygon,a,b,side):
    result=[]
    for p,q in zip(polygon,polygon[1:]+polygon[:1]):
        dp,dq=orient(a,b,p)*side,orient(a,b,q)*side
        if dp>=0:result.append(p)
        if (dp<0<dq) or (dq<0<dp):
            t=dp/(dp-dq);result.append([p[i]+(q[i]-p[i])*t for i in range(2)])
    cleaned=[]
    for p in result:
        if not cleaned or sum((x-y)**2 for x,y in zip(p,cleaned[-1]))>1e-16:cleaned.append(p)
    if len(cleaned)>1 and sum((x-y)**2 for x,y in zip(cleaned[0],cleaned[-1]))<=1e-16:cleaned.pop()
    return cleaned if len(cleaned)>=3 and abs(area(cleaned))>1e-8 else []


def regions(room):
    outline=[[p['x'],p['z']] for p in room['plan']['vertices']];base=triangles(outline)
    walls=interior_walls(room)
    if len(walls)>8:walls=[]
    cells=[('',p) for p in base]
    for wall in walls:
        cells=[(key+bit,part) for key,p in cells for bit,side in (('0',-1),('1',1))
               if (part:=clip(p,wall['startXZ'],wall['endXZ'],side))]
        if len(cells)>256:walls=[];cells=[('',p) for p in base];break
    groups={}
    for key,p in cells:groups.setdefault(key,[]).append(p)
    if len(groups)>64:walls=[];groups={'':base}
    prefix=room['id']+'|'+'|'.join(w['id'] for w in walls)+'|'
    return [{'zoneID':'zone_'+sha((prefix+key).encode())[:16],'polygons':groups[key]} for key in sorted(groups)]
