"""One image per room, fixed layout guides and conservative visual checks.

Checks are a model-assisted preflight, never proof of real-world accuracy. The
user must still inspect the furnished whole-home plan before approving 3D work.
"""
import io
import math

from PIL import Image, ImageDraw, ImageFilter
from contract import Failure, require


def furniture(room):
    return [item for item in room['sourceObjects'] if item['kind'] == 'furniture']


def frame(room, size=1024):
    vertices = room['plan']['vertices']
    lowx, highx = min(v['x'] for v in vertices), max(v['x'] for v in vertices)
    lowz, highz = min(v['z'] for v in vertices), max(v['z'] for v in vertices)
    extent = max(highx-lowx, highz-lowz)
    scale = (size-96)/extent
    return {'size': size, 'scale': scale,
            'originX': (lowx+highx)/2-size/scale/2,
            'originZ': (lowz+highz)/2-size/scale/2}


def pixel(mapping, x, z):
    return ((x-mapping['originX'])*mapping['scale'],
            (z-mapping['originZ'])*mapping['scale'])


def footprint(item):
    t = item['transform']; width, _, depth = item['dimensions']
    return [(t[12]+t[0]*x+t[8]*z, t[14]+t[2]*x+t[10]*z)
            for x, z in [(-width/2,-depth/2),(width/2,-depth/2),
                         (width/2,depth/2),(-width/2,depth/2)]]


def boxes(room, mapping):
    result = {}
    for item in furniture(room):
        points = [pixel(mapping, x, z) for x, z in footprint(item)]
        box = [min(p[0] for p in points), min(p[1] for p in points),
               max(p[0] for p in points), max(p[1] for p in points)]
        require(box[2]-box[0] >= 3 and box[3]-box[1] >= 3,
                '房间里有过小的主要物件，当前分辨率无法可靠核对。')
        require(min(box) >= 0 and max(box) <= mapping['size'],
                '部分家具超出房间预览范围，请先核对户型与占位。')
        result[item['id']] = [v/mapping['size'] for v in box]
    return result


def png(image):
    buffer = io.BytesIO(); image.save(buffer, format='PNG')
    return buffer.getvalue()


def _darken(hex_color, factor=0.72):
    """Return a darker version of a hex colour for outlines."""
    r = max(0, int(int(hex_color[1:3], 16) * factor))
    g = max(0, int(int(hex_color[3:5], 16) * factor))
    b = max(0, int(int(hex_color[5:7], 16) * factor))
    return f'#{r:02X}{g:02X}{b:02X}'


def _luminance(hex_color):
    r, g, b = int(hex_color[1:3], 16), int(hex_color[3:5], 16), int(hex_color[5:7], 16)
    return 0.299 * r + 0.587 * g + 0.114 * b


def draw_structure(draw, room, point, wall_color, floor_color, wall_width):
    """Use the same accepted walls/openings as 3D, including partitions.

    Scans do not establish a hinge/swing here. Doors are opening markers,
    never invented swing arcs. This drawing does not modify source geometry.
    """
    from miniature_orientation import room_anchors
    anchors = room_anchors(room)
    for wall in anchors['walls']:
        draw.line([point(*wall['startXZ']), point(*wall['endXZ'])],
                  fill=wall_color, width=wall_width)
    for opening in anchors['openings']:
        ends = [point(*p) for p in opening['endpointsXZ']]
        draw.line(ends, fill=floor_color, width=wall_width+4)
        if opening['kind'] == 'window':
            draw.line(ends, fill='#7BBBD4', width=max(3, wall_width-2))
            draw.line(ends, fill='#E6F3F7', width=1)
        elif opening['kind'] == 'door':
            draw.line(ends, fill='#C49558', width=max(2, wall_width//3))


def guide(room, appearance=None):
    mapping = frame(room)
    expected = boxes(room, mapping)

    # Background: warm off-white matching HS-LOOK-001 palette
    bg = '#F7F3EC'
    image = Image.new('RGB', (mapping['size'], mapping['size']), bg)
    draw = ImageDraw.Draw(image)

    polygon = [pixel(mapping, v['x'], v['z']) for v in room['plan']['vertices']]
    floor_color = appearance['floor']['color'] if appearance else '#EDE5D4'

    # Subtle drop-shadow for the room boundary (offset filled polygon)
    shadow_poly = [(x + 5, y + 5) for x, y in polygon]
    shadow_layer = Image.new('RGBA', (mapping['size'], mapping['size']), (0, 0, 0, 0))
    shadow_draw = ImageDraw.Draw(shadow_layer)
    shadow_draw.polygon(shadow_poly, fill=(60, 50, 40, 45))
    blurred = shadow_layer.filter(ImageFilter.GaussianBlur(radius=7))
    image.paste(Image.new('RGB', image.size, bg), mask=Image.new('L', image.size, 255))
    image = image.convert('RGBA')
    image.alpha_composite(blurred)
    image = image.convert('RGB')
    draw = ImageDraw.Draw(image)

    # Floor fill
    draw.polygon(polygon, fill=floor_color)

    # Furniture shadows (slightly offset dark fill drawn before the furniture)
    for item in furniture(room):
        pts = [pixel(mapping, x, z) for x, z in footprint(item)]
        shadow_pts = [(x + 4, y + 4) for x, y in pts]
        draw.polygon(shadow_pts, fill='#C8C0B0')

    # Furniture fills
    for index, item in enumerate(furniture(room), 1):
        points = [pixel(mapping, x, z) for x, z in footprint(item)]
        finish = next((a for a in appearance['objects'] if a['id'] == item['id']), None) if appearance else None
        fill = finish['color'] if finish else '#CDD5DC'
        outline = _darken(fill, 0.68)
        draw.polygon(points, fill=fill, outline=outline, width=2)

        cx, cy = pixel(mapping, item['transform'][12], item['transform'][14])
        label_color = '#FFFFFF' if _luminance(fill) < 140 else '#2A2A2A'

        # Category label
        cat = {'storage': 'cabinet', 'washerDryer': 'washer',
               'coffeeTable': 'table', 'nightstand': 'cabinet'}.get(item['category'], item['category'])
        if cat in {'chair', 'table', 'cabinet', 'bed', 'sofa', 'desk', 'stool',
                   'sink', 'toilet', 'bathtub', 'washer', 'refrigerator',
                   'stove', 'oven', 'shelf', 'television'}:
            draw.text((cx, cy - 8), cat, fill=label_color, anchor='mm',
                      font_size=12, stroke_width=1,
                      stroke_fill='#000000' if label_color == '#FFFFFF' else '#FFFFFF')
        draw.text((cx, cy + 8), str(index), fill=label_color, anchor='mm',
                  font_size=18, stroke_width=1,
                  stroke_fill='#000000' if label_color == '#FFFFFF' else '#FFFFFF')

    # Draw all accepted walls and real openings last, including interior walls.
    draw_structure(draw, room, lambda x,z: pixel(mapping,x,z), '#595653', floor_color, 7)

    return png(image), mapping, expected


def inspection_issues(expected, report):
    """Bounded, program-derived issue codes. Never display raw provider prose."""
    issues=[]
    def add(code,object_id=None):
        entry={'code':code,'objectID':object_id}
        if entry not in issues:issues.append(entry)
    if not isinstance(report,dict):return [{'code':'unchecked','objectID':None}]
    for field,code,wanted in [('topDown','viewpoint',True),('sameRoomShape','room_shape',True),('labelsOrGridVisible','labels',False)]:
        if report.get(field) is not wanted:add(code)
    if type(report.get('extraMajorObjects')) is not int or report['extraMajorObjects']!=0:add('furniture_count')
    objects=report.get('objects')
    if not isinstance(objects,list):add('furniture_count');return issues
    if (len(objects)!=len(expected) or any(not isinstance(o,dict) for o in objects)
            or {o.get('id') for o in objects if isinstance(o,dict)}!=set(expected)):
        add('furniture_count')
    for item in objects:
        if not isinstance(item,dict) or item.get('id') not in expected:continue
        key=item['id'];box=item.get('box')
        if item.get('visible') is not True:add('missing_furniture',key)
        if item.get('appearanceMatchesReferences') is not True:add('appearance',key)
        if (not isinstance(box,list) or len(box)!=4 or not all(type(v) in (int,float) and math.isfinite(v) and 0<=v<=1 for v in box)
                or box[0]>=box[2] or box[1]>=box[3]):add('unchecked',key);continue
        target=expected[key]
        for axis in (0,1):
            size=target[axis+2]-target[axis]
            if abs((box[axis]+box[axis+2]-target[axis]-target[axis+2])/2)>max(.012,size*.18):add('position',key)
            if not .7 <= (box[axis+2]-box[axis])/size <= 1.3:add('size',key)
    return issues[:300]


def inspection_schema(room):
    def obj(properties):
        return {'type':'object','properties':properties,'required':list(properties),'additionalProperties':False}
    item = obj({'id':{'type':'string','enum':[i['id'] for i in furniture(room)] or ['none']},
                'visible':{'type':'boolean'},
                'box':{'type':'array','items':{'type':'number'},'minItems':4,'maxItems':4},
                'appearanceMatchesReferences':{'type':'boolean'}})
    return obj({'topDown':{'type':'boolean'},'sameRoomShape':{'type':'boolean'},
                'extraMajorObjects':{'type':'integer'},'labelsOrGridVisible':{'type':'boolean'},
                'objects':{'type':'array','items':item}})


def validate_inspection(room, expected, report):
    def reject(message):
        raise Failure('room_preview_mismatch', message+'；候选已保留，没有自动重画或替换原稿。')
    if not (report.get('topDown') is True and report.get('sameRoomShape') is True
            and type(report.get('extraMajorObjects')) is int and report['extraMajorObjects']==0
            and report.get('labelsOrGridVisible') is False):
        reject('房间候选的视角、轮廓或主要物件核对未通过')
    objects = report.get('objects')
    if not isinstance(objects,list) or len(objects)!=len(expected) or {o.get('id') for o in objects}!=set(expected):
        reject('房间候选遗漏或重复了主要物件')
    for item in objects:
        box = item.get('box')
        if (item.get('visible') is not True or item.get('appearanceMatchesReferences') is not True
                or not isinstance(box,list) or len(box)!=4
                or not all(type(v) in (int,float) and math.isfinite(v) and 0<=v<=1 for v in box)
                or box[0]>=box[2] or box[1]>=box[3]):
            reject('部分物件的外观或可见位置无法核对')
        target = expected[item['id']]
        # A conservative pilot threshold, not centimetre-accurate measurement.
        for axis in (0,1):
            size = target[axis+2]-target[axis]
            center = (box[axis]+box[axis+2])/2
            if abs(center-(target[axis]+target[axis+2])/2)>max(.012,size*.18):
                reject('主要物件的位置明显偏离已确认布局')
            if not .7 <= (box[axis+2]-box[axis])/size <= 1.3:
                reject('主要物件的占位明显偏离已确认布局')
    return report


def validate_image(data, size=1024):
    require(isinstance(data,bytes) and 0<len(data)<=12_000_000, '房间候选图大小无法验证。')
    with Image.open(io.BytesIO(data)) as source:
        require(source.format=='PNG' and source.size==(size,size), '房间候选图的坐标画布已变化。')
        source.load()
        require('A' not in source.getbands() or source.getchannel('A').getextrema()==(255,255),
                '房间候选图不能包含透明或未完成的区域。')


def normalize_image(data, size=1024):
    require(isinstance(data,bytes) and 0<len(data)<=12_000_000,'房间候选图大小无法验证。')
    try:
        with Image.open(io.BytesIO(data)) as source:
            metadata={'format':source.format,'width':source.width,'height':source.height}
            require(source.format in ('PNG','JPEG','WEBP') and source.width==source.height and
                    size<=source.width<=4096 and source.getexif().get(274,1)==1,
                    '房间候选的画布比例或方向已变化，无法按原布局组合。')
            source.load()
            require('A' not in source.getbands() or source.getchannel('A').getextrema()==(255,255),
                    '房间候选包含透明或未完成的区域。')
            image=source.convert('RGB')
            if image.size!=(size,size):image=image.resize((size,size),Image.Resampling.LANCZOS)
            encoded=png(image)
        validate_image(encoded,size)
        return encoded,metadata
    except (OSError,ValueError):
        raise Failure('provider_image_invalid','房间候选图无法读取；提供商原始返回已保留，没有自动重发。') from None


def compose(layout, appearances, room_images):
    vertices = [v for room in layout['rooms'] for v in room['plan']['vertices']]
    minx,maxx = min(v['x'] for v in vertices),max(v['x'] for v in vertices)
    minz,maxz = min(v['z'] for v in vertices),max(v['z'] for v in vertices)
    scale = min(3800/max(1,maxx-minx),3800/max(1,maxz-minz))
    size = (max(512,int((maxx-minx)*scale)+140),max(512,int((maxz-minz)*scale)+140))
    output = Image.new('RGB',size,'#f8f5ef')
    def point(x,z): return ((x-minx)*scale+70,(z-minz)*scale+70)
    # Room pixels never change the saved layout or the combined room outline.
    for room in layout['rooms']:
        data,mapping = room_images[room['id']]
        with Image.open(io.BytesIO(data)) as source:
            ratio = mapping['scale']/scale
            coeff = (ratio,0,(minx-70/scale-mapping['originX'])*mapping['scale'],
                     0,ratio,(minz-70/scale-mapping['originZ'])*mapping['scale'])
            image = source.convert('RGB').transform(size,Image.Transform.AFFINE,coeff,Image.Resampling.BICUBIC)
        mask = Image.new('L',size,0)
        ImageDraw.Draw(mask).polygon([point(v['x'],v['z']) for v in room['plan']['vertices']],fill=255)
        output.paste(image,(0,0),mask)
    # Repaint all structure last so neighboring room images cannot hide it.
    draw = ImageDraw.Draw(output)
    for room in layout['rooms']:
        draw_structure(draw,room,point,'#595653',appearances[room['id']]['floor']['color'],
                       max(6,round(.07*scale)))
    return png(output)
