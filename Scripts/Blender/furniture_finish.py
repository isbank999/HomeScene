"""Conservative category finishes, independent of room identities and palettes."""
import math


def finished_part(category,part,source_dimensions=None,long_axis='x'):
    name=part['id'].lower()
    if category=='table' and part['kind'] in ('ellipsoid','box') and 'top' in name and source_dimensions:
        d=list(part['dimensions']);width,depth=(source_dimensions[0],source_dimensions[2]) if long_axis=='x' else (source_dimensions[2],source_dimensions[0])
        expected=d[0]*depth/max(.001,width)
        if d[1]<expected*.4:
            d[1]=expected;return {**part,'kind':'box','dimensions':d,'bevel':min(.025,min(d)*.3)}
    upholstered=(category=='bed' and any(k in name for k in ('mattress','pillow','headboard','duvet')) or
        category in ('chair','sofa') and any(k in name for k in ('back','seat','cushion')))
    if upholstered and part['kind']=='ellipsoid':
        # Ellipsoids turn mattresses into balloons. Preserve the supplied size
        # and pose, replacing only the surface primitive with a padded rectangle.
        from mathutils import Euler
        d=list(part['dimensions']);rotation=part['rotation']
        if d[1]<d[2]:
            d=[d[0],d[2],d[1]];rotation=list((Euler(rotation,'XYZ').to_matrix()@Euler((math.pi/2,0,0),'XYZ').to_matrix()).to_euler())
        return {**part,'kind':'cushion','dimensions':d,'rotation':rotation,'buttons':'back' in name or 'headboard' in name,
            'seamMaterial':part['material'],'cornerExponent':6}
    return part


def office_base(g,name,part,parent,material):
    from mathutils import Vector,Euler
    dims=part['dimensions'];radius=min(dims[:2])*.45
    matrix=Euler(part['rotation'],'XYZ').to_matrix();origin=Vector(part['position'])
    for i in range(5):
        angle=2*math.pi*i/5;direction=Vector((math.cos(angle),math.sin(angle),0))
        spoke=g.box(name+'_spoke_'+str(i),(radius,.025,.025),origin+matrix@(direction*radius/2),material,parent,.008)
        spoke.rotation_euler=(matrix@Euler((0,0,angle),'XYZ').to_matrix()).to_euler()
        wheel=g.cylinder(name+'_caster_'+str(i),.038,.035,origin+matrix@(direction*radius+Vector((0,0,-.025))),material,parent)
        wheel.rotation_euler=(matrix@Euler((0,math.pi/2,angle+math.pi/2),'XYZ').to_matrix()).to_euler()


def is_office_base(category,part):
    return category=='chair' and part['kind']=='ellipsoid' and 'base' in part['id'].lower() and part['dimensions'][2]<min(part['dimensions'][:2])*.4


def sink_basin(g,definition,parent,mats):
    import bpy
    part=next((p for p in definition['parts'] if any(k in p['id'].lower() for k in ('basin','bowl'))),definition['parts'][0]);material=mats[part['material']]
    basin=g.box('part_portable_basin',(.6,.46,.25),(0,0,.125),material,parent,.018)
    bpy.ops.mesh.primitive_uv_sphere_add(segments=48,ring_count=24,location=(0,-.012,.25));cutter=bpy.context.object
    for v in cutter.data.vertices:v.co.x*=.245;v.co.y*=.175;v.co.z*=.16
    modifier=basin.modifiers.new('Inset wash basin','BOOLEAN');modifier.operation='DIFFERENCE';modifier.solver='EXACT';modifier.object=cutter
    bpy.context.view_layer.update();deps=bpy.context.evaluated_depsgraph_get()
    mesh=bpy.data.meshes.new_from_object(basin.evaluated_get(deps),preserve_all_data_layers=True,depsgraph=deps)
    basin.modifiers.clear();basin.data=mesh;bpy.data.objects.remove(cutter,do_unlink=True)
    metal=next((mats[m['id']] for m in g.recipe['materials'] if m['metallic']>.4),material)
    g.cylinder('part_portable_tap',.014,.11,(0,.18,.305),metal,parent)
    g.cylinder('part_portable_spout',.014,.12,(0,.13,.36),metal,parent,rotation=(math.pi/2,0,0))
