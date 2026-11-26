"""Build a separate retrieval catalog from the App's schematic furniture recipes."""
import hashlib
import json
import sys
from pathlib import Path

import bpy


def build(source, output):
    recipes = json.loads((source / 'recipes.json').read_bytes())
    output.mkdir(parents=True, exist_ok=False)
    models = output / 'Models'
    models.mkdir()
    catalog = {}
    for recipe in recipes:
        asset_id = recipe['assetID']
        if not asset_id.startswith('standard-') or not all(c.isalnum() or c == '-' for c in asset_id) or asset_id in catalog:
            raise ValueError('Invalid or repeated recipe identifier')
        archive = source / (asset_id + '.usdz')
        bpy.ops.wm.read_factory_settings(use_empty=True)
        bpy.ops.wm.usd_import(filepath=str(archive))
        meshes = [o for o in bpy.context.scene.objects if o.type == 'MESH']
        triangles = 0
        for mesh in meshes:
            mesh.data.calc_loop_triangles()
            triangles += len(mesh.data.loop_triangles)
        if not 0 < triangles <= 50_000:
            raise ValueError(f'{asset_id} outside catalog triangle budget: {triangles}')
        temporary = output / (asset_id + '.glb')
        bpy.ops.export_scene.gltf(filepath=str(temporary), export_format='GLB')
        if temporary.stat().st_size > 2_000_000:
            raise ValueError(f'{asset_id} outside catalog file budget')
        digest = hashlib.sha256(temporary.read_bytes()).hexdigest()
        temporary.rename(models / (digest + '.glb'))
        catalog[asset_id] = {
            'revision': 'recipe-v1-' + digest[:12], 'sha256': digest,
            'categories': [recipe['category']], 'approvalScope': 'general-library',
            'provenance': 'project-authored-schematic-recipe', 'mobileBudgetVerified': False,
            'recipeDigest': hashlib.sha256(archive.read_bytes()).hexdigest(),
            'recipeDimensions': recipe['dimensions'], 'triangleCount': triangles,
            'finishSlots': {}, 'finishBindings': {},
            'fitPolicy': {'scale':'uniform','anchor':'source-floor','bounds':'source-dimensions',
                          'orientation':'source-heading','assetYawRadians':0},
        }
    (output/'bounded-catalog-v1.json').write_text(json.dumps(catalog, indent=2, sort_keys=True)+'\n')


if __name__ == '__main__':
    args = sys.argv[sys.argv.index('--')+1:]
    build(Path(args[0]).resolve(), Path(args[1]).resolve())
