import copy,io,unittest
from PIL import Image,ImageDraw
from contract import Failure,sha
from scene_recipe import validate_scene,assemble,material_bindings,room_schema
from scene_material_assets import prepare,validate,audit,image_count
from test_scene_recipe import sample
from test_service import uid


def fixture():
    plan,source,photo,_=sample();room=plan['rooms'][0]
    im=Image.new('RGB',(400,300),'#765032');draw=ImageDraw.Draw(im)
    for x in range(0,400,9):draw.line((x,0,x,300),fill='#643F26',width=2)
    buf=io.BytesIO();im.save(buf,format='JPEG',quality=98);data=buf.getvalue()
    photo.update(width=400,height=300,bytes=len(data),digest=sha(data))
    source['photos']=[photo]
    room['materials'][0]['color']='#765032'
    room['materialPatches']=[{'materialID':room['materials'][0]['id'],'photoID':photo['id'],
        'quad':[[.1,.1],[.9,.1],[.9,.9],[.1,.9]],'quarterTurns':0,'lighting':'flatten-broad-shading','repeatMeters':[.5,1.2]}]
    return plan,source,photo,data


class SceneMaterialAssetTests(unittest.TestCase):
    def test_shared_same_room_material_needs_one_observed_anchor_not_every_consumer(self):
        plan,source,photo,data=fixture();room=plan['rooms'][0]
        other=copy.deepcopy(photo);other['id']=uid();source['photos'].append(other)
        room['objects'][0]['referencePhotoIDs']=[other['id']]
        self.assertEqual(len(prepare(plan,source,lambda _:data)),1)
        room['wall']['referencePhotoIDs']=room['floor']['referencePhotoIDs']=[other['id']]
        with self.assertRaises(Failure):prepare(plan,source,lambda _:data)

    def test_wall_finish_can_change_material_only_on_known_source_wall(self):
        plan,source,photo,_=fixture();room=plan['rooms'][0]
        room['wallFinishes']=[{'wallID':source['layout']['rooms'][0]['plan']['vertices'][0]['id'],'material':room['materials'][0]['id'],'referencePhotoIDs':[photo['id']]}]
        self.assertEqual(validate_scene(plan,source)['rooms'],1)
        from scene_recipe import wall_finish_audit
        self.assertEqual(len(wall_finish_audit(plan,source)),4)
        room['wallFinishes'][0]['wallID']=uid()
        with self.assertRaises(Failure):validate_scene(plan,source)
    def test_freezes_same_room_pixels_and_records_real_crop_without_mutating_source(self):
        plan,source,photo,data=fixture();before=copy.deepcopy(source)
        validate_scene(plan,source);assets=prepare(plan,source,lambda p:data)
        files=validate(plan,source,assets)
        self.assertEqual(len(files),1);self.assertEqual(source,before)
        self.assertEqual(sha(files[0][1]),assets[0]['receipt']['textureDigest'])
        self.assertEqual(assets[0]['receipt']['photoID'],photo['id']);self.assertEqual(len(audit(assets)),1)
        source['materialAssets']=assets
        self.assertEqual(image_count(plan,source),1,'Observed patch replaces its procedural fallback')

    def test_mixed_room_materials_with_equal_colors_keep_distinct_photo_identity(self):
        plan,source,photo,data=fixture();room=copy.deepcopy(source['layout']['rooms'][0]);room['id']=uid()
        for o in room['sourceObjects']:o['id']=uid()
        source['layout']['rooms'].append(room);other=copy.deepcopy(photo);other.update(id=uid(),roomID=room['id'])
        source['photos'].append(other);p=copy.deepcopy(plan['rooms'][0]);p['roomID']=room['id']
        for key in ('wall','floor'):p[key]['referencePhotoIDs']=[other['id']]
        p['objects'][0].update(roomID=room['id'],sourceID=room['sourceObjects'][0]['id'],referencePhotoIDs=[other['id']])
        p['materialPatches'][0]['photoID']=other['id'];plan['rooms'].append(p)
        validate_scene(plan,source);bindings=material_bindings(plan)
        self.assertNotEqual(bindings[p['roomID']],bindings[plan['rooms'][0]['roomID']])
        assets=prepare(plan,source,lambda p:data)
        self.assertEqual(len(validate(plan,source,assets)),2)
        self.assertEqual(len(assemble(plan,source)[0]['materials']),2)

    def test_wrong_room_unreferenced_photo_missing_or_tampered_patch_is_rejected(self):
        plan,source,photo,data=fixture();assets=prepare(plan,source,lambda p:data)
        for field,value in [('textureDigest','b'*64),('sourceDigest','c'*64),('specDigest','d'*64),('appearanceColor','#FFFFFF'),('repeatMeters',[1,1])]:
            changed=copy.deepcopy(assets);changed[0]['receipt'][field]=value
            with self.assertRaises(Failure):validate(plan,source,changed)
        for changed in [[],[{**assets[0],'png':'wrong'}]]:
            with self.assertRaises(Failure):validate(plan,source,changed)
        wrong=copy.deepcopy(source);wrong['photos'][0]['roomID']=uid()
        with self.assertRaises(Failure):validate_scene(plan,wrong)
        wrong=copy.deepcopy(plan);wrong['rooms'][0]['materialPatches'][0]['repeatMeters']=[0,1]
        with self.assertRaises(Failure):validate_scene(wrong,source)

    def test_required_photographic_schema_has_bounded_crop_and_no_paths(self):
        plan,source,photo,_=fixture();schema=room_schema(source['layout']['rooms'][0],[photo['id']],photographic=True)
        self.assertIn('materialPatches',schema['required'])
        keys=set(schema['properties']['materialPatches']['items']['properties'])
        self.assertEqual(keys,{'materialID','photoID','quad','quarterTurns','lighting','repeatMeters'})
        self.assertNotIn('url',str(keys).lower())

    def test_legacy_plan_without_patches_has_no_inference_or_loader_requirement(self):
        plan,source,_,_=sample();self.assertEqual(prepare(plan,source,None),[])
        self.assertEqual(validate(plan,source,[]),[])


if __name__=='__main__':unittest.main()
