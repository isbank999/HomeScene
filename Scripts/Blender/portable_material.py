"""Conservative color correction that survives GLB/USDZ material export.

No unexportable color-mixing shader nodes: tint is baked into a new packed
image. Originals remain unchanged. This is a manually chosen correction, not
illumination-calibrated photo albedo estimation.
"""
import math
import bpy
import numpy as np


def tinted_copy(material, multiplier, name):
    if len(multiplier) != 3 or not all(math.isfinite(x) and 0 <= x <= 1 for x in multiplier):
        raise ValueError('Tint must contain three finite factors in [0, 1]')
    if not material.use_nodes:
        raise ValueError('Expected node material')
    shader = material.node_tree.nodes.get('Principled BSDF')
    if shader is None:
        raise ValueError('Expected Principled material')
    source = shader.inputs['Base Color']
    multiply, add = np.ones(3), np.zeros(3)
    image_node_name = None
    if source.is_linked:
        node = source.links[0].from_node
        if node.type == 'VECT_MATH' and node.operation == 'MULTIPLY_ADD':
            if not node.inputs[0].is_linked or node.inputs[1].is_linked or node.inputs[2].is_linked:
                raise ValueError('Only a texture with constant multiply/add is supported')
            multiply = np.asarray(node.inputs[1].default_value)
            add = np.asarray(node.inputs[2].default_value)
            node = node.inputs[0].links[0].from_node
        if node.type != 'TEX_IMAGE' or node.image is None:
            raise ValueError('Unsupported color graph; bake explicitly before export')
        image_node_name = node.name
    result = material.copy()
    result.name = name
    color = result.node_tree.nodes.get('Principled BSDF').inputs['Base Color']
    if color.is_linked:
        node = result.node_tree.nodes[image_node_name]
        original = node.image
        pixels = np.empty(len(original.pixels), dtype=np.float32)
        original.pixels.foreach_get(pixels)
        pixels = pixels.reshape((-1, 4))
        pixels[:, :3] = np.clip((pixels[:, :3] * multiply + add) * np.asarray(multiplier), 0, 1)
        image = bpy.data.images.new(name + '_albedo', width=original.size[0], height=original.size[1], alpha=True)
        image.colorspace_settings.name = original.colorspace_settings.name
        image.pixels.foreach_set(pixels.ravel())
        image.update()
        image.pack()
        node.image = image
        result.node_tree.links.new(node.outputs['Color'], color)
    else:
        color.default_value = tuple(color.default_value[i] * multiplier[i] for i in range(3)) + (color.default_value[3],)
    return result
