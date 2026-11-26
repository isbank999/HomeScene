"""Build observed wall-art planes and frames from checked photo-ray records.

Used by the internal room study; not an enabled production generation route.
Only bounded texture IDs and verified local staging PNGs may be loaded.
"""
from pathlib import Path
import struct
import math
import bpy
from mathutils import Matrix,Vector
from contract import require,sha
from photo_surfaces import resolve


def same_placement(expected,actual):
    # Coordinator and Blender embed different Python releases. Keep identity
    # exact while allowing sub-nanometre arithmetic rounding in ray results.
    if type(expected) in (int,float) and type(actual) in (int,float):return math.isclose(expected,actual,rel_tol=1e-10,abs_tol=1e-10)
    if isinstance(expected,list) and isinstance(actual,list):return len(expected)==len(actual) and all(same_placement(a,b) for a,b in zip(expected,actual))
    return expected==actual


def add_surfaces(source,prepared,assets,geometry,*,qualified=False):
    from scene_photo_assets import MAX_SURFACES,filename
    assets=Path(assets).resolve();require(isinstance(prepared,list) and len(prepared)<=MAX_SURFACES)
    created=[];audit=[]
    for value in prepared:
        receipt=value['receipt'];spec=value['spec'];record=resolve(spec,source,receipt['roomID'])
        require(all(same_placement(record[k],receipt[k]) for k in record),'墙画位置与当前照片或户型不一致。')
        name=filename(record['roomID'],record['id']) if qualified else record['id']+'.png'
        prefix=name[:-4]
        path=assets/name
        require(path.is_file() and not path.is_symlink() and path.parent==assets and 0<path.stat().st_size<=4_000_000)
        data=path.read_bytes();require(sha(data)==receipt['textureDigest'],'墙画贴图已变化。')
        require(data[:8]==b'\x89PNG\r\n\x1a\n' and data[12:16]==b'IHDR' and struct.unpack('>II',data[16:24])==(512,512))
        image=bpy.data.images.load(str(path),check_existing=True)
        require(tuple(image.size)==(512,512));image.pack()
        material=geometry.material('observed_'+prefix,'#FFFFFF',.85)
        node=material.node_tree.nodes.new('ShaderNodeTexImage');node.image=image
        material.node_tree.links.new(node.outputs['Color'],material.node_tree.nodes['Principled BSDF'].inputs['Base Color'])
        def zup(v):return Vector((v[0],-v[2],v[1]))
        horizontal=zup(record['horizontalAxisYUp']);normal=zup(record['frontNormalYUp']);up=Vector((0,0,1))
        room=next(r for r in source['layout']['rooms'] if r['id']==record['roomID'])
        center=zup(record['centerYUp'])+normal*(room['plan']['thickness']/2+record['depth'])
        width,height,border,depth=(record[k] for k in ('width','height','border','depth'))
        # Texture UVs retain the source quad's top/left ordering.
        points=[center+horizontal*x*width/2+up*z*height/2 for x,z in ((-1,1),(1,1),(1,-1),(-1,-1))]
        mesh=bpy.data.meshes.new(prefix);mesh.from_pydata(points,[],[(0,1,2,3)]);mesh.update()
        uv=mesh.uv_layers.new(name='UVMap')
        for index,coord in enumerate(((0,1),(1,1),(1,0),(0,0))):uv.data[index].uv=coord
        art=bpy.data.objects.new(prefix,mesh);geometry.scene.collection.objects.link(art);art.data.materials.append(material);created.append(art)
        frame=geometry.material('frame_'+prefix,record['frameColor'],.5)
        basis=Matrix(((horizontal.x,normal.x,up.x),(horizontal.y,normal.y,up.y),(horizontal.z,normal.z,up.z)))
        for name,dims,offset in [('top',(width+border*2,depth,border),up*(height+border)/2),
                ('bottom',(width+border*2,depth,border),-up*(height+border)/2),
                ('left',(border,depth,height),-horizontal*(width+border)/2),
                ('right',(border,depth,height),horizontal*(width+border)/2)]:
            obj=geometry.box(prefix+'_'+name,dims,center+offset-normal*depth/2,frame,None,.002)
            obj.rotation_euler=basis.to_euler();created.append(obj)
        for obj in created[-5:]:
            obj['sourcePhotoID']=record['photoID'];obj['sourceWallID']=record['wallID'];obj['appearanceRole']='observed-wall-art'
            obj['sourceRoomID']=record['roomID'];obj['sourceSurfaceID']=record['id']
        audit.append({**receipt,'textureEmbedded':True,'geometryObjects':5})
    return created,audit


def add_scene_surfaces(source,plan,geometry,output):
    from scene_photo_assets import validate,audit
    assets=source.get('photoAssets',[])
    prepared=[{'spec':a['spec'],'receipt':a['receipt']} for a in assets if a['receipt'].get('placementStatus','placed')=='placed']
    for name,data in validate(plan,source,assets):(Path(output)/name).write_bytes(data)
    # Unplaced art stays in the editable source without fabricating a wall
    # transform. It can be positioned later using these same original pixels.
    from scene_photo_assets import filename
    for a in assets:
        if a['receipt'].get('placementStatus')=='unplaced':
            image=bpy.data.images.load(str(Path(output)/filename(a['receipt']['roomID'],a['receipt']['id'])),check_existing=True)
            image.use_fake_user=True;image.pack()
    created,_=add_surfaces(source,prepared,output,geometry,qualified=True)
    for obj in created:
        name='HSWall_'+obj['sourceRoomID'].replace('-','')[:16]+'_'+obj['sourceWallID'].replace('-','')
        group=bpy.data.objects.get(name)
        if group is not None:
            world=obj.matrix_world.copy();obj.parent=group;obj.matrix_world=world
    return created,audit(assets)
