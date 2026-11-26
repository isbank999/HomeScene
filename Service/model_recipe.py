"""Bounded modelling data. It contains no Python, paths, URLs or world poses.

The source layout and 2D approval are server authority; an appearance recipe can
describe only local parts/materials. This is a worker contract, not an AI model.
"""
import math
import re
from contract import Failure, STYLE_DIGEST, canonical, digest, identity, number, require, sha, validate_layout

VERSION = 'blender-recipe-v1'
MAX_TRIANGLES = 1_000_000
MAX_PARTS = 2048


def exact(value, keys):
    require(isinstance(value, dict) and set(value) == set(keys), '建模参数包含未知字段或缺少字段。')


def vector(value, positive=False, limit=20):
    require(isinstance(value,list) and len(value)==3 and all(number(v,limit) and (not positive or v>=.001) for v in value), '局部形状参数超出范围。')


def validate_recipe(recipe, source):
    exact(recipe,['version','inputDigest','styleDigest','scope','materials','objects'])
    require(recipe['version']==VERSION and recipe['inputDigest']==source['inputDigest'] and recipe['styleDigest']==STYLE_DIGEST)
    require(recipe['scope'] in ('selected-objects','all-furniture'))
    layout=source['layout'];validate_layout(layout)
    materials=recipe['materials'];require(isinstance(materials,list) and 1<=len(materials)<=64)
    mids=set()
    for m in materials:
        exact(m,['id','color','roughness','metallic','texture'])
        require(isinstance(m['id'],str) and re.fullmatch('[a-zA-Z][a-zA-Z0-9_]{0,39}',m['id']) is not None and m['id'] not in mids)
        mids.add(m['id'])
        require(isinstance(m['color'],str) and re.fullmatch('#[a-fA-F0-9]{6}',m['color']) is not None)
        require(all(number(m[k],1) and 0<=m[k]<=1 for k in ('roughness','metallic')))
        require(m['texture'] in ('none','wood','leather','fabric','tile'))
    allowed={(r['id'],o['id']):o for r in layout['rooms'] for o in r['sourceObjects'] if o['kind']=='furniture'}
    photos={r['id']:{p['id'] for p in source['photos'] if p['roomID']==r['id']} for r in layout['rooms']}
    objects=recipe['objects'];require(isinstance(objects,list) and 0<=len(objects)<=300)
    require(objects or (recipe['scope']=='all-furniture' and not allowed), '家具清单不能留空。')
    seen=set();parts=0;triangles=0
    for obj in objects:
        base={'roomID','sourceID','sourceLongAxis','frontSign','referencePhotoIDs','parts'}
        require(isinstance(obj,dict) and set(obj) in (base,base|{'fitMode'}))
        require(obj.get('fitMode','scan-bounds') in ('scan-bounds','photo-proportions'))
        identity(obj['roomID']);identity(obj['sourceID']);key=(obj['roomID'],obj['sourceID'])
        require(key in allowed and key not in seen,'建模物件与当前户型不对应。');seen.add(key)
        item=allowed[key];require(all(v>.001 for v in item['dimensions']),'原物件尺寸无法用于三维。')
        # Only rigid source bases are accepted: generated parts cannot mask an
        # invalid/skewed source transform by normalizing its world scale.
        t=item['transform'];axes=[t[i:i+3] for i in (0,4,8)]
        require(all(abs(sum(v*v for v in a)-1)<.01 for a in axes) and all(abs(sum(a*b for a,b in zip(axes[i],axes[j])))<.01 for i,j in ((0,1),(0,2),(1,2))))
        require(obj['sourceLongAxis'] in ('x','z'))
        require(type(obj['frontSign']) is int and obj['frontSign'] in (-1,1))
        refs=obj['referencePhotoIDs'];require(isinstance(refs,list) and 1<=len(refs)<=24 and all(isinstance(v,str) for v in refs) and len(set(refs))==len(refs) and set(refs)<=photos[obj['roomID']], '物件参考图来源不对应。')
        require(isinstance(obj['parts'],list) and 1<=len(obj['parts'])<=256)
        pids=set()
        for p in obj['parts']:
            base={'id','kind','material','position','rotation'}
            shapes={'box':{'dimensions','bevel'},'cylinder':{'radius','depth'},'ellipsoid':{'dimensions'},
                    'cushion':{'dimensions','buttons','seamMaterial','cornerExponent'},'tube':{'points','radius'}}
            require(isinstance(p,dict) and isinstance(p.get('kind'),str) and p['kind'] in shapes)
            exact(p,base|shapes[p['kind']])
            require(isinstance(p['id'],str) and re.fullmatch('[a-zA-Z][a-zA-Z0-9_]{0,39}',p['id']) is not None and p['id'] not in pids)
            pids.add(p['id']);require(isinstance(p['material'],str) and p['material'] in mids)
            vector(p['position']);vector(p['rotation'],limit=2*math.pi)
            if 'dimensions' in p:vector(p['dimensions'],True)
            if p['kind']=='box':
                require(number(p['bevel'],.2) and 0<=p['bevel']<=min(p['dimensions'])/2);triangles+=200
            elif p['kind']=='cylinder':
                require(number(p['radius'],10) and .001<=p['radius'] and number(p['depth'],20) and .001<=p['depth']);triangles+=1000
            elif p['kind']=='ellipsoid':triangles+=1000
            elif p['kind']=='cushion':
                require(type(p['buttons']) is bool and isinstance(p['seamMaterial'],str) and p['seamMaterial'] in mids and type(p['cornerExponent']) is int and 2<=p['cornerExponent']<=8);triangles+=15000
            else:
                require(number(p['radius'],.2) and p['radius']>=.001)
                points=p['points'];require(isinstance(points,list) and 2<=len(points)<=128)
                for point in points:vector(point)
                require(all(math.dist(a,b)>.0001 for a,b in zip(points,points[1:])))
                triangles+=len(points)*96
            parts+=1
    require(parts<=MAX_PARTS and triangles<=MAX_TRIANGLES, '建模复杂度超出本次任务上限。')
    if recipe['scope']=='all-furniture':require(seen==set(allowed),'全屋主要家具尚未完整建模，不能按整屋交付。')
    require(len(canonical(recipe))<=2_000_000)
    return {'objects':len(objects),'parts':parts,'triangleEstimate':triangles,'scope':recipe['scope']}


def approved_source(engine, job_id, approval_id):
    """Current explicit approval, verified bytes, no provider or HomeKit calls."""
    from contract import validate_submission
    row=engine.get(job_id)
    require(row['status']=='done' and row['approval'] is not None and row['result'] is not None,'请先确认完整二维方案，再生成三维。')
    import json
    approval=json.loads(row['approval']);result=json.loads(row['result'])
    require(identity(approval_id)==approval['id'] and approval['preview']==result, '二维方案批准版本已变化。')
    value=json.loads(row['submission']);layout,photos,_=validate_submission(value)
    require(result['inputDigest']==row['input_digest']==value['request']['inputDigest'])
    # Files are checked as well as DB descriptors. A partial/corrupt old preview
    # cannot grant a new model job simply because a row says "done".
    for name,key in [('preview.png','imageDigest'),('design.json','designDigest')]:
        path=engine.root/'jobs'/row['id']/name
        require(path.is_file() and not path.is_symlink() and path.stat().st_size<=30_000_000)
        require(digest(result[key]) and sha(path.read_bytes())==result[key], '已批准方案文件已变化，不能继续三维任务。')
    return {'version':1,'jobID':row['id'],'approvalID':approval['id'],'inputDigest':row['input_digest'],
            'previewDigest':sha(canonical(result)),'layout':layout,'photos':photos}
