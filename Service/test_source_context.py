import base64
import copy
import io
import json
import sqlite3
import unittest
from pathlib import Path

from PIL import Image
import source_context as context
import appearance_atlas as atlas
from contract import canonical,validate_submission
from provider import render
from room_preview import png
from test_service import fixture,uid


class SourceContextTests(unittest.TestCase):
    def room(self):
        room=validate_submission(fixture()[0])[0]['rooms'][0]
        floor={'id':uid(),'kind':'floor','category':'floor','dimensions':[4,0,3],
               'transform':[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]}
        desk=room['sourceObjects'][0];desk['category']='table';desk['dimensions']=[1,.8,.7];desk['transform'][12:15]=[0,.4,0]
        upper=copy.deepcopy(desk);upper.update(id=uid(),category='storage',dimensions=[.8,.8,.3]);upper['transform'][13]=1.8
        room['sourceObjects']=[floor,desk,upper];return room,desk,upper

    def test_upper_cabinet_height_and_overlap_disambiguate_it_from_a_floor_cabinet(self):
        room,desk,upper=self.room();original=canonical(room);value=context.context(room)
        actual=next(p for p in value['objects'] if p['id']==upper['id'])
        self.assertAlmostEqual(actual['baseAboveFloor'],1.4);self.assertEqual(actual['aboveObjectIDs'],[desk['id']])
        self.assertEqual(actual['placementClass'],'elevated');self.assertEqual(atlas.expected_representation(room,upper),'elevated_furniture')
        self.assertEqual(atlas.expected_representation(room,desk),'floor_furniture')
        with Image.open(io.BytesIO(context.diagram(room,value))) as image:self.assertEqual(image.size,(2048,1120))
        self.assertEqual(canonical(room),original);self.assertFalse(value['photoPosesInferred'])

    def test_floor_surface_axes_are_interpreted_without_assuming_zero_world_height(self):
        room,desk,upper=self.room();floor=room['sourceObjects'][0]
        for item in room['sourceObjects']:item['transform'][13]-=1.45
        floor['dimensions']=[4,3,0];floor['transform']=[1,0,0,0,0,0,-1,0,0,1,0,0,0,-1.45,0,1]
        self.assertAlmostEqual(context.floor_y(room),-1.45)
        self.assertAlmostEqual(next(x for x in context.context(room)['objects'] if x['id']==upper['id'])['baseAboveFloor'],1.4)

    def test_missing_or_disagreeing_floors_do_not_get_an_invented_reference_level(self):
        room,desk,upper=self.room();other=copy.deepcopy(room['sourceObjects'][0]);other['transform'][13]=.3;room['sourceObjects'].append(other)
        self.assertIsNone(context.floor_y(room));self.assertFalse(context.elevated(upper,room))
        self.assertTrue(all(p['baseAboveFloor'] is None for p in context.context(room)['objects']))
        room['sourceObjects']=[desk,upper];self.assertIsNone(context.floor_y(room))

    def test_rotated_or_reflected_intersections_use_actual_polygons(self):
        a=[(-1,-1),(1,-1),(1,1),(-1,1)];b=[(0,0),(2,0),(2,2),(0,2)]
        self.assertAlmostEqual(context.intersection_area(a,b),1)
        self.assertAlmostEqual(context.intersection_area(a,list(reversed(b))),1)
        self.assertEqual(context.intersection_area(a,[(3,3),(4,3),(4,4),(3,4)]),0)

    def test_overhead_composition_layers_elevated_objects_above_ground_objects(self):
        value=fixture()[0];layout=validate_submission(value)[0];room,desk,upper=self.room();layout['rooms']=[room]
        appearance={'floor':{'color':'#aaaaaa','material':'other'},'wall':{'color':'#eeeeee','material':'paint'},'objects':[
            {'id':desk['id'],'color':'#0000ff','representation':{'kind':'floor_furniture'}},
            {'id':upper['id'],'color':'#ff0000','representation':{'kind':'elevated_furniture'}}]}
        sprites={(room['id'],p['id']):png(Image.new('RGBA',(120,120),color)) for p,color in ((desk,'blue'),(upper,'red'))}
        first=render(layout,{room['id']:appearance},sprites,refined=True);mapping=atlas.composition(layout)['frame']
        with Image.open(io.BytesIO(first)) as image:
            def pixel(x,z):return image.getpixel((round((x-mapping['originX'])*mapping['scale']),round((z-mapping['originZ'])*mapping['scale'])))
            self.assertEqual(pixel(0,0),(255,0,0));self.assertEqual(pixel(0,.3),(0,0,255))
        room['sourceObjects'].reverse()
        self.assertEqual(render(layout,{room['id']:appearance},sprites,refined=True),first)

    def test_retained_real_room_has_an_upper_cabinet_above_the_desk(self):
        source=Path(__file__).resolve().parents[3]/'work/home-generator-lan/state/tasks.sqlite3'
        if not source.is_file():self.skipTest('Local real-room fixture is absent')
        with sqlite3.connect('file:'+str(source)+'?mode=ro',uri=True) as db:
            row=db.execute("select submission from jobs where id='D90E122C-CA11-4838-BD3E-E396167B55F8'").fetchone()
        if row is None:self.skipTest('Local room fixture is absent')
        layout=json.loads(base64.b64decode(json.loads(row[0])['layoutData']));room=layout['rooms'][0];value=context.context(room)
        upper=next(p for p in value['objects'] if p['id']=='ED28E74B-3D76-4769-B212-FABCD649E86E')
        self.assertAlmostEqual(upper['baseAboveFloor'],1.37637875,places=6)
        self.assertIn('E9AEA135-7B12-40CE-96E6-5CE8078E8BD8',upper['aboveObjectIDs'])
        bedside=next(p for p in value['objects'] if p['id']=='8F2FF3FD-7EE4-43F1-8FF4-6837DC3713AF')
        self.assertLess(abs(bedside['baseAboveFloor']),.01);self.assertEqual(bedside['placementClass'],'ground_level')
