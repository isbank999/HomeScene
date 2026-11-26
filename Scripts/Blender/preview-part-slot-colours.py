"""Illustrate source-bound colour proposals on unapproved library candidates.

Never exports/adopts a scene. Preserve original material properties and geometry;
observed sRGB colours here are not calibrated albedo or inferred material types.
"""
import hashlib,json,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
import bpy
from mathutils import Vector
from asset_finishes import apply_finishes


def sha(value):return hashlib.sha256(value).hexdigest()
def canonical(value):return json.dumps(value,sort_keys=True,separators=(',',':')).encode()
def geometry(objects):
    return sha(canonical([{'name':obj.name,'matrix':[list(row) for row in obj.matrix_world],
        'vertices':[list(v.co) for v in obj.data.vertices],'polygons':[list(p.vertices) for p in obj.data.polygons]}
        for obj in sorted(objects,key=lambda o:o.name)]))


def run(request_path,output):
    request=json.loads(request_path.read_bytes());library=Path(request['library']).resolve()
    catalog_bytes=(library/'bounded-catalog-v1.json').read_bytes();catalog=json.loads(catalog_bytes)
    if sha(catalog_bytes)!=request['catalogDigest']:raise ValueError('Candidate library changed')
    output.mkdir(parents=True,exist_ok=False);rows=[]
    for index,item in enumerate(request['items']):
        asset=catalog[item['assetID']]
        if asset['sha256']!=item['assetSHA256'] or asset['revision']!=item['assetRevision']:raise ValueError('Candidate version changed')
        if not item['illustrationOnly'] or item['adopted']:raise ValueError('Only unadopted illustrations are supported')
        path=library/'Models'/(asset['sha256']+'.glb')
        if sha(path.read_bytes())!=asset['sha256']:raise ValueError('Asset digest mismatch')
        bpy.ops.wm.read_factory_settings(use_empty=True);bpy.ops.import_scene.gltf(filepath=str(path))
        scene=bpy.context.scene;meshes=[o for o in scene.objects if o.type=='MESH'];bpy.context.view_layer.update();before=geometry(meshes)
        points=[o.matrix_world@Vector(v) for o in meshes for v in o.bound_box]
        low=Vector([min(p[i] for p in points) for i in range(3)]);high=Vector([max(p[i] for p in points) for i in range(3)])
        center=(low+high)/2;span=max(high-low)
        scene.render.engine='CYCLES';scene.cycles.device='CPU';scene.cycles.samples=16;scene.cycles.use_denoising=True
        scene.render.threads_mode='FIXED';scene.render.threads=2;scene.render.resolution_x=512;scene.render.resolution_y=512;scene.render.resolution_percentage=100
        scene.render.image_settings.file_format='PNG';scene.render.image_settings.color_mode='RGBA';scene.render.film_transparent=True
        scene.view_settings.view_transform='Standard';scene.world=bpy.data.worlds.new('Neutral proposal comparison');scene.world.use_nodes=True
        scene.world.node_tree.nodes['Background'].inputs['Strength'].default_value=.7
        for location,energy in [((-2,-3,4),180),((3,1,2),80)]:
            data=bpy.data.lights.new('Proposal comparison light','AREA');data.energy=energy*span**2;data.size=span*3
            light=bpy.data.objects.new(data.name,data);scene.collection.objects.link(light);light.location=center+Vector(location)*span
            light.rotation_euler=(center-light.location).to_track_quat('-Z','Y').to_euler()
        data=bpy.data.cameras.new('Candidate comparison');camera=bpy.data.objects.new(data.name,data);scene.collection.objects.link(camera)
        data.type='ORTHO';data.ortho_scale=span*1.65;camera.location=center+Vector((1,-3,1.6))*span
        camera.rotation_euler=(center-camera.location).to_track_quat('-Z','Y').to_euler();scene.camera=camera
        scene.render.filepath=str(output/f'{index:02d}-before.png');bpy.ops.render.render(write_still=True)
        finishes={s['slot']:{'color':s['observedColour'],'material':'unclassified-observed-colour'} for s in item['slots']}
        changes=apply_finishes(meshes,finishes,asset['finishBindings'],item['sourceObjectID'])
        if geometry(meshes)!=before:raise ValueError('Colour proposal changed geometry')
        scene.render.filepath=str(output/f'{index:02d}-after.png');bpy.ops.render.render(write_still=True)
        rows.append({**item,'before':f'{index:02d}-before.png','after':f'{index:02d}-after.png',
            'geometryFingerprint':before,'geometryPreserved':True,'shaderPropertiesPreservedExceptBaseColour':True,
            'changes':changes,'materialTypeInferred':False,'calibratedAlbedo':False,'roomModelExported':False})
    (output/'receipt.json').write_text(json.dumps({'items':rows,'sceneReplacements':0,'illustrationOnly':True},indent=2))


if __name__=='__main__':
    a=sys.argv[sys.argv.index('--')+1:];run(Path(a[0]).resolve(),Path(a[1]).resolve())
