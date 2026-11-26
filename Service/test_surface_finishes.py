import copy,io,unittest
from PIL import Image
from contract import Failure
from scene_recipe import validate_scene,wall_finish_audit,assemble,room_schema
from scene_material_assets import prepare,validate
from test_scene_material_assets import fixture

class SurfaceFinishTests(unittest.TestCase):
    def test_bounded_coverage_is_frozen_and_invalid_intervals_rejected(self):
        plan,source,photo,_=fixture();r=plan['rooms'][0];wid=source['layout']['rooms'][0]['plan']['vertices'][0]['id']
        f=dict(wallID=wid,side='positive',coverage=[.25,.75],material=r['materials'][0]['id'],referencePhotoIDs=[photo['id']])
        r['wallFinishes']=[f];validate_scene(plan,source)
        self.assertEqual(next(x for x in wall_finish_audit(plan,source) if 'side' in x)['coverage'],[.25,.75])
        for bad in ([-.1,.8],[.1,1.1],[.5,.5],[.8,.2],[0,float('nan')],[0,True],None,[0,1,2]):
            f['coverage']=bad
            with self.assertRaises(Failure):validate_scene(plan,source)
        f['coverage']=[.2,.8];del f['side']
        with self.assertRaises(Failure):validate_scene(plan,source)
    def test_two_sides_freeze_separately_without_structure_changes(self):
        plan,source,photo,_=fixture();before=copy.deepcopy(source);r=plan['rooms'][0]
        wid=source['layout']['rooms'][0]['plan']['vertices'][0]['id']
        r['wallFinishes']=[dict(wallID=wid,side=s,material=r['materials'][0]['id'],referencePhotoIDs=[photo['id']]) for s in ('positive','negative')]
        validate_scene(plan,source);self.assertEqual(before,source)
        self.assertEqual(len([x for x in wall_finish_audit(plan,source) if 'side' in x]),2)
        self.assertNotIn(wid,assemble(plan,source)[1][r['roomID']]['wallFinishes'])
        for extra in [r['wallFinishes'][0],{k:v for k,v in r['wallFinishes'][0].items() if k!='side'},dict(r['wallFinishes'][0],side='left')]:
            bad=copy.deepcopy(plan);bad['rooms'][0]['wallFinishes'].append(extra)
            with self.assertRaises(Failure):validate_scene(bad,source)

    def test_existing_v1_provider_schema_stays_compatible(self):
        _,source,photo,_=fixture();room=source['layout']['rooms'][0]
        schema=room_schema(room,[photo['id']],photographic=True,window_treatments=True)
        self.assertNotIn('side',schema['properties']['wallFinishes']['items']['properties'])

    def test_photo_tile_freezes_pixels_and_joint_in_same_receipt(self):
        plan,source,photo,data=fixture();plan['rooms'][0]['materials'][0]['texture']='tile'
        validate_scene(plan,source);assets=prepare(plan,source,lambda _:data);files=validate(plan,source,assets)
        self.assertEqual(assets[0]['receipt']['correction']['textureTreatment'],'photo-derived-tile-with-portable-grout')
        im=Image.open(io.BytesIO(files[0][1]));self.assertEqual(im.size,(512,512))
        for xy in [(0,0),(200,0),(511,200),(200,511),(0,200)]:self.assertEqual(im.getpixel(xy),im.getpixel((0,0)))
        self.assertNotEqual(im.getpixel((256,256)),im.getpixel((0,0)))

if __name__=='__main__':unittest.main()
