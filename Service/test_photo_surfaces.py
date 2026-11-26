import copy,json,math,unittest
from pathlib import Path
from contract import Failure
from photo_surfaces import project,ray,resolve,prepare,reconcile_art_walls


class PhotoSurfaceTests(unittest.TestCase):
    def test_wrong_art_wall_is_corrected_only_by_unique_measured_intersection(self):
        from test_scene_photo_assets import surface_sample
        from miniature_orientation import room_anchors
        plan,source,_,_=surface_sample();room=source['layout']['rooms'][0];spec=plan['rooms'][0]['wallArt'][0]
        correct=spec['wallID'];before=copy.deepcopy(source)
        candidates=[]
        for wall in room_anchors(room)['walls']:
            try:resolve({**spec,'wallID':wall['sourceWallID']},source,room['id']);candidates.append(wall['sourceWallID'])
            except Failure:pass
        self.assertEqual(candidates,[correct])
        spec['wallID']=next(w['sourceWallID'] for w in room_anchors(room)['walls'] if w['sourceWallID']!=correct)
        repairs=reconcile_art_walls(plan,source)
        self.assertEqual(len(repairs),1);self.assertEqual(spec['wallID'],correct);self.assertEqual(source,before)
        self.assertEqual(reconcile_art_walls(plan,source),[])

    def test_unmeasured_art_remains_unplaced_and_foreign_wall_is_not_repaired(self):
        from test_scene_photo_assets import surface_sample
        plan,source,photo,_=surface_sample();photo['poseAlignmentStatus']='appearance-reference-only'
        before=copy.deepcopy(plan);self.assertEqual(reconcile_art_walls(plan,source),[]);self.assertEqual(plan,before)
        plan['rooms'][0]['wallArt'][0]['wallID']='foreign'
        with self.assertRaises(Failure):reconcile_art_walls(plan,source)

    def camera(self,rotation):
        return {'width':1920,'height':1440,'pose':{'displayRotation':rotation,
            'intrinsics':[1340,0,0,0,1340,0,960,720,1],
            'transform':[1,0,0,0,0,1,0,0,0,0,1,0,.3,1.4,2,1]}}
    def test_projection_and_ray_agree_for_all_display_rotations(self):
        for rotation in (0,90,180,270):
            p=self.camera(rotation);point=[.6,1.2,-1]
            uv=project(p,point);origin,direction=ray(p,uv)
            distance=math.dist(origin,point)
            for x,y in zip(point,[o+d*distance for o,d in zip(origin,direction)]):self.assertAlmostEqual(x,y,places=10)
            self.assertIsNone(project(p,[.3,1.4,3]))
    def test_invalid_camera_and_off_image_rays_do_not_fabricate_positions(self):
        for uv in ([2,.5],[float('nan'),.5],['.3',.5]):
            with self.assertRaises(Failure):ray(self.camera(90),uv)
        p=self.camera(90);p['pose']['transform'][0]=2
        with self.assertRaises(Failure):project(p,[0,0,0])
        p=self.camera(90);p['pose']['intrinsics'][0]=0
        with self.assertRaises(Failure):ray(p,[.5,.5])
        p=self.camera(90);p['pose']['transform'][10]=-1
        with self.assertRaises(Failure):ray(p,[.5,.5])
    def retained(self):
        folder=Path(__file__).resolve().parents[3]/'work/room-appearance-20261029'
        if not (folder/'photo-surfaces.json').exists():self.skipTest('Retained photo-derived wall-art fixture unavailable')
        source=json.loads((folder/'source.json').read_bytes());surfaces=json.loads((folder/'photo-surfaces.json').read_bytes())
        paths=json.loads((folder/'photo-paths.json').read_bytes());paths=dict(zip(paths[::2],paths[1::2])) if isinstance(paths,list) else paths
        return source,surfaces,paths
    def test_two_observed_pictures_stay_on_bed_wall_with_original_pixel_content(self):
        source,surfaces,paths=self.retained();before=copy.deepcopy(source);room=source['layout']['rooms'][0]
        self.assertEqual(len(surfaces),2)
        for item in surfaces:
            spec=item['spec'];actual=resolve(spec,source,room['id']);self.assertEqual(actual['wallID'],room['plan']['vertices'][-1]['id'])
            self.assertTrue(.15<actual['width']<.3 and .15<actual['height']<.3)
            png,receipt=prepare(spec,source,room['id'],lambda p:Path(paths[p['id']]).read_bytes())
            self.assertTrue(png.startswith(b'\x89PNG'));self.assertEqual(receipt['textureDigest'],item['receipt']['textureDigest'])
            self.assertEqual(receipt['contentTreatment'],'observed-photo-pixels');self.assertEqual(receipt['imageGenerationCalls'],0)
        self.assertEqual(source,before)
    def test_stale_foreign_or_unpositioned_references_and_free_transforms_are_rejected(self):
        source,surfaces,_=self.retained();spec=surfaces[0]['spec'];room=source['layout']['rooms'][0]
        cases=[]
        s=copy.deepcopy(source);s['layout']['id']='changed';cases.append((spec,s))
        s=copy.deepcopy(source);p=next(p for p in s['photos'] if p['id']==spec['photoID']);p['poseAlignmentStatus']='appearance-reference-only';cases.append((spec,s))
        x=copy.deepcopy(spec);x['wallID']='foreign';cases.append((x,source))
        x=copy.deepcopy(spec);x['worldTransform']=[1]*16;cases.append((x,source))
        x=copy.deepcopy(spec);x['quad']=list(reversed(x['quad']));cases.append((x,source))
        for spec,value in cases:
            with self.assertRaises(Failure):resolve(spec,value,room['id'])


if __name__=='__main__':unittest.main()
