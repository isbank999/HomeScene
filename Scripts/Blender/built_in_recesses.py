"""Open a measured desk recess inside an overlapping tall cabinet scan box.

Only long, shallow storage containing a separate measured table is eligible.
All original source transforms and combined cabinet bounds must remain intact.
"""
import bpy
from mathutils import Vector,Matrix


def apply(source,g,roots):
    items={(r['id'],o['id']):o for r in source['layout']['rooms'] for o in r['sourceObjects'] if o['kind']=='furniture'}
    lookup={(o['sourceRoomID'],o['sourceObjectID']):o for o in roots};reports=[]
    def children(root):return [o for o in g.furniture if o.parent==root]
    def bounds(objects,frame,overrides=None):
        points=[frame@o.matrix_world@v.co for o in objects for v in ((overrides or {}).get(o,o.data)).vertices]
        if not points:return None
        return Vector([min(p[i] for p in points) for i in range(3)]),Vector([max(p[i] for p in points) for i in range(3)])
    for key,item in items.items():
        if item['category'] not in ('storage','cabinet'):continue
        root=lookup[key];objects=children(root);frame=root.matrix_world.inverted();original=bounds(objects,frame)
        if original is None:continue
        low,high=original;extent=high-low;wide=0 if extent.x>=extent.y else 1;depth=1-wide
        if extent.z<1.4:
            # A RoomPlan cabinet proxy is solid; a separately measured sink
            # must remain visible within its countertop without moving either.
            for sink_key,sink in items.items():
                if sink_key[0]!=key[0] or sink['category']!='sink':continue
                measured=bounds(children(lookup[sink_key]),frame)
                if measured is None:continue
                a,b=measured;center=(a+b)/2
                if not all(low[i]<=center[i]<=high[i] for i in (0,1)) or not low.z+.15< b.z:continue
                cut_low=Vector([max(low[i]+.025,a[i]+.015) for i in range(3)])
                cut_high=Vector([min(high[i]-.025,b[i]-.015) for i in range(3)]);cut_high.z=high.z+.03
                if min(cut_high-cut_low)<.08:continue
                cutter=g.box('internal_sink_recess',cut_high-cut_low,(0,0,0),objects[0].data.materials[0],None,0)
                cutter.matrix_world=root.matrix_world@Matrix.Translation((cut_low+cut_high)/2);meshes={}
                try:
                    for obj in objects:
                        modifier=obj.modifiers.new('Measured sink recess','BOOLEAN');modifier.operation='DIFFERENCE';modifier.solver='EXACT';modifier.object=cutter
                        bpy.context.view_layer.update();deps=bpy.context.evaluated_depsgraph_get()
                        meshes[obj]=bpy.data.meshes.new_from_object(obj.evaluated_get(deps),preserve_all_data_layers=True,depsgraph=deps);obj.modifiers.remove(modifier)
                    after=bounds(objects,frame,meshes)
                    if after is None or (after[0]-low).length>.0002 or (after[1]-high).length>.0002:continue
                    for obj,mesh in meshes.items():
                        obj.data=mesh
                        if not len(mesh.vertices):g.furniture.remove(obj);bpy.data.objects.remove(obj,do_unlink=True)
                    objects=children(root)
                    reports.append({'roomID':key[0],'storageID':key[1],'sinkID':sink_key[1],
                        'boundsLocalZUp':[[round(v,8) for v in cut_low],[round(v,8) for v in cut_high]],'sourceBoundsPreserved':True})
                finally:bpy.data.objects.remove(cutter,do_unlink=True)
            continue
        if extent[wide]<1.8 or extent[depth]>1.2:continue
        for table_key,table in items.items():
            if table_key[0]!=key[0] or table['category']!='table':continue
            measured=bounds(children(lookup[table_key]),frame)
            if measured is None:continue
            a,b=measured;center=(a+b)/2
            if not all(low[i]-.08<=center[i]<=high[i]+.08 for i in (0,1)):continue
            if b.z<=low.z+.25 or b.z>=high.z-.25:continue
            left=max(low[wide]+.06,a[wide]-.04);right=min(high[wide]-.06,b[wide]+.04)
            top=min(high.z-.08,b.z+.85)
            if right-left<.4 or top<=low.z+.6:continue
            cut_low=low-Vector((.03,.03,.01));cut_high=high+Vector((.03,.03,0))
            cut_low[wide]=left;cut_high[wide]=right;cut_high.z=top
            cutter=g.box('internal_desk_recess',cut_high-cut_low,(0,0,0),objects[0].data.materials[0],None,0)
            cutter.matrix_world=root.matrix_world@Matrix.Translation((cut_low+cut_high)/2)
            bpy.context.view_layer.update();meshes={}
            try:
                for obj in objects:
                    modifier=obj.modifiers.new('Measured desk recess','BOOLEAN');modifier.operation='DIFFERENCE';modifier.solver='EXACT';modifier.object=cutter
                    bpy.context.view_layer.update();deps=bpy.context.evaluated_depsgraph_get()
                    meshes[obj]=bpy.data.meshes.new_from_object(obj.evaluated_get(deps),preserve_all_data_layers=True,depsgraph=deps)
                    obj.modifiers.remove(modifier)
                after=bounds(objects,frame,meshes)
                if after is None or (after[0]-low).length>.0002 or (after[1]-high).length>.0002:continue
                for obj,mesh in meshes.items():
                    obj.data=mesh
                    if not len(mesh.vertices):g.furniture.remove(obj);bpy.data.objects.remove(obj,do_unlink=True)
                objects=children(root)
                reports.append({'roomID':key[0],'storageID':key[1],'tableID':table_key[1],
                    'boundsLocalZUp':[[round(v,8) for v in cut_low],[round(v,8) for v in cut_high]],'sourceBoundsPreserved':True})
            finally:
                bpy.data.objects.remove(cutter,do_unlink=True)
    bpy.context.view_layer.update()
    return reports
