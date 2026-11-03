"""Measured placement cues for identity matching, never inferred camera poses."""
import math

from PIL import Image,ImageDraw
from room_preview import footprint,png
from source_geometry import floor_y, vertical_extent

VERSION='source-context-v1'


def elevated(item,room):
    floor=floor_y(room)
    return floor is not None and vertical_extent(item)[0]-floor>=.6


def intersection_area(subject,clip):
    """Convex source footprints, including reflected RoomPlan bases."""
    polygon=list(subject)
    orientation=1 if sum(a[0]*b[1]-b[0]*a[1] for a,b in zip(clip,clip[1:]+clip[:1]))>=0 else -1
    for a,b in zip(clip,clip[1:]+clip[:1]):
        def side(p):return orientation*((b[0]-a[0])*(p[1]-a[1])-(b[1]-a[1])*(p[0]-a[0]))
        incoming=polygon;polygon=[]
        if not incoming:break
        previous=incoming[-1];pvalue=side(previous)
        for point in incoming:
            value=side(point)
            if (value>=0)!=(pvalue>=0):
                fraction=pvalue/(pvalue-value)
                polygon.append((previous[0]+fraction*(point[0]-previous[0]),previous[1]+fraction*(point[1]-previous[1])))
            if value>=0:polygon.append(point)
            previous=point;pvalue=value
    return abs(sum(a[0]*b[1]-b[0]*a[1] for a,b in zip(polygon,polygon[1:]+polygon[:1])))/2


def context(room):
    floor=floor_y(room);items=sorted((p for p in room['sourceObjects'] if p['kind']=='furniture'),key=lambda p:p['id'])
    objects=[]
    for number,item in enumerate(items,1):
        lower,upper=vertical_extent(item);t=item['transform'];above=[]
        for other in items:
            if other['id']==item['id'] or lower<vertical_extent(other)[1]+.02:continue
            if intersection_area(footprint(item),footprint(other))>.01:above.append(other['id'])
        neighbors=sorted((p for p in items if p['id']!=item['id']),key=lambda p:math.dist([t[12],t[14]],[p['transform'][12],p['transform'][14]]))[:3]
        objects.append({'number':number,'id':item['id'],'category':item['category'],'dimensions':item['dimensions'],
                        'centerXZ':[t[12],t[14]],'lowerY':lower,'upperY':upper,
                        'baseAboveFloor':None if floor is None else lower-floor,
                        'topAboveFloor':None if floor is None else upper-floor,
                        'placementClass':'unknown_floor' if floor is None else 'elevated' if lower-floor>=.6 else 'ground_level',
                        'aboveObjectIDs':above,'nearbyObjectIDs':[p['id'] for p in neighbors]})
    return {'version':VERSION,'roomID':room['id'],'floorY':floor,'objects':objects,
            'positionsAreScanned':True,'photoPosesInferred':False}


def diagram(room,value):
    points=[(v['x'],v['z']) for v in room['plan']['vertices']]
    items={p['id']:p for p in room['sourceObjects'] if p['kind']=='furniture'}
    all_points=points+[p for item in items.values() for p in footprint(item)]
    lowx,highx=min(p[0] for p in all_points),max(p[0] for p in all_points)
    lowz,highz=min(p[1] for p in all_points),max(p[1] for p in all_points)
    scale=min(900/max(1,highx-lowx),900/max(1,highz-lowz));ox=(lowx+highx)/2;oz=(lowz+highz)/2
    def pixel(p):return (512+(p[0]-ox)*scale,512+(p[1]-oz)*scale)
    image=Image.new('RGB',(2048,1120),'#faf8f3');draw=ImageDraw.Draw(image)
    polygon=[pixel(p) for p in points];draw.polygon(polygon,fill='#ebe5da');draw.line(polygon+polygon[:1],fill='#514a42',width=5)
    for entry in value['objects']:
        item=items[entry['id']];corners=[pixel(p) for p in footprint(item)]
        draw.polygon(corners,fill='#bcd9e4' if entry['placementClass']=='elevated' else '#d1ccc3',outline='#5b6269',width=3)
    vertices=room['plan']['vertices'];lookup={p['id']:i for i,p in enumerate(vertices)}
    for opening in room['plan'].get('openings',[]):
        index=lookup[opening['wallID']];a,b=vertices[index],vertices[(index+1)%len(vertices)]
        length=math.hypot(b['x']-a['x'],b['z']-a['z']);half=opening['width']/length/2
        ends=[pixel((a['x']+(b['x']-a['x'])*(opening['position']+delta),a['z']+(b['z']-a['z'])*(opening['position']+delta))) for delta in (-half,half)]
        draw.line(ends,fill='#4496b3' if opening['kind']=='window' else '#c99254',width=10)
    for entry in value['objects']:
        x,y=pixel(entry['centerXZ']);draw.ellipse((x-16,y-16,x+16,y+16),fill='#385b71')
        draw.text((x,y),str(entry['number']),anchor='mm',font_size=23,fill='white')
    draw.text((40,1054),'SCANNED POSITION GUIDE - NOT A DESIGN',font_size=25,fill='#3d4850')
    line_height=min(116,980/max(1,len(value['objects'])));font=max(9,min(23,int(line_height/4)))
    for row,entry in enumerate(value['objects']):
        x,y=1060,30+row*line_height
        draw.text((x,y),f"{entry['number']}. {entry['category']}   {entry['id'][:8]}",font_size=font,fill='#2b3a44')
        base=entry['baseAboveFloor'];base=0 if base is not None and abs(base)<.005 else base
        level='floor unavailable' if base is None else f"base {base:.2f} m / top {entry['topAboveFloor']:.2f} m"
        draw.text((x,y+font+6),level,font_size=font,fill='#3b596d')
        numbers=[str(p['number']) for p in value['objects'] if p['id'] in entry['aboveObjectIDs']]
        if numbers:draw.text((x,y+2*(font+6)),'ABOVE object '+', '.join(numbers),font_size=font,fill='#3b596d')
    return png(image)
