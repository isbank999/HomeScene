import copy,math,unittest
from contract import Failure
from preview_camera import camera,cut_walls,validate,dot,unit,cross
from scene_recipe import packet,OBLIQUE_RENDERER_VERSION,RENDERER_VERSION
from source_geometry import floor_y,wall_cells
from test_scene_recipe import sample


class PreviewCameraTests(unittest.TestCase):
    def test_all_candidate_frames_contain_the_full_layout_and_wall_heights(self):
        _,source,_,_=sample()
        for index in range(8):
            c=camera(source,index);eye,target=c['positionYUp'],c['targetYUp']
            forward=unit([t-e for e,t in zip(eye,target)]);right=unit(cross(forward,[0,1,0]));up=unit(cross(right,forward))
            for room in source['layout']['rooms']:
                for v in room['plan']['vertices']:
                    for height in (0,room['height']):
                        delta=[v['x']-target[0],floor_y(room)+height-target[1],v['z']-target[2]]
                        self.assertLessEqual(abs(dot(delta,right)),c['span']/2)
                        self.assertLessEqual(abs(dot(delta,up)),c['span']/2)
            validate(source,c,cut_walls(source,index))
    def test_camera_and_cutaway_are_read_only_and_use_existing_source_wall_ids(self):
        _,source,_,_=sample();before=copy.deepcopy(source)
        allowed={(c['roomID'],c['wallID']) for r in source['layout']['rooms'] for c in wall_cells(r)}
        for index in range(8):
            cuts=cut_walls(source,index)
            self.assertTrue(all((c['roomID'],c['wallID']) in allowed and c['visibleHeight']==.32 for c in cuts))
        self.assertEqual(source,before)
    def test_unknown_camera_or_modified_projection_or_cuts_are_rejected(self):
        _,source,_,_=sample();c=camera(source,0);cuts=cut_walls(source,0)
        for bad in (-1,8,True):
            with self.assertRaises(Failure):camera(source,bad)
        changed=copy.deepcopy(c);changed['positionYUp'][0]+=.5
        with self.assertRaises(Failure):validate(source,changed,cuts)
        with self.assertRaises(Failure):validate(source,c,cuts+[{'roomID':'foreign','wallID':'foreign','visibleHeight':.32}])
    def test_legacy_plan_stays_top_down_and_new_room_contract_uses_cutaway(self):
        plan,source,_,_=sample();self.assertEqual(packet(plan,source)['rendererVersion'],RENDERER_VERSION)
        plan['rooms'][0]['wallArt']=[];self.assertEqual(packet(plan,source)['rendererVersion'],OBLIQUE_RENDERER_VERSION)


if __name__=='__main__':unittest.main()
