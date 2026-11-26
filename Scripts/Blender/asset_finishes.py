"""Apply declared asset finish slots before committing a furniture replacement."""
import re
import bpy
import numpy as np


def linear_color(hex_color):
    if not isinstance(hex_color, str) or not re.fullmatch(r'#[0-9a-fA-F]{6}', hex_color):
        raise ValueError('Invalid finish color')
    rgb = [int(hex_color[i:i+2], 16) / 255 for i in (1, 3, 5)]
    return np.array([x / 12.92 if x <= .04045 else ((x + .055) / 1.055) ** 2.4 for x in rgb])


def recolor(material, color, name):
    """Retain texture luminance variation, normal and roughness maps.

    Requested color is an approximate average albedo, not rendered pixel color.
    Direct-image and constant base colors only; unknown shader graphs fail.
    """
    target = linear_color(color)
    if not material.use_nodes:
        raise ValueError('Asset material is not a PBR node material')
    shader = material.node_tree.nodes.get('Principled BSDF')
    if shader is None:
        raise ValueError('Missing Principled shader')
    source = shader.inputs['Base Color']
    if source.is_linked:
        node = source.links[0].from_node
        if node.type != 'TEX_IMAGE' or node.image is None:
            raise ValueError('Asset color graph must be baked before recoloring')
    result = material.copy(); result.name = name
    socket = result.node_tree.nodes['Principled BSDF'].inputs['Base Color']
    if not socket.is_linked:
        socket.default_value = (*target, source.default_value[3])
        return result
    node = socket.links[0].from_node; original = node.image
    data = np.empty(len(original.pixels), dtype=np.float32)
    original.pixels.foreach_get(data); data = data.reshape((-1, 4))
    luminance = data[:, :3] @ np.array([.2126, .7152, .0722])
    visible = data[:, 3] > .01
    if not visible.any():
        raise ValueError('Asset texture is fully transparent')
    mean = float(luminance[visible].mean())
    if mean <= 1e-6:
        raise ValueError('Asset texture has no usable color variation')
    detail = np.clip(luminance / mean, .25, 2.0)
    data[:, :3] = np.clip(detail[:, None] * target, 0, 1)
    image = bpy.data.images.new(name + '_albedo', width=original.size[0], height=original.size[1], alpha=True)
    image.colorspace_settings.name = original.colorspace_settings.name
    image.pixels.foreach_set(data.ravel()); image.update(); image.pack(); node.image = image
    return result


def apply_finishes(objects, finishes, bindings, source_id):
    if not finishes:
        return []
    materials = {slot.material for obj in objects for slot in obj.material_slots if slot.material}
    changes = []; replacements = {}
    for key, finish in finishes.items():
        expected = bindings.get(key)
        if not expected:
            raise ValueError('Missing registered finish slot mapping: ' + key)
        found = {m for m in materials if re.sub(r'\.\d{3,}$', '', m.name) in expected}
        if {re.sub(r'\.\d{3,}$', '', m.name) for m in found} != set(expected):
            raise ValueError('Asset material names do not match registered slot: ' + key)
        for material in found:
            if material in replacements:
                raise ValueError('Material assigned to multiple finish slots')
            replacements[material] = recolor(material, finish['color'], 'HSFinish_' + source_id[:8] + '_' + key + '_' + material.name)
        changes.append({'slot': key, 'color': finish['color'].upper(), 'material': finish['material'],
                        'materialCount': len(found), 'method': 'portable-albedo-with-luminance-detail'})
    for obj in objects:
        for slot in obj.material_slots:
            if slot.material in replacements:
                slot.material = replacements[slot.material]
    return changes
