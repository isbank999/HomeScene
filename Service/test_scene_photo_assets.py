import base64,copy,io,json,sys,tempfile,unittest
from pathlib import Path
from unittest.mock import patch
from PIL import Image
from contract import Failure,canonical,sha
from scene_photo_assets import VERSION,prepare,validate,audit,filename
from scene_recipe import validate_scene
from provider import OpenAIProvider
from engine import Engine
from test_scene_recipe import sample
from test_service import uid,FixtureProvider


def surface_sample():
    plan,source,photo,image=sample();room=source['layout']['rooms'][0]
    anchors=[uid() for _ in range(3)]
    for ident in anchors:
        room['sourceObjects'].append({'id':ident,'kind':'wall','category':'wall','dimensions':[4,2.8,0],
            'transform':[1,0,0,0,0,1,0,0,0,0,1,0,0,1.4,-1.5,1]})
    camera=[1,0,0,0,0,1,0,0,0,0,1,0,0,1.4,0,1]
    identity=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    photo.update(pose={'coordinateSessionID':source['layout']['coordinateSessionID'],'timestamp':0,'displayRotation':0,
        'intrinsics':[40,0,0,0,40,0,32,24,1],'transform':camera},poseAlignmentStatus='matched-source-objects',
        poseAlignment={'version':'scan-to-layout-rigid-v1','roomID':room['id'],'layoutID':source['layout']['id'],
            'sourceRoomDigest':'a'*64,'anchorIDs':anchors,'captureToLayout':identity,'captureCamera':camera,
            'rmsResidual':0,'maxResidual':0,'layoutManuallyAdjusted':False})
    source['photos']=[photo]
    spec={'id':'art','photoID':photo['id'],'wallID':room['plan']['vertices'][0]['id'],
          'quad':[[.1,.1],[.9,.1],[.9,.9],[.1,.9]],'frameColor':'#222222','border':.025,'depth':.025}
    plan['rooms'][0]['wallArt']=[spec]
    plan['rooms'][0]['floorFinishes']=[]
    for o in plan['rooms'][0]['objects']:o['fitMode']='scan-bounds'
    validate_scene(plan,source)
    return plan,source,photo,image


class ScenePhotoAssetTests(unittest.TestCase):
    def test_unpositioned_art_keeps_observed_pixels_without_blocking_the_room(self):
        plan,source,photo,image=surface_sample()
        photo['pose']=None;photo['poseAlignment']=None;photo['poseAlignmentStatus']='appearance-reference-only'
        self.assertEqual(validate_scene(plan,source)['objects'],1)
        assets=prepare(plan,source,lambda _:image);receipt=assets[0]['receipt']
        self.assertEqual(receipt['placementStatus'],'unplaced');self.assertEqual(receipt['positionBasis'],'not-inferred')
        self.assertNotIn('centerYUp',receipt);self.assertEqual(len(validate(plan,source,assets)),1)
        self.assertEqual(receipt['sourcePhotoDigest'],sha(image));self.assertEqual(receipt['contentTreatment'],'observed-photo-pixels')
    def test_unresolved_wall_intersection_does_not_become_a_fabricated_transform(self):
        plan,source,photo,image=surface_sample()
        photo['pose']['transform'][12]=100;photo['poseAlignment']['captureCamera'][12]=100
        assets=prepare(plan,source,lambda _:image)
        self.assertEqual(assets[0]['receipt']['placementStatus'],'unplaced');self.assertNotIn('centerYUp',assets[0]['receipt'])
    def test_unplaced_fallback_still_rejects_foreign_ids_and_invalid_source_quads(self):
        plan,source,photo,image=surface_sample();photo['pose']=None;photo['poseAlignment']=None;photo['poseAlignmentStatus']='appearance-reference-only'
        plan['rooms'][0]['wallArt'][0]['photoID']=uid()
        with self.assertRaises(Failure):prepare(plan,source,lambda _:image)
    def test_prepare_freezes_original_pixels_and_current_measured_placement(self):
        plan,source,_,image=surface_sample();before=copy.deepcopy(source)
        assets=prepare(plan,source,lambda _:image);files=validate(plan,source,assets)
        self.assertEqual(len(files),1);self.assertEqual(len(audit(assets)),1)
        self.assertEqual(sha(files[0][1]),assets[0]['receipt']['textureDigest']);self.assertEqual(source,before)
        self.assertEqual(assets[0]['receipt']['contentTreatment'],'observed-photo-pixels')
    def test_missing_stale_corrupt_or_changed_asset_never_reaches_compiler(self):
        plan,source,_,image=surface_sample();assets=prepare(plan,source,lambda _:image)
        changes=[[]]
        for key,value in [('layoutID',uid()),('sourceInputDigest','b'*64),('textureDigest','c'*64),('centerYUp',[0,0,0])]:
            changed=copy.deepcopy(assets);changed[0]['receipt'][key]=value;changes.append(changed)
        changed=copy.deepcopy(assets);changed[0]['png']='invalid!';changes.append(changed)
        for changed in changes:
            with self.assertRaises(Failure):validate(plan,source,changed)
    def test_names_are_room_scoped_and_legacy_plans_need_no_photo_loader(self):
        self.assertNotEqual(filename(uid(),'art'),filename(uid(),'art'))
        plan,source,_,_=sample();self.assertEqual(prepare(plan,source,None),[])
        self.assertEqual(validate(plan,source,[]),[])
    def test_preparation_cannot_replace_verified_source_photo(self):
        plan,source,_,_=surface_sample()
        with self.assertRaises(Failure):prepare(plan,source,lambda _:b'other image')
        with self.assertRaises(Failure):prepare(plan,source,None)
    def test_provider_returns_one_whole_room_and_uses_upright_reference_coordinates(self):
        plan,source,photo,image=surface_sample();photo['pose']['displayRotation']=90
        plan['rooms'][0]['materialPatches']=[];plan['rooms'][0]['wallFinishes']=[]
        camera=[0,-1,0,0,1,0,0,0,0,0,1,0,0,1.4,0,1]
        photo['pose']['transform']=camera;photo['poseAlignment']['captureCamera']=camera
        p=OpenAIProvider({'OPENAI_API_KEY':'unit-test-not-a-key','OPENAI_VISION_MODEL':'fixture',
            'HOMESCENE_GENERATION_POLICY':'geometry_recipe_pilot','HOMESCENE_ROOM_PHOTO_SURFACES':'1'})
        p.reference=Path(__file__)
        response={'status':'completed','output':[{'content':[{'type':'output_text','text':json.dumps(plan['rooms'][0])}]}]}
        with patch.object(p,'request',return_value=response) as call:
            result,_,_=p.geometry_recipe(source['layout']['rooms'][0],[(photo,image)],source,lambda _:None)
            self.assertEqual(result,plan['rooms'][0]);self.assertEqual(call.call_count,1)
            body=call.call_args.args[1];self.assertTrue(body['text']['format']['strict'])
            instruction=body['instructions']
            self.assertTrue(instruction.startswith('NON-NEGOTIABLE GEOMETRY:'))
            self.assertIn('Do not restore geometry removed during layout correction.',instruction)
            self.assertIn("Use this home's actual photos",instruction)
            self.assertIn('HS-LOOK-001 sets the rendering language only',instruction)
            self.assertIn('wallArt',body['text']['format']['schema']['required'])
            content=body['input'][0]['content'];images=[c['image_url'] for c in content if c['type']=='input_image']
            with Image.open(io.BytesIO(base64.b64decode(images[1].split(',')[1]))) as upright:self.assertEqual(upright.size,(48,64))
    def test_provider_receives_required_photo_evidence_targets_before_render(self):
        import appearance_preflight
        plan,source,photo,image=surface_sample()
        room=source['layout']['rooms'][0]
        checklist=appearance_preflight.room_checklist(room,[photo])
        source['appearanceChecklist']=checklist
        p=OpenAIProvider({'OPENAI_API_KEY':'unit-test-not-a-key','OPENAI_VISION_MODEL':'fixture',
            'HOMESCENE_GENERATION_POLICY':'geometry_recipe_pilot','HOMESCENE_ROOM_PHOTO_SURFACES':'1'})
        p.reference=Path(__file__)
        reply={'checks':[{'target':key,'status':'missing','photoIDs':[]} for key in checklist['targets']],'plan':None}
        response={'status':'completed','output':[{'content':[{'type':'output_text','text':json.dumps(reply)}]}]}
        with patch.object(p,'request',return_value=response) as call:
            self.assertEqual(p.geometry_recipe(room,[(photo,image)],source,lambda _:None)[0],reply)
            body=call.call_args.args[1]
            self.assertIn('APPEARANCE PREFLIGHT',body['instructions'])
            self.assertEqual(body['text']['format']['schema']['required'],['checks','plan'])
            self.assertIn(next(o['id'] for o in room['sourceObjects'] if o['kind']=='furniture'),checklist['targets'])

    def test_provider_rejects_citation_to_a_photo_not_sent_in_this_request(self):
        plan,source,photo,image=surface_sample();other=copy.deepcopy(photo);other['id']=uid();source['photos'].append(other)
        plan['rooms'][0]['wallArt'][0]['photoID']=other['id']
        p=OpenAIProvider({'OPENAI_API_KEY':'unit-test-not-a-key','OPENAI_VISION_MODEL':'fixture',
            'HOMESCENE_GENERATION_POLICY':'geometry_recipe_pilot','HOMESCENE_ROOM_PHOTO_SURFACES':'1'});p.reference=Path(__file__)
        response={'status':'completed','output':[{'content':[{'type':'output_text','text':json.dumps(plan['rooms'][0])}]}]}
        with patch.object(p,'request',return_value=response) as call:
            with self.assertRaises(Failure):p.geometry_recipe(source['layout']['rooms'][0],[(photo,image)],source,lambda _:None)
            self.assertEqual(call.call_count,1)
    def test_new_quote_needs_client_support_and_does_not_enable_three_d(self):
        plan,source,photo,image=surface_sample()
        class Provider(FixtureProvider):
            photographic_room=True
            env={'HOMESCENE_GENERATION_POLICY':'geometry_recipe_pilot'}
            def capability(self):return {**super().capability(),'generationMode':'experimental-geometry-recipe'}
        with tempfile.TemporaryDirectory() as temp:
            e=Engine(temp,Provider(),preview_renderer=object())
            body={'inputDigest':source['inputDigest'],'roomCount':1,'objectCount':1,'roomObjectCounts':[1],
                  'photoCount':1,'photoBytes':len(image),'supportsGeometryRecipe':True}
            with self.assertRaises(Failure):e.estimate(body)
            q=e.estimate({**body,'supportsRoomPhotoAppearance':VERSION})
            self.assertEqual(q['roomAppearanceVersion'],VERSION);self.assertEqual(q['maximumProviderCalls'],1)
            self.assertEqual(q['imageCount'],0);self.assertIsNone(e.model_worker);e.check_configuration(q)
            with self.assertRaises(Failure):e.check_configuration({**q,'roomAppearanceVersion':None})


if __name__=='__main__':unittest.main()
