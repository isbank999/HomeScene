import copy,math,unittest
from contract import Failure
from furniture_fit import fit,validate_record,SCAN,PHOTO
from floor_regions import regions,area
from scene_recipe import assemble,validate_scene,finish_audit
from test_scene_recipe import sample
from test_service import uid


class RoomFinishTests(unittest.TestCase):
    def bed(self):
        plan,source,photo,_=sample();room=source['layout']['rooms'][0];item=room['sourceObjects'][0]
        item.update(category='bed',dimensions=[1.8,.6,2.2],transform=[1,0,0,0,0,1,0,0,0,0,1,0,1,.3,1,1])
        return plan,source,photo,room,item
    def test_clipped_bed_headboard_recovers_height_without_moving_footprint_or_bottom(self):
        _,_,_,room,item=self.bed();before=copy.deepcopy(item)
        result=fit(item,room,PHOTO,[1.8,2.2,1.2])
        self.assertEqual(result['localExtentsZUp'],[1.8,2.2,1.2])
        self.assertAlmostEqual(result['localCenterZUp'][2]-result['localExtentsZUp'][2]/2,-.3)
        self.assertEqual(item,before)
    def test_legacy_and_elevated_or_tilted_furniture_keep_original_bounds(self):
        _,_,_,room,item=self.bed()
        self.assertEqual(fit(item,room,SCAN,[1.8,2.2,1.2])['localExtentsZUp'],[1.8,2.2,.6])
        item['transform'][13]=1.2
        self.assertEqual(fit(item,room,PHOTO,[1.8,2.2,1.2])['fitMode'],SCAN)
        item['transform'][13]=.3;item['transform'][5]=.8
        self.assertEqual(fit(item,room,PHOTO,[1.8,2.2,1.2])['fitMode'],SCAN)
    def test_extreme_generated_height_stays_bounded_and_may_not_change_the_support_level(self):
        _,_,_,room,item=self.bed();record=fit(item,room,PHOTO,[1.8,2.2,10])
        self.assertLessEqual(record['localExtentsZUp'][2],1.5)
        definition={'fitMode':PHOTO};validate_record(record,definition,item,room)
        record['localCenterZUp'][2]+=.1
        with self.assertRaises(Failure):validate_record(record,definition,item,room)
        with self.assertRaises(Failure):fit(item,room,PHOTO,[True,2,1])
    def partition(self):
        plan,source,photo,_=sample();room=source['layout']['rooms'][0]
        # Rectangular measured partition; the door gap does not join the finishes.
        room['sourceObjects'].append({'id':uid(),'kind':'wall','category':'wall','dimensions':[3,2.8,0],
            'transform':[0,0,1,0,0,1,0,0,-1,0,0,0,0,1.4,0,1]})
        return plan,source,photo,room
    def test_partition_regions_cover_original_floor_once_without_modifying_source(self):
        _,source,_,room=self.partition();before=copy.deepcopy(source);zones=regions(room)
        self.assertEqual(len(zones),2)
        expected=abs(area([[v['x'],v['z']] for v in room['plan']['vertices']]))
        self.assertAlmostEqual(sum(abs(area(p)) for z in zones for p in z['polygons']),expected)
        self.assertEqual(source,before);self.assertEqual(zones,regions(room))
        room=copy.deepcopy(room);room['id']=uid();self.assertNotEqual(zones[0]['zoneID'],regions(room)[0]['zoneID'])
    def test_concave_and_collinear_outline_stays_covered_without_fake_walls(self):
        _,_,_,room=self.partition();room['plan']['vertices']=[{'id':uid(),'x':x,'z':z} for x,z in ((0,0),(1,0),(2,0),(2,1),(1,1),(1,2),(0,2))]
        original_walls=copy.deepcopy(room['sourceObjects'])
        self.assertAlmostEqual(sum(abs(area(p)) for z in regions(room) for p in z['polygons']),3)
        self.assertEqual(room['sourceObjects'],original_walls)
    def test_floor_override_is_source_bound_and_shared_by_preview_and_export_recipe(self):
        plan,source,photo,room=self.partition();z=regions(room)[0]
        plan['rooms'][0]['floorFinishes']=[{'zoneID':z['zoneID'],'material':'leather','referencePhotoIDs':[photo['id']]}]
        validate_scene(plan,source);recipe,finishes=assemble(plan,source)
        self.assertEqual(len(finish_audit(plan,source)),2)
        self.assertIn(z['zoneID'],finishes[room['id']]['floorFinishes'])
        for key,value in [('zoneID','foreign'),('referencePhotoIDs',[uid()]),('position',[0,0,0])]:
            changed=copy.deepcopy(plan);changed['rooms'][0]['floorFinishes'][0][key]=value
            with self.assertRaises(Failure):validate_scene(changed,source)
        changed=copy.deepcopy(plan);changed['rooms'][0]['floorFinishes']*=2
        with self.assertRaises(Failure):validate_scene(changed,source)


if __name__=='__main__':unittest.main()
