"""Validate measured capture-to-layout provenance; never infer missing poses."""
import math
from contract import require,number,digest,identity,inside


def multiply(a,b):
    return [sum(a[k*4+i%4]*b[(i//4)*4+k] for k in range(4)) for i in range(16)]


def validate(photo,layout):
    evidence=photo.get('poseAlignment');status=photo.get('poseAlignmentStatus')
    if status is None:
        require(evidence is None);return
    require(status in ('matched-source-objects','appearance-reference-only'))
    pose=photo.get('pose')
    if status=='appearance-reference-only':
        require(pose is None and evidence is None);return
    require(isinstance(pose,dict) and isinstance(evidence,dict))
    require(evidence.get('version')=='scan-to-layout-rigid-v1'
        and evidence.get('roomID')==photo['roomID'] and evidence.get('layoutID')==layout['id']
        and digest(evidence.get('sourceRoomDigest')) and type(evidence.get('layoutManuallyAdjusted')) is bool
        and evidence['layoutManuallyAdjusted']==layout.get('manuallyAdjusted',False))
    room=next(r for r in layout['rooms'] if r['id']==photo['roomID'])
    ids=evidence.get('anchorIDs');allowed={o['id'] for o in room['sourceObjects'] if o['kind']!='furniture'}
    require(isinstance(ids,list) and 3<=len(ids)<=1000 and all(isinstance(v,str) for v in ids)
        and len(set(ids))==len(ids) and set(ids)<=allowed)
    for value in ids:identity(value)
    require(number(evidence.get('rmsResidual')) and 0<=evidence['rmsResidual']<=.12
        and number(evidence.get('maxResidual')) and 0<=evidence['maxResidual']<=.25
        and evidence['rmsResidual']<=evidence['maxResidual']+1e-8)
    matrix=evidence.get('captureToLayout');camera=evidence.get('captureCamera')
    require(all(isinstance(v,list) and len(v)==16 and all(number(n) for n in v) for v in (matrix,camera)))
    # Proper Y-up rigid transform; never a scale, reflection, tilt or shear.
    c,s=matrix[0],matrix[2]
    expected=[c,0,s,0,0,1,0,0,-s,0,c,0,matrix[12],matrix[13],matrix[14],1]
    require(abs(c*c+s*s-1)<1e-5 and max(abs(a-b) for a,b in zip(matrix,expected))<1e-5)
    require(all(abs(camera[i])<.001 for i in (3,7,11)) and abs(camera[15]-1)<.001)
    result=multiply(matrix,camera)
    require(max(abs(a-b) for a,b in zip(result,pose['transform']))<1e-5,'照片方位与户型坐标转换不一致。')


def hints(layout,photos,selected_ids):
    """Source-bound camera arrows and coarse contour-ray cues, not visibility.

    Legacy/unknown poses remain usable appearance references. They never get
    guessed directions. A contour hit can be occluded by furniture in reality.
    """
    rooms={r['id']:(i,r) for i,r in enumerate(layout['rooms'],1)}
    ordered=sorted(photos,key=lambda p:(rooms[p['roomID']][0],p['id']));selected=set(selected_ids);result=[]
    for index,photo in enumerate(ordered,1):
        if photo['id'] not in selected or photo.get('poseAlignmentStatus')!='matched-source-objects':continue
        validate(photo,layout)
        number,room=rooms[photo['roomID']];t=photo['pose']['transform'];length=math.hypot(t[8],t[10])
        if length<.15:continue
        direction=(-t[8]/length,-t[10]/length);origin=(t[12],t[14]);wall=None;hits=[]
        vertices=room['plan']['vertices']
        if not layout.get('manuallyAdjusted',False) and inside({'x':origin[0],'z':origin[1]},vertices):
            cross=lambda a,b:a[0]*b[1]-a[1]*b[0]
            for i,(a,b) in enumerate(zip(vertices,vertices[1:]+vertices[:1]),1):
                edge=(b['x']-a['x'],b['z']-a['z']);delta=(a['x']-origin[0],a['z']-origin[1]);den=cross(direction,edge)
                if abs(den)<1e-8:continue
                distance=cross(delta,edge)/den;along=cross(delta,direction)/den
                if distance>0 and 0<=along<=1:hits.append((distance,'W'+str(i)))
            if hits:wall=min(hits)[1]
        result.append({'photoID':photo['id'],'label':'R'+str(number)+'/P'+str(index),'roomID':room['id'],
            'cameraXZ':[round(v,3) for v in origin],'forwardXZ':[round(v,4) for v in direction],
            'contourRayWallHint':wall,'occlusionChecked':False,'basis':'matched-scan-to-layout-coordinates'})
    return result
