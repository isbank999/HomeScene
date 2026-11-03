"""Bind verified portable photo albedos to one room, without recoloring others."""
import json,re,hashlib
from pathlib import Path
import bpy
from mathutils import Vector


def apply(room_id,bindings,source,root,materials,objects):
    root=Path(root).resolve();report=json.loads((root/'receipts.json').read_bytes())
    photos={p['id']:p for p in source['photos'] if p['roomID']==room_id}
    receipts={m['materialID']:m for m in report['materials']};bound=[];replaced={}
    for texture_id,material_id in bindings.items():
        if re.fullmatch('[A-Za-z][A-Za-z0-9_]{0,39}',texture_id) is None:raise ValueError('Invalid photo material name')
        record=receipts[texture_id];photo=photos[record['photoID']]
        if record['sourceDigest']!=photo['digest'] or record['roomID']!=room_id:raise ValueError('Photo source changed')
        file=root/(texture_id+'-albedo.png')
        if file.is_symlink() or hashlib.sha256(file.read_bytes()).hexdigest()!=record['albedo']['digest']:raise ValueError('Photo albedo changed')
        old=materials[material_id];m=old.copy();m.name=old.name+'_photo_'+texture_id;replaced[old]=m;materials[material_id]=m
        nodes=m.node_tree.nodes;p=nodes.get('Principled BSDF')
        for link in list(m.node_tree.links):
            if link.to_node==p and link.to_socket==p.inputs['Base Color']:m.node_tree.links.remove(link)
        tex=nodes.new('ShaderNodeTexImage');tex.image=bpy.data.images.load(str(file),check_existing=True);tex.image.pack();tex.interpolation='Linear'
        m.node_tree.links.new(tex.outputs['Color'],p.inputs['Base Color']);p.inputs['Roughness'].default_value=.46 if 'Leather' in texture_id else .39
        # A photo's shading is removed outside Blender. The exported asset gets
        # the same packed image, not a render-only procedural color texture.
        if 'Leather' in texture_id and p.inputs.get('Coat Weight'):p.inputs['Coat Weight'].default_value=.07
        bound.append({'materialID':material_id,'photoMaterialID':texture_id,'photoID':photo['id'],'sourceDigest':photo['digest'],'albedoDigest':record['albedo']['digest']})
    def room(o):
        while o:
            if o.get('sourceRoomID'):return o['sourceRoomID']
            o=o.parent
    for o in objects:
        if o.type!='MESH' or room(o)!=room_id:continue
        for slot in o.material_slots:
            if slot.material in replaced:slot.material=replaced[slot.material]
    return bound


def timber_uv(objects,wood_materials):
    """Keep photographed grain aligned with each board's longest face axis."""
    for o in objects:
        if o.type!='MESH' or not any(s.material in wood_materials for s in o.material_slots):continue
        mesh=o.data
        if not mesh.uv_layers:continue
        # Soft cushions and cylinders already carry their own meaningful UVs.
        if len(mesh.polygons)>36:continue
        lo=Vector((min(v.co[i] for v in mesh.vertices) for i in range(3)));hi=Vector((max(v.co[i] for v in mesh.vertices) for i in range(3)));span=hi-lo
        for face in mesh.polygons:
            normal=max(range(3),key=lambda i:abs(face.normal[i]));axes=[i for i in range(3) if i!=normal];axes.sort(key=lambda i:span[i],reverse=True);u,v=axes
            for index in face.loop_indices:
                p=mesh.vertices[mesh.loops[index].vertex_index].co
                mesh.uv_layers.active.data[index].uv=((p[u]-lo[u])/max(span[u],.001),(p[v]-lo[v])/max(span[v],.001))
