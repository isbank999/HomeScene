"""Register semantic finish slots from project-authored node names.

Only general, project-authored assets are supported. No residential input is
accepted. Material references may change; effective geometry and binary data
must remain identical. New slots are capability declarations, not observations.
"""
import copy
import json
import struct
from contract import canonical,require,sha

VERSION='authored-part-slots-v1'
# Exact authored node stems, including Blender's numbered duplicate suffixes.
NODES={
 'chair':{'Back':'backrest','BackCushionInset':'backrest','Seat':'seat',
          'LegBackLeft':'legs','LegBackRight':'legs','LegFrontLeft':'legs','LegFrontRight':'legs'},
 'table':{'Top':'tabletop','BackPanel':'frame','DrawerBox':'frame','DrawerFront':'drawer_front',
          'DrawerHandle':'hardware','LegBackLeft':'legs','LegBackRight':'legs','LegFrontLeft':'legs','LegFrontRight':'legs'},
 'storage':{'Carcass':'frame','DoorLeft':'cabinet_front','DoorRight':'cabinet_front',
            'HandleLeft':'hardware','HandleRight':'hardware','TopCap':'cabinet_top'},
 'bed':{'FramePlatform':'frame','Foot':'legs','Mattress':'mattress','Duvet':'bedding',
        'FoldedDuvetEdge':'bedding','Headboard':'headboard','HeadboardSoftPanel':'headboard',
        'RaisedWoodPanel':'headboard','PillowLeft':'pillow','PillowRight':'pillow'}}


def unpack(data):
    require(data[:4]==b'glTF' and struct.unpack('<II',data[4:12])==(2,len(data)))
    offset=12;chunks=[]
    while offset<len(data):
        length,kind=struct.unpack('<II',data[offset:offset+8]);offset+=8
        require(offset+length<=len(data) and length%4==0);chunks.append((kind,data[offset:offset+length]));offset+=length
    require(chunks and chunks[0][0]==0x4e4f534a)
    return json.loads(chunks[0][1]),chunks[1:]


def pack(document,chunks):
    data=canonical(document);data+=b' '*((-len(data))%4)
    body=struct.pack('<II',len(data),0x4e4f534a)+data
    for kind,value in chunks:body+=struct.pack('<II',len(value),kind)+value
    return b'glTF'+struct.pack('<II',2,len(body)+12)+body


def geometry_fingerprint(document,chunks):
    # Resolve each node's effective mesh rather than its index. A shared mesh
    # can be cloned for separate material assignment without changing geometry.
    result=copy.deepcopy(document);meshes=result.pop('meshes',[]);result.pop('materials',None)
    for node in result.get('nodes',[]):
        if 'mesh' in node:
            mesh=copy.deepcopy(meshes[node.pop('mesh')])
            for primitive in mesh['primitives']:primitive.pop('material',None)
            node['effectiveMesh']=mesh
    return sha(canonical({'document':result,'chunks':[[kind,sha(value)] for kind,value in chunks]}))


def stem(name):
    parts=name.rsplit('.',1)
    return parts[0] if len(parts)==2 and parts[1].isdigit() else name


def normalize(asset,data):
    require(asset.get('approvalScope')=='general-library' and not asset.get('sourceScope'))
    require(asset.get('provenance','').startswith('project-authored-'))
    require(len(asset['categories'])==1 and asset['categories'][0] in NODES and sha(data)==asset['sha256'])
    original,chunks=unpack(data);document=copy.deepcopy(original);category=asset['categories'][0]
    before=geometry_fingerprint(original,chunks);bindings={};parts={};material_map={};mesh_map={}
    for node in document.get('nodes',[]):
        if 'mesh' not in node:continue
        name=node.get('name','');role=NODES[category].get(stem(name))
        require(role is not None,'通用资产包含未声明的部件，不能猜测材质区域。')
        parts.setdefault(role,[]).append(name)
        old_mesh=node['mesh'];key=(old_mesh,role)
        if key not in mesh_map:
            mesh=copy.deepcopy(original['meshes'][old_mesh])
            for primitive in mesh['primitives']:
                old_material=primitive.get('material');require(type(old_material) is int)
                material_key=(old_material,role)
                if material_key not in material_map:
                    material=copy.deepcopy(original['materials'][old_material])
                    material['name']='HSPart_'+role+'_'+str(old_material)
                    material_map[material_key]=len(document['materials']);document['materials'].append(material)
                    bindings.setdefault(role,[]).append(material['name'])
                primitive['material']=material_map[material_key]
            mesh_map[key]=len(document['meshes']);document['meshes'].append(mesh)
        node['mesh']=mesh_map[key]
    require(geometry_fingerprint(document,chunks)==before,'材质槽登记改变了原资产几何。')
    result=pack(document,chunks);require(len(result)<=2_000_000)
    entry=copy.deepcopy(asset);value=sha(result)
    # Renderer currently uses the registered material tag for validation; no
    # observed photo material type is inferred by this capability declaration.
    entry.update(sha256=value,revision=VERSION+'-'+value[:12],
        finishSlots={role:asset.get('finishSlots',{}).get(role,['fabric','leather','wood','plastic','metal']) for role in parts},
        finishBindings=bindings,partBindings=parts,partSlotsVersion=VERSION,
        geometryFingerprint=before,previousAssetSHA256=asset['sha256'],previousAssetRevision=asset['revision'],
        automaticUseApproved=False,deviceLoadVerified=False,mobileBudgetVerified=False)
    return entry,result,{'geometryFingerprint':before,'binaryChunksPreserved':True,
        'defaultMaterialValuesPreserved':True,'registeredParts':parts,'finishBindings':bindings}
