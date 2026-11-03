"""Independent GLB simplification study with measured surface deviation.

Input is a portable static GLB validated by generated_asset. No network, provider
requests, application store access, home approval, or replacement is performed.
"""
import bpy,json,sys,math,time,hashlib,importlib.util,argparse
from pathlib import Path
from mathutils.bvhtree import BVHTree

HERE=Path(__file__).resolve().parent
sys.path.insert(0,str(HERE.parents[1]/'Service'))
from generated_asset import inspect_glb


def digest(data):return hashlib.sha256(data).hexdigest()


def triangle_count(mesh):
    mesh.calc_loop_triangles();return len(mesh.loop_triangles)


def surface(mesh,matrix):
    mesh.calc_loop_triangles()
    positions=[matrix@v.co for v in mesh.vertices]
    triangles=[tuple(t.vertices) for t in mesh.loop_triangles]
    return positions,triangles,BVHTree.FromPolygons(positions,triangles,all_triangles=True)


def deviation(a,b,matrix):
    """All vertices and all triangle centres, in both directions, in metres.

    A dense sample check rather than an exact continuous Hausdorff guarantee.
    Thin components stay separate objects; it cannot measure texture quality.
    """
    av,at,ab=surface(a,matrix);bv,bt,bb=surface(b,matrix)
    worst=0.;squared=0.;count=0
    for vertices,triangles,tree in ((av,at,bb),(bv,bt,ab)):
        for p in vertices:
            hit=tree.find_nearest(p)
            if hit[0] is None:raise ValueError('Simplified surface is missing')
            distance=hit[3];worst=max(worst,distance);squared+=distance*distance;count+=1
        for tri in triangles:
            p=(vertices[tri[0]]+vertices[tri[1]]+vertices[tri[2]])/3
            hit=tree.find_nearest(p)
            if hit[0] is None:raise ValueError('Simplified surface is missing')
            distance=hit[3];worst=max(worst,distance);squared+=distance*distance;count+=1
    return dict(maximumSampleDeviationMetres=worst,rmsSampleDeviationMetres=math.sqrt(squared/max(count,1)),surfaceSamples=count)


def material_summary(objects):
    return {o.name:[s.material.name if s.material else None for s in o.material_slots] for o in objects}


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('asset',type=Path);parser.add_argument('output',type=Path)
    parser.add_argument('--target-triangles',type=int,default=90000)
    parser.add_argument('--maximum-deviation-mm',type=float,default=1.5)
    parser.add_argument('--render',action='store_true')
    args=parser.parse_args(sys.argv[sys.argv.index('--')+1:])
    if not 1000<=args.target_triangles<=1_000_000 or not .1<=args.maximum_deviation_mm<=5:
        parser.error('Invalid triangle or geometric error bound')
    asset=args.asset.resolve();out=args.output.resolve();out.mkdir(parents=True,exist_ok=False)
    started=time.monotonic();input_bytes=asset.read_bytes();input_audit=inspect_glb(input_bytes)
    bpy.ops.wm.read_factory_settings(use_empty=True);scene=bpy.context.scene;scene.unit_settings.system='METRIC'
    bpy.ops.import_scene.gltf(filepath=str(asset),import_pack_images=True)
    all_objects=list(scene.objects);objects=[o for o in all_objects if o.type=='MESH']
    before_materials=material_summary(objects)
    matrices={o.name:[list(r) for r in o.matrix_world] for o in all_objects}
    original_count=sum(triangle_count(o.data) for o in objects)
    fixed=sum(triangle_count(o.data) for o in objects if triangle_count(o.data)<512)
    ratio=min(1.,max(.04,(args.target_triangles-fixed)/max(1,original_count-fixed)))
    reports=[];cap=args.maximum_deviation_mm/1000
    for ob in objects:
        original=ob.data;before=triangle_count(original)
        entry=dict(name=ob.name,sourceTriangles=before,triangles=before,simplified=False)
        if before>=512 and ratio<1:
            # Retry only local simplification at a less aggressive ratio; this
            # never restarts a generation task or consumes provider credits.
            attempts=[];candidates=(ratio,(1+ratio)/2,(3+ratio)/4)
            for proposed in candidates:
                mod=ob.modifiers.new('Local surface simplification','DECIMATE')
                mod.decimate_type='COLLAPSE';mod.ratio=proposed;mod.use_collapse_triangulate=True
                deps=bpy.context.evaluated_depsgraph_get()
                mesh=bpy.data.meshes.new_from_object(ob.evaluated_get(deps),preserve_all_data_layers=True,depsgraph=deps)
                ob.modifiers.remove(mod);n=triangle_count(mesh)
                check=deviation(original,mesh,ob.matrix_world)
                attempts.append(dict(ratio=proposed,triangles=n,**check))
                if n>0 and n<before and check['maximumSampleDeviationMetres']<=cap:
                    ob.data=mesh;entry.update(triangles=n,simplified=True,**check);break
                bpy.data.meshes.remove(mesh)
            entry['attempts']=attempts
        reports.append(entry)
    if material_summary(objects)!=before_materials:raise ValueError('Material slot bindings changed')
    if any([list(r) for r in o.matrix_world]!=matrices[o.name] for o in all_objects):raise ValueError('Asset transform changed')
    after_count=sum(triangle_count(o.data) for o in objects)
    for image in bpy.data.images:
        if image.has_data and not image.packed_file:image.pack()
    bpy.ops.object.select_all(action='DESELECT')
    for ob in all_objects:ob.select_set(True)
    bpy.context.view_layer.objects.active=objects[0]
    bpy.ops.wm.usd_export(filepath=str(out/'model.usdz'),selected_objects_only=True,export_materials=True,export_textures=True,export_animation=False,export_custom_properties=True)
    bpy.ops.export_scene.gltf(filepath=str(out/'model.glb'),export_format='GLB',use_selection=True,export_animations=False)
    output_audit=inspect_glb((out/'model.glb').read_bytes())
    if after_count!=output_audit['trianglesBeforeInstanceExpansion']:
        raise ValueError('Export changed triangle count')
    if output_audit['embeddedImages']!=input_audit['embeddedImages'] or output_audit['usedTexturedMaterials']!=input_audit['usedTexturedMaterials']:
        raise ValueError('Export lost portable image materials')
    if args.render:
        spec=importlib.util.spec_from_file_location('chair_studio',HERE/'build-chair-appearance-study.py')
        studio=importlib.util.module_from_spec(spec);spec.loader.exec_module(studio)
        studio.g.scene=scene;studio.g.furniture=[];studio.studio(objects,out,24,900)
    else:bpy.ops.wm.save_as_mainfile(filepath=str(out/'optimized-study.blend'))
    report=dict(version=1,scope='local-generated-asset-simplification-study',adoptable=False,userApproved=False,visualAcceptance=False,
        externalCalls=0,homeKitWrites=0,originalSceneModified=False,sourceAssetSHA256=digest(input_bytes),sourceTriangles=original_count,
        geometryObjects=len(objects),triangles=after_count,targetTriangles=args.target_triangles,budgetMet=after_count<=args.target_triangles,
        maximumAllowedSampleDeviationMetres=cap,maximumMeasuredSampleDeviationMetres=max((r.get('maximumSampleDeviationMetres',0) for r in reports),default=0),
        sampledErrorNotExactHausdorff=True,materialSlotsPreserved=True,transformsPreserved=True,inputAsset=input_audit,outputAsset=output_audit,
        objects=reports,seconds=time.monotonic()-started)
    (out/'build-result.json').write_text(json.dumps(report,indent=2))
    print(json.dumps({k:v for k,v in report.items() if k not in ('objects','inputAsset','outputAsset')}),flush=True)


if __name__=='__main__':main()
