"""Measured photo rays for wall decoration; no inference or model requests.

An appearance analyser may identify an observed artwork quad and wall ID. Its
world placement is computed here from the retained camera and accepted wall,
not supplied as an arbitrary generated transform. Intersections assume that
the artwork lies on that wall; they do not prove semantics or occlusion.
"""
import math
import re
from contract import require,number
from photo_alignment import validate as validate_alignment
from miniature_orientation import room_anchors
from source_geometry import floor_y

VERSION='photo-wall-surface-v1'


def reconcile_art_walls(plan,source):
    """Use a unique measured wall intersection to correct an analyser's wall ID."""
    from contract import Failure
    repairs=[]
    for proposal in plan['rooms']:
        room_id=proposal['roomID'];room=next(r for r in source['layout']['rooms'] if r['id']==room_id)
        for spec in proposal.get('wallArt',[]):
            validate_spec(spec,source,room_id)
            try:resolve(spec,source,room_id);continue
            except Failure:pass
            candidates=[]
            for wall in room_anchors(room)['walls']:
                candidate={**spec,'wallID':wall['sourceWallID']}
                try:resolve(candidate,source,room_id);candidates.append(candidate)
                except Failure:pass
            if len(candidates)==1:
                previous=spec['wallID'];spec['wallID']=candidates[0]['wallID']
                repairs.append({'roomID':room_id,'surfaceID':spec['id'],'photoID':spec['photoID'],'fromWallID':previous,'wallID':spec['wallID'],'basis':'unique-measured-camera-ray-wall-intersection'})
    return repairs


def displayed(uv,rotation):
    u,v=uv
    require(rotation in (0,90,180,270))
    return {0:(u,v),90:(1-v,u),180:(1-u,1-v),270:(v,1-u)}[rotation]


def camera_values(photo):
    pose=photo.get('pose');require(isinstance(pose,dict),'照片缺少实测机位，仅作外观参考。')
    t,k=pose.get('transform'),pose.get('intrinsics')
    require(isinstance(t,list) and len(t)==16 and all(number(v) for v in t))
    require(isinstance(k,list) and len(k)==9 and all(number(v,10000) for v in k) and k[0]>0 and k[4]>0)
    require(all(type(photo.get(n)) is int and 0<photo[n]<=6000 for n in ('width','height')))
    rotation=pose.get('displayRotation',0);require(type(rotation) is int and rotation in (0,90,180,270))
    axes=[t[i:i+3] for i in (0,4,8)]
    determinant=axes[0][0]*(axes[1][1]*axes[2][2]-axes[1][2]*axes[2][1])-axes[1][0]*(axes[0][1]*axes[2][2]-axes[0][2]*axes[2][1])+axes[2][0]*(axes[0][1]*axes[1][2]-axes[0][2]*axes[1][1])
    require(all(abs(sum(v*v for v in a)-1)<.001 for a in axes) and
            all(abs(sum(a*b for a,b in zip(axes[i],axes[j])))<.001 for i,j in ((0,1),(0,2),(1,2))) and abs(determinant-1)<.001)
    return t,k,rotation


def project(photo,world):
    """World Y-up -> upright photo UV; None for points behind the camera."""
    require(isinstance(world,(list,tuple)) and len(world)==3 and all(number(v) for v in world))
    t,k,rotation=camera_values(photo);delta=[world[i]-t[12+i] for i in range(3)]
    p=[sum(t[axis*4+i]*delta[i] for i in range(3)) for axis in range(3)];depth=-p[2]
    if depth<=.01:return None
    return displayed(((k[0]*p[0]/depth+k[6])/photo['width'],(-k[4]*p[1]/depth+k[7])/photo['height']),rotation)


def ray(photo,uv):
    require(isinstance(uv,(list,tuple)) and len(uv)==2 and all(number(v,1) and 0<=v<=1 for v in uv))
    t,k,rotation=camera_values(photo)
    u,v=displayed(uv,(360-rotation)%360)
    local=((u*photo['width']-k[6])/k[0],-(v*photo['height']-k[7])/k[4],-1)
    direction=[sum(t[axis*4+i]*local[axis] for axis in range(3)) for i in range(3)]
    length=math.sqrt(sum(v*v for v in direction));require(length>.01)
    return t[12:15],[v/length for v in direction]


def validate_spec(spec,source,room_id):
    require(isinstance(spec,dict) and set(spec)=={'id','photoID','wallID','quad','frameColor','border','depth'})
    require(isinstance(spec['id'],str) and re.fullmatch('[a-zA-Z][a-zA-Z0-9_]{0,39}',spec['id']) is not None)
    room=next((r for r in source['layout']['rooms'] if r['id']==room_id),None)
    photo=next((p for p in source['photos'] if p['id']==spec['photoID'] and p['roomID']==room_id),None)
    require(room is not None and photo is not None)
    require(isinstance(spec['frameColor'],str) and re.fullmatch('#[a-fA-F0-9]{6}',spec['frameColor']) is not None)
    require(number(spec['border'],.12) and .005<=spec['border'] and number(spec['depth'],.1) and .003<=spec['depth'])
    quad=spec['quad'];require(isinstance(quad,list) and len(quad)==4)
    require(all(isinstance(p,list) and len(p)==2 and all(number(v,1) and 0<=v<=1 for v in p) for p in quad))
    cross=[(b[0]-a[0])*(c[1]-b[1])-(b[1]-a[1])*(c[0]-b[0]) for a,b,c in zip(quad,quad[1:]+quad[:1],quad[2:]+quad[:2])]
    require(all(v>1e-7 for v in cross),'墙画选区不是顺时针凸四边形。')
    wall=next((w for w in room_anchors(room)['walls'] if w['sourceWallID']==spec['wallID']),None)
    require(wall is not None,'墙画所属墙不在当前户型中。')
    return room,photo,wall


def resolve(spec,source,room_id):
    room,photo,wall=validate_spec(spec,source,room_id)
    quad=spec['quad']
    require(photo.get('poseAlignmentStatus')=='matched-source-objects','这张照片尚不能用于确定墙画位置，原照片仍保留。')
    validate_alignment(photo,source['layout'])
    a,b=wall['startXZ'],wall['endXZ'];length=math.dist(a,b);floor=floor_y(room)
    require(length>.08 and floor is not None)
    axis=[(b[0]-a[0])/length,0,(b[1]-a[1])/length];normal=[-axis[2],0,axis[0]]
    plane=[a[0],floor,a[1]];points=[];coords=[];depths=[]
    for uv in quad:
        origin,direction=ray(photo,uv);den=sum(n*d for n,d in zip(normal,direction))
        require(abs(den)>.08,'照片与墙面夹角过大，不能可靠放置墙画。')
        depth=sum(n*(p-o) for n,p,o in zip(normal,plane,origin))/den
        require(.15<=depth<=12,'墙画射线未落在相机前方的有效墙面。')
        p=[o+depth*d for o,d in zip(origin,direction)];along=sum((p[i]-plane[i])*axis[i] for i in range(3));height=p[1]-floor
        require(-.03<=along<=length+.03 and -.03<=height<=room['height']+.03,'墙画射线超出已确认墙段。')
        points.append(p);coords.append([along,height]);depths.append(depth)
    width=(math.dist(points[0],points[1])+math.dist(points[2],points[3]))/2
    height=(math.dist(points[0],points[3])+math.dist(points[1],points[2]))/2
    require(.06<=width<=3 and .06<=height<=3)
    # A picture can tilt slightly, but an oblique view cannot be silently
    # stretched into a tall or folded invented wall decoration.
    require(abs(coords[0][1]-coords[1][1])<height*.25 and abs(coords[2][1]-coords[3][1])<height*.25 and
            abs(coords[0][0]-coords[3][0])<width*.25 and abs(coords[1][0]-coords[2][0])<width*.25,
            '照片选区与墙面矩形不一致，先保留为参考。')
    center=[sum(p[i] for p in points)/4 for i in range(3)]
    horizontal=axis if sum((points[1][i]-points[0][i])*axis[i] for i in range(3))>0 else [-v for v in axis]
    origin=photo['pose']['transform'][12:15]
    if sum(n*(o-c) for n,o,c in zip(normal,origin,center))<0:normal=[-n for n in normal]
    return {'version':VERSION,'id':spec['id'],'roomID':room_id,'wallID':spec['wallID'],'photoID':photo['id'],
        'sourcePhotoDigest':photo['digest'],'layoutID':source['layout']['id'],'sourceInputDigest':source['inputDigest'],
        'centerYUp':center,'horizontalAxisYUp':horizontal,'frontNormalYUp':normal,'width':width,'height':height,
        'frameColor':spec['frameColor'],'border':spec['border'],'depth':spec['depth'],'photoQuad':quad,
        'positionBasis':'measured-camera-ray-to-accepted-wall','wallCoplanarityAssumed':True,'occlusionVerified':False,
        'semanticSelection':'caller-provided-observed-artwork','imageGenerationCalls':0}


def placement(spec,source,room_id):
    """Preserve a valid observed crop even when its wall position is unknown.

    Foreign IDs, malformed quads and altered references still fail validation;
    only geometric placement can degrade to an explicit unplaced record.
    """
    from contract import Failure
    _,photo,_=validate_spec(spec,source,room_id)
    if photo.get('poseAlignmentStatus')=='matched-source-objects':validate_alignment(photo,source['layout'])
    try:return {**resolve(spec,source,room_id),'placementStatus':'placed'}
    except Failure:
        return {'version':VERSION,'id':spec['id'],'roomID':room_id,'wallID':spec['wallID'],'photoID':photo['id'],
            'sourcePhotoDigest':photo['digest'],'layoutID':source['layout']['id'],'sourceInputDigest':source['inputDigest'],
            'photoQuad':spec['quad'],'frameColor':spec['frameColor'],'border':spec['border'],'depth':spec['depth'],
            'placementStatus':'unplaced','placementIssue':'wall-position-unresolved','positionBasis':'not-inferred',
            'imageGenerationCalls':0}


def prepare(spec,source,room_id,read_photo):
    # Blender uses the geometry resolver without installing Pillow; extraction
    # belongs to the coordinator's verified image-preparation stage.
    from photo_materials import extract
    resolved=placement(spec,source,room_id)
    crop={'materialID':spec['id'],'photoID':spec['photoID'],'quad':spec['quad'],'quarterTurns':0,'lighting':'preserve'}
    image,receipt=extract(crop,room_id,source['photos'],read_photo,size=512,minimum_source_edge=1)
    return image,{**resolved,'textureDigest':receipt['digest'],'textureBytes':receipt['bytes'],'contentTreatment':'observed-photo-pixels'}
