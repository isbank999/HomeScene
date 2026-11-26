"""Portable photographed finishes, applied identically to preview and export."""
from pathlib import Path
import bpy
from mathutils import Vector
from contract import require
from scene_recipe import material_bindings
from scene_material_assets import validate,audit,filename


def apply_materials(source,plan,geometry,mats,meshes,output):
    assets=source.get('materialAssets',[])
    for name,data in validate(plan,source,assets):(Path(output)/name).write_bytes(data)
    bindings=material_bindings(plan)
    for asset in assets:
        receipt=asset['receipt'];spec=asset['spec'];material=mats[bindings[receipt['roomID']][receipt['materialID']]]
        path=Path(output)/filename(receipt['roomID'],receipt['materialID'])
        image=bpy.data.images.load(str(path),check_existing=True);image.pack()
        # Discard the procedural fallback for this material; its unused image
        # must not consume a second texture slot in the delivered package.
        for node in list(material.node_tree.nodes):
            if node.type=='TEX_IMAGE':
                old=node.image;material.node_tree.nodes.remove(node)
                if old is not None and old.users==0:bpy.data.images.remove(old)
        node=material.node_tree.nodes.new('ShaderNodeTexImage');node.image=image;node.extension='REPEAT'
        shader=material.node_tree.nodes.get('Principled BSDF')
        material.node_tree.links.new(node.outputs['Color'],shader.inputs['Base Color'])
        width,height=spec['repeatMeters'];used=0
        for obj in meshes:
            slots={i for i,m in enumerate(obj.data.materials) if m==material}
            if not slots:continue
            uv=obj.data.uv_layers.active or obj.data.uv_layers.new(name='UVMap')
            # Furniture vertices already carry exact source-local fitting;
            # slabs/walls use their world axes. Neither changes source geometry.
            matrix=obj.matrix_basis if obj.parent and obj.parent.get('sourceObjectID') else obj.matrix_world
            normal_matrix=matrix.to_3x3().inverted().transposed()
            for face in obj.data.polygons:
                if face.material_index not in slots:continue
                normal=(normal_matrix@face.normal).normalized()
                if abs(normal.z)>.65:u,v=Vector((1,0,0)),Vector((0,1,0))
                else:
                    v=Vector((0,0,1));u=v.cross(normal).normalized()
                for index in face.loop_indices:
                    point=matrix@obj.data.vertices[obj.data.loops[index].vertex_index].co
                    uv.data[index].uv=(point.dot(u)/width,point.dot(v)/height)
                used+=1
        require(used>0,'实拍材质未能对应当前房间的模型表面。')
        from repeating_surface import floor_repeat
        floor_repeat(material,image,meshes)
    return audit(assets)
