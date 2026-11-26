"""Photo-derived portable material patches. No model-provided paths or URLs."""
import io,math,re
from contract import canonical,number,require,sha
from model_recipe import exact
VERSION='photo-material-v1'


def validate(spec,room_id,photos):
    exact(spec,['materialID','photoID','quad','quarterTurns','lighting'])
    require(isinstance(spec['materialID'],str) and re.fullmatch('[a-zA-Z][a-zA-Z0-9_]{0,39}',spec['materialID']) is not None)
    photo=next((p for p in photos if p['id']==spec['photoID'] and p['roomID']==room_id),None)
    require(photo is not None,'材质参考照片与房间不对应。')
    q=spec['quad'];require(isinstance(q,list) and len(q)==4 and all(isinstance(p,list) and len(p)==2 and all(number(v,1) and 0<=v<=1 for v in p) for p in q))
    cross=[(b[0]-a[0])*(c[1]-b[1])-(b[1]-a[1])*(c[0]-b[0]) for a,b,c in zip(q,q[1:]+q[:1],q[2:]+q[:2])]
    require(all(c>1e-7 for c in cross),'材质选区顺序或形状无法验证。')
    require(abs(sum(a[0]*b[1]-a[1]*b[0] for a,b in zip(q,q[1:]+q[:1])))/2>=.001,'材质选区太小。')
    require(type(spec['quarterTurns']) is int and spec['quarterTurns'] in (0,1,2,3))
    require(spec['lighting'] in ('preserve','flatten-broad-shading'))
    return photo


def display_image(photo,data):
    from PIL import Image,ImageCms,ImageOps
    require(isinstance(data,bytes) and 0<len(data)<=6_000_000 and sha(data)==photo['digest'],'材质源照片已变化。')
    with Image.open(io.BytesIO(data)) as raw:
        require(raw.format=='JPEG' and raw.size==(photo['width'],photo['height']) and max(raw.size)<=6000)
        image=ImageOps.exif_transpose(raw).convert('RGB');icc=raw.info.get('icc_profile')
        if icc:
            require(len(icc)<=1_000_000)
            try:image=ImageCms.profileToProfile(image,ImageCms.ImageCmsProfile(io.BytesIO(icc)),ImageCms.createProfile('sRGB'),outputMode='RGB')
            except (OSError,ValueError,ImageCms.PyCMSError):require(False,'照片色彩描述无法读取。')
    rotation=(photo.get('pose') or {}).get('displayRotation',0);require(rotation in (0,90,180,270))
    return image.rotate(-rotation,expand=True) if rotation else image


def perspective(quad,width,height,size):
    """Output-pixel -> source-pixel homography, with no resampling of originals."""
    p=[(x*(width-1),y*(height-1)) for x,y in quad]
    (x0,y0),(x1,y1),(x2,y2),(x3,y3)=p
    dx1=x1-x2;dx2=x3-x2;dx3=x0-x1+x2-x3
    dy1=y1-y2;dy2=y3-y2;dy3=y0-y1+y2-y3
    if abs(dx3)+abs(dy3)<1e-9:g=h=0
    else:
        den=dx1*dy2-dx2*dy1;require(abs(den)>1e-8)
        g=(dx3*dy2-dx2*dy3)/den;h=(dx1*dy3-dx3*dy1)/den
    require(min(1,1+g,1+h,1+g+h)>1e-5)
    a=x1-x0+g*x1;b=x3-x0+h*x3;d=y1-y0+g*y1;e=y3-y0+h*y3;n=size-1
    return (a/n,b/n,x0,d/n,e/n,y0,g/n,h/n)


def extract(spec,room_id,photos,read_photo,*,size=1024,minimum_source_edge=24):
    from PIL import Image,ImageFilter,ImageStat
    require(type(size) is int and 256<=size<=2048)
    require(type(minimum_source_edge) is int and 1<=minimum_source_edge<=24)
    photo=validate(spec,room_id,photos);image=display_image(photo,read_photo(photo));w,h=image.size
    points=[(x*(w-1),y*(h-1)) for x,y in spec['quad']]
    require(min(math.dist(a,b) for a,b in zip(points,points[1:]+points[:1]))>=minimum_source_edge,'材质选区清晰度不足。')
    patch=image.transform((size,size),Image.Transform.PERSPECTIVE,perspective(spec['quad'],w,h,size),Image.Resampling.BICUBIC)
    if spec['quarterTurns']:patch=patch.rotate(-90*spec['quarterTurns'],expand=False)
    if spec['lighting']=='flatten-broad-shading':
        field=patch.convert('L').filter(ImageFilter.GaussianBlur(size/8));median=ImageStat.Stat(field).median[0]
        require(median>=8,'选区过暗，不能推断材质纹理。');corrected=[]
        for rgb,level in zip(patch.getdata(),field.getdata()):
            gain=max(.75,min(1.33,median/max(16,level)));corrected.append(tuple(min(255,round(c*gain)) for c in rgb))
        patch.putdata(corrected)
    buffer=io.BytesIO();patch.save(buffer,format='PNG',optimize=True);png=buffer.getvalue()
    median='#'+''.join(f'{round(v):02X}' for v in ImageStat.Stat(patch.resize((64,64))).median)
    return png,{'version':VERSION,'materialID':spec['materialID'],'roomID':room_id,'photoID':photo['id'],'sourceDigest':photo['digest'],
        'specDigest':sha(canonical(spec)),'digest':sha(png),'bytes':len(png),'width':size,'height':size,'displaySourceSize':[w,h],
        'colorSpace':'sRGB','medianColor':median,'lighting':spec['lighting'],'approximateAlbedo':True,'imageGenerationCalls':0}


def normalize_illuminant(png,color):
    """Keep photographed grain; remove the crop's overall light/color cast.

    The appearance color is an explicit, photo-supported modelling decision,
    not a claim of calibrated physical albedo. Originals are never modified.
    """
    from PIL import Image,ImageStat
    require(isinstance(color,str) and re.fullmatch('#[a-fA-F0-9]{6}',color) is not None)
    require(isinstance(png,bytes) and 0<len(png)<=20_000_000)
    with Image.open(io.BytesIO(png)) as image:
        require(image.format=='PNG' and image.mode=='RGB' and 256<=min(image.size) and max(image.size)<=2048)
        image.load();median=ImageStat.Stat(image).median
        require(min(median)>=8,'选区过暗，不能校正材质受光。')
        target=[int(color[i:i+2],16) for i in (1,3,5)]
        gain=[target[i]/median[i] for i in range(3)]
        require(all(.25<=v<=4 for v in gain),'选区受光与物件主色差异过大。')
        image=Image.merge('RGB',tuple(c.point([min(255,round(v*g)) for v in range(256)]) for c,g in zip(image.split(),gain)))
        out=io.BytesIO();image.save(out,format='PNG',optimize=True);data=out.getvalue()
    return data,{'sourcePatchDigest':sha(png),'digest':sha(data),'appearanceColor':color,
                 'sourceMedianColor':'#'+''.join(f'{int(c):02X}' for c in median),
                 'colorTreatment':'photo-grain-with-estimated-illuminant-normalization','approximateAlbedo':True}


def fine_leather_grain(png,color):
    """Keep source microvariation without repeating chair edges as upholstery."""
    return fine_surface_grain(png,color,.03,8)


def tile_grout(png):
    """A portable, narrow joint around one photographed tile; no new geometry."""
    from PIL import Image,ImageDraw,ImageStat
    with Image.open(io.BytesIO(png)) as image:
        image=image.convert('RGB');w,h=image.size
        require(256<=min(w,h) and max(w,h)<=2048)
        # Match the accepted sample's grout contrast in linear light.
        def shade(value):
            c=value/255;linear=c/12.92 if c<=.04045 else ((c+.055)/1.055)**2.4
            c=linear*.84
            return round(255*(12.92*c if c<=.0031308 else 1.055*c**(1/2.4)-.055))
        color=tuple(shade(v) for v in ImageStat.Stat(image).median)
        edge=max(1,round(min(w,h)*3/512))
        ImageDraw.Draw(image).rectangle((0,0,w-1,h-1),outline=color,width=edge)
        out=io.BytesIO();image.save(out,format='PNG',optimize=True)
    return out.getvalue()


def fine_surface_grain(png,color,strength=.12,radius=12):
    """Retain fine observed grain without tiling photographed furniture edges."""
    from PIL import Image,ImageFilter,ImageChops
    with Image.open(io.BytesIO(png)) as image:
        image.load();grey=image.convert('L');detail=ImageChops.subtract(grey,grey.filter(ImageFilter.GaussianBlur(radius)),offset=128)
        channels=[]
        for i in (1,3,5):
            c=int(color[i:i+2],16);channels.append(detail.point([max(0,min(255,round(c*(1+(v-128)/128*strength)))) for v in range(256)]))
        result=Image.merge('RGB',channels);out=io.BytesIO();result.save(out,format='PNG',optimize=True)
    return out.getvalue()
