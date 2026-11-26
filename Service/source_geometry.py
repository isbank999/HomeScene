"""Dependency-free measured source geometry, shared with Blender Python."""
import math
import statistics

def floor_y(room):
    levels=[]
    for item in room['sourceObjects']:
        if item['kind']!='floor':continue
        dimensions=item['dimensions'];matrix=item['transform'];axis=min(range(3),key=lambda n:dimensions[n])
        normal=matrix[axis*4:axis*4+3];length=math.sqrt(sum(v*v for v in normal))
        if length>=.9 and abs(normal[1])/length>=.94:levels.append(matrix[13])
    return statistics.median(levels) if levels and max(levels)-min(levels)<=.12 else None


def vertical_extent(item):
    t=item['transform'];half=sum(abs(t[4*axis+1])*size/2 for axis,size in enumerate(item['dimensions']))
    return t[13]-half,t[13]+half


def point_segment_distance(p,a,b):
    dx,dz=b[0]-a[0],b[1]-a[1];length=dx*dx+dz*dz
    u=max(0,min(1,((p[0]-a[0])*dx+(p[1]-a[1])*dz)/length)) if length>0 else 0
    return math.hypot(p[0]-a[0]-u*dx,p[1]-a[1]-u*dz)


def interior_walls(room):
    """Observed walls whose centres are inside, rather than on the outline.

    A merged exterior wall may span multiple room outlines; it must not become
    a duplicate interior wall merely because neither edge contains its ends.
    """
    from contract import inside
    vertices=room['plan']['vertices'];edges=[([a['x'],a['z']],[b['x'],b['z']]) for a,b in zip(vertices,vertices[1:]+vertices[:1])]
    result=[]
    for wall in sorted(room['sourceObjects'],key=lambda o:o['id']):
        if wall['kind']!='wall':continue
        t=wall['transform'];h=wall['dimensions'][0]/2
        a=[t[12]-t[0]*h,t[14]-t[2]*h];b=[t[12]+t[0]*h,t[14]+t[2]*h];middle=[(a[0]+b[0])/2,(a[1]+b[1])/2]
        if math.dist(a,b)<.08:continue
        if not inside({'x':middle[0],'z':middle[1]},vertices) or min(point_segment_distance(middle,p,q) for p,q in edges)<=.06:continue
        if any(all(point_segment_distance(v,p,q)<.06 for v in (a,b)) for p,q in edges):continue
        result.append({'id':wall['id'],'startXZ':a,'endXZ':b,'source':wall})
    return result



def wall_cells(room):
    """Accepted wall rectangles minus openings, independent of Blender."""
    from contract import require
    cells=[];vertices=room['plan']['vertices'];height=room['height']
    require(len(room['plan'].get('openings',[]))<=256)
    segments=[{'id':a['id'],'startXZ':[a['x'],a['z']],'endXZ':[b['x'],b['z']]} for a,b in zip(vertices,vertices[1:]+vertices[:1])]
    segments+=interior_walls(room)
    parent={p['openingID']:p['wallID'] for p in room.get('internalOpeningWalls',[]) or []}
    by_id={o['id']:o for o in room.get('internalPassages',[])}
    floor=floor_y(room)
    for segment in segments:
        a,b=segment['startXZ'],segment['endXZ'];interior='source' in segment
        height=room['height'];offset=0
        if interior:
            from contract import require
            require(floor is not None,'内部隔墙缺少地面基准。')
            bottom,top=vertical_extent(segment['source']);offset=bottom-floor
            # The accepted room ceiling governs the presentation shell. Raw
            # partition estimates must not grow above the confirmed walls.
            height=min(top,floor+room['height'])-bottom
            if height<=.00001:continue
        a,b={'x':a[0],'z':a[1]},{'x':b[0],'z':b[1]}
        length=math.hypot(b['x']-a['x'],b['z']-a['z']);holes=[]
        openings=[o for o in room['plan'].get('openings',[]) if o['wallID']==segment['id']] if not interior else []
        if interior:
            for oid,wid in parent.items():
                if wid!=segment['id'] or oid not in by_id:continue
                o=by_id[oid];t=o['transform'];lo,hi=vertical_extent(o)
                position=((t[12]-a['x'])*(b['x']-a['x'])+(t[14]-a['z'])*(b['z']-a['z']))/(length*length)
                openings.append({'position':position,'width':o['dimensions'][0],'height':hi-lo,'sill':max(0,lo-floor-offset)})
        for o in openings:
            lo=max(0,o['position']*length-o['width']/2);hi=min(length,o['position']*length+o['width']/2)
            bottom=min(height,o['sill']);top=min(height,o['sill']+o['height'])
            if hi>lo and top>bottom:holes.append((lo,hi,bottom,top))
        require(len(holes)<=64)
        xs=sorted({0,length,*[v for h in holes for v in h[:2]]});zs=sorted({0,height,*[v for h in holes for v in h[2:]]})
        for x1,x2 in zip(xs,xs[1:]):
            for z1,z2 in zip(zs,zs[1:]):
                if x2-x1<.00001 or z2-z1<.00001:continue
                x,z=(x1+x2)/2,(z1+z2)/2
                if any(lo<x<hi and low<z<high for lo,hi,low,high in holes):continue
                cell={'roomID':room['id'],'wallID':segment['id'],'along':[x1,x2],'height':[z1,z2]}
                if interior:cell.update(startXZ=segment['startXZ'],endXZ=segment['endXZ'],floorOffset=offset,interior=True)
                cells.append(cell)
                require(len(cells)<=20000)
    return cells
