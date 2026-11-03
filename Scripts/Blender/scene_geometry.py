"""Shared fixed scene compiler, used by preview and approved delivery."""
import importlib.util
import math
import sys
from pathlib import Path
import bpy
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Service'))
from contract import require
from scene_recipe import assemble
from source_geometry import floor_y, wall_cells
from floor_regions import regions


def build_scene(source, plan, output):
    recipe,finishes=assemble(plan,source)
    spec=importlib.util.spec_from_file_location('recipe_geometry',Path(__file__).with_name('compile-recipe.py'))
    geometry=importlib.util.module_from_spec(spec);spec.loader.exec_module(geometry)
    geometry.initialize({'source':source,'recipe':recipe},output)
    records,roots,mats,triangles=geometry.build_geometry()
    scene=geometry.scene;out=geometry.OUT
    structure=[];cells=[]
    for room in source['layout']['rooms']:
        rid=room['id'];vertices=room['plan']['vertices'];floor=floor_y(room)
        mesh=bpy.data.meshes.new('floor_'+rid.replace('-',''))
        points=[];faces=[];face_materials=[]
        regional=finishes[rid].get('floorFinishes');names=[finishes[rid]['floor']]
        zones=regions(room) if regional is not None else [{'polygons':[[[p['x'],p['z']] for p in vertices]]}]
        for zone in zones:
            name=regional.get(zone['zoneID'],names[0]) if regional is not None else names[0]
            if name not in names:names.append(name)
            for polygon in zone['polygons']:
                p=[(x,-z,floor) for x,z in polygon];start=len(points);points+=p
                area=sum(a[0]*b[1]-b[0]*a[1] for a,b in zip(p,p[1:]+p[:1]));indices=list(range(start,len(points)))
                faces.append(indices if area>0 else list(reversed(indices)));face_materials.append(names.index(name))
        mesh.from_pydata(points,[],faces);mesh.update()
        uv=mesh.uv_layers.new(name='UVMap')
        for loop in mesh.loops:
            p=mesh.vertices[loop.vertex_index].co;uv.data[loop.index].uv=(p.x/3,p.y/3)
        obj=bpy.data.objects.new(mesh.name,mesh);scene.collection.objects.link(obj)
        for name in names:obj.data.materials.append(mats[name])
        for face,index in zip(mesh.polygons,face_materials):face.material_index=index
        structure.append(obj)
        obj['sourceRoomID']=rid;obj['structureRole']='floor'
        solid=obj.modifiers.new('Floor slab','SOLIDIFY');solid.thickness=.08
        for index,cell in enumerate(wall_cells(room)):
            if cell.get('interior'):
                a,b=({'x':p[0],'z':p[1]} for p in (cell['startXZ'],cell['endXZ']))
            else:a,b=next((a,b) for a,b in zip(vertices,vertices[1:]+vertices[:1]) if a['id']==cell['wallID'])
            length=math.hypot(b['x']-a['x'],b['z']-a['z']);x1,x2=cell['along'];z1,z2=cell['height'];t=(x1+x2)/2/length
            loc=(a['x']+(b['x']-a['x'])*t,-a['z']-(b['z']-a['z'])*t,floor+cell.get('floorOffset',0)+(z1+z2)/2)
            wall=geometry.box('wall_'+rid.replace('-','')+'_'+str(index),(x2-x1,room['plan']['thickness'],z2-z1),loc,mats[finishes[rid]['wall']],None,0)
            wall.rotation_euler.z=math.atan2(-(b['z']-a['z']),b['x']-a['x']);structure.append(wall)
            wall['sourceRoomID']=rid;wall['sourceWallID']=cell['wallID'];wall['structureRole']='wall'
            cells.append(cell)
    require(len(cells)<=20000)
    bpy.context.view_layer.update()
    return geometry,records,roots,mats,triangles,structure,cells
