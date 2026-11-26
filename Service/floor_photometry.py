"""Conservative same-room floor colour consensus from measured camera rays.

No model calls, new geometry or new photographs. Only the current room's
verified, measured-camera photos can vote. Ambiguous/occluded samples abstain.
"""
import math,statistics
from contract import inside,sha
from floor_regions import regions
from source_geometry import floor_y,wall_cells
from photo_surfaces import project

VERSION='visible-floor-colour-v1'


def hit_box(origin,target,center,axes,extent):
    delta=[target[i]-origin[i] for i in range(3)];lo,hi=0.0,1.0
    for axis,half in zip(axes,extent):
        o=sum((origin[i]-center[i])*axis[i] for i in range(3));d=sum(delta[i]*axis[i] for i in range(3))
        if abs(d)<1e-8:
            if abs(o)>half:return False
            continue
        a,b=sorted(((-half-o)/d,(half-o)/d));lo=max(lo,a);hi=min(hi,b)
        if lo>hi:return False
    return hi>.002 and lo<.985


def blockers(room):
    result=[];floor=floor_y(room);vertices=room['plan']['vertices']
    for obj in room['sourceObjects']:
        if obj['kind']!='furniture':continue
        t=obj['transform'];result.append((t[12:15],[t[i:i+3] for i in (0,4,8)],[d/2 for d in obj['dimensions']]))
    for cell in wall_cells(room):
        if cell.get('interior'):a,b=cell['startXZ'],cell['endXZ']
        else:
            x,y=next((a,b) for a,b in zip(vertices,vertices[1:]+vertices[:1]) if a['id']==cell['wallID']);a,b=[x['x'],x['z']],[y['x'],y['z']]
        length=math.dist(a,b);tx,tz=(b[0]-a[0])/length,(b[1]-a[1])/length;s1,s2=cell['along'];h1,h2=cell['height'];along=(s1+s2)/2
        result.append(([a[0]+tx*along,floor+cell.get('floorOffset',0)+(h1+h2)/2,a[1]+tz*along],[[tx,0,tz],[0,1,0],[-tz,0,tx]],[(s2-s1)/2,(h2-h1)/2,room['plan']['thickness']/2]))
    return result


def points(zone,floor):
    polygons=zone['polygons'];xs=[p[0] for poly in polygons for p in poly];zs=[p[1] for poly in polygons for p in poly]
    width,depth=max(xs)-min(xs),max(zs)-min(zs);nx=min(14,max(2,math.ceil(width*3)));nz=min(14,max(2,math.ceil(depth*3)))
    for i in range(nx):
        for j in range(nz):
            x=min(xs)+(i+.5)*width/nx;z=min(zs)+(j+.5)*depth/nz
            if any(inside({'x':x,'z':z},[{'x':a,'z':b} for a,b in poly]) for poly in polygons):yield [x,floor+.008,z]


def estimate(plan,source,read_photo):
    from photo_materials import display_image
    from PIL import Image
    receipts=[]
    for proposal in plan['rooms']:
        room=next(r for r in source['layout']['rooms'] if r['id']==proposal['roomID']);floor=floor_y(room)
        if floor is None:continue
        overrides={f['zoneID']:f for f in proposal.get('floorFinishes',[])};groups={}
        for zone in regions(room):
            finish=overrides.get(zone['zoneID'],proposal['floor']);group=groups.setdefault(finish['material'],{'points':[],'refs':set()})
            group['points'].extend(points(zone,floor));group['refs'].update(finish['referencePhotoIDs'])
        occluders=blockers(room);images={}
        for material_id,group in groups.items():
            observations=[]
            for photo in source['photos']:
                if photo['roomID']!=room['id'] or photo.get('poseAlignmentStatus')!='matched-source-objects' or not isinstance(photo.get('pose'),dict):continue
                if photo['id'] not in images:
                    image=display_image(photo,read_photo(photo));image.thumbnail((1024,1024),Image.Resampling.LANCZOS);images[photo['id']]=image
                origin=photo['pose']['transform'][12:15];image=images[photo['id']];w,h=image.size;samples=[]
                for point in group['points']:
                    if math.dist(origin,point)<.5 or any(hit_box(origin,point,*b) for b in occluders):continue
                    uv=project(photo,point)
                    if uv is None or not all(.03<=v<=.97 for v in uv):continue
                    x,y=round(uv[0]*(w-1)),round(uv[1]*(h-1))
                    if not 2<=x<w-2 or not 2<=y<h-2:continue
                    patch=[image.getpixel((x+dx,y+dy)) for dx in (-2,0,2) for dy in (-2,0,2)]
                    rgb=[statistics.median(p[c] for p in patch) for c in range(3)]
                    if not 8<sum(rgb)/3<238 or any(max(p[c] for p in patch)-min(p[c] for p in patch)>55 for c in range(3)):continue
                    samples.append(rgb)
                if len(samples)>=4:observations.append({'photoID':photo['id'],'photoDigest':photo['digest'],'samples':len(samples),'rgb':[statistics.median(p[c] for p in samples) for c in range(3)]})
            if len(observations)<2:continue
            median=[statistics.median(o['rgb'][c] for o in observations) for c in range(3)]
            agree=[o for o in observations if math.sqrt(sum((o['rgb'][c]-median[c])**2 for c in range(3)))<60]
            if len(agree)<2:continue
            rgb=[round(statistics.median(o['rgb'][c] for o in agree)) for c in range(3)];color='#'+''.join(f'{v:02X}' for v in rgb)
            material=next(m for m in proposal['materials'] if m['id']==material_id);old=material['color'];material['color']=color
            receipts.append({'version':VERSION,'roomID':room['id'],'materialID':material_id,'previousColor':old,'color':color,
                'observations':agree,'approximateAlbedo':True,'method':'measured-camera-visible-floor-consensus','imageGenerationCalls':0})
    return receipts


def wall_estimate(source,read_photo):
    """Retain high-confidence dark wall finishes on each actual wall face.

    Bright neutral patches abstain, so shadows cannot make all white walls grey.
    Door/window cell ranges are preserved; no new wall or opening is created.
    """
    from photo_materials import display_image
    from PIL import Image
    result=[]
    for room in source['layout']['rooms']:
        floor=floor_y(room)
        if floor is None:continue
        cells=wall_cells(room);occluders=blockers(room);vertices=room['plan']['vertices'];groups={};images={}
        for cell in cells:groups.setdefault((cell['wallID'],*cell['along']),[]).append(cell)
        photos=[p for p in source['photos'] if p['roomID']==room['id'] and p.get('poseAlignmentStatus')=='matched-source-objects' and isinstance(p.get('pose'),dict)]
        for (wall_id,start,end),sections in groups.items():
            if end-start<.12:continue
            cell=sections[0]
            if cell.get('interior'):a,b=cell['startXZ'],cell['endXZ']
            else:
                x,y=next((a,b) for a,b in zip(vertices,vertices[1:]+vertices[:1]) if a['id']==wall_id);a,b=[x['x'],x['z']],[y['x'],y['z']]
            length=math.dist(a,b);tx,tz=(b[0]-a[0])/length,(b[1]-a[1])/length
            for side in (-1,1):
                normal=[-tz*side,0,tx*side];center=[a[0]+tx*(start+end)/2,0,a[1]+tz*(start+end)/2]
                if not inside({'x':center[0]+normal[0]*.08,'z':center[2]+normal[2]*.08},vertices):continue
                targets=[]
                for section in sections:
                    h1,h2=section['height'];base=floor+section.get('floorOffset',0)
                    if h2-h1<.18:continue
                    for u in (.2,.5,.8):
                        along=start+(end-start)*u
                        for v in (.25,.55,.8):targets.append([a[0]+tx*along+normal[0]*(room['plan']['thickness']/2+.008),base+h1+(h2-h1)*v,a[1]+tz*along+normal[2]*(room['plan']['thickness']/2+.008)])
                observations=[]
                for photo in photos:
                    origin=photo['pose']['transform'][12:15]
                    if sum((origin[i]-center[i])*normal[i] for i in (0,2))<.15:continue
                    if photo['id'] not in images:
                        im=display_image(photo,read_photo(photo));im.thumbnail((1024,1024),Image.Resampling.LANCZOS);images[photo['id']]=im
                    im=images[photo['id']];w,h=im.size;colors=[]
                    for target in targets:
                        if any(hit_box(origin,target,*o) for o in occluders):continue
                        uv=project(photo,target)
                        if uv is None or not all(.03<=x<=.97 for x in uv):continue
                        x,y=round(uv[0]*(w-1)),round(uv[1]*(h-1))
                        if not 2<=x<w-2 or not 2<=y<h-2:continue
                        pixels=[im.getpixel((x+dx,y+dy)) for dx in (-2,0,2) for dy in (-2,0,2)]
                        if any(max(p[c] for p in pixels)-min(p[c] for p in pixels)>45 for c in range(3)):continue
                        color=[statistics.median(p[c] for p in pixels) for c in range(3)]
                        if 12<sum(color)/3<230:colors.append(color)
                    if len(colors)>=3:observations.append({'photoID':photo['id'],'photoDigest':photo['digest'],'samples':len(colors),'rgb':[statistics.median(p[c] for p in colors) for c in range(3)]})
                if len(observations)<2:continue
                rgb=[statistics.median(o['rgb'][c] for o in observations) for c in range(3)]
                agree=[o for o in observations if math.sqrt(sum((o['rgb'][c]-rgb[c])**2 for c in range(3)))<45]
                if len(agree)<2:continue
                rgb=[round(statistics.median(o['rgb'][c] for o in agree)) for c in range(3)]
                if sum(rgb)/3>120:continue
                result.append({'version':'visible-wall-colour-v1','roomID':room['id'],'wallID':wall_id,'along':[start,end],'side':side,
                    'color':'#'+''.join(f'{v:02X}' for v in rgb),'observations':agree,'approximateAlbedo':True,'method':'measured-camera-visible-wall-consensus'})
    return result[:128]


def validate_wall_evidence(source):
    from contract import require
    import re
    values=source.get('wallColorEvidence',[]);require(isinstance(values,list) and len(values)<=128)
    cells={(r['id'],c['wallID'],tuple(c['along'])) for r in source['layout']['rooms'] for c in wall_cells(r)};seen=set()
    for value in values:
        key=(value['roomID'],value['wallID'],tuple(value['along']));identity=(*key,value['side'])
        require(key in cells and identity not in seen and value['side'] in (-1,1));seen.add(identity)
        require(value['version']=='visible-wall-colour-v1' and isinstance(value['color'],str) and re.fullmatch('#[0-9A-F]{6}',value['color']) is not None)
        require(len(value['observations'])>=2)
        for o in value['observations']:require(any(p['roomID']==value['roomID'] and p['id']==o['photoID'] and p['digest']==o['photoDigest'] for p in source['photos']))
    return values
