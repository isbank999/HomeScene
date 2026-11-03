"""Batch appearance assets; scanned geometry is never inferred from AI pixels."""
import io
import math
import re
from collections import deque

from PIL import Image, ImageDraw, ImageOps
from contract import Failure, require, sha
from room_preview import png, footprint
import source_context

CAPACITY=9
SIZE=1536
COMPOSITION='layout-atlas-v1'
GUIDE_VERSION='surface-guide-v5'
CAMERA_VERSION='camera-batches-v1'
EXTRACTION_VERSION='isolated-subjects-v1'
REPRESENTATION_VERSION='surface-aware-v2'
REVIEW_ISSUES={'atlas_unchecked','atlas_incomplete','atlas_cell_overlap','atlas_extra_object','atlas_missing_object','atlas_small_object','atlas_visual_review'}


def reviewed(condition,code,message):
    if not condition:raise Failure(code,message)


def facade_segments(room,item):
    """Clipped source-plane spans on existing walls, never an inferred depth."""
    w,h,d=item['dimensions'];t=item['transform'];major=max(w,d)
    if item['category']!='storage' or major<.6 or min(w,d)>.08 or h<1.4:return []
    vx,vz=(t[0],t[2]) if w>=d else (t[8],t[10]);axis=math.hypot(vx,vz)
    if axis<.9:return []
    vertices=room['plan']['vertices'];result=[]
    for a,b in zip(vertices,vertices[1:]+vertices[:1]):
        dx,dz=b['x']-a['x'],b['z']-a['z'];length=math.hypot(dx,dz)
        if abs((dx*vx+dz*vz)/(length*axis))<.94:continue
        if abs(dx*(t[14]-a['z'])-dz*(t[12]-a['x']))/length>.12:continue
        center=((t[12]-a['x'])*dx+(t[14]-a['z'])*dz)/length
        half=abs((dx*vx+dz*vz)/length)*major/2
        lo,hi=max(0,center-half),min(length,center+half)
        if hi-lo>.1:result.append(((a['x']+dx*lo/length,a['z']+dz*lo/length),(a['x']+dx*hi/length,a['z']+dz*hi/length)))
    return result if sum(math.dist(a,b) for a,b in result)>=major*.4 else []


def expected_representation(room,item,contextual=True):
    if facade_segments(room,item):return 'wall_facade'
    if contextual and source_context.elevated(item,room):return 'elevated_furniture'
    return 'floor_furniture'


def render_kind(kind):
    return {'wall_facade':'wall_facade','elevated_furniture':'elevated_asset'}.get(kind,'floor_asset')


def representation_issues(room,appearance,photo_ids,contextual=False):
    appearances={a['id']:a for a in appearance['objects']}
    issues=[]
    for item in furniture(room):
        rep=appearances[item['id']].get('representation')
        require(isinstance(rep,dict) and set(rep)=={'kind','evidenceSufficient','evidencePhotoIDs'},'外形依据尚未完整返回，原资料已保留。')
        refs=rep['evidencePhotoIDs']
        require(isinstance(refs,list) and 1<=len(refs)<=8 and len(set(refs))==len(refs) and set(refs)<=set(photo_ids))
        if rep['evidenceSufficient'] is not True or rep['kind']!=expected_representation(room,item,contextual):
            issues.append(item['id'])
    return issues


def validate_representations(room,appearance,photo_ids):
    reviewed(not representation_issues(room,appearance,photo_ids,True),'geometry_review_required',
             '这次未能稳定识别部分家具；原资料保留，可用现有照片重新准备方案。')


def composition(layout,appearances=None):
    vertices=[v for room in layout['rooms'] for v in room['plan']['vertices']]
    minx,maxx=min(v['x'] for v in vertices),max(v['x'] for v in vertices)
    minz,maxz=min(v['z'] for v in vertices),max(v['z'] for v in vertices)
    scale=min(3800/max(1,maxx-minx),3800/max(1,maxz-minz))
    frame={'width':max(512,int((maxx-minx)*scale)+140),'height':max(512,int((maxz-minz)*scale)+140),
           'scale':scale,'originX':minx-70/scale,'originZ':minz-70/scale}
    placements={}
    for room in layout['rooms']:
        for item in furniture(room):
            t=item['transform'];corners=[[(x-frame['originX'])*scale,(z-frame['originZ'])*scale] for x,z in footprint(item)]
            require(abs(t[0]*t[10]-t[8]*t[2])>.05,'家具的俯视朝向尚不适合生成预览，请先核对摆放。')
            require(max(v[0] for v in corners)-min(v[0] for v in corners)>=3 and
                    max(v[1] for v in corners)-min(v[1] for v in corners)>=3,'有主要家具在全屋预览中过小，请先按区域准备。')
            require(all(0<=x<frame['width'] and 0<=z<frame['height'] for x,z in corners),'有家具超出全屋预览范围，请先核对布局。')
            placement={'corners':corners}
            if appearances is not None:
                app=next(a for a in appearances[room['id']]['objects'] if a['id']==item['id'])
                placement['renderKind']=render_kind(app['representation']['kind'])
            placements[room['id']+'/'+item['id']]=placement
    return {'version':COMPOSITION,'frame':frame,'placements':placements}


def project(data,item,mapping):
    """Map a canonical top-view asset to the exact scanned XZ basis, not a
    thumbnail or an axis-aligned bounding box. This preserves yaw/reflection
    and the full physical footprint even when the drawing has another ratio.
    """
    with Image.open(io.BytesIO(data)) as source:
        source=source.convert('RGBA');bounds=source.getchannel('A').getbbox()
        require(bounds is not None,'家具外观为空。');source=source.crop(bounds)
        t=item['transform'];w,_,depth=item['dimensions'];scale=mapping['scale']
        a,b=t[0]*w*scale/source.width,t[8]*depth*scale/source.height
        d,e=t[2]*w*scale/source.width,t[10]*depth*scale/source.height
        c=(t[12]-mapping['originX'])*scale-(a*source.width+b*source.height)/2
        f=(t[14]-mapping['originZ'])*scale-(d*source.width+e*source.height)/2
        det=a*e-b*d;require(abs(det)>1e-9,'家具投影无法验证。')
        points=[((x-mapping['originX'])*scale,(z-mapping['originZ'])*scale) for x,z in footprint(item)]
        left,top=math.floor(min(p[0] for p in points)),math.floor(min(p[1] for p in points))
        width,height=math.ceil(max(p[0] for p in points))-left,math.ceil(max(p[1] for p in points))-top
        require(0<width<=4096 and 0<height<=4096,'家具投影范围无法验证。')
        inverse=(e/det,-b/det,(e*(left-c)-b*(top-f))/det,
                 -d/det,a/det,(-d*(left-c)+a*(top-f))/det)
        return source.transform((width,height),Image.Transform.AFFINE,inverse,resample=Image.Resampling.BICUBIC,fillcolor=(0,0,0,0)),left,top


def furniture(room):
    return sorted((item for item in room['sourceObjects'] if item['kind']=='furniture'),key=lambda item:item['id'])


def view_counts(room):
    items=furniture(room);facades=sum(bool(facade_segments(room,item)) for item in items)
    return [len(items)-facades,facades]


def pages(room,camera_separated=False):
    items=furniture(room)
    groups=([item for item in items if not facade_segments(room,item)],
            [item for item in items if facade_segments(room,item)]) if camera_separated else (items,)
    return [group[start:start+CAPACITY] for group in groups for start in range(0,len(group),CAPACITY)]


def page_count(counts):
    return sum((count+CAPACITY-1)//CAPACITY for count in counts)


def cells(items):
    require(1<=len(items)<=CAPACITY)
    side=math.ceil(math.sqrt(len(items)));cell=SIZE//side
    return side,[{'id':item['id'],'cell':[i%side*cell,i//side*cell,(i%side+1)*cell,(i//side+1)*cell]}
                 for i,item in enumerate(items)]


def guide(items,appearance=None):
    side,slots=cells(items)
    views={'front_elevation' if next(value for value in appearance['objects'] if value['id']==item['id']).get('representation',{}).get('kind')=='wall_facade'
           else 'overhead' for item in items} if appearance else {'overhead'}
    require(len(views)==1,'俯视家具与柜门正面需分别绘制，请重新准备方案。')
    camera=next(iter(views))
    image=Image.new('RGBA',(SIZE,SIZE),'#f6f3ed');draw=ImageDraw.Draw(image)
    for i,(item,slot) in enumerate(zip(items,slots),1):
        a=next(value for value in appearance['objects'] if value['id']==item['id']) if appearance else {'color':'#d8cbb7'}
        left,top,right,bottom=slot['cell'];cx,cy=(left+right)/2,(top+bottom)/2
        rep=a.get('representation',{})
        facade=rep.get('kind')=='wall_facade'
        width,depth=(max(item['dimensions'][0],item['dimensions'][2]),item['dimensions'][1]) if facade else (item['dimensions'][0],item['dimensions'][2])
        cell=right-left;scale=cell*.54/max(width,depth)
        # This board teaches camera/view identity, not physical occupancy.
        # A scanned cabinet front can be only 2 cm deep; keep its schematic
        # roof visible without changing any accepted dimensions or placement.
        w,h=max(cell*.14,width*scale),max(cell*.14,depth*scale)
        x0,y0,x1,y1=cx-w/2,cy-h/2,cx+w/2,cy+h/2
        draw.rectangle((left+3,top+3,right-4,bottom-4),outline='#586675',width=4)
        category=item['category']
        # Only an explicit appearance description supplies the round-top cue;
        # square source bounds alone cannot distinguish a round and square table.
        style=a.get('style','').lower()
        round_top=not facade and category in ('table','nightstand') and bool(re.search(r'\b(?:round|circular)\b|圆形|圆桌',style))
        if round_top:draw.ellipse((x0,y0,x1,y1),fill=a['color'],outline='#334455',width=3)
        else:draw.rounded_rectangle((x0,y0,x1,y1),radius=min(w,h)*.05,fill=a['color'],outline='#334455',width=3)
        # A camera cue, not a replacement furniture design: top panels only,
        # pillows above mattress, chair seat below a narrow backrest cap.
        if facade:
            for u in (.25,.5,.75):draw.line((x0+w*u,y0+h*.04,x0+w*u,y1-h*.04),fill='#746352',width=3)
        elif category=='bed':
            draw.rectangle((x0+w*.04,y0+h*.02,x1-w*.04,y0+h*.07),fill='#6d6256')
            for l,r in ((.08,.46),(.54,.92)):
                draw.rounded_rectangle((x0+w*l,y0+h*.1,x0+w*r,y0+h*.28),radius=min(w,h)*.025,fill='#f1eadc',outline='#746d62',width=2)
            draw.line((x0+w*.04,y0+h*.34,x1-w*.04,y0+h*.34),fill='#746d62',width=3)
        elif category in ('chair','sofa'):
            draw.rectangle((x0,y0,x1,y0+h*.13),fill='#746352',outline='#334455',width=2)
            draw.line((x0+w*.12,y0+h*.2,x0+w*.12,y1-h*.1),fill='#746352',width=5)
            draw.line((x1-w*.12,y0+h*.2,x1-w*.12,y1-h*.1),fill='#746352',width=5)
        elif round_top:
            draw.ellipse((x0+w*.07,y0+h*.07,x1-w*.07,y1-h*.07),outline='#8b7a68',width=2)
        elif category in ('table','storage','nightstand'):
            draw.rectangle((x0+w*.07,y0+h*.07,x1-w*.07,y1-h*.07),outline='#8b7a68',width=2)
        draw.text((cx,top+cell*.1),str(i),fill='#111111',anchor='mm',font_size=30)
        draw.text((cx,bottom-cell*.1),'facade front' if facade else category[:24],fill='#111111',anchor='mm',font_size=22)
        slot['expectedView']='front_elevation' if facade else 'overhead'
        slot['expectedAppearance']=a.get('style','')
        slot['topShape']='round' if round_top else 'from_references'
    return png(image),{'size':SIZE,'gridSide':side,'slots':slots,'guideVersion':GUIDE_VERSION,
                       'cameraView':camera,'cameraVersion':CAMERA_VERSION,'schematicOnly':True}


def normalize(data):
    require(isinstance(data,bytes) and 0<len(data)<=18_000_000,'批量外观图过大或为空。')
    try:
        with Image.open(io.BytesIO(data)) as source:
            metadata={'format':source.format,'width':source.width,'height':source.height}
            require(source.format=='PNG' and source.width==source.height and 768<=source.width<=4096,
                    '批量外观图的画布或透明格式无法验证；原始返回已保留。')
            source.load();image=source.convert('RGBA')
            require(image.getchannel('A').getextrema()[0]==0,'提供商没有返回透明背景；没有自动重画。')
            if image.size!=(SIZE,SIZE):image=image.resize((SIZE,SIZE),Image.Resampling.LANCZOS)
        return png(image),metadata
    except (OSError,ValueError):
        raise Failure('atlas_invalid','批量外观图无法读取；原始返回已保留，没有自动重发。') from None


def diagnostic_preview(data):
    """Contain a nonconforming raw PNG for viewing ONLY. Never a cell atlas.
    Publication keeps normalize()'s square/transparent requirements. Padding
    cannot repair ignored cell geometry, cropped objects or a wrong camera.
    """
    require(isinstance(data,bytes) and 0<len(data)<=18_000_000)
    try:
        with Image.open(io.BytesIO(data)) as source:
            require(source.format=='PNG' and all(768<=v<=4096 for v in source.size) and .5<=source.width/source.height<=2)
            source.load();image=source.convert('RGBA');alpha=image.getchannel('A').getextrema()
            require(alpha[0]==0 and alpha[1]>8)
            fitted=ImageOps.contain(image,(SIZE,SIZE),Image.Resampling.LANCZOS)
            canvas=Image.new('RGBA',(SIZE,SIZE));canvas.alpha_composite(fitted,((SIZE-fitted.width)//2,(SIZE-fitted.height)//2))
            return png(canvas),{'diagnosticOnly':True,'width':source.width,'height':source.height,
                                'fit':'contain-centre','cellMappingVerified':False}
    except (OSError,ValueError):raise Failure('atlas_invalid','保留的原始候选无法读取。') from None


def extract(data,items):
    side,slots=cells(items);cell=SIZE//side
    result={};proof={}
    with Image.open(io.BytesIO(data)) as source:
        require(source.format=='PNG' and source.size==(SIZE,SIZE),'批量画布无法核对。')
        source=source.convert('RGBA');alpha=source.getchannel('A').point(lambda p:255 if p>8 else 0)
        # The visible contents must stay within each fixed cell. Otherwise an
        # object crossing cells would be silently clipped into another asset.
        for i in range(side*side):
            box=(i%side*cell,i//side*cell,(i%side+1)*cell,(i//side+1)*cell)
            visible=alpha.crop(box).getbbox()
            if i>=len(items):
                reviewed(visible is None,'atlas_extra_object','家具候选出现了额外物品，本次未采用。');continue
            reviewed(visible is not None,'atlas_missing_object','家具候选仍有遗漏，原资料已保留。')
            margin=max(8,round(cell*.035))
            reviewed(min(visible[:2])>=margin and max(visible[2:])<=cell-margin,'atlas_cell_overlap',
                    '部分家具外观没有正确分开，暂不能组合全屋；生成记录已保留。')
            reviewed(min(visible[2]-visible[0],visible[3]-visible[1])>=16,'atlas_small_object','家具候选过小，暂时无法核对外观。')
            actual=(box[0]+visible[0],box[1]+visible[1],box[0]+visible[2],box[1]+visible[3])
            key=items[i]['id'];result[key]=png(source.crop(actual));proof[key]=[v/SIZE for v in actual]
    return result,proof


def isolated_candidates(data,items):
    """Complete subjects for a sheet whose objects drift across cells.
    Keep complete disconnected subjects, never split a joined silhouette or
    approve its camera/style. An independent identity/view check must pass
    before the caller can promote these crops to composition assets.
    """
    side,slots=cells(items)
    with Image.open(io.BytesIO(data)) as original:
        require(original.format=='PNG' and original.size==(SIZE,SIZE))
        source=original.convert('RGBA');mask=bytearray(source.getchannel('A').point(lambda p:int(p>16)).tobytes())
        components=[]
        for start,value in enumerate(mask):
            if not value:continue
            mask[start]=0;queue=deque([start]);left=top=SIZE;right=bottom=count=0
            while queue:
                i=queue.popleft();x,y=i%SIZE,i//SIZE;count+=1
                left=min(left,x);top=min(top,y);right=max(right,x+1);bottom=max(bottom,y+1)
                for neighbor in (i-1 if x else -1,i+1 if x+1<SIZE else -1,i-SIZE if y else -1,i+SIZE if y+1<SIZE else -1):
                    if neighbor>=0 and mask[neighbor]:mask[neighbor]=0;queue.append(neighbor)
            components.append({'box':[left,top,right,bottom],'pixels':count})
            require(len(components)<=64,'外观碎片过多，无法安全分开。')
        minimum=max(64,SIZE*SIZE//1000)
        major=[dict(box=c['box'][:],pixels=c['pixels']) for c in components if c['pixels']>=minimum]
        require(len(major)==len(items),'独立外观数量无法核对，不拆开相连的物体。')
        ignored=0
        for c in components:
            if c['pixels']>=minimum:continue
            def gap(other):
                a,b=c['box'],other['box'];return math.hypot(max(0,a[0]-b[2],b[0]-a[2]),max(0,a[1]-b[3],b[1]-a[3]))
            distances=sorted((gap(m),i) for i,m in enumerate(major))
            if distances[0][0]<=SIZE/side*.08 and (len(distances)==1 or distances[1][0]-distances[0][0]>SIZE/side*.02):
                m=major[distances[0][1]];a,b=m['box'],c['box'];m['box']=[min(a[0],b[0]),min(a[1],b[1]),max(a[2],b[2]),max(a[3],b[3])];m['pixels']+=c['pixels']
            elif c['pixels']<=4:ignored+=c['pixels']
            else:raise Failure('atlas_ambiguous_component','有未归属的外观部件，未自动删除或采用。')
        require(ignored<=32,'有未归属的外观碎片，未自动采用。')
        result={};proof={};used=set();boxes=[];cell=SIZE//side
        for m in major:
            a=m['box'];cx,cy=(a[0]+a[2])/2,(a[1]+a[3])/2
            distances=sorted((math.hypot(cx-(s['cell'][0]+s['cell'][2])/2,cy-(s['cell'][1]+s['cell'][3])/2),i) for i,s in enumerate(slots))
            require(distances[0][0]<=cell*.4 and (len(distances)==1 or distances[1][0]-distances[0][0]>cell*.08),'外观与原对象的对应不明确。')
            index=distances[0][1];require(index not in used,'多个物体落在同一对象位置，未自动猜测身份。');used.add(index)
            box=[max(0,a[0]-2),max(0,a[1]-2),min(SIZE,a[2]+2),min(SIZE,a[3]+2)]
            require(box[0]>0 and box[1]>0 and box[2]<SIZE and box[3]<SIZE,'外观碰到画布边缘，无法确认主体完整。')
            require(min(box[2]-box[0],box[3]-box[1])>=16,'独立外观过小，暂不能采用。')
            require(all(box[2]<=b[0] or b[2]<=box[0] or box[3]<=b[1] or b[3]<=box[1] for b in boxes),'外观范围有交叠，未裁断物体。')
            boxes.append(box);key=items[index]['id'];result[key]=png(source.crop(box))
            proof[key]={'bounds':[v/SIZE for v in box],'pixels':m['pixels']}
        return result,{'imageDigest':sha(data),'objects':proof,'ignoredTinyPixels':ignored,'requiresVisualInspection':True,'canPublish':False}


def inspection_schema(items):
    def obj(properties):return {'type':'object','properties':properties,'required':list(properties),'additionalProperties':False}
    item=obj({'id':{'type':'string','enum':[item['id'] for item in items]},'objectCount':{'type':'integer'},
              **{key:{'type':'boolean'} for key in ('visible','categoryMatches','appearanceMatchesReferences','topDown','frontFacesBottom','isolated','expectedViewMatches','identityMatches')}})
    return obj({'noLabels':{'type':'boolean'},'objects':{'type':'array','items':item}})


def validate_inspection(items,value,views=None):
    expected={item['id'] for item in items}
    require(isinstance(value,dict) and value.get('noLabels') is True and isinstance(value.get('objects'),list),
            '批量外观核对未完成，未形成可确认方案。')
    objects=value['objects']
    require(len(objects)==len(expected) and all(isinstance(item,dict) for item in objects) and
            {item.get('id') for item in objects}==expected,'批量图中的物件遗漏或身份不一致。')
    def valid_view(item):
        if views is None:return item.get('topDown') is True and item.get('frontFacesBottom') is True
        return item.get('expectedViewMatches') is True and item.get('identityMatches') is True and (
            (views[item['id']]=='front_elevation' and item.get('topDown') is False and item.get('frontFacesBottom') is False) or
            (views[item['id']]=='overhead' and item.get('topDown') is True and item.get('frontFacesBottom') is True))
    reviewed(all(type(item.get('objectCount')) is int and item['objectCount']==1 and valid_view(item) and
                all(item.get(key) is True for key in ('visible','categoryMatches','appearanceMatchesReferences','isolated'))
                for item in objects),'atlas_visual_review','部分家具的款式、数量或方向核对未通过；候选保留，没有自动重画。')
    return value
