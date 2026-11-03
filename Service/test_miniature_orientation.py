"""Spatial constraints keep actual wall identity without claiming visual accuracy."""
import copy,math,unittest
from test_service import fixture
from contract import validate_submission
from miniature_orientation import room_anchors,compact
from miniature_preview import blueprint,prompt


class MiniatureOrientationTests(unittest.TestCase):
    def setUp(self):
        self.room=validate_submission(fixture()[0])[0]['rooms'][0]
        self.room['sourceObjects']=[{'id':'bed','kind':'furniture','category':'bed','dimensions':[1,1,2],
            'transform':[1,0,0,0,0,1,0,0,0,0,1,0,0,.5,-.5,1]}]
    def opening(self,kind,width,wall):
        return {'id':kind+str(width),'kind':kind,'wallID':self.room['plan']['vertices'][wall]['id'],
            'position':.5,'width':width,'sill':0}
    def test_openings_preserve_wall_and_kind_without_assuming_cabinet_is_person_door(self):
        self.room['plan']['openings']=[self.opening('door',.8,0),self.opening('door',2.8,1),self.opening('opening',1.2,2),self.opening('window',1,3)]
        before=copy.deepcopy(self.room);anchors=room_anchors(self.room);doors=anchors['openings']
        self.assertEqual([d['wall'] for d in doors],['W1','W2','W3','W4'])
        self.assertTrue(doors[0]['personDoor']);self.assertFalse(doors[1]['personDoor']);self.assertTrue(doors[1]['wideDoorMayBeBuiltInFacade'])
        self.assertEqual(doors[2]['kind'],'opening');self.assertTrue(doors[2]['unclassifiedOpening'])
        self.assertEqual(doors[3]['kind'],'window');self.assertEqual(self.room,before)
        self.assertAlmostEqual(math.dist(*doors[0]['endpointsXZ']),.8)
        self.assertEqual(compact(anchors)['openings'][2]['kind'],'opening')
    def test_bed_axis_uses_long_dimension_and_headboard_is_only_geometric_hint(self):
        bed=room_anchors(self.room)['beds'][0]
        self.assertEqual(bed['longAxisXZ'],[0,1]);self.assertEqual(bed['headboardHint']['wall'],'W1')
        self.assertFalse(bed['headboardHint']['photoVerified'])
        self.assertFalse(room_anchors(self.room)['cameraPosesInferred'])
    def test_rotating_source_bed_changes_axis_and_width_longer_than_depth_is_supported(self):
        bed=self.room['sourceObjects'][0];bed['transform'][8:11]=[1,0,0]
        self.assertEqual(room_anchors(self.room)['beds'][0]['longAxisXZ'],[1,0])
        bed['dimensions']=[2,1,1];bed['transform'][:3]=[-1,0,0]
        self.assertEqual(room_anchors(self.room)['beds'][0]['longAxisXZ'],[-1,0])
    def test_ambiguous_ends_do_not_invent_headboard(self):
        self.room['sourceObjects'][0]['transform'][14]=0
        self.assertIsNone(room_anchors(self.room)['beds'][0]['headboardHint'])
        self.room['sourceObjects'][0]['dimensions'][2]=3
        self.assertIsNone(room_anchors(self.room)['beds'][0]['headboardHint'])
    def test_prompt_keeps_wall_identity_but_does_not_require_exact_dimensions_or_retake(self):
        source=validate_submission(fixture()[0])[0];source['rooms']=[self.room]
        plan=blueprint(source);self.assertIn('orientationAnchors',plan['rooms'][0])
        instruction=prompt(plan,{'selectedLabels':['R1/P1']})
        self.assertIn('Do not swap two walls',instruction);self.assertIn('preserve the bed long-axis direction',instruction)
        self.assertIn('unclassified opening is not automatically a window',instruction)
        self.assertIn('Do not invent camera poses',instruction);self.assertFalse(plan['requiresOneToOneDimensions'])


if __name__=='__main__':unittest.main()
