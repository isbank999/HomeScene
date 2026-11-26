import copy,io,unittest
from PIL import Image
from contract import sha
from floor_photometry import estimate,hit_box
from test_scene_recipe import sample
from test_service import uid


class FloorPhotometryTests(unittest.TestCase):
    def fixture(self):
        plan,source,photo,_=sample();out=io.BytesIO();Image.new('RGB',(400,300),(88,64,40)).save(out,format='JPEG');data=out.getvalue()
        room=source['layout']['rooms'][0]
        room['sourceObjects']=[o for o in room['sourceObjects'] if o['kind']!='furniture']
        photo.update(width=400,height=300,bytes=len(data),digest=sha(data),poseAlignmentStatus='matched-source-objects',
            pose={'intrinsics':[120,0,0,0,120,0,200,150,1],'displayRotation':0,
                'transform':[1,0,0,0,0,0,-1,0,0,1,0,0,0,2,0,1]})
        second=copy.deepcopy(photo);second['id']=uid();second['pose']['transform'][12]=.25
        source['photos']=[photo,second]
        return plan,source,data

    def test_photo_consensus_changes_only_material_color_with_bound_provenance(self):
        plan,source,data=self.fixture();before=copy.deepcopy(source)
        result=estimate(plan,source,lambda _:data)
        self.assertEqual(len(result),1);self.assertEqual(result[0]['color'],'#584028')
        self.assertEqual(len(result[0]['observations']),2);self.assertEqual(result[0]['imageGenerationCalls'],0)
        self.assertEqual(source,before)
        for observation in result[0]['observations']:self.assertEqual(observation['photoDigest'],sha(data))

    def test_single_frame_or_unmeasured_photos_abstain(self):
        plan,source,data=self.fixture();before=copy.deepcopy(plan);source['photos']=source['photos'][:1]
        self.assertEqual(estimate(plan,source,lambda _:data),[]);self.assertEqual(plan,before)
        source['photos'][0].pop('pose')
        self.assertEqual(estimate(plan,source,lambda _:self.fail('Unmeasured photo must not be loaded')),[])

    def test_occlusion_uses_segment_not_infinite_ray(self):
        axes=[[1,0,0],[0,1,0],[0,0,1]]
        self.assertTrue(hit_box([0,2,0],[0,0,0],[0,1,0],axes,[.2,.2,.2]))
        self.assertFalse(hit_box([0,2,0],[0,0,0],[0,-1,0],axes,[.2,.2,.2]))
        self.assertFalse(hit_box([0,2,0],[0,0,0],[1,1,0],axes,[.2,.2,.2]))


if __name__=='__main__':unittest.main()
