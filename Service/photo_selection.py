"""Local reference diversity, not object recognition or a coverage guarantee."""
import io
import math

from PIL import Image, ImageDraw, ImageFilter, ImageStat, ImageOps
from contract import require, sha

VERSION = 'album-views-v1'
LIMIT = 8


def select(photos, load, limit=LIMIT):
    """Use real camera separation where present and visual variety otherwise.
    Never infer a pose, delete a source, or send a model request.
    """
    records = []
    for photo in sorted(photos, key=lambda p: p['id']):
        data = load(photo)
        require(sha(data) == photo['digest'], '参考照片已变化，请保留资料后重新准备。')
        with Image.open(io.BytesIO(data)) as source:
            image = source.convert('RGB')
            rotation = (photo.get('pose') or {}).get('displayRotation', 0)
            if rotation: image = image.rotate(-rotation, expand=True)
            image.thumbnail((160, 160))
            small = image.resize((12, 12), Image.Resampling.BOX)
            descriptor = [v / 255 for v in small.tobytes()]
            colors = []
            for band in image.split():
                counts = band.histogram(); total = sum(counts)
                colors.extend(math.sqrt(sum(counts[i:i+16]) / total) for i in range(0,256,16))
            gray = image.convert('L')
            histogram = gray.histogram(); pixels = sum(histogram)
            clipped = (sum(histogram[:12]) + sum(histogram[244:])) / pixels
            edges = ImageStat.Stat(gray.filter(ImageFilter.FIND_EDGES)).mean[0] / 255
            quality = max(.25, 1 - .7 * clipped) * (.8 + min(.2, edges))
        records.append({'photo': photo, 'descriptor': descriptor, 'colors': colors, 'quality': quality})
    if not records: return [], {'version': VERSION, 'selectedPhotoIDs': [], 'availablePhotoCount': 0}

    def visual(a, b):
        spatial = math.sqrt(sum((x-y)**2 for x,y in zip(a['descriptor'], b['descriptor'])) / len(a['descriptor']))
        colors = math.sqrt(sum((x-y)**2 for x,y in zip(a['colors'], b['colors'])) / 6)
        return .4 * spatial + .6 * colors

    def distance(a, b):
        difference = visual(a, b)
        x, y = ((r['photo'].get('pose') or {}).get('transform') for r in (a, b))
        if x and y:
            position = min(1, math.dist(x[12:15], y[12:15]) / 1.5)
            direction = min(1, math.dist(x[8:11], y[8:11]) / 1.4)
            return .55 * difference + .3 * position + .15 * direction
        return difference

    # Start at a representative, reasonably exposed view rather than a UUID.
    first = min(records, key=lambda r: sum(visual(r, other) for other in records) / r['quality'])
    chosen = [first]; remaining = [r for r in records if r is not first]
    while remaining and len(chosen) < limit:
        # Exact duplicate unpositioned images add no visual evidence.
        remaining = [r for r in remaining if r['photo'].get('pose') or
                     all(r['photo']['digest'] != q['photo']['digest'] for q in chosen)]
        if not remaining: break
        next_view = max(remaining, key=lambda r: min(distance(r, q) for q in chosen) * r['quality'])
        chosen.append(next_view); remaining.remove(next_view)
    selected = [r['photo'] for r in chosen]
    return selected, {'version': VERSION, 'selectedPhotoIDs': [p['id'] for p in selected],
                      'availablePhotoCount': len(photos),
                      'positionedPhotoCount': sum(bool(p.get('pose')) for p in selected),
                      'completeCoverageVerified': False}


def bundle(photos, load):
    """Keep all views in an album plus up to seven detail reference images.
    There are at most eight reference images per call, as before. The album
    is context, not proof that a small or occluded object is visible.
    """
    if len(photos)<=LIMIT:
        selected,proof=select(photos,load)
        return selected,None,{**proof,'overviewPhotoIDs':[]}
    selected,proof=select(photos,load,limit=LIMIT-1)
    ordered=sorted(photos,key=lambda p:p['id']);columns=math.ceil(math.sqrt(len(ordered)*1.4))
    rows=math.ceil(len(ordered)/columns);tile_width=3072//columns;tile_height=min(640,4096//rows)
    canvas=Image.new('RGB',(columns*tile_width,rows*tile_height),'#f7f4ee');draw=ImageDraw.Draw(canvas)
    for index,photo in enumerate(ordered):
        data=load(photo);require(sha(data)==photo['digest'])
        with Image.open(io.BytesIO(data)) as source:
            image=source.convert('RGB');rotation=(photo.get('pose') or {}).get('displayRotation',0)
            if rotation:image=image.rotate(-rotation,expand=True)
            image=ImageOps.contain(image,(tile_width-12,tile_height-28))
            x=index%columns*tile_width;y=index//columns*tile_height
            canvas.paste(image,(x+(tile_width-image.width)//2,y))
        draw.text((x+6,y+tile_height-21),'Photo '+str(index+1),fill='#352b26')
    output=io.BytesIO();canvas.save(output,format='JPEG',quality=88)
    album={'data':output.getvalue(),'photos':[{'number':n+1,'id':p['id']} for n,p in enumerate(ordered)]}
    return selected,album,{**proof,'overviewPhotoIDs':[p['id'] for p in ordered],
                          'overviewDigest':sha(album['data']),'referenceImageCount':len(selected)+1}
