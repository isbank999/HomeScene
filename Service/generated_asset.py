"""Portable generated GLB validation, independent of a generation provider.

This accepts actual textured meshes. It does not convert a recipe into boxes,
change a home's source data, or grant permission to adopt an asset.
"""
import json,struct,math
from contract import Failure,require,sha
MAX_BYTES=200_000_000


def inspect_glb(data):
    require(isinstance(data,bytes) and 20<=len(data)<=MAX_BYTES,'三维文件大小不支持。')
    magic,version,length=struct.unpack_from('<4sII',data)
    require(magic==b'glTF' and version==2 and length==len(data),'未收到完整的GLB三维文件。')
    chunks=[];offset=12
    while offset<len(data):
        require(offset+8<=len(data));size,kind=struct.unpack_from('<I4s',data,offset);offset+=8
        require(size%4==0 and offset+size<=len(data));chunks.append((kind,data[offset:offset+size]));offset+=size
    require(len(chunks)==2 and chunks[0][0]==b'JSON' and chunks[1][0]==b'BIN\0','GLB必须自带几何和材质，不能依赖临时网络文件。')
    require(len(chunks[0][1])<=12_000_000)
    try:doc=json.loads(chunks[0][1],parse_constant=lambda _: (_ for _ in ()).throw(ValueError()))
    except (ValueError,UnicodeError):raise Failure('invalid_asset','三维文件描述无法解码。') from None
    require(isinstance(doc,dict) and isinstance(doc.get('asset'),dict) and doc['asset'].get('version')=='2.0')
    # Fail closed for unsupported required decoders; Blender's glTF importer
    # remains responsible for full geometry/UV/material evaluation afterwards.
    supported={'KHR_texture_transform','KHR_materials_clearcoat','KHR_materials_transmission','KHR_materials_specular',
               'KHR_materials_sheen','KHR_materials_ior','KHR_materials_volume','KHR_materials_emissive_strength','KHR_materials_anisotropy'}
    extensions=doc.get('extensionsRequired',[])
    require(isinstance(extensions,list) and all(isinstance(e,str) and e in supported for e in extensions), '模型需要本机未验证的解码扩展。')
    buffers=doc.get('buffers',[]);require(isinstance(buffers,list) and len(buffers)==1 and isinstance(buffers[0],dict) and 'uri' not in buffers[0])
    require(type(buffers[0].get('byteLength')) is int and 1<=buffers[0]['byteLength']<=len(chunks[1][1])<=buffers[0]['byteLength']+3)
    binary_size=buffers[0]['byteLength'];views=doc.get('bufferViews',[]);accessors=doc.get('accessors',[])
    require(isinstance(views,list) and 1<=len(views)<=20000 and isinstance(accessors,list) and 1<=len(accessors)<=30000)
    for view in views:
        require(isinstance(view,dict) and view.get('buffer')==0 and type(view.get('byteLength')) is int and view['byteLength']>0)
        start=view.get('byteOffset',0);require(type(start) is int and start>=0 and start+view['byteLength']<=binary_size)
    def ref(items,index):
        require(type(index) is int and 0<=index<len(items));return items[index]
    def acc(index):
        value=ref(accessors,index);require(isinstance(value,dict) and 'sparse' not in value)
        view=ref(views,value.get('bufferView'));require(type(value.get('count')) is int and 1<=value['count']<=3_000_000)
        components={'SCALAR':1,'VEC2':2,'VEC3':3,'VEC4':4,'MAT2':4,'MAT3':9,'MAT4':16}
        sizes={5120:1,5121:1,5122:2,5123:2,5125:4,5126:4}
        require(value.get('componentType') in sizes and value.get('type') in components)
        width=sizes[value['componentType']];element=width*components[value['type']];stride=view.get('byteStride',element);offset=value.get('byteOffset',0)
        require(type(offset) is int and offset>=0 and offset%width==0 and type(stride) is int and element<=stride<=max(252,element) and stride%width==0)
        require(offset+(value['count']-1)*stride+element<=view['byteLength'],'模型几何数据不完整。')
        return value
    images=doc.get('images',[]);textures=doc.get('textures',[]);materials=doc.get('materials',[])
    require(isinstance(images,list) and 1<=len(images)<=512 and isinstance(textures,list) and isinstance(materials,list) and 1<=len(materials)<=512,'三维模型缺少便携图片材质。')
    for image in images:
        require(isinstance(image,dict) and 'uri' not in image and image.get('mimeType') in ('image/png','image/jpeg'))
        view=ref(views,image.get('bufferView'));start=view.get('byteOffset',0);head=chunks[1][1][start:start+12]
        require(head.startswith(b'\x89PNG\r\n\x1a\n') if image['mimeType']=='image/png' else head.startswith(b'\xff\xd8\xff'),'材质图片编码不一致。')
    for texture in textures:
        require(isinstance(texture,dict));ref(images,texture.get('source'))
    textured={}
    for index,material in enumerate(materials):
        require(isinstance(material,dict));pbr=material.get('pbrMetallicRoughness',{});require(isinstance(pbr,dict))
        if isinstance(pbr.get('baseColorTexture'),dict):
            color=pbr['baseColorTexture'];ref(textures,color.get('index'));uv=color.get('texCoord',0)
            require(type(uv) is int and 0<=uv<=7);textured[index]=uv
    require(textured,'三维文件只有纯色占位材质。')
    meshes=doc.get('meshes',[]);require(isinstance(meshes,list) and 1<=len(meshes)<=3000)
    triangles=0;primitives=0;used_textured=set()
    for mesh in meshes:
        require(isinstance(mesh,dict) and isinstance(mesh.get('primitives'),list) and 1<=len(mesh['primitives'])<=512)
        for primitive in mesh['primitives']:
            require(isinstance(primitive,dict) and primitive.get('mode',4)==4 and not primitive.get('targets'))
            attrs=primitive.get('attributes');require(isinstance(attrs,dict) and 'POSITION' in attrs,'模型缺少几何。')
            pos=acc(attrs['POSITION']);require(pos.get('componentType')==5126 and pos.get('type')=='VEC3')
            index=primitive.get('material');ref(materials,index)
            if index in textured:
                key='TEXCOORD_'+str(textured[index]);require(key in attrs,'图片材质缺少对应的贴图坐标。')
                uv=acc(attrs[key]);require(uv.get('type')=='VEC2' and uv['count']==pos['count']);used_textured.add(index)
            if 'indices' in primitive:
                indices=acc(primitive['indices']);require(indices.get('type')=='SCALAR' and indices.get('componentType') in (5121,5123,5125));count=indices['count']
            else:count=pos['count']
            require(count%3==0);triangles+=count//3;primitives+=1
    require(1<=triangles<=1_000_000 and primitives<=10000 and used_textured,'三维几何复杂度或材质绑定不能使用。')
    nodes=doc.get('nodes',[]);scenes=doc.get('scenes',[])
    require(isinstance(nodes,list) and 1<=len(nodes)<=10000 and isinstance(scenes,list) and 1<=len(scenes)<=100)
    for node in nodes:
        require(isinstance(node,dict))
        if 'mesh' in node:ref(meshes,node['mesh'])
        require('skin' not in node and not doc.get('skins') and not doc.get('animations'),'首件家具不接收骨骼或动画。')
        for key,size in [('matrix',16),('translation',3),('rotation',4),('scale',3)]:
            if key in node:require(isinstance(node[key],list) and len(node[key])==size and all(type(v) in (float,int) and math.isfinite(v) and abs(v)<1e8 for v in node[key]))
        require(isinstance(node.get('children',[]),list))
        for child in node.get('children',[]):ref(nodes,child)
    visiting=set();done=set()
    def walk(index,depth=0):
        require(depth<=128 and index not in visiting,'模型节点存在循环或过多嵌套。')
        if index in done:return
        visiting.add(index)
        for child in nodes[index].get('children',[]):walk(child,depth+1)
        visiting.remove(index);done.add(index)
    for index in range(len(nodes)):walk(index)
    for scene in scenes:
        require(isinstance(scene,dict) and isinstance(scene.get('nodes',[]),list))
        for index in scene.get('nodes',[]):ref(nodes,index)
    ref(scenes,doc.get('scene',0))
    return {'version':1,'format':'glb','digest':sha(data),'bytes':len(data),'meshes':len(meshes),'primitives':primitives,
            'trianglesBeforeInstanceExpansion':triangles,'materials':len(materials),'usedTexturedMaterials':len(used_textured),'embeddedImages':len(images),
            'actualGeometryEvaluated':False,'visualAcceptance':False,'adoptable':False}


def study_packet(source,room_id,source_id,data,*,canonical_yaw=0):
    """Source-bound test placement, with original anchors and free visual height.

    Uniform scale fits the scanned footprint; never squash an asset's headboard
    or chair back to an incomplete scanned height. Not a formal adoption record.
    """
    from model_recipe import vector
    from source_geometry import floor_y
    require(type(canonical_yaw) in (float,int) and math.isfinite(canonical_yaw) and abs(canonical_yaw)<=360)
    room=next((r for r in source['layout']['rooms'] if r['id']==room_id),None);require(room is not None)
    item=next((i for i in room['sourceObjects'] if i['id']==source_id and i['kind']=='furniture'),None);require(item is not None)
    vector(item['dimensions'],True);require(floor_y(room) is not None)
    t=item['transform'];require(isinstance(t,list) and len(t)==16 and all(type(x) in (float,int) and math.isfinite(x) for x in t))
    axes=[t[i:i+3] for i in (0,4,8)]
    require(all(abs(sum(v*v for v in a)-1)<.01 for a in axes) and all(abs(sum(a*b for a,b in zip(axes[i],axes[j])))<.01 for i,j in ((0,1),(0,2),(1,2))))
    return {'version':'generated-asset-study-v1','inputDigest':source['inputDigest'],'roomID':room_id,'sourceID':source_id,
            'sourceTransformYUp':t,'sourceDimensions':item['dimensions'],'asset':inspect_glb(data),'canonicalYawDegrees':canonical_yaw,
            'scalePolicy':'uniform-fit-footprint','heightPolicy':'preserve-generated-proportions','sourceKind':'unverified',
            'visualAcceptance':False,'adoptable':False,'homeKitWrites':0}
