"""Unit tests for photo_color_sampler; no AI calls, no external fixtures."""
import io
import re
import unittest
import uuid

from PIL import Image

from contract import sha
from photo_color_sampler import (
    _guess_floor_material,
    extract_appearance,
    floor_color,
    furniture_color,
    wall_color,
)


def uid():
    return str(uuid.uuid4()).upper()


def jpeg(image):
    buf = io.BytesIO()
    image.save(buf, format='JPEG', quality=95)
    return buf.getvalue()


def photo(room_id, img, pose=None):
    data = jpeg(img)
    p = {'id': uid(), 'roomID': room_id, 'width': img.width, 'height': img.height,
         'digest': sha(data)}
    if pose:
        p['pose'] = pose
    return p, data


def room(room_id=None, furniture_ids=None):
    rid = room_id or uid()
    items = [{'id': fid, 'kind': 'furniture', 'category': 'chair',
               'dimensions': [.7, .9, .6],
               'transform': [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, .5, .45, 0, 1]}
              for fid in (furniture_ids or [])]
    vertices = [{'id': uid(), 'x': x, 'z': z}
                for x, z in [(-2, -1.5), (2, -1.5), (2, 1.5), (-2, 1.5)]]
    return {
        'id': rid,
        'plan': {'vertices': vertices, 'openings': [], 'floorID': uid(), 'thickness': .1},
        'sourceObjects': items,
        'internalWalls': [],
        'unplacedOpenings': [],
        'internalPassages': [],
        'height': 2.8,
    }


def bicolor(w, h, top_color, bottom_color, split=0.5):
    """Image with top_color in the upper fraction and bottom_color in the lower."""
    img = Image.new('RGB', (w, h), top_color)
    split_y = int(h * split)
    for y in range(split_y, h):
        for x in range(w):
            img.putpixel((x, y), bottom_color)
    return img


def _hex_channels(hex_color):
    """Return (R, G, B) from a '#RRGGBB' string."""
    hex_color = hex_color.lstrip('#')
    return tuple(int(hex_color[i:i+2], 16) for i in (0, 2, 4))


class PhotoColorSamplerTests(unittest.TestCase):

    # ------------------------------------------------------------------ wall

    def test_wall_color_uses_upper_band_of_photo(self):
        """Wall region is the upper part of the image (y 8-32%)."""
        rid = uid()
        # top 40% bright red, bottom 60% bright blue
        img = bicolor(120, 90, (220, 30, 30), (30, 30, 220), split=0.4)
        p, data = photo(rid, img)
        color = wall_color({'id': rid}, [p], lambda _: data)
        r, g, b = _hex_channels(color)
        self.assertGreater(r, b, f'Expected red-dominant wall color, got {color}')

    # ------------------------------------------------------------------ floor

    def test_floor_color_uses_lower_band_of_photo(self):
        """Floor heuristic region is the lower portion of the image (y 60-88%)."""
        rid = uid()
        # top 50% bright red, bottom 50% bright blue
        img = bicolor(120, 100, (220, 30, 30), (30, 30, 220), split=0.5)
        p, data = photo(rid, img)
        color = floor_color({'id': rid, 'plan': {'vertices': []}}, [p], lambda _: data)
        r, g, b = _hex_channels(color)
        self.assertGreater(b, r, f'Expected blue-dominant floor color, got {color}')

    # -------------------------------------------------------------- furniture

    def test_furniture_color_uses_centre_of_photo(self):
        """Furniture centre crop covers x 28-72%, y 28-68% of the image."""
        rid = uid()
        fid = uid()
        # All red background, centre region filled green
        img = Image.new('RGB', (100, 100), (220, 30, 30))
        # fill the 28-72% x 28-68% centre with green
        for y in range(28, 68):
            for x in range(28, 72):
                img.putpixel((x, y), (30, 220, 30))
        p, data = photo(rid, img)
        r_obj = room(rid, [fid])
        item = r_obj['sourceObjects'][0]
        color = furniture_color(item, r_obj, [p], lambda _: data)
        r, g, b = _hex_channels(color)
        self.assertGreater(g, r, f'Expected green-dominant furniture color, got {color}')

    # ------------------------------------------------------------- fallbacks

    def test_fallback_returned_when_no_photos_for_room(self):
        rid = uid()
        r = {'id': rid, 'plan': {'vertices': []}}
        self.assertEqual(floor_color(r, [], lambda _: b''), '#D4C5A9')
        self.assertEqual(wall_color(r, [], lambda _: b''), '#EDE8DE')

    def test_wall_falls_back_to_any_photo_when_no_room_match(self):
        """Wall color uses any photo if no room-specific photo exists."""
        rid = uid()
        other_rid = uid()
        img = Image.new('RGB', (120, 90), (200, 50, 50))
        p, data = photo(other_rid, img)  # different room
        color = wall_color({'id': rid}, [p], lambda _: data)
        self.assertRegex(color, r'^#[0-9A-F]{6}$')
        r, g, b = _hex_channels(color)
        self.assertGreater(r, 100)

    # -------------------------------------------------------- floor material

    def test_guess_floor_material_warm_dark_is_wood(self):
        self.assertEqual(_guess_floor_material('#8B5E3C'), 'wood')

    def test_guess_floor_material_neutral_grey_is_tile(self):
        self.assertEqual(_guess_floor_material('#AAAAAA'), 'tile')

    def test_guess_floor_material_near_neutral_is_tile(self):
        # near-neutral: r-b < 30 or near-equal channels
        self.assertEqual(_guess_floor_material('#C8C0B8'), 'tile')

    # --------------------------------------------------- display rotation

    def test_display_rotation_changes_sampled_color(self):
        """Rotation=180 flips the image; wall sampling should see different pixels."""
        rid = uid()
        img = bicolor(100, 100, (220, 30, 30), (30, 30, 220), split=0.5)
        p_no_rot, data = photo(rid, img)
        p_rot, _ = photo(rid, img)
        p_rot['pose'] = {'displayRotation': 180}
        color_normal = wall_color({'id': rid}, [p_no_rot], lambda _: data)
        color_flipped = wall_color({'id': rid}, [p_rot], lambda _: data)
        self.assertNotEqual(color_normal, color_flipped,
                            'Rotation should change what pixels are sampled')

    # --------------------------------------------------- extract_appearance

    def test_extract_appearance_returns_complete_schema(self):
        rid = uid()
        fid = uid()
        img = Image.new('RGB', (120, 90), '#C8A87A')
        p, data = photo(rid, img)
        r = room(rid, [fid])
        result = extract_appearance(r, [p], lambda _: data)
        self.assertIn('version', result)
        self.assertIn('wall', result)
        self.assertIn('floor', result)
        self.assertIn('objects', result)
        # wall
        self.assertRegex(result['wall']['color'], r'^#[0-9A-Fa-f]{6}$')
        self.assertEqual(result['wall']['material'], 'paint')
        # floor
        self.assertRegex(result['floor']['color'], r'^#[0-9A-Fa-f]{6}$')
        self.assertIn(result['floor']['material'], ('wood', 'tile', 'other'))
        # objects
        self.assertEqual(len(result['objects']), 1)
        obj = result['objects'][0]
        self.assertEqual(obj['id'], fid)
        self.assertRegex(obj['color'], r'^#[0-9A-Fa-f]{6}$')
        self.assertEqual(obj['style'], 'scan-derived')

    def test_extract_appearance_skips_non_furniture_source_objects(self):
        """Only kind='furniture' items appear in objects list."""
        rid = uid()
        fid = uid()
        img = Image.new('RGB', (80, 60), '#D4C5A9')
        p, data = photo(rid, img)
        r = room(rid, [fid])
        # add a floor source object (should be ignored)
        r['sourceObjects'].append({'id': uid(), 'kind': 'floor',
                                   'dimensions': [4, .05, 3],
                                   'transform': [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]})
        result = extract_appearance(r, [p], lambda _: data)
        self.assertEqual(len(result['objects']), 1)
        self.assertEqual(result['objects'][0]['id'], fid)


if __name__ == '__main__':
    unittest.main()
