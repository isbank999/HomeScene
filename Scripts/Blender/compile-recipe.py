"""Compile validated local geometry data; no supplied Python or asset paths."""
import bpy, math, json, sys, hashlib, time
from pathlib import Path
from mathutils import Vector, Matrix
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Service'))
from model_recipe import validate_recipe, MAX_TRIANGLES
def initialize(packet, output):
    """Shared geometry compiler. Importing this file does not export a model."""
    global START, OUT, recipe, source, scene, furniture
    START=time.monotonic()
    OUT=Path(output).resolve();OUT.mkdir(parents=True,exist_ok=True)
    recipe,source=packet['recipe'],packet['source']
    validate_recipe(recipe,source)
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene=bpy.context.scene
    scene.unit_settings.system='METRIC';scene.unit_settings.scale_length=1
    furniture=[]

def linear(c):
    return c/12.92 if c <= .04045 else ((c+.055)/1.055)**2.4

def rgb(h):
    return tuple(linear(int(h[i:i+2],16)/255) for i in (1,3,5))

def material(name, color, roughness=.45, metallic=0):
    m=bpy.data.materials.new(name);m.use_nodes=True
    p=m.node_tree.nodes.get('Principled BSDF')
    p.inputs['Base Color'].default_value=(*rgb(color),1)
    p.inputs['Roughness'].default_value=roughness
    p.inputs['Metallic'].default_value=metallic
    m.diffuse_color=(*rgb(color),1)
    return m


def finish(o, mat, parent):
    o.data.materials.append(mat)
    if parent:
        o.parent=parent;furniture.append(o)
    return o


def progress(phase, fraction):
    (OUT/'progress.json').write_text(json.dumps({'phase':phase,'fraction':fraction}))


def image_texture(m, definition):
    if definition['texture']=='none':return
    name=definition['id']+'-albedo';size=256
    image=bpy.data.images.new(name,width=size,height=size,alpha=False)
    encoded=[int(definition['color'][i:i+2],16)/255 for i in (1,3,5)]
    pixels=[]
    for y in range(size):
        for x in range(size):
            u,v=x/size,y/size
            if definition['texture']=='wood':
                warp=.004*math.sin(v*2*math.pi)+.001*math.sin(v*12*math.pi)
                f=.99+.025*math.sin((u+warp)*math.pi*52)+.008*math.sin((u+warp)*math.pi*170)+.006*math.sin(u*290+v*440)
            elif definition['texture']=='tile':f=.92 if min(x,y,size-1-x,size-1-y)<2 else 1
            elif definition['texture']=='fabric':f=.99+.014*math.sin(x*3.1)*math.sin(y*3.3)
            else:f=.97+.025*math.sin(x*2.6+y*1.3)*math.sin(y*2.7-x*.8)
            # Blender's image pixel buffer is scene-linear. Saving sRGB values
            # here applies gamma twice and washes walnut/leather into pastels.
            pixels.extend((*[linear(min(1,c*f)) for c in encoded],1))
    image.pixels.foreach_set(pixels);image.filepath_raw=str(OUT/(name+'.png'));image.file_format='PNG';image.save()
    node=m.node_tree.nodes.new('ShaderNodeTexImage');node.image=image
    m.node_tree.links.new(node.outputs['Color'],m.node_tree.nodes['Principled BSDF'].inputs['Base Color'])


def build_geometry():
    global chair,leather,piping
    progress('geometry',.05)
    mats={}
    for definition in recipe['materials']:
        m=material(definition['id'],definition['color'],definition['roughness'],definition['metallic'])
        image_texture(m,definition);mats[definition['id']]=m
    records=[];roots=[]
    B=Matrix(((1,0,0,0),(0,0,-1,0),(0,1,0,0),(0,0,0,1)))
    lookup={(r['id'],o['id']):o for r in source['layout']['rooms'] for o in r['sourceObjects']}
    for definition in recipe['objects']:
        item=lookup[(definition['roomID'],definition['sourceID'])]
        name='source_'+definition['roomID'].replace('-','')+'_'+definition['sourceID'].replace('-','')
        chair=bpy.data.objects.new(name,None);scene.collection.objects.link(chair);roots.append(chair)
        chair['sourceObjectID']=definition['sourceID'];chair['sourceRoomID']=definition['roomID']
        chair['sourceTransformYUp']=item['transform']
        if item['category']=='sink':
            from furniture_finish import sink_basin
            sink_basin(sys.modules[__name__],definition,chair,mats)
        for part in ([] if item['category']=='sink' else definition['parts']):
            from furniture_finish import finished_part,is_office_base,office_base
            if is_office_base(item['category'],part):
                office_base(sys.modules[__name__],'part_'+part['id'],part,chair,mats[part['material']]);continue
            part=finished_part(item['category'],part,item['dimensions'],definition['sourceLongAxis'])
            name='part_'+part['id'];mat=mats[part['material']];pos=part['position'];rot=part['rotation']
            kind=part['kind']
            if kind=='box':o=box(name,part['dimensions'],pos,mat,chair,part['bevel'])
            elif kind=='cylinder':o=cylinder(name,part['radius'],part['depth'],pos,mat,chair)
            elif kind=='tube':o=tube(name,part['points'],part['radius'],mat,chair);o.location=pos
            elif kind=='cushion':
                leather=mat;piping=mats[part['seamMaterial']]
                cushion(name,*part['dimensions'],pos,rot,part['buttons'],part['cornerExponent']);continue
            else:
                bpy.ops.mesh.primitive_uv_sphere_add(segments=32,ring_count=16,location=pos)
                o=bpy.context.object;o.name=name
                for v in o.data.vertices:v.co=Vector([v.co[i]*part['dimensions'][i]/2 for i in range(3)])
                for p in o.data.polygons:p.use_smooth=True
                finish(o,mat,chair)
            o.rotation_euler=rot
        bpy.context.view_layer.update()
        deps=bpy.context.evaluated_depsgraph_get()
        # Convert curves and evaluated bevels before measuring and exporting.
        # This also gives the manifest exactly the geometry Apple will read.
        children=[o for o in furniture if o.parent==chair]
        for old in children:
            mesh=bpy.data.meshes.new_from_object(old.evaluated_get(deps),preserve_all_data_layers=True,depsgraph=deps)
            new=bpy.data.objects.new(old.name+'_mesh',mesh);scene.collection.objects.link(new)
            new.parent=chair;new.matrix_basis=old.matrix_basis.copy()
            furniture[furniture.index(old)]=new;bpy.data.objects.remove(old,do_unlink=True)
        children=[o for o in furniture if o.parent==chair]
        angle=(-math.pi/2 if definition['sourceLongAxis']=='z' else 0)+(math.pi if definition['frontSign']==-1 else 0)
        R=Matrix.Rotation(angle,4,'Z')
        low=Vector((float('inf'),)*3);high=-low
        for o in children:
            matrix=R@o.matrix_basis
            for v in o.data.vertices:
                p=matrix@v.co
                for axis in range(3):low[axis]=min(low[axis],p[axis]);high[axis]=max(high[axis],p[axis])
        extent=high-low
        if min(extent)<.001:raise ValueError('Degenerate object geometry')
        from furniture_fit import fit
        room=next(r for r in source['layout']['rooms'] if r['id']==definition['roomID'])
        fitted=fit(item,room,definition.get('fitMode','scan-bounds'),list(extent));target=Vector(fitted['localExtentsZUp'])
        scale=Vector([target[i]/extent[i] for i in range(3)])
        if max(scale)/min(scale)>8:raise ValueError('Recipe silhouette does not match source proportions')
        N=Matrix.Translation(Vector(fitted['localCenterZUp']))@Matrix.Diagonal((*scale,1))@Matrix.Translation(-(low+high)/2)@R
        for o in children:
            # Nonuniform normalization followed by a rotated cushion can carry
            # shear. Object matrix_basis decomposes to L/R/S and loses it, so
            # bake the exact local affine map into mesh vertices instead.
            o.data.transform(N@o.matrix_basis);o.data.update();o.matrix_basis=Matrix.Identity(4)
        t=item['transform'];T=Matrix([[t[c*4+r] for c in range(4)] for r in range(4)])
        chair.matrix_world=B@T@B.transposed()
        records.append({'roomID':definition['roomID'],'sourceID':definition['sourceID'],'rootName':chair.name,
                        'sourceTransformYUp':t,'sourceDimensions':item['dimensions'],'canonicalAxis':definition['sourceLongAxis'],'frontSign':definition['frontSign'],
                        **fitted,'normalizationScale':list(scale),'referencePhotoIDs':definition['referencePhotoIDs']})
    bpy.context.view_layer.update()
    triangles=0
    for o in furniture:o.data.calc_loop_triangles();triangles+=len(o.data.loop_triangles)
    if triangles>MAX_TRIANGLES:raise ValueError('Actual mesh budget exceeded')
    return records,roots,mats,triangles


def compile_model():
    records,roots,mats,triangles=build_geometry()
    progress('export',.55)
    for o in bpy.context.selected_objects:o.select_set(False)
    for o in furniture+roots:o.select_set(True)
    bpy.ops.wm.usd_export(filepath=str(OUT/'model.usdz'),selected_objects_only=True,export_materials=True,
        export_textures=True,export_animation=False,export_custom_properties=True,convert_world_material=False)
    bpy.ops.export_scene.gltf(filepath=str(OUT/'model.glb'),export_format='GLB',use_selection=True)
    # Job staging is renamed on publication. An editable .blend must not keep
    # external image paths into the vanished staging folder.
    for image in bpy.data.images:
        if image.has_data:image.pack()
    bpy.ops.wm.save_as_mainfile(filepath=str(OUT/'source.blend'))
    progress('render',.8)
    scene.render.engine='BLENDER_EEVEE_NEXT'
    scene.render.resolution_x=1100;scene.render.resolution_y=1000;scene.render.resolution_percentage=100
    scene.render.image_settings.file_format='PNG';scene.view_settings.view_transform='AgX'
    scene.world=bpy.data.worlds.new('Studio');scene.world.use_nodes=True
    scene.world.node_tree.nodes['Background'].inputs['Color'].default_value=(.75,.75,.75,1)
    scene.world.node_tree.nodes['Background'].inputs['Strength'].default_value=.5
    bounds=[o.matrix_world@Vector(c) for o in furniture for c in o.bound_box]
    low=Vector([min(v[i] for v in bounds) for i in range(3)]);high=Vector([max(v[i] for v in bounds) for i in range(3)])
    center=(low+high)/2;size=max(high-low)
    box('Studio floor',(200,200,.02),(center.x,center.y,low.z-.02),material('StudioCream','#E9E5DE',.8),None,.001)
    for name,offset,power in [('Key',(-3,-4,5),650),('Fill',(3,-1,3),300),('Rim',(0,4,4),500)]:
        d=bpy.data.lights.new(name,'AREA');d.energy=power;d.shape='DISK';d.size=4
        o=bpy.data.objects.new(name,d);scene.collection.objects.link(o);o.location=center+Vector(offset)
        o.rotation_euler=(center-o.location).to_track_quat('-Z','Y').to_euler()
    c=bpy.data.cameras.new('Preview camera');camera=bpy.data.objects.new('Preview camera',c);scene.collection.objects.link(camera)
    camera.location=center+Vector((3,-5,3))*max(size,1)/2
    camera.rotation_euler=(center-camera.location).to_track_quat('-Z','Y').to_euler();c.type='ORTHO';c.ortho_scale=max(size,1)*1.55
    scene.camera=camera;scene.render.filepath=str(OUT/'preview.png');bpy.ops.render.render(write_still=True)
    files={p.name:{'bytes':p.stat().st_size,'digest':hashlib.sha256(p.read_bytes()).hexdigest()} for p in OUT.iterdir() if p.suffix in ('.usdz','.glb','.blend','.png')}
    result={'version':1,'artifactKind':'furniture-layer','scope':recipe['scope'],'inputDigest':source['inputDigest'],
            'approvalID':source['approvalID'],'previewDigest':source['previewDigest'],'recipeDigest':hashlib.sha256(json.dumps(recipe,sort_keys=True,separators=(',',':'),ensure_ascii=False,allow_nan=False).encode()).hexdigest(),
            'blender':bpy.app.version_string,'geometryObjects':len(furniture),'triangles':triangles,
            'packedImages':sum(image.packed_file is not None for image in bpy.data.images),'objects':records,'files':files,'seconds':time.monotonic()-START}
    (OUT/'manifest.json').write_text(json.dumps(result,indent=2));progress('done',1)


def box(name, dims, loc, mat, parent, bevel=.012):
    x,y,z=[v/2 for v in dims]
    verts=[(a*x,b*y,c*z) for c in (-1,1) for b in (-1,1) for a in (-1,1)]
    faces=[(0,2,3,1),(4,5,7,6),(0,1,5,4),(2,6,7,3),(0,4,6,2),(1,3,7,5)]
    mesh=bpy.data.meshes.new(name);mesh.from_pydata(verts,[],faces);mesh.update()
    # Explicit box UVs ensure exported image textures have a valid primvar.
    uv=mesh.uv_layers.new(name='UVMap')
    for p in mesh.polygons:
        for i,j in enumerate(p.loop_indices):uv.data[j].uv=((0,0),(1,0),(1,1),(0,1))[i]
    o=bpy.data.objects.new(name,mesh);scene.collection.objects.link(o);o.location=loc
    if bevel:
        b=o.modifiers.new('Small softened edges','BEVEL');b.width=bevel;b.segments=3
        o.modifiers.new('Weighted corner normals','WEIGHTED_NORMAL')
    return finish(o,mat,parent)

def cylinder(name, radius, depth, loc, mat, parent, rotation=None):
    bpy.ops.mesh.primitive_cylinder_add(vertices=32,radius=radius,depth=depth,location=loc)
    o=bpy.context.object;o.name=name
    if rotation:o.rotation_euler=rotation
    b=o.modifiers.new('Rounded rim','BEVEL');b.width=min(radius*.18,.008);b.segments=3
    for p in o.data.polygons:p.use_smooth=True
    return finish(o,mat,parent)

def tube(name, coords, radius, mat, parent):
    c=bpy.data.curves.new(name,'CURVE');c.dimensions='3D';c.resolution_u=3
    c.bevel_depth=radius;c.bevel_resolution=2
    s=c.splines.new('BEZIER');s.bezier_points.add(len(coords)-1)
    for p,co in zip(s.bezier_points,coords):p.co=co;p.handle_left_type='AUTO';p.handle_right_type='AUTO'
    o=bpy.data.objects.new(name,c);scene.collection.objects.link(o)
    return finish(o,mat,parent)

def rounded(u,v,w,d,exponent=6):
    r=max(abs(u),abs(v))
    if r<1e-8:return (0,0)
    a=math.atan2(v,u);s=(abs(math.cos(a))**exponent+abs(math.sin(a))**exponent)**(-1/exponent)
    return (r*s*math.cos(a)*w/2,r*s*math.sin(a)*d/2)

def cushion(name,w,d,t,loc,rotation=(0,0,0),buttons=False,cornerExponent=6):
    nx=48;ny=36;verts=[];faces=[];uvs=[]
    def height(x,y):
        core=max(0,1-(2*x/w)**4)*max(0,1-(2*y/d)**4)
        z=t/2+.025*core
        if buttons:
            for bx in (-w*.22,w*.22):
                dx=x-bx;dy=y
                z-=.017*math.exp(-(dx/.042)**2-(dy/.065)**2)
                # Restrained folds surrounding each upholstered button.
                z-=.002*math.cos(math.atan2(dy,dx)*5)*math.exp(-((dx/.07)**2+(dy/.1)**2))
        return z
    for side in (1,-1):
        for j in range(ny+1):
            for i in range(nx+1):
                u=i/nx*2-1;v=j/ny*2-1;x,y=rounded(u,v,w,d,cornerExponent)
                verts.append((x,y,height(x,y) if side==1 else -t/2))
                uvs.append((i/nx,j/ny))
    count=(nx+1)*(ny+1)
    for side in (0,1):
        for j in range(ny):
            for i in range(nx):
                a=side*count+j*(nx+1)+i;f=(a,a+1,a+nx+2,a+nx+1)
                faces.append(f if side==0 else f[::-1])
    rim=list(range(nx+1))+[j*(nx+1)+nx for j in range(1,ny+1)]+[ny*(nx+1)+i for i in range(nx-1,-1,-1)]+[j*(nx+1) for j in range(ny-1,0,-1)]
    for a,b in zip(rim,rim[1:]+rim[:1]):faces.append((a,a+count,b+count,b))
    m=bpy.data.meshes.new(name);m.from_pydata(verts,[],faces);m.update()
    uv=m.uv_layers.new(name='UVMap')
    for p in m.polygons:
        p.use_smooth=True
        for li in p.loop_indices:uv.data[li].uv=uvs[m.loops[li].vertex_index]
    o=bpy.data.objects.new(name,m);scene.collection.objects.link(o);o.location=loc;o.rotation_euler=rotation
    finish(o,leather,chair)
    seam=tube(name+' edge seam',[(verts[k][0],verts[k][1],t/2+.001) for k in rim[::2]]+[verts[rim[0]]],.0018,piping,chair)
    seam.location=loc;seam.rotation_euler=rotation
    if buttons:
        for x in (-w*.22,w*.22):
            b=cylinder(name+' upholstered button',.0085,.003,(0,0,0),leather,chair)
            b.rotation_euler=rotation;b.location=Vector(loc)+o.rotation_euler.to_matrix()@Vector((x,0,height(x,0)+.0008))
    return o


if __name__=='__main__':
    args=sys.argv[sys.argv.index('--')+1:]
    initialize(json.loads(Path(args[0]).read_bytes()),args[1])
    compile_model()

