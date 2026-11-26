"""Isolated compatibility pilot for pinned third-party GLB and Sand3D code."""
import hashlib
import json
import runpy
import shutil
import sys
from pathlib import Path

import bpy
from mathutils import Vector


def measure():
    bpy.context.view_layer.update()
    meshes = [o for o in bpy.context.scene.objects if o.type == 'MESH']
    points = [o.matrix_world @ Vector(v) for o in meshes for v in o.bound_box]
    if not points:
        raise ValueError('No mesh imported')
    extents = [max(v[i] for v in points)-min(v[i] for v in points) for i in range(3)]
    triangles = 0
    for mesh in meshes:
        mesh.data.calc_loop_triangles()
        triangles += len(mesh.data.loop_triangles)
    images = [i for i in bpy.data.images if i.source == 'FILE']
    return {'extentsZUp':extents,'triangles':triangles,'meshes':len(meshes),
            'imageCount':len(images),'missingImages':[i.name for i in images if min(i.size)==0]}


def run(root):
    library = root/'library'
    (library/'Models').mkdir(parents=True,exist_ok=False)
    catalog = {}
    results = []
    for item in json.loads((root/'selected.json').read_bytes()):
        record = {'id':item['id'],'stage':'download','passed':False}
        try:
            if item['downloadStatus']!='ok':raise ValueError(item.get('error','Download unavailable'))
            path = root/(item['id']+'.glb')
            if hashlib.sha256(path.read_bytes()).hexdigest()!=item['sha256']:raise ValueError('Source digest mismatch')
            record['stage']='import'
            bpy.ops.wm.read_factory_settings(use_empty=True)
            bpy.ops.import_scene.gltf(filepath=str(path))
            measured=measure();record.update(measured)
            expected = [item['size_metres'][i] for i in (0,2,1)]
            error = max(abs(a-b) for a,b in zip(expected,measured['extentsZUp']))
            record['maxBoundsErrorMeters']=error
            if error>.02 or measured['missingImages']:raise ValueError('Dimensions or textures failed')
            name='abo-'+item['id'].lower()
            shutil.copyfile(path,library/'Models'/(item['sha256']+'.glb'))
            catalog[name]={'revision':item['sourceRevision'],'sha256':item['sha256'],
                'categories':['storage' if item['product_type']=='cabinet' else item['product_type']],
                'approvalScope':'external-pilot','mobileBudgetVerified':False,
                'source':'codepawl/abo-glb','sourceID':item['id'],'title':item['name'],
                'license':'CC-BY-4.0','author':'Amazon.com','sourceRevision':item['sourceRevision'],
                'sourceURL':'https://huggingface.co/datasets/codepawl/abo-glb',
                'fitPolicy':{'scale':'uniform','anchor':'source-floor','bounds':'source-dimensions','orientation':'source-heading','assetYawRadians':0},
                'finishSlots':{},'finishBindings':{}}
            record.update(passed=True,stage='validated')
        except Exception as error:
            record['error']=str(error)
        results.append(record)
    (library/'bounded-catalog-v1.json').write_text(json.dumps(catalog,indent=2))
    (root/'abo-import-results.json').write_text(json.dumps(results,indent=2))
    if not (root/'tufted_chair.py').exists():
        print('ABO_IMPORT_DONE',sum(r['passed'] for r in results),flush=True)
        return
    sys.path.insert(0,str(root/'vendor'))
    sand_results=[]
    try:
        import sand3d
        module=runpy.run_path(str(root/'tufted_chair.py'),run_name='reviewed_example')
        for width in (520,620):
            bpy.ops.wm.read_factory_settings(use_empty=True)
            chair=module['tufted_chair'](width=width)
            path=root/f'sand3d-chair-{width}.glb'
            sand3d.export(chair,str(path))
            bpy.ops.wm.read_factory_settings(use_empty=True)
            bpy.ops.import_scene.gltf(filepath=str(path))
            sand_results.append({'widthParameterMM':width,'passed':True,**measure(),
                'digest':hashlib.sha256(path.read_bytes()).hexdigest()})
    except Exception as error:
        sand_results.append({'passed':False,'error':str(error)})
    (root/'sand3d-results.json').write_text(json.dumps(sand_results,indent=2))
    print('EXTERNAL_PILOT_DONE',sum(r['passed'] for r in results),sand_results,flush=True)


if __name__=='__main__':
    run(Path(sys.argv[sys.argv.index('--')+1]).resolve())
