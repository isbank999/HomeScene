"""Fixed-layout 2D render, separate from the approved 3D delivery worker.

Only PNG + audit JSON leave this entry point. No USDZ/GLB/blend export is called.
"""
import importlib.util
import json
import math
import sys
from pathlib import Path

import bpy
from mathutils import Vector

sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Service'))
sys.path.insert(0,str(Path(__file__).resolve().parent))
from contract import canonical, require, sha
from scene_recipe import packet as checked_packet, OBLIQUE_RENDERER_VERSION, compiler_digest,finish_audit,wall_finish_audit
from scene_geometry import build_scene
from source_geometry import floor_y
from photo_surface_geometry import add_scene_surfaces
from scene_material_assets import audit as material_audit


def render(packet, output):
    require(packet==checked_packet(packet['plan'],packet['source']))
    source=packet['source'];plan=packet['plan']
    geometry,records,roots,mats,triangles,structure,wall_cells=build_scene(source,plan,output)
    photo_nodes,photo_audit=add_scene_surfaces(source,plan,geometry,output)
    scene=geometry.scene;out=geometry.OUT
    from scene_look import prepare
    camera_record,cuts,selection,hidden,caps=prepare(source,plan,geometry,records,roots,structure,wall_cells,photo_nodes)
    scene.render.filepath=str(out/'preview.png');bpy.ops.render.render(write_still=True)
    if hidden or caps:
        from preview_presentation import restore
        restore(hidden,caps)
    # Audit bounds are evaluated vertices in world space, not Blender's cached
    # object boxes; this catches lost parent scale/shear and displaced meshes.
    bounds=[]
    for record,root in zip(records,roots):
        points=[o.matrix_world@v.co for o in geometry.furniture if o.parent==root for v in o.data.vertices]
        bounds.append({'roomID':record['roomID'],'sourceID':record['sourceID'],
            'lowZUp':[min(v[i] for v in points) for i in range(3)],'highZUp':[max(v[i] for v in points) for i in range(3)]})
    manifest={'version':1,'artifactKind':'internal-2d-preview','productionThreeD':False,
        'rendererVersion':packet['rendererVersion'],'compilerDigest':compiler_digest(),'inputDigest':source['inputDigest'],'planDigest':sha(canonical(plan)),
        'layoutDigest':sha(canonical(source['layout'])),'imageDigest':sha((out/'preview.png').read_bytes()),
        'rooms':[{'roomID':r['id'],'floorY':floor_y(r),'vertices':r['plan']['vertices'],'openings':r['plan']['openings']} for r in source['layout']['rooms']],
        'objects':records,'actualVertexBounds':bounds,'wallCells':wall_cells,'triangles':triangles,'photoSurfaces':photo_audit,'floorRegions':finish_audit(plan,source),
        'camera':camera_record,'cutawayWalls':cuts,'cameraSelection':selection,
        'photoMaterials':material_audit(source.get('materialAssets',[])),
        'wallFinishes':wall_finish_audit(plan,source),
        'builtInRecesses':getattr(geometry,'builtInRecesses',[]),
        'boundedAppearance':getattr(geometry,'boundedAppearance',None),
        'preparedImageCount':sum(i.type=='IMAGE' and bool(i.packed_file) for i in bpy.data.images),
        'wallColorEvidence':source.get('wallColorEvidence',[]),
        'windowAppearance':getattr(geometry,'windowAppearance',[]),
        'blender':bpy.app.version_string}
    (out/'manifest.json').write_bytes(canonical(manifest))
    # Reject accidental delivery exports if the shared compiler is changed.
    require(not any(p.suffix in ('.usdz','.glb','.blend') for p in out.iterdir()))
    geometry.progress('done',1)


if __name__=='__main__':
    args=sys.argv[sys.argv.index('--')+1:]
    render(json.loads(Path(args[0]).read_bytes()),args[1])
