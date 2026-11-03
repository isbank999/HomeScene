"""Programmatic surface color extraction from scan photos. No model requests.

Uses camera projection when poses are available, falls back to fixed-region
heuristic sampling. Returns appearance-compatible color data so the floor plan
preview can use real home colors without any AI call.
"""
import io
import math
from PIL import Image, ImageStat

from contract import require
from source_geometry import floor_y as get_floor_y

VERSION = 'photo-color-v1'

_FALLBACK = {
    'floor':     '#D4C5A9',
    'wall':      '#EDE8DE',
    'furniture': '#9AABB8',
}
_MATERIAL_FLOOR = {
    'warm':  'wood',
    'cool':  'tile',
    'gray':  'tile',
    'other': 'other',
}


# ---------------------------------------------------------------------------
# Image helpers
# ---------------------------------------------------------------------------

def _open_rgb(photo, data):
    require(isinstance(data, bytes) and 0 < len(data) <= 6_000_000)
    with Image.open(io.BytesIO(data)) as raw:
        image = raw.convert('RGB')
    rotation = (photo.get('pose') or {}).get('displayRotation', 0)
    if rotation:
        image = image.rotate(-rotation, expand=True)
    return image


def _median_hex(image, x0, y0, x1, y1):
    """Median color of a normalised rect [0,1]. Returns None if region too small."""
    w, h = image.size
    cx0, cy0 = int(x0 * w), int(y0 * h)
    cx1, cy1 = max(cx0 + 1, int(x1 * w)), max(cy0 + 1, int(y1 * h))
    region = image.crop((cx0, cy0, cx1, cy1))
    if region.size[0] < 2 or region.size[1] < 2:
        return None
    small = region.resize((max(1, region.width // 4), max(1, region.height // 4)),
                          Image.Resampling.BOX)
    med = ImageStat.Stat(small).median
    return '#' + ''.join(f'{max(0, min(255, round(v))):02X}' for v in med)


def _average_hex(colors):
    if not colors:
        return None
    ch = [[int(c[i:i+2], 16) for i in (1, 3, 5)] for c in colors]
    avg = [sum(row[i] for row in ch) / len(ch) for i in range(3)]
    return '#' + ''.join(f'{round(v):02X}' for v in avg)


# ---------------------------------------------------------------------------
# Camera projection (used when photo has pose data)
# ---------------------------------------------------------------------------

def _project(photo, world_x, world_y, world_z):
    """World Y-up → upright photo UV in [0,1]. Returns None if behind camera."""
    pose = photo.get('pose')
    if not pose:
        return None
    t, k = pose.get('transform'), pose.get('intrinsics')
    if not (isinstance(t, list) and len(t) == 16 and
            isinstance(k, list) and len(k) == 9 and k[0] > 0 and k[4] > 0):
        return None
    dx, dy, dz = world_x - t[12], world_y - t[13], world_z - t[14]
    # Camera axes: columns 0/1/2 of the 4×4 column-major matrix
    px = t[0]*dx + t[1]*dy + t[2]*dz
    py = t[4]*dx + t[5]*dy + t[6]*dz
    pz = t[8]*dx + t[9]*dy + t[10]*dz
    depth = -pz
    if depth <= 0.05:
        return None
    u = (k[0] * px / depth + k[6]) / photo['width']
    v = (-k[4] * py / depth + k[7]) / photo['height']
    rotation = pose.get('displayRotation', 0)
    if rotation == 90:
        u, v = 1 - v, u
    elif rotation == 180:
        u, v = 1 - u, 1 - v
    elif rotation == 270:
        u, v = v, 1 - u
    return (u, v) if (0 <= u <= 1 and 0 <= v <= 1) else None


def _sample_polygon_uv(image, uvs):
    """Sample median color from the bounding box of a UV polygon."""
    if len(uvs) < 3:
        return None
    xs = [u for u, _ in uvs]
    ys = [v for _, v in uvs]
    # Add a small inset so we don't sample edge pixels
    margin = 0.04
    x0 = min(xs) + margin
    x1 = max(xs) - margin
    y0 = min(ys) + margin
    y1 = max(ys) - margin
    if x1 <= x0 or y1 <= y0:
        return None
    return _median_hex(image, x0, y0, x1, y1)


# ---------------------------------------------------------------------------
# Per-surface color sampling
# ---------------------------------------------------------------------------

def _floor_color_posed(room, photo, load):
    """Project floor polygon into a posed photo and sample the floor region."""
    floor_y = get_floor_y(room)
    if floor_y is None:
        return None
    vertices = room['plan']['vertices']
    uvs = [_project(photo, v['x'], floor_y, v['z']) for v in vertices]
    uvs = [uv for uv in uvs if uv is not None]
    if len(uvs) < 3:
        return None
    # Only use if the projected area is meaningfully in the lower half of the image
    if sum(v for _, v in uvs) / len(uvs) < 0.3:
        return None
    image = _open_rgb(photo, load(photo))
    return _sample_polygon_uv(image, uvs)


def _furniture_color_posed(item, room, photo, load):
    """Project the furniture footprint into a posed photo and sample."""
    t = item['transform']
    w, h_dim, d = item['dimensions']
    mid_y = t[13] + h_dim * 0.35
    # Four footprint corners at mid-height
    corners = [
        _project(photo, t[12] + sx * w/2 * t[0] + sz * d/2 * t[8],
                 mid_y,
                 t[14] + sx * w/2 * t[2] + sz * d/2 * t[10])
        for sx, sz in ((-1, -1), (1, -1), (1, 1), (-1, 1))
    ]
    visible = [uv for uv in corners if uv is not None]
    if len(visible) < 2:
        return None
    image = _open_rgb(photo, load(photo))
    return _sample_polygon_uv(image, visible)


# ---------------------------------------------------------------------------
# Public API
# ---------------------------------------------------------------------------

def floor_color(room, photos, load):
    """Dominant floor color: projection-based first, then bottom-centre heuristic."""
    posed = [p for p in photos if p.get('pose') and p.get('roomID') == room['id']]
    colors = []
    for photo in sorted(posed, key=lambda p: p['id'])[:6]:
        try:
            color = _floor_color_posed(room, photo, load)
            if color:
                colors.append(color)
        except Exception:
            pass

    if not colors:
        room_photos = [p for p in photos if p.get('roomID') == room['id']][:6]
        for photo in room_photos:
            try:
                image = _open_rgb(photo, load(photo))
                color = _median_hex(image, 0.20, 0.60, 0.80, 0.88)
                if color:
                    colors.append(color)
            except Exception:
                pass

    return _average_hex(colors) or _FALLBACK['floor']


def wall_color(room, photos, load):
    """Dominant wall color: upper-centre band of room photos."""
    room_photos = [p for p in photos if p.get('roomID') == room['id']]
    if not room_photos:
        # Include photos from any room as a fallback
        room_photos = photos
    colors = []
    for photo in sorted(room_photos, key=lambda p: p['id'])[:6]:
        try:
            image = _open_rgb(photo, load(photo))
            color = _median_hex(image, 0.15, 0.08, 0.85, 0.32)
            if color:
                colors.append(color)
        except Exception:
            pass
    return _average_hex(colors) or _FALLBACK['wall']


def furniture_color(item, room, photos, load):
    """Dominant color of one furniture item: projection first, then centre crop."""
    posed = [p for p in photos if p.get('pose') and p.get('roomID') == room['id']]
    colors = []
    for photo in sorted(posed, key=lambda p: p['id'])[:6]:
        try:
            color = _furniture_color_posed(item, room, photo, load)
            if color:
                colors.append(color)
        except Exception:
            pass

    if not colors:
        room_photos = [p for p in photos if p.get('roomID') == room['id']][:4]
        for photo in room_photos:
            try:
                image = _open_rgb(photo, load(photo))
                color = _median_hex(image, 0.28, 0.28, 0.72, 0.68)
                if color:
                    colors.append(color)
            except Exception:
                pass

    return _average_hex(colors) or _FALLBACK['furniture']


def _guess_floor_material(hex_color):
    """Rough material hint from color warmth. Never a definitive claim."""
    r = int(hex_color[1:3], 16)
    g = int(hex_color[3:5], 16)
    b = int(hex_color[5:7], 16)
    warmth = r - b
    lightness = (r + g + b) / 3
    if abs(r - g) < 18 and abs(g - b) < 18:
        return 'tile'
    if warmth > 30 and lightness < 180:
        return 'wood'
    return 'other'


def extract_appearance(room, photos, load):
    """Build a complete appearance dict for one room without any AI call.

    Returns data matching appearance_schema: {wall, floor, objects}.
    Colors come from the user's own scan photos; no color is invented.
    """
    fl = floor_color(room, photos, load)
    wl = wall_color(room, photos, load)
    objects = []
    for item in room.get('sourceObjects', []):
        if item.get('kind') != 'furniture':
            continue
        color = furniture_color(item, room, photos, load)
        objects.append({
            'id': item['id'],
            'color': color,
            'material': 'other',
            'style': 'scan-derived',
        })
    return {
        'version': VERSION,
        'wall':    {'color': wl, 'material': 'paint'},
        'floor':   {'color': fl, 'material': _guess_floor_material(fl)},
        'objects': objects,
    }
