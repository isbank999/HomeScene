"""Generate a neutral upholstered high-back swivel chair. No residential inputs."""
import bpy,sys,math,json,hashlib
from pathlib import Path
from mathutils import Vector

def build(lib):
    lib.mkdir(exist_ok=False);(lib/'Models').mkdir()
    bpy.ops.wm.read_factory_settings(use_empty=True)
    parts={}
    def material(name,rgb,rough):
        m=bpy.data.materials.new(name);m.use_nodes=True
        n=m.node_tree.nodes['Principled BSDF'];n.inputs['Base Color'].default_value=(*rgb,1);n.inputs['Roughness'].default_value=rough
        return m
    leather=material('Swivel upholstery',(.34,.30,.26),.54); base=material('Dark base',(.085,.085,.08),.35)
    def block(name,role,pos,size,radius,mat,tilt=0,yaw=0):
        bpy.ops.mesh.primitive_cube_add(size=1,location=pos);o=bpy.context.object;o.name=name;o.dimensions=size
        bpy.ops.object.transform_apply(location=False,rotation=False,scale=True)
        b=o.modifiers.new('Rounded','BEVEL');b.width=radius;b.segments=5;bpy.ops.object.modifier_apply(modifier=b.name)
        b=o.modifiers.new('Normals','WEIGHTED_NORMAL');bpy.ops.object.modifier_apply(modifier=b.name)
        o.rotation_euler=(tilt,0,yaw);o.data.materials.append(mat);parts.setdefault(role,[]).append(o.name)
    block('Seat','seat',(0,-.015,.46),(.55,.52,.12),.055,leather)
    block('Padded back','backrest',(0,.235,.77),(.53,.12,.60),.058,leather,-.12)
    block('Head cushion','headrest',(0,.27,1.10),(.47,.145,.17),.065,leather,-.12)
    block('Column','base',(0,0,.24),(.075,.075,.38),.035,base)
    for side in (-1,1):
        block('Arm post','base',(side*.29,.045,.52),(.044,.075,.24),.019,base)
        block('Arm pad','armrest',(side*.29,-.006,.64),(.084,.34,.069),.031,leather)
    for i in range(5):
        a=i*2*math.pi/5;x=math.cos(a);y=math.sin(a)
        block('Spoke','base',(.14*x,.14*y,.092),(.31,.041,.044),.016,base,yaw=a)
        block('Caster','base',(.28*x,.28*y,.045),(.069,.055,.09),.024,base,yaw=a)
    bpy.context.view_layer.update()
    pts=[o.matrix_world@Vector(p) for o in bpy.context.scene.objects for p in o.bound_box];dims=[max(p[i] for p in pts)-min(p[i] for p in pts) for i in (0,2,1)]
    path=lib/'chair.glb';bpy.ops.export_scene.gltf(filepath=str(path),export_format='GLB');h=hashlib.sha256(path.read_bytes()).hexdigest();path.rename(lib/'Models'/(h+'.glb'))
    asset=dict(categories=['chair'],approvalScope='general-library',automaticUseApproved=False,revision='swivel-v1-'+h[:12],sha256=h,recipeDimensions=dims,partBindings=parts,finishBindings={k:[base.name if k=='base' else leather.name] for k in parts},deviceLoadVerified=False)
    (lib/'bounded-catalog-v1.json').write_text(json.dumps({'standard-chair-highback-swivel':asset},indent=2))
if __name__=='__main__':build(Path(sys.argv[-1]))
