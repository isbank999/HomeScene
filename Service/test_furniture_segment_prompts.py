import copy,math,unittest
from contract import Failure
from furniture_segment_prompts import build,split,plane_support,measure


def sample():
    return [{'depthPixel':[x,y],'cropPixel':[x*12+8,y*12+8],
        'world':[x*.04,y*.04,1.5 if 2<=x<=13 and 2<=y<=13 else 2.5],
        'relation':'inside-target' if 2<=x<=13 and 2<=y<=13 else 'outside-target','floorLike':False}
        for x in range(16) for y in range(16)]


class SegmentationPromptTests(unittest.TestCase):
    def test_missing_measurements_abstain_without_inventing_points(self):
        self.assertEqual(build([],[200,200])['status'],'insufficient-measured-points')

    def test_prompts_use_training_measurements_only_and_preserve_source(self):
        points=sample();before=copy.deepcopy(points);r=build(points,[200,200])
        self.assertEqual(r['status'],'measured-prompt-proposal')
        self.assertTrue(all(split(p)>=2 for p in r['sourceDepthPixels']))
        self.assertEqual(points,before);self.assertEqual(r,build(points,[200,200]))

    def test_positive_negative_labels_follow_measured_relation(self):
        points=sample();r=build(points,[200,200]);lookup={tuple(p['depthPixel']):p for p in points}
        for pixel,label in zip(r['sourceDepthPixels'],r['labels']):
            self.assertEqual(lookup[tuple(pixel)]['relation'],'inside-target' if label else 'outside-target')

    def test_duplicate_or_unknown_correspondence_rejected(self):
        points=sample()
        with self.assertRaises(Failure):build(points+[points[0]],[200,200])
        points[0]['cropPixel']=[-1,0]
        with self.assertRaises(Failure):build(points,[200,200])

    def test_no_assumption_that_supported_planes_are_horizontal(self):
        points=sample();inside=[p for p in points if p['relation']=='inside-target']
        kept,receipt=plane_support(inside)
        self.assertEqual(len(kept),len(inside));self.assertEqual(receipt['status'],'dominant-measured-plane')
        self.assertGreater(abs(receipt['normal'][2]),.99)
        rotated=copy.deepcopy(inside)
        for p in rotated:p['world']=[p['world'][0]+3,p['world'][2]-2,-p['world'][1]+1]
        kept2,receipt2=plane_support(rotated)
        self.assertEqual(len(kept2),len(kept));self.assertGreater(abs(receipt2['normal'][1]),.99)

    def test_floor_like_points_never_become_positive_seeds(self):
        points=sample()
        for p in points:
            if p['depthPixel'][0]<6:p['floorLike']=True
        r=build(points,[200,200]);lookup={tuple(p['depthPixel']):p for p in points}
        self.assertTrue(all(not lookup[tuple(p)]['floorLike'] for p,l in zip(r['sourceDepthPixels'],r['labels']) if l))

    def test_spatial_diagnostic_does_not_accept_all_background_or_all_foreground(self):
        for value in (0,255):
            r=measure(bytes([value])*(200*200),[200,200],sample(),'heldout')
            self.assertFalse(r['passesDiagnosticGate'])

    def test_measured_target_mask_and_withheld_partition(self):
        points=sample();mask=bytearray(200*200)
        for p in points:
            if p['relation']=='inside-target':
                x,y=p['cropPixel'];mask[y*200+x]=255
        r=measure(bytes(mask),[200,200],points,'heldout')
        self.assertTrue(r['passesDiagnosticGate']);self.assertEqual(r['spatialPrecision'],1)
        self.assertEqual(r['counts']['tp']+r['counts']['tn'],sum(split(p['depthPixel'])==0 for p in points))
        self.assertFalse(r['semanticMaskIoUMeasured'])

    def test_corrupt_mask_is_rejected(self):
        with self.assertRaises(Failure):measure(bytes(3),[200,200],sample(),'heldout')
        with self.assertRaises(Failure):measure(bytes([128])*(200*200),[200,200],sample(),'heldout')


if __name__=='__main__':unittest.main()
