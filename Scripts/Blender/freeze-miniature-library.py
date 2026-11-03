"""Development-only: freeze owned authored assets as normalized portable USD meshes.
The installed app reads bundled USD, never Blender or a developer filesystem path.
"""
import bpy,sys,json,hashlib,math
from pathlib import Path
from mathutils import Vector
args=sys.argv[sys.argv.index('--')+1:];source=Path(args[0]);out=Path(args[1]);out.mkdir(parents=True,exist_ok=True)
bpy.ops.wm.open_mainfile(filepath=str(source))

def fmt(n):return format(0 if abs(n)<1e-12 else n,'.8g')
def vec(p):return '('+','.join(fmt(float(n)) for n in p)+')'
def role(name,obj):
    low=name.lower();oname=obj.lower()
    if 'leather' in low:return 'back' if 'back' in oname else 'seat'
    if 'walnut' in low:return 'wood'
    if 'metal' in low:return 'metal'
    return 'dark'

def export(label,root):
    objects=[o for o in bpy.data.objects if o.parent==root and o.type in ('MESH','CURVE')]
    deps=bpy.context.evaluated_depsgraph_get();allpoints=[];items=[]
    for o in objects:
        if o.type=='CURVE':o.data.bevel_resolution=2;o.data.resolution_u=8
        if o.type=='MESH' and len(o.data.polygons)>1000:
            modifier=o.modifiers.new('Mobile detail budget','DECIMATE');modifier.ratio=.35
        bpy.context.view_layer.update();deps=bpy.context.evaluated_depsgraph_get()
        evaluated=o.evaluated_get(deps);mesh=evaluated.to_mesh();mesh.calc_loop_triangles()
        mat=root.matrix_world.inverted() @ o.matrix_world
        points=[mat@v.co for v in mesh.vertices];allpoints.extend(points)
        slots=[m.name if m else 'dark' for m in o.data.materials]
        normal_matrix=mat.to_3x3().inverted().transposed()
        items.append((o.name,[tuple(p) for p in points],[(tuple(t.vertices),t.material_index,[tuple(normal_matrix@mesh.corner_normals[i].vector) for i in t.loops]) for t in mesh.loop_triangles],slots,
          [[tuple(mesh.uv_layers.active.data[i].uv) for i in t.loops] for t in mesh.loop_triangles] if mesh.uv_layers.active else None))
        evaluated.to_mesh_clear()
    lo=Vector([min(p[i] for p in allpoints) for i in range(3)]);hi=Vector([max(p[i] for p in allpoints) for i in range(3)])
    size=hi-lo;center=(lo+hi)/2
    def normalized(p):return [(p[0]-center.x)/size.x,(p[2]-lo.z)/size.z,-(p[1]-center.y)/size.y]
    usd='#usda 1.0\n(defaultPrim="Furniture"\nmetersPerUnit=1\nupAxis="Y")\ndef Xform "Furniture" {\ndef Scope "Materials" {\n'
    for r in ('seat','back','wood','metal','dark'):
        texture='leather' if r in ('seat','back') else 'wood' if r=='wood' else None
        usd+=f'def Material "{r}" {{\ntoken outputs:surface.connect=</Furniture/Materials/{r}/Surface.outputs:surface>\n'
        if texture:
            usd+='def Shader "UV" {\nuniform token info:id="UsdPrimvarReader_float2"\ntoken inputs:varname="st"\nfloat2 outputs:result\n}\n'
            usd+=f'def Shader "Texture" {{\nuniform token info:id="UsdUVTexture"\nasset inputs:file=@{texture}.png@\ntoken inputs:sourceColorSpace="raw"\nfloat2 inputs:st.connect=</Furniture/Materials/{r}/UV.outputs:result>\nfloat4 inputs:scale=(__{r.upper()}__,1)\nfloat3 outputs:rgb\n}}\n'
        usd+='def Shader "Surface" {\nuniform token info:id="UsdPreviewSurface"\n'
        usd+=f'color3f inputs:diffuseColor.connect=</Furniture/Materials/{r}/Texture.outputs:rgb>\n' if texture else f'color3f inputs:diffuseColor=(__{r.upper()}__)\n'
        usd+=f'float inputs:roughness={0.3 if r=="metal" else 0.58}\nfloat inputs:metallic={0.75 if r=="metal" else 0}\ntoken outputs:surface\n}}\n}}\n'
    usd+='}\n'
    tris=0
    for j,(name,points,triangles,slots,uvs) in enumerate(items):
        for r in sorted(set(role(slots[t[1]] if t[1]<len(slots) else 'dark',name) for t in triangles)):
            ps=[];ns=[];uv=[];indices=[];unique={}
            for i,(tri,slot,normals) in enumerate(triangles):
                if role(slots[slot] if slot<len(slots) else 'dark',name)!=r:continue
                for corner,k in enumerate(tri):
                    p=normalized(points[k]);n=normals[corner]
                    n=Vector((n[0]*size.x,n[2]*size.z,-n[1]*size.y)).normalized()
                    tex=uvs[i][corner] if uvs else ((0,0),(1,0),(0,1))[corner]
                    key=tuple(round(v,7) for v in (*p,*n,*tex))
                    if key not in unique:unique[key]=len(ps);ps.append(p);ns.append(tuple(n));uv.append(tex)
                    indices.append(unique[key])
            tris+=len(indices)//3
            usd+=f'def Mesh "Part{j}_{r}" (prepend apiSchemas=["MaterialBindingAPI"]) {{\nuniform token subdivisionScheme="none"\nrel material:binding=</Furniture/Materials/{r}>\n'
            usd+='point3f[] points=['+','.join(vec(p) for p in ps)+']\nnormal3f[] normals=['+','.join(vec(n) for n in ns)+'] (interpolation="vertex")\n'
            usd+='texCoord2f[] primvars:st=['+','.join(vec(p) for p in uv)+'] (interpolation="vertex")\nint[] faceVertexCounts=['+','.join(['3']*(len(indices)//3))+']\nint[] faceVertexIndices=['+','.join(map(str,indices))+']\n}\n'
    usd+='}\n';(out/(label+'.usda-template')).write_text(usd)
    return {'kind':label,'triangles':tris,'parts':len(items),'normalizedBounds':[[-.5,0,-.5],[.5,1,.5]],'sourceSize':[size.x,size.z,size.y],'sourceRoot':root.name,'colorTokens':['seat','back','wood','metal','dark']}
manifest={'version':1,'mode':'bundled-authored-library-not-image-to-3d','sourceSHA256':hashlib.sha256(source.read_bytes()).hexdigest(),'models':[]}
for kind,prefix in [('chair','Chair_'),('desk','Desk_')]:manifest['models'].append(export(kind,next(o for o in bpy.data.objects if o.name.startswith(prefix))))
# Greyscale portable texture modulation, recolored by each home's sampled material.
for kind in ('wood','leather'):
    n=256;im=bpy.data.images.new('neutral-'+kind,width=n,height=n,alpha=False);pixels=[]
    for y in range(n):
        for x in range(n):
            if kind=='wood':
                u=x/n;v=y/n;warp=.012*math.sin(v*6.28)+.004*math.sin(v*31.4)
                value=.91+.065*math.sin((u+warp)*math.pi*42)+.025*math.sin((u+warp)*math.pi*120)
            else:value=.95+.035*math.sin(x*2.6+y*1.3)*math.sin(y*2.7-x*.8)
            pixels.extend((value,value,value,1))
    im.pixels.foreach_set(pixels);im.filepath_raw=str(out/(kind+'.png'));im.file_format='PNG';im.save()
manifest['files']={p.name:{'sha256':hashlib.sha256(p.read_bytes()).hexdigest(),'bytes':p.stat().st_size} for p in out.iterdir() if p.is_file() and p.name != "manifest.json"}
(out/'manifest.json').write_text(json.dumps(manifest,indent=2));print(json.dumps(manifest['models']))
