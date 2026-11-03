import copy,unittest
from contract import Failure
from photo_alignment import validate,multiply,hints


class PhotoAlignmentTests(unittest.TestCase):
    def fixture(self):
        ids=['00000000-0000-0000-0000-00000000000'+str(i) for i in range(1,4)]
        matrix=[0,0,1,0,0,1,0,0,-1,0,0,0,.8,.1,-.6,1]
        camera=[1,0,0,0,0,1,0,0,0,0,1,0,1,1.4,2,1]
        layout={'id':'layout','manuallyAdjusted':False,'rooms':[{'id':'room','sourceObjects':[{'id':i,'kind':'wall'} for i in ids]}]}
        evidence={'version':'scan-to-layout-rigid-v1','roomID':'room','layoutID':'layout','sourceRoomDigest':'a'*64,
            'anchorIDs':ids,'captureToLayout':matrix,'captureCamera':camera,'rmsResidual':.01,'maxResidual':.03,'layoutManuallyAdjusted':False}
        return {'roomID':'room','pose':{'transform':multiply(matrix,camera)},'poseAlignment':evidence,'poseAlignmentStatus':'matched-source-objects'},layout
    def test_rigid_mapping_and_unpositioned_reference_are_accepted(self):
        photo,layout=self.fixture();validate(photo,layout)
        validate({'roomID':'room','poseAlignmentStatus':'appearance-reference-only'},layout)
        validate({'roomID':'room','pose':None},layout)
    def test_changed_result_and_wrong_layout_anchors_are_rejected(self):
        for change in ('result','layout','anchors','reflection','residual'):
            photo,layout=self.fixture()
            if change=='result':photo['pose']['transform'][12] += .2
            if change=='layout':photo['poseAlignment']['layoutID']='wrong'
            if change=='anchors':photo['poseAlignment']['anchorIDs'][-1]='foreign'
            if change=='reflection':photo['poseAlignment']['captureToLayout'][5] = -1
            if change=='residual':photo['poseAlignment']['maxResidual']=.8
            with self.assertRaises(Failure,msg=change):validate(photo,layout)
    def test_only_measured_aligned_cameras_produce_nonbinding_wall_hints(self):
        photo,layout=self.fixture();photo['id']='photo'
        layout['rooms'][0]['plan']={'vertices':[{'x':x,'z':z} for x,z in [(-2,-2),(2,-2),(2,2),(-2,2)]]}
        hint=hints(layout,[photo],['photo'])[0]
        self.assertEqual(hint['contourRayWallHint'],'W2');self.assertEqual(hint['label'],'R1/P1')
        self.assertFalse(hint['occlusionChecked'])
        legacy={'id':'photo','roomID':'room','pose':photo['pose']}
        self.assertEqual(hints(layout,[legacy],['photo']),[])
        layout['manuallyAdjusted']=True;photo['poseAlignment']['layoutManuallyAdjusted']=True
        self.assertIsNone(hints(layout,[photo],['photo'])[0]['contourRayWallHint'])


if __name__=='__main__':unittest.main()
