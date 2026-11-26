"""Project-authored generic bed families, independent of scans/sample assets.

No source room IDs, photos, placements or dimensions are accepted. Assets enter
the general retrieval catalog as device-unverified candidates, never auto-use.
"""
import hashlib,json,sys
from pathlib import Path
import bpy
from mathutils import Vector


def material(name,color,roughness=.65):
    value=bpy.data.materials.new(name);value.diffuse_color=(*color,1);value.use_nodes=True
    node=value.node_tree.nodes.get('Principled BSDF');node.inputs['Base Color'].default_value=(*color,1);node.inputs['Roughness'].default_value=roughness
    return value


def box(name,location,dimensions,mat,radius=.025):
    bpy.ops.mesh.primitive_cube_add(size=1,location=location);obj=bpy.context.object;obj.name=name;obj.dimensions=dimensions
    bpy.ops.object.transform_apply(location=False,rotation=False,scale=True)
    if radius:
        bevel=obj.modifiers.new('Generic rounded edges','BEVEL');bevel.width=min(radius,min(dimensions)*.25);bevel.segments=3
        bpy.ops.object.modifier_apply(modifier=bevel.name)
    obj.data.materials.append(mat);return obj


def pillow(name,x,mat):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=24,ring_count=12,location=(x,.72,.61));obj=bpy.context.object;obj.name=name
    obj.scale=(.37,.22,.075);bpy.ops.object.transform_apply(location=False,rotation=False,scale=True)
    for polygon in obj.data.polygons:polygon.use_smooth=True
    obj.data.materials.append(mat)


def build(library,expected_digest,receipt_path):
    path=library/'bounded-catalog-v1.json';original=path.read_bytes()
    if hashlib.sha256(original).hexdigest()!=expected_digest:raise ValueError('Catalog changed; refuse to overwrite')
    catalog=json.loads(original);created=[]
    for family in ('upholstered','paneled'):
        ident='standard-bed-'+family
        if ident in catalog:raise ValueError('Generic bed already exists; no silent replacement')
        bpy.ops.wm.read_factory_settings(use_empty=True)
        linen=material('Bedding fabric',(.80,.80,.77));mattress=material('Mattress fabric',(.87,.87,.84));metal=material('Leg material',(.13,.14,.14),.4)
        frame=material('Frame material',(.40,.41,.39) if family=='upholstered' else (.29,.18,.10))
        head=material('Headboard material',(.47,.48,.46) if family=='upholstered' else (.36,.24,.14))
        # Nominal library dimensions; fitting is a separate source-bound stage.
        box('FramePlatform',(0,0,.24),(1.89,2.15,.24),frame,.045)
        for x in (-.79,.79):
            for y in (-.89,.89):box('Foot', (x,y,.06),(.09,.09,.12),metal,.012)
        box('Mattress',(0,-.015,.43),(1.80,2.02,.18),mattress,.06)
        box('Duvet',(0,-.19,.555),(1.83,1.62,.12),linen,.045)
        box('FoldedDuvetEdge',(0,-.91,.605),(1.83,.18,.055),linen,.018)
        height=1.05 if family=='upholstered' else .95
        box('Headboard',(0,1.055,height/2),(1.96,.12,height),head,.055 if family=='upholstered' else .018)
        if family=='upholstered':
            for x in (-.47,.47):box('HeadboardSoftPanel',(x,.983,.78),(.87,.035,.40),head,.03)
        else:
            for x in (-.48,.48):box('RaisedWoodPanel',(x,.976,.70),(.83,.04,.32),frame,.012)
        pillow('PillowLeft',-.43,linen);pillow('PillowRight',.43,linen)
        meshes=[o for o in bpy.context.scene.objects if o.type=='MESH'];bpy.context.view_layer.update()
        points=[o.matrix_world@Vector(v) for o in meshes for v in o.bound_box]
        low=[min(p[i] for p in points) for i in range(3)];high=[max(p[i] for p in points) for i in range(3)]
        triangles=0
        for obj in meshes:obj.data.calc_loop_triangles();triangles+=len(obj.data.loop_triangles)
        if not 0<triangles<=50_000:raise ValueError('Asset triangle budget exceeded')
        temporary=library/(ident+'.glb');bpy.ops.export_scene.gltf(filepath=str(temporary),export_format='GLB')
        data=temporary.read_bytes()
        if len(data)>2_000_000:raise ValueError('Asset byte budget exceeded')
        digest=hashlib.sha256(data).hexdigest();dest=library/'Models'/(digest+'.glb');temporary.rename(dest)
        roles={'bedding':['fabric'],'mattress':['fabric'],'headboard':['fabric'] if family=='upholstered' else ['wood'],
            'frame':['fabric'] if family=='upholstered' else ['wood'],'legs':['metal']}
        bindings={'bedding':['Bedding fabric'],'mattress':['Mattress fabric'],'headboard':['Headboard material'],
            'frame':['Frame material'],'legs':['Leg material']}
        entry={'revision':'general-bed-v1-'+digest[:12],'sha256':digest,'categories':['bed'],'approvalScope':'general-library',
            'provenance':'project-authored-generic-parameter-family','sourceScope':None,'family':family,
            'mobileBudgetVerified':False,'resourceBudgetVerified':True,'deviceLoadVerified':False,'automaticUseApproved':False,
            'recipeDimensions':[high[0]-low[0],high[2]-low[2],high[1]-low[1]],'triangleCount':triangles,
            'finishSlots':roles,'finishBindings':bindings,'defaultColoursAreObservedHomeColours':False,
            'fitPolicy':{'scale':'uniform','anchor':'source-floor','bounds':'source-dimensions','orientation':'source-heading','assetYawRadians':0}}
        catalog[ident]=entry;created.append({'assetID':ident,**entry,'bytes':len(data)})
    if path.read_bytes()!=original:raise ValueError('Catalog changed during build; preserve newer version')
    pending=path.with_name(path.name+'.pending')
    pending.write_text(json.dumps(catalog,indent=2,sort_keys=True)+'\n');pending.replace(path)
    receipt={'previousCatalogSHA256':expected_digest,'catalogSHA256':hashlib.sha256(path.read_bytes()).hexdigest(),
        'created':created,'sourceRoomInputs':0,'sampleAssetPromotions':0,'automaticSceneReplacements':0}
    receipt_path.write_text(json.dumps(receipt,indent=2));print('GENERAL_BED_FAMILIES_CREATED',json.dumps(receipt),flush=True)


if __name__=='__main__':
    args=sys.argv[sys.argv.index('--')+1:]
    build(Path(args[0]).resolve(),args[1],Path(args[2]).resolve())
