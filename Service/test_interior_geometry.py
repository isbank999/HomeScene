"""Interior partitions/parent doors survive native conversion and rendering."""
import copy,json,math,unittest
from pathlib import Path
from contract import Failure,validate_layout
from source_geometry import floor_y,interior_walls,vertical_extent,wall_cells
from miniature_orientation import room_anchors
from test_scene_recipe import sample


class InteriorGeometryTests(unittest.TestCase):
    def test_overestimated_partition_is_capped_at_confirmed_ceiling_without_changing_door_or_source(self):
        _,source,_,_=sample();r=source['layout']['rooms'][0]
        from test_service import uid
        wall={'id':uid(),'kind':'wall','category':'wall','dimensions':[2,3.5,.1],'transform':[1,0,0,0,0,1,0,0,0,0,1,0,0,1.75,0,1]}
        r['sourceObjects'].append(wall);r['height']=2.8;before=copy.deepcopy(r)
        cells=[c for c in wall_cells(r) if c.get('interior')]
        self.assertTrue(cells);self.assertAlmostEqual(max(c['floorOffset']+c['height'][1] for c in cells),2.8)
        self.assertEqual(r,before)
    def room(self):
        _,source,_,_=sample();r=source['layout']['rooms'][0]
        # Interior wall at X=0, along Z. Door occupies its middle.
        from test_service import uid
        wall={'id':uid(),'kind':'wall','category':'wall','dimensions':[2,2.8,0],
              'transform':[0,0,1,0,0,1,0,0,-1,0,0,0,0,1.4,0,1]}
        door={'id':uid(),'kind':'door','category':'door','dimensions':[.8,2.1,0],
              'transform':[0,0,1,0,0,1,0,0,-1,0,0,0,0,1.05,0,1]}
        r['sourceObjects'] += [wall,door];r['internalPassages']=[door];r['internalOpeningWalls']=[{'openingID':door['id'],'wallID':wall['id']}]
        return r,wall,door,source

    def test_interior_parent_door_is_a_real_hole_and_orientation_anchor(self):
        r,wall,door,source=self.room();before=copy.deepcopy(r)
        validate_layout(source['layout']);walls=interior_walls(r);self.assertEqual([w['id'] for w in walls],[wall['id']])
        cells=[c for c in wall_cells(r) if c.get('interior')];self.assertTrue(cells)
        area=sum((c['along'][1]-c['along'][0])*(c['height'][1]-c['height'][0]) for c in cells)
        self.assertAlmostEqual(area,2*2.8-.8*2.1)
        self.assertFalse(any(c['along'][0]<1<c['along'][1] and c['height'][0]<1<c['height'][1] for c in cells))
        anchors=room_anchors(r);opening=next(o for o in anchors['openings'] if o['sourceID']==door['id'])
        self.assertTrue(opening['interior']);self.assertEqual(opening['wall'],'I1');self.assertEqual(r,before)

    def test_exterior_wall_spanning_adjacent_outlines_is_not_an_interior_wall(self):
        r,wall,door,_=self.room();r['sourceObjects']=[{**wall,'dimensions':[20,2.8,0],
            'transform':[1,0,0,0,0,1,0,0,0,0,1,0,0,1.4,r['plan']['vertices'][0]['z'],1]}]
        r['internalPassages']=[];r['internalOpeningWalls']=None
        self.assertFalse(interior_walls(r));self.assertFalse(any(c.get('interior') for c in wall_cells(r)))

    def test_parent_relationship_must_reference_a_retained_opening_and_wall(self):
        r,wall,door,source=self.room()
        r['internalOpeningWalls'][0]['wallID']=door['id']
        with self.assertRaises(Failure):validate_layout(source['layout'])
        r['internalOpeningWalls']=[7]
        with self.assertRaises(Failure):validate_layout(source['layout'])

    def test_fresh_retained_phone_scan_contains_all_three_partitions_and_ensuite_door(self):
        file=Path(__file__).resolve().parents[3]/'work/interior-structure-20261029/proposed-layout.json'
        if not file.exists():self.skipTest('Local proposed phone-layout fixture unavailable')
        layout=json.loads(file.read_bytes());room=layout['rooms'][0];before=copy.deepcopy(layout)
        # Confirmation is simulated only in this isolated protocol test.
        test=copy.deepcopy(layout);test['acceptedAt']=0;validate_layout(test)
        walls=interior_walls(room);self.assertEqual(len(walls),3)
        door=next(o for o in room['internalPassages'] if o['kind']=='door')
        parent=next(x['wallID'] for x in room['internalOpeningWalls'] if x['openingID']==door['id'])
        cells=[c for c in wall_cells(room) if c.get('interior')]
        self.assertEqual({c['wallID'] for c in cells},{w['id'] for w in walls})
        door_wall=next(w for w in walls if w['id']==parent);length=math.dist(door_wall['startXZ'],door_wall['endXZ'])
        bottom,top=vertical_extent(door_wall['source']);door_bottom,door_top=vertical_extent(door)
        area=sum((c['along'][1]-c['along'][0])*(c['height'][1]-c['height'][0]) for c in cells if c['wallID']==parent)
        top=min(top,floor_y(room)+room['height'])
        self.assertAlmostEqual(area,length*(top-bottom)-door['dimensions'][0]*max(0,min(top,door_top)-max(bottom,door_bottom)),places=5)
        self.assertTrue(any(o.get('interior') and o['sourceID']==door['id'] for o in room_anchors(room)['openings']))
        self.assertEqual(layout,before)


if __name__=='__main__':unittest.main()
