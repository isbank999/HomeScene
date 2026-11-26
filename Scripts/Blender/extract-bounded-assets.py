"""Offline migration of explicitly selected approved furniture to metre/Z-up GLB.

Run with -- PACKET_JSON OUTPUT_DIR. Never extracts walls or whole-room meshes.
The packet is a developer-authored migration record, not model-generated code.
"""
import hashlib
import json
import sys
from pathlib import Path
import bpy
from mathutils import Matrix


def extract(packet, output):
    source = Path(packet['sourceBlend']).resolve()
    if hashlib.sha256(source.read_bytes()).hexdigest() != packet['sourceBlendSHA256']:
        raise ValueError('Approved source digest changed')
    output = Path(output).resolve(); output.mkdir(parents=True, exist_ok=False)
    bpy.ops.wm.open_mainfile(filepath=str(source))
    objects = {o['id']:o for room in packet['layout']['rooms'] for o in room['sourceObjects']}
    result = []
    for selected in packet['objects']:
        item = objects[selected['sourceObjectID']]
        if item['kind'] != 'furniture':
            raise ValueError('Only source furniture can become an appearance asset')
        asset_id = selected['assetID']
        if not asset_id or any(c not in 'abcdefghijklmnopqrstuvwxyz0123456789-' for c in asset_id):
            raise ValueError('Invalid asset ID')
        root = bpy.data.objects[selected['rootName']]
        if root.type != 'EMPTY':
            raise ValueError('Expected explicit furniture root')
        t = item['transform']
        if root.get('sourceObjectID') not in (None,item['id']):
            raise ValueError('Furniture root belongs to another source object')
        anchor=root.matrix_world.translation
        offset_root=(abs(anchor.x-t[12])>1e-3 or abs(anchor.y+t[14])>1e-3 or
                    min(abs(anchor.z-t[13]),abs(anchor.z-(t[13]-item['dimensions'][1]/2)))>1e-3)
        scoped_allocation=(selected.get('preserveApprovedAllocation') is True and item['category'] in ('storage','cabinet')
                           and packet.get('approvalBaselineID') is not None)
        if offset_root and not scoped_allocation:
            raise ValueError('Furniture root is not at the confirmed source anchor')
        world = Matrix(((t[0],-t[8],t[4],t[12]),(-t[2],t[10],-t[6],-t[14]),
                        (t[1],-t[9],t[5],t[13]),(0,0,0,1)))
        to_asset = Matrix.Translation((0,0,item['dimensions'][1]/2)) @ world.inverted()
        bpy.context.view_layer.update(); deps=bpy.context.evaluated_depsgraph_get()
        extracted=[]; triangle_count=0; materials=set()
        for old in root.children_recursive:
            if old.type != 'MESH' or old.hide_render:continue
            mesh=bpy.data.meshes.new_from_object(old.evaluated_get(deps),preserve_all_data_layers=True,depsgraph=deps)
            mesh.transform(to_asset @ old.matrix_world);mesh.update();mesh.calc_loop_triangles()
            triangle_count+=len(mesh.loop_triangles)
            new=bpy.data.objects.new(asset_id+'_'+old.name,mesh)
            bpy.context.scene.collection.objects.link(new);extracted.append(new)
            materials.update(m.name for m in mesh.materials if m)
        if not extracted:raise ValueError('Furniture subtree is empty')
        points=[v.co for obj in extracted for v in obj.data.vertices]
        extents=[max(p[i] for p in points)-min(p[i] for p in points) for i in range(3)]
        bpy.ops.object.select_all(action='DESELECT')
        for obj in extracted:obj.select_set(True)
        path=output/(asset_id+'.glb')
        bpy.ops.export_scene.gltf(filepath=str(path),export_format='GLB',use_selection=True,export_animations=False,
                                 export_cameras=False,export_lights=False,export_extras=False)
        result.append({'assetID':asset_id,'sha256':hashlib.sha256(path.read_bytes()).hexdigest(),
                       'bytes':path.stat().st_size,'category':item['category'],'sourceObjectID':item['id'],
                       'rootName':root.name,'meshCount':len(extracted),'triangles':triangle_count,
                       'materials':sorted(materials),'sourceDimensions':item['dimensions'],'assetExtentsZUp':extents,
                       'preservedApprovedAllocation':bool(offset_root and scoped_allocation)})
        for obj in extracted:bpy.data.objects.remove(obj,do_unlink=True)
    (output/'extraction.json').write_text(json.dumps({'sourceBlendSHA256':packet['sourceBlendSHA256'],
        'coordinateConvention':'metres, Z-up, source heading, scan floor at Z=0',
        'externalCalls':0,'assets':result},indent=2))
    print('APPROVED_ASSETS_EXTRACTED',len(result),flush=True)


if __name__=='__main__':
    args=sys.argv[sys.argv.index('--')+1:]
    extract(json.loads(Path(args[0]).read_bytes()),args[1])
