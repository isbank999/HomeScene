"""Render versioned standard views from registered assets; never edit assets."""
import hashlib,json,math,sys
from pathlib import Path
import bpy
from mathutils import Vector


def run(library,output,angles=(0,90,180,270),transparent=False):
    library=Path(library).resolve();output=Path(output).resolve();output.mkdir(parents=True,exist_ok=False)
    catalog_bytes=(library/'bounded-catalog-v1.json').read_bytes();catalog=json.loads(catalog_bytes);records=[]
    for ident,asset in sorted(catalog.items()):
        path=library/'Models'/(asset['sha256']+'.glb')
        if path.is_symlink() or hashlib.sha256(path.read_bytes()).hexdigest()!=asset['sha256']:raise ValueError('Asset digest mismatch')
        bpy.ops.wm.read_factory_settings(use_empty=True)
        bpy.ops.import_scene.gltf(filepath=str(path))
        scene=bpy.context.scene;meshes=[o for o in scene.objects if o.type=='MESH']
        bpy.context.view_layer.update()
        points=[o.matrix_world@Vector(v) for o in meshes for v in o.bound_box]
        if not points:raise ValueError('Empty asset')
        low=Vector([min(p[i] for p in points) for i in range(3)]);high=Vector([max(p[i] for p in points) for i in range(3)])
        center=(low+high)/2;extents=high-low;span=max(extents)
        scene.render.engine='CYCLES';scene.cycles.device='CPU';scene.cycles.samples=4;scene.cycles.use_denoising=True
        scene.render.threads_mode='FIXED';scene.render.threads=2
        scene.render.resolution_x=384;scene.render.resolution_y=384;scene.render.resolution_percentage=100
        scene.render.image_settings.file_format='PNG';scene.render.film_transparent=transparent
        scene.render.image_settings.color_mode='RGBA'
        scene.view_settings.view_transform='Standard'
        scene.world=bpy.data.worlds.new('Neutral retrieval background');scene.world.use_nodes=True
        scene.world.node_tree.nodes['Background'].inputs['Color'].default_value=(.5,.5,.5,1)
        scene.world.node_tree.nodes['Background'].inputs['Strength'].default_value=.7
        for index,offset in enumerate(((-2,-3,4),(3,1,2))):
            data=bpy.data.lights.new('Retrieval light','AREA');data.energy=(180 if index==0 else 80)*span**2;data.size=span*3
            obj=bpy.data.objects.new(data.name,data);scene.collection.objects.link(obj);obj.location=center+Vector(offset)*span
            obj.rotation_euler=(center-obj.location).to_track_quat('-Z','Y').to_euler()
        data=bpy.data.cameras.new('Standard asset view');camera=bpy.data.objects.new(data.name,data);scene.collection.objects.link(camera)
        data.type='ORTHO';data.ortho_scale=span*1.65;scene.camera=camera
        for number,degrees in enumerate(angles):
            yaw=math.radians(degrees);camera.location=center+Vector((math.sin(yaw)*3,-math.cos(yaw)*3,1.6))*span
            camera.rotation_euler=(center-camera.location).to_track_quat('-Z','Y').to_euler()
            name=f'{ident}-{number}.png';scene.render.filepath=str(output/name);bpy.ops.render.render(write_still=True)
            records.append({'assetID':ident,'assetRevision':asset['revision'],'assetSHA256':asset['sha256'],
                'file':name,'digest':hashlib.sha256((output/name).read_bytes()).hexdigest(),
                'viewIndex':number,'yawDegrees':degrees,'extentsZUp':list(extents)})
        print('ASSET_VIEWS_DONE',ident,flush=True)
    result={'version':1,'profile':'neutral-asset-retrieval-alpha-v2' if transparent else 'neutral-asset-retrieval-v1','catalogDigest':hashlib.sha256(catalog_bytes).hexdigest(),
            'renderer':bpy.app.version_string,'samples':4,'views':records,'notProductStyle':True}
    if transparent:result['transparentBackground']=True
    (output/'index.json').write_text(json.dumps(result,indent=2))


if __name__=='__main__':
    a=sys.argv[sys.argv.index('--')+1:]
    angles=tuple(float(v) for v in a[2].split(',')) if len(a)>2 else (0,90,180,270)
    if not angles or len(angles)>16 or any(not math.isfinite(v) for v in angles):raise ValueError('Invalid camera angles')
    run(a[0],a[1],angles,len(a)>3 and a[3]=='transparent')
