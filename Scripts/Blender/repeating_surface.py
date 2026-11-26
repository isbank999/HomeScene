"""Portable reflected repeat for cropped photographs with unequal edges.

Keep every source pixel and its colour. A 2x2 reflected tile meets exactly at
all edges; halved UVs preserve the original physical grain scale. Apply only
to floor slots, never mutate a shared furniture material or the source image.
"""
import bpy
import numpy as np


def floor_repeat(material, image, meshes):
    floors = [o for o in meshes if o.get('structureRole') == 'floor'
              and any(m == material for m in o.data.materials)]
    if not floors:
        return
    width, height = image.size
    if not (0 < width <= 1024 and 0 < height <= 1024):
        raise ValueError('Floor source texture exceeds repeat budget')
    pixels = np.empty(width * height * 4, dtype=np.float32)
    image.pixels.foreach_get(pixels)
    pixels = pixels.reshape(height, width, 4)
    row = np.concatenate((pixels, pixels[:, ::-1]), axis=1)
    tile = np.concatenate((row, row[::-1]), axis=0)
    repeated = bpy.data.images.new(image.name + '_floor_repeat', width=width * 2,
                                   height=height * 2, alpha=True)
    repeated.colorspace_settings.name = image.colorspace_settings.name
    repeated.pixels.foreach_set(tile.ravel())
    repeated.pack()
    finish = material.copy()
    finish.name = material.name + '_floor_repeat'
    for node in finish.node_tree.nodes:
        if node.type == 'TEX_IMAGE' and node.image == image:
            node.image = repeated
    for obj in floors:
        slots = {i for i, m in enumerate(obj.data.materials) if m == material}
        for index in slots:
            obj.data.materials[index] = finish
        uv = obj.data.uv_layers.active
        for face in obj.data.polygons:
            if face.material_index in slots:
                for index in face.loop_indices:
                    uv.data[index].uv *= .5
    return repeated
