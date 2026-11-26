import copy,json,unittest
from contract import Failure
from opening_appearance import VERSION,catalog,window_records,confirmed_bay_depth
from scene_recipe import validate_scene,room_schema
from test_scene_recipe import sample
from test_service import uid


def fixture():
    plan,source,photo,data=sample();room=source['layout']['rooms'][0];proposal=plan['rooms'][0]
    opening={'id':uid(),'wallID':room['plan']['vertices'][0]['id'],'kind':'window','position':.5,'width':1.2,'height':1.2,'sill':.8}
    room['plan']['openings']=[opening]
    proposal['windowTreatments']=[{'openingID':opening['id'],'frameMaterial':'leather','glassMaterial':'leather','sillMaterial':'leather','curtainMaterial':'leather',
        'curtain':'open-long','sillStyle':'thin','mullions':1,'referencePhotoIDs':[photo['id']]}]
    return plan,source,photo,data


class WindowAppearanceTests(unittest.TestCase):
    def test_observed_styles_change_no_layout_or_furniture(self):
        plan,source,_,_=fixture();before=copy.deepcopy(source);validate_scene(plan,source)
        records=window_records(plan,source);self.assertEqual(len(records),1)
        self.assertEqual(records[0]['positionBasis'],'accepted-window-opening');self.assertEqual(records[0]['sillDepth'],.06)
        self.assertEqual(source,before)

    def test_foreign_photo_opening_door_and_free_transform_are_rejected(self):
        plan,source,_,_=fixture()
        for key,value in [('openingID',uid()),('referencePhotoIDs',[uid()]),('transform',[1]*16),('mullions',4),('curtain','invented')]:
            changed=copy.deepcopy(plan);changed['rooms'][0]['windowTreatments'][0][key]=value
            with self.assertRaises(Failure):validate_scene(changed,source)
        source['layout']['rooms'][0]['plan']['openings'][0]['kind']='door'
        with self.assertRaises(Failure):validate_scene(plan,source)

    def test_window_contract_is_negotiated_and_cannot_invent_an_opening(self):
        _,source,photo,_=fixture();room=source['layout']['rooms'][0]
        self.assertNotIn('windowTreatments',room_schema(room,[photo['id']],photographic=True)['properties'])
        schema=room_schema(room,[photo['id']],photographic=True,window_treatments=True)
        self.assertIn('windowTreatments',schema['required'])
        self.assertEqual(schema['properties']['windowTreatments']['items']['properties']['openingID']['enum'],[room['plan']['openings'][0]['id']])

    def test_bay_ledge_requires_real_accepted_recess(self):
        plan,source,_,_=fixture();room=source['layout']['rooms'][0];spec=plan['rooms'][0]['windowTreatments'][0];spec['sillStyle']='bay-sill'
        self.assertEqual(window_records(plan,source)[0]['sillDepthBasis'],'standard-thin-ledge-not-measured')
        points=[(-2,-1.5),(-.8,-1.5),(-.65,-2.1),(.65,-2.1),(.8,-1.5),(2,-1.5),(2,1.5),(-2,1.5)]
        room['plan']['vertices']=[{'id':uid(),'x':x,'z':z} for x,z in points]
        room['plan']['openings'][0]['wallID']=room['plan']['vertices'][2]['id'];room['plan']['openings'][0]['width']=1.1
        record=window_records(plan,source)[0];self.assertAlmostEqual(record['sillDepth'],.6);self.assertEqual(record['sillDepthBasis'],'accepted-contour-recess')

    def test_request_snapshot_records_real_model_instructions_schema_without_image_bytes(self):
        from test_scene_recipe import SceneRecipeTests
        plan,source,photo,image=fixture();source['windowAppearanceVersion']=VERSION
        provider=SceneRecipeTests().provider();calls=[];snapshots=[]
        def record(_):pass
        record.archive_request_contract=snapshots.append
        def request(endpoint,payload,_):
            calls.append(payload)
            return {'id':'test-response','status':'completed','usage':{},'output':[{'content':[{'type':'output_text','text':json.dumps(plan['rooms'][0])}]}]}
        provider.request=request
        provider.geometry_recipe(source['layout']['rooms'][0],[(photo,image)],source,record)
        self.assertEqual(len(calls),1);self.assertEqual(len(snapshots),1)
        self.assertEqual(snapshots[0]['instructions'],calls[0]['instructions']);self.assertEqual(snapshots[0]['outputSchema'],calls[0]['text']['format']['schema'])
        self.assertEqual(snapshots[0]['model'],'fixture');self.assertNotIn('data:image',json.dumps(snapshots[0]));self.assertNotIn('api_key',json.dumps(snapshots[0]))


if __name__=='__main__':unittest.main()
