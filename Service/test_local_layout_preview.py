"""Actual layout pixels retain internal structure; no provider is involved."""
import copy
import io
import json
import unittest
from pathlib import Path
from PIL import Image
from room_preview import guide, compose, pixel
from miniature_orientation import room_anchors


class LocalLayoutPreviewTests(unittest.TestCase):
    def fixture(self):
        from test_interior_geometry import InteriorGeometryTests
        return InteriorGeometryTests().room()

    def test_partition_and_door_pixels_survive_guide(self):
        room, wall, door, _ = self.fixture()
        original = copy.deepcopy(room)
        data, mapping, _ = guide(room)
        image = Image.open(io.BytesIO(data))
        def color(x,z):
            u,v = pixel(mapping,x,z)
            return image.getpixel((round(u),round(v)))
        self.assertEqual(color(0,.8),(89,86,83))
        self.assertEqual(color(0,0),(196,149,88))
        self.assertEqual(room,original)

    def test_composition_keeps_partition_and_door(self):
        room, _, _, source = self.fixture()
        data,mapping,_ = guide(room)
        appearance = {room['id']:{'wall':{'color':'#FFFFFF'},'floor':{'color':'#EDE5D4'}}}
        image = Image.open(io.BytesIO(compose(source['layout'],appearance,{room['id']:(data,mapping)})))
        vs = room['plan']['vertices']
        lx,hx = min(v['x'] for v in vs),max(v['x'] for v in vs)
        lz,hz = min(v['z'] for v in vs),max(v['z'] for v in vs)
        scale = min(3800/max(1,hx-lx),3800/max(1,hz-lz))
        self.assertEqual(image.getpixel((round((0-lx)*scale+70),round((.8-lz)*scale+70))),(89,86,83))
        self.assertEqual(image.getpixel((round((0-lx)*scale+70),round((0-lz)*scale+70))),(196,149,88))

    def test_retained_bedroom_ensuite_all_structure_is_rendered(self):
        file=Path(__file__).resolve().parents[3]/'work/room-appearance-20261029/source.json'
        if not file.exists():self.skipTest('Retained scan not available')
        source=json.loads(file.read_text());room=source['layout']['rooms'][0]
        anchors=room_anchors(room)
        self.assertEqual(len(anchors['walls']),11)
        self.assertEqual(sum(w.get('interior',False) for w in anchors['walls']),3)
        image,mapping,_=guide(room)
        self.assertTrue(image.startswith(b'\x89PNG'))
        removed=copy.deepcopy(room)
        ids={w['sourceWallID'] for w in anchors['walls'] if w.get('interior')}
        removed['sourceObjects']=[o for o in removed['sourceObjects'] if o['id'] not in ids]
        removed['internalPassages']=[];removed['internalOpeningWalls']=[]
        self.assertNotEqual(image,guide(removed)[0])
