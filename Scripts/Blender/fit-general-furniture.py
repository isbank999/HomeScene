"""Build derived library assets in source-local metres; never edit the source catalog.
For a long cabinet reserve desk/other overlapping furniture bays. For beds keep
the footprint independent of vertical clearance, preserving bedding layer order.
"""
import bpy, json, math, hashlib,itertools
from mathutils import Matrix,Vector

def cabinet_runs(obj,others):
    w,h,d=obj['dimensions'];m=obj['transform']; runs=[(-w/2,w/2)]
    for other in others:
        if other['id']==obj['id']:continue
        t=other['transform'];dims=other['dimensions']
        corners=[[sum((t[12+i]-m[12+i]+sum(t[4*j+i]*dims[j]*s[j]/2 for j in range(3)))*m[4*k+i] for i in range(3)) for k in range(3)] for s in itertools.product((-1,1),repeat=3)]
        intervals=[(min(p[k] for p in corners),max(p[k] for p in corners)) for k in range(3)]
        overlap=[min(b,v/2)-max(a,-v/2) for (a,b),v in zip(intervals,(w,h,d))]
        if min(overlap)<.05:continue
        a,b=intervals[0];runs=[seg for x,y in runs for seg in [(x,min(y,a-.01)),(max(x,b+.01),y)] if seg[1]-seg[0]>=.25]
    return runs

def derive(obj,others,source,asset,dest):
    w,h,d=obj['dimensions'];cat=obj['category']
    if asset['approvalScope']!='general-library' or cat not in asset['categories']:raise ValueError('wrong library category')
    if cat!='bed' and not(cat=='storage' and w>=2*asset['recipeDimensions'][0] and w>2*d):return None
    assert hashlib.sha256(source.read_bytes()).hexdigest()==asset['sha256']
    runs=cabinet_runs(obj,others) if cat=='storage' else [(-w/2,w/2)]
    if not runs:return None
    bpy.ops.wm.read_factory_settings(use_empty=True);bpy.ops.import_scene.gltf(filepath=str(source))
    originals=[o for o in bpy.context.scene.objects if o.type=='MESH'];points=[o.matrix_world@v.co for o in originals for v in o.data.vertices]
    lo,hi=[[f(p[k] for p in points) for k in range(3)] for f in (min,max)]
    n=0
    for a,b in runs:
        count=max(1,round((b-a)/asset['recipeDimensions'][0])) if cat=='storage' else 1
        for j in range(count):
            width=(b-a)/count; x0=a+j*width;n+=1
            for o in originals:
                me=o.data.copy();me.transform(o.matrix_world);child=bpy.data.objects.new(o.name+'_fit',me);bpy.context.scene.collection.objects.link(child)
                for v in me.vertices:
                    x,y,z=[(v.co[k]-lo[k])/(hi[k]-lo[k]) for k in range(3)]
                    if cat=='bed':
                        # Piecewise height: common mapping across adjacent parts; headboard
                        # above the mattress adapts separately without shrinking floor area.
                        knee=.63;body=min(.46,h*.74)
                        zz=z/knee*body if z<=knee else body+(z-knee)/(1-knee)*(h-body)
                    else:zz=z*h
                    v.co=(x0+x*width,(y-.5)*d,zz)
                me.update()
    for o in originals:bpy.data.objects.remove(o,do_unlink=True)
    bpy.ops.export_scene.gltf(filepath=str(dest),export_format='GLB')
    return dict(category=cat,runs=runs,modules=n,sha256=hashlib.sha256(dest.read_bytes()).hexdigest())
