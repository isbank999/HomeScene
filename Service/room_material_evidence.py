"""Room-scoped observed material inputs, never geometry or final PBR output.

The caller validates camera/depth provenance before supplying observations.
Hashes bind this sidecar to the exact source geometry and source images. This
module retains uncertainty; it never fills missing evidence with preset colours.
"""
import copy
import io
import math
import statistics
from PIL import Image,ImageChops
from contract import canonical,digest,require,sha

VERSION='room-observed-material-input-v1'


def rgb(value):
    require(isinstance(value,str) and len(value)==7 and value[0]=='#')
    try:return [int(value[i:i+2],16) for i in (1,3,5)]
    except ValueError:require(False,'观察颜色不是有效色值。')


def independent(a,b):
    x,y=a['cameraTransform'],b['cameraTransform']
    distance=math.dist(x[12:15],y[12:15]);dot=sum(u*v for u,v in zip(x[8:11],y[8:11]))
    return distance>=.15 or math.degrees(math.acos(max(-1,min(1,dot))))>=10


def load_image(value,expected,reader):
    require(digest(value));data=reader(value)
    require(isinstance(data,bytes) and len(data)<=12_000_000 and sha(data)==value,'材质参考已变化。')
    with Image.open(io.BytesIO(data)) as raw:
        require(list(raw.size)==expected and 0<raw.width<=2048 and 0<raw.height<=2048)
        return raw.copy()


def texture(view,reader):
    if not view.get('maskDigest') or not view.get('regionMapDigest'):return None,None
    image=load_image(view['imageDigest'],view['imageSize'],reader).convert('RGB')
    mask=load_image(view['maskDigest'],view['imageSize'],reader)
    region=load_image(view['regionMapDigest'],view['imageSize'],reader)
    require(mask.mode=='L' and region.mode=='RGBA')
    colors=region.getcolors(maxcolors=65536);require(colors is not None)
    visible=[colour[:3] for _,colour in colors if colour[3]>=200]
    if not visible:return None,None
    primary=rgb(view['observedColour']);closest=min(set(visible),key=lambda c:(sum((c[i]-primary[i])**2 for i in range(3)),c))
    difference=ImageChops.difference(region.convert('RGB'),Image.new('RGB',region.size,closest))
    channels=[c.point(lambda p:255 if p==0 else 0) for c in difference.split()]
    valid=mask.point(lambda p:255 if p>=200 else 0)
    for channel in channels:valid=ImageChops.multiply(valid,channel)
    valid=ImageChops.multiply(valid,region.getchannel('A').point(lambda p:255 if p>=200 else 0))
    w,h=image.size;raw=valid.tobytes();previous=[0]*(w+1);row_best=[]
    # Largest fully contained square per row. No manual crop, inpainting, or
    # invented texture. Actual source pixels remain unchanged.
    for y in range(h):
        current=[0]*(w+1);best=(0,0,0,0)
        for x in range(w):
            if raw[y*w+x]:
                side=1+min(previous[x],previous[x+1],current[x]);current[x+1]=side
                if side>best[0]:best=(side,x-side+1,y-side+1,x+1)
        if best[0]>=24:row_best.append((best[0],best[1],best[2],best[3],y+1))
        previous=current
    points=view['supportedPixels']
    for side,left,top,right,bottom in sorted(row_best,key=lambda p:(-p[0],p[2],p[1]))[:100]:
        anchors=sum(left<=p[0]<right and top<=p[1]<bottom for p in points)
        if anchors<4:continue
        patch=image.crop((left,top,right,bottom));out=io.BytesIO();patch.save(out,format='PNG');data=out.getvalue()
        return {'digest':sha(data),'sourceRectPixels':[left,top,right,bottom],'sourceImageDigest':view['imageDigest'],
            'sourcePhotoDigest':view['sourcePhotoDigest'],'sourceObservationID':view['id'],
            'maskDigest':view['maskDigest'],'regionMapDigest':view['regionMapDigest'],'measuredAnchorCount':anchors,
            'nativePatchSize':[side,side],'sourcePixelsModified':False,'metresPerTexel':None,
            'usage':'visual-reference-only','uvMappingVerified':False,'albedoVerified':False},data
    return None,None


def build(room_id,coordinate_session_id,geometry,observations,reader):
    require(isinstance(room_id,str) and isinstance(coordinate_session_id,str))
    require(isinstance(geometry,list) and 0<len(geometry)<=512)
    geometry_digest=sha(canonical(geometry));objects={o['id']:o for o in geometry}
    require(len(objects)==len(geometry))
    require(isinstance(observations,list) and len(observations)<=512)
    grouped={key:[] for key in objects};seen=set()
    for value in observations:
        require(value['roomID']==room_id and value['coordinateSessionID']==coordinate_session_id)
        require(value['geometryDigest']==geometry_digest,'外观证据不属于当前结构版本。')
        require(value['sourceObjectID'] in objects)
        key=(value['sourceObjectID'],value['frameKey']);require(key not in seen,'同一帧不能重复计为多视角证据。');seen.add(key)
        require(digest(value['sourcePhotoDigest']) and digest(value['evidenceDigest']))
        require(isinstance(value['id'],str) and isinstance(value['frameKey'],str))
        rgb(value['observedColour'])
        camera=value['cameraTransform'];require(isinstance(camera,list) and len(camera)==16 and all(type(v) in (int,float) and math.isfinite(v) for v in camera))
        axes=[camera[i:i+3] for i in (0,4,8)]
        require(all(abs(sum(v*v for v in a)-1)<.001 for a in axes) and all(abs(sum(x*y for x,y in zip(axes[i],axes[j])))<.001 for i,j in ((0,1),(0,2),(1,2))))
        require(isinstance(value['supportedPixels'],list) and len(value['supportedPixels'])<=20000)
        require(isinstance(value['imageSize'],list) and len(value['imageSize'])==2 and all(type(v) is int and 0<v<=2048 for v in value['imageSize']))
        for p in value['supportedPixels']:require(isinstance(p,list) and len(p)==2 and all(type(v) is int and 0<=v<value['imageSize'][i] for i,v in enumerate(p)))
        require(len(set(map(tuple,value['supportedPixels'])))==len(value['supportedPixels']))
        grouped[value['sourceObjectID']].append(copy.deepcopy(value))
    results=[];artifacts={}
    for obj in geometry:
        views=sorted(grouped[obj['id']],key=lambda v:v['id']);distinct=[]
        for view in views:
            if all(independent(view,other) for other in distinct):distinct.append(view)
        colours=[rgb(v['observedColour']) for v in distinct]
        median=[round(statistics.median(c[i] for c in colours)) for i in range(3)] if colours else None
        spread=max((math.dist(rgb(v['observedColour']),median) for v in views),default=0)
        status='unknown' if not colours else 'conflicting-observations' if spread>65 else 'single-view-only' if len(colours)==1 else 'multi-view-observed-colour'
        colour_status=status
        if obj['kind']=='wall' and views:status='regional-observations-only'
        patches=[]
        for view in views:
            patch,data=texture(view,reader)
            if patch:patches.append(patch);artifacts[patch['digest']]=data
        results.append({'sourceObjectID':obj['id'],'kind':obj['kind'],'category':obj.get('category'),
            'status':status,'observedColour':'#'+''.join(f'{v:02X}' for v in median) if median is not None else None,
            'colourEvidenceStatus':colour_status,
            'independentViewCount':len(distinct),'availableViewCount':len(views),'maxObservedRGBDistance':spread,
            'colourDistanceThresholdCalibrated':False,'observations':views,'textureCandidates':patches,
            'materialType':None,'roughness':None,'metalness':None,'albedoVerified':False,
            'applyToWholeObjectAllowed':False,'assetSelectionAllowed':False,
            'fallback':'retain original scan proxy and original references; no preset or random asset'})
    return {'version':VERSION,'roomID':room_id,'coordinateSessionID':coordinate_session_id,
        'geometryDigest':geometry_digest,'geometryOverrides':[],'objects':results,
        'semanticIdentityVerified':False,'finalMaterialApplicationAllowed':False,
        'requiresCallerValidatedProvenance':True,'physicalProvenanceIndependentlyVerifiedHere':False},artifacts


def verify(profile,geometry,expected_digest,reader):
    """Consume only a frozen server-trusted input, never a self-declared digest.

    expected_digest must come from the caller's trusted job/version record. This
    does not authenticate an arbitrary user-supplied manifest or prove semantics.
    """
    require(digest(expected_digest) and sha(canonical(profile))==expected_digest,'材质输入包版本不匹配。')
    require(profile['version']==VERSION and profile['geometryDigest']==sha(canonical(geometry)))
    require(profile['geometryOverrides']==[] and profile['finalMaterialApplicationAllowed'] is False)
    targets={obj['id']:obj for obj in geometry}
    require({obj['sourceObjectID'] for obj in profile['objects']}==set(targets) and len(profile['objects'])==len(targets))
    checked=0
    for obj in profile['objects']:
        source=targets[obj['sourceObjectID']]
        require(obj['kind']==source['kind'] and obj['category']==source.get('category'))
        require(not any(key in obj for key in ('transform','dimensions','curve','polygonCorners','geometry')))
        require(obj['applyToWholeObjectAllowed'] is False and obj['assetSelectionAllowed'] is False)
        views={v['id']:v for v in obj['observations']};require(len(views)==len(obj['observations']))
        for view in views.values():
            require(view['roomID']==profile['roomID'] and view['coordinateSessionID']==profile['coordinateSessionID'])
            require(view['sourceObjectID']==obj['sourceObjectID'] and view['geometryDigest']==profile['geometryDigest'])
            for key in ('sourcePhotoDigest','evidenceDigest'):
                data=reader(view[key]);require(isinstance(data,bytes) and sha(data)==view[key],'材质来源凭据已变化。')
            load_image(view['imageDigest'],view['imageSize'],reader)
            for key in ('maskDigest','regionMapDigest'):
                if view.get(key):load_image(view[key],view['imageSize'],reader)
        for patch in obj['textureCandidates']:
            require(patch['sourceObservationID'] in views);view=views[patch['sourceObservationID']]
            require(patch['sourcePhotoDigest']==view['sourcePhotoDigest'] and patch['sourceImageDigest']==view['imageDigest'])
            require(patch['maskDigest']==view['maskDigest'] and patch['regionMapDigest']==view['regionMapDigest'])
            rect=patch['sourceRectPixels'];require(isinstance(rect,list) and len(rect)==4 and all(type(v) is int for v in rect))
            require(0<=rect[0]<rect[2]<=view['imageSize'][0] and 0<=rect[1]<rect[3]<=view['imageSize'][1])
            require(patch['nativePatchSize']==[rect[2]-rect[0],rect[3]-rect[1]])
            image=load_image(view['imageDigest'],view['imageSize'],reader).convert('RGB')
            actual=load_image(patch['digest'],patch['nativePatchSize'],reader).convert('RGB')
            require(ImageChops.difference(actual,image.crop(rect)).getbbox() is None,'纹理参考不再是原照片像素。')
            mask=load_image(view['maskDigest'],view['imageSize'],reader)
            require(mask.mode=='L' and mask.crop(rect).getextrema()[0]>=200)
            require(sum(rect[0]<=p[0]<rect[2] and rect[1]<=p[1]<rect[3] for p in view['supportedPixels'])>=4)
            require(patch['sourcePixelsModified'] is False and patch['usage']=='visual-reference-only' and patch['uvMappingVerified'] is False)
            checked+=1
    return {'version':VERSION,'profileDigest':expected_digest,'geometryDigest':profile['geometryDigest'],
        'sourcePatchPixelsVerified':checked,'geometryOverridesAccepted':False,'finalMaterialApplicationAllowed':False,
        'semanticIdentityVerified':False}
