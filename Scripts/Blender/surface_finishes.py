"""Explicit wall sides from source tangent, with no structural changes.

positive is the left normal (-dz, 0, dx) in source X/Z coordinates.
Blender's Z-up wall-local Y points the other way, hence the negative sign.
"""
from scene_recipe import material_bindings
import bmesh


def apply_wall_sides(plan, walls, mats):
    bindings = material_bindings(plan)
    specs = {(r['roomID'], f['wallID'], f['side']): f
             for r in plan['rooms'] for f in r.get('wallFinishes', []) if 'side' in f}
    for wall in walls:
        room, ident = wall['sourceRoomID'], wall['sourceWallID']
        for side, normal in [('positive', -1), ('negative', 1)]:
            spec = specs.get((room, ident, side))
            if spec is None:
                continue
            coverage=spec.get('coverage')
            low=high=None
            if coverage is not None:
                start,end=wall['sourceAlongRange'];length=wall['sourceWallLength']
                low,high=[value*length-(start+end)/2 for value in coverage]
                # Tessellate existing planar faces at finish boundaries only.
                # No displacement, deletion, wall extrusion or opening changes.
                bm=bmesh.new();bm.from_mesh(wall.data)
                for x in (low,high):
                    if -(end-start)/2+1e-6 < x < (end-start)/2-1e-6:
                        bmesh.ops.bisect_plane(bm,geom=[*bm.verts,*bm.edges,*bm.faces],dist=1e-7,
                            plane_co=(x,0,0),plane_no=(1,0,0),clear_inner=False,clear_outer=False)
                bm.normal_update();bm.to_mesh(wall.data);bm.free();wall.data.update()
            material = mats[bindings[room][spec['material']]]
            index = len(wall.data.materials)
            wall.data.materials.append(material)
            for face in wall.data.polygons:
                if face.normal.y * normal > .9 and (low is None or low-1e-6 <= face.center.x <= high+1e-6):
                    face.material_index = index
