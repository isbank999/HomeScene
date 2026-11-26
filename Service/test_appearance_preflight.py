"""Evidence granularity: renderer cells and minor side pieces cannot block a home."""
import copy,unittest
from contract import Failure
from scene_recipe import validate_scene
from test_scene_recipe import sample
from test_service import uid
from appearance_preflight import room_checklist,accept,optional_furniture


class AppearancePreflightTests(unittest.TestCase):
    def test_duplicate_optional_check_is_reconciled_only_by_unique_exact_existing_citations(self):
        plan,source,checklist,response,item=self.fixture();photo=source['photos'][0]
        # Add a distinct same-room photo so only the missing side-piece record
        # shares its citation with the duplicate; never infer by category alone.
        other={**photo,'id':uid()};source['photos'].append(other)
        response['plan']['objects'][0]['referencePhotoIDs']=[other['id']]
        response['checks']=[{'target':'wall','status':'supported','photoIDs':[photo['id']]},
            {'target':'floor','status':'supported','photoIDs':[photo['id']]},
            {'target':'wall','status':'supported','photoIDs':[other['id']]}]
        checklist=room_checklist(source['layout']['rooms'][0],source['photos']);audit={}
        result=accept(response,checklist,'测试房间',record_audit=audit.update)
        self.assertNotIn('simplifiedObjects',result);self.assertEqual(audit['checks'][-1]['target'],item['id'])
        self.assertEqual(response['checks'][-1]['target'],'wall','Raw paid result must stay intact')
        response['checks'][-1]['photoIDs']=[photo['id']]
        with self.assertRaises(Failure):accept(response,checklist,'测试房间')
    def test_unseen_scan_classified_toilet_uses_declared_standard_ceramic_in_same_frame(self):
        plan,source,_,_,item=self.fixture(False);item['category']='toilet';room=source['layout']['rooms'][0]
        checklist=room_checklist(room,source['photos']);photo=source['photos'][0]
        response={'checks':[{'target':t,'status':'missing' if t==item['id'] else 'supported','photoIDs':[] if t==item['id'] else [photo['id']]} for t in checklist['targets']], 'plan':copy.deepcopy(plan['rooms'][0])}
        result=accept(response,checklist,'测试房间');plan['rooms'][0]=result
        self.assertEqual(validate_scene(plan,source)['objects'],1)
        self.assertEqual(result['simplifiedObjects'],[item['id']]);self.assertEqual(result['objects'][0]['sourceID'],item['id'])
        self.assertEqual(len(result['objects'][0]['parts']),4);self.assertEqual(result['materials'][-1]['color'],'#F0F0EC')
        self.assertEqual(result['objects'][0]['fitMode'],'scan-bounds')
        from appearance_preflight import schema
        self.assertEqual(schema({'type':'object'},checklist)['properties']['plan'],{'type':'object'})
    def fixture(self,small=True):
        plan,source,photo,_=sample();room=source['layout']['rooms'][0]
        if small:room['sourceObjects'][0].update(category='table',dimensions=[.5,.7,.5])
        checklist=room_checklist(room,[photo]);item=room['sourceObjects'][0]
        checks=[{'target':target,'status':'missing' if target==item['id'] else 'supported',
            'photoIDs':[] if target==item['id'] else [photo['id']]} for target in checklist['targets']]
        return plan,source,checklist,{'checks':checks,'plan':copy.deepcopy(plan['rooms'][0])},item

    def test_optional_small_piece_can_be_explicitly_simplified_without_new_photos(self):
        plan,source,checklist,response,item=self.fixture()
        result=accept(response,checklist,'测试房间');self.assertEqual(result['simplifiedObjects'],[item['id']])
        plan['rooms'][0]=result;self.assertEqual(validate_scene(plan,source)['objects'],1)
        self.assertEqual(result['objects'][0]['sourceID'],item['id'])

    def test_missing_main_finish_or_seating_is_still_a_required_failure(self):
        _,_,checklist,response,_=self.fixture(False);response['plan']=None
        with self.assertRaises(Failure):accept(response,checklist,'测试房间')
        _,_,checklist,response,_=self.fixture()
        for check in response['checks']:
            if check['target']=='floor':check.update(status='missing',photoIDs=[])
        response['plan']=None
        with self.assertRaises(Failure):accept(response,checklist,'测试房间')

    def test_unsupported_small_piece_cannot_invent_a_detailed_material(self):
        _,_,checklist,response,_=self.fixture();response['plan']['objects'][0]['parts'][0]['material']='invented-silk'
        with self.assertRaises(Failure):accept(response,checklist,'测试房间')

    def test_renderer_floor_subdivisions_do_not_become_mandatory_photo_targets(self):
        _,source,_,_,_=self.fixture();room=source['layout']['rooms'][0]
        room['sourceObjects'].append({'id':uid(),'kind':'wall','category':'wall','dimensions':[2.4,2.8,.1],
            'transform':[1,0,0,0,0,1,0,0,0,0,1,0,0,1.4,0,1]})
        from floor_regions import regions
        self.assertGreater(len(regions(room)),1)
        self.assertFalse(any(k.startswith('zone_') for k in room_checklist(room,source['photos'])['targets']))

    def test_major_or_foreign_object_cannot_be_marked_simplified(self):
        plan,source,_,_,item=self.fixture(False);plan['rooms'][0]['simplifiedObjects']=[item['id']]
        with self.assertRaises(Failure):validate_scene(plan,source)
        plan['rooms'][0]['simplifiedObjects']=[uid()]
        with self.assertRaises(Failure):validate_scene(plan,source)


if __name__=='__main__':unittest.main()
