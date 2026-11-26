import io,unittest
from PIL import Image,ImageDraw
from contract import Failure,sha
from furniture_colour_regions import extract


def encode(image):
    data=io.BytesIO();image.save(data,format='PNG');return data.getvalue()


def fixture(base='#c4772c'):
    image=Image.new('RGB',(48,48),base);ImageDraw.Draw(image).rectangle((16,16,31,31),fill='#557d35')
    mask=Image.new('L',image.size,255);pixels=[[x,y] for y in range(48) for x in range(48)]
    return encode(image),encode(mask),pixels


class ColourRegionTests(unittest.TestCase):
    def run_extract(self,data,mask,pixels,exclusions=()):
        return extract(data,mask,pixels,list(exclusions),source_digest=sha(data),mask_source_digest=sha(data))

    def test_source_and_coordinate_mismatch_refuse_foreign_masks(self):
        data,mask,pixels=fixture()
        with self.assertRaises(Failure):extract(data,mask,pixels,[],source_digest='0'*64,mask_source_digest='0'*64)
        with self.assertRaises(Failure):extract(data,mask,pixels,[],source_digest=sha(data),mask_source_digest='0'*64)
        with self.assertRaises(Failure):self.run_extract(data,encode(Image.new('L',(24,24),255)),pixels)

    def test_empty_foreground_or_missing_depth_does_not_guess_colour(self):
        data,mask,pixels=fixture()
        for actual_mask,actual_points in [(encode(Image.new('L',(48,48))),pixels),(mask,[])]:
            r,_=self.run_extract(data,actual_mask,actual_points)
            self.assertEqual(r['status'],'insufficient-supported-pixels');self.assertIsNone(r['primaryColour'])

    def test_excluding_accessory_changes_sampling_and_keeps_original_foreground(self):
        data,mask,pixels=fixture();before,original=self.run_extract(data,mask,pixels)
        after,artifacts=self.run_extract(data,mask,pixels,[{'label':'pillow','score':.8,'boxUV':[16/48,16/48,32/48,32/48]}])
        self.assertEqual(before['status'],'colour-region-proposal')
        self.assertLess(after['retainedSupportedPixels'],before['retainedSupportedPixels'])
        self.assertEqual(artifacts['foreground-mask.png'],original['foreground-mask.png'])
        self.assertEqual(after['primaryColour'],'#C4772C')

    def test_exclusion_of_nearly_all_target_abstains(self):
        data,mask,pixels=fixture()
        r,_=self.run_extract(data,mask,pixels,[{'label':'cloth','score':.9,'boxUV':[0,0,1,1]}])
        self.assertEqual(r['status'],'auxiliary-exclusion-ambiguous');self.assertIsNone(r['primaryColour'])

    def test_colours_come_from_different_inputs_without_room_presets(self):
        for colour,expected in [('#4169a8','#4169A8'),('#ad426a','#AD426A')]:
            data,mask,pixels=fixture(colour);r,_=self.run_extract(data,mask,pixels)
            self.assertEqual(r['primaryColour'].upper(),expected.upper())

    def test_multiple_observed_colours_remain_regions(self):
        data,mask,pixels=fixture();r,_=self.run_extract(data,mask,pixels)
        self.assertGreaterEqual(len(r['regions']),2)
        self.assertTrue(all(v['semanticMaterial'] is None for v in r['regions']))

    def test_bad_sample_coordinates_and_invalid_exclusions_are_rejected(self):
        data,mask,pixels=fixture()
        with self.assertRaises(Failure):self.run_extract(data,mask,[[48,2]])
        with self.assertRaises(Failure):self.run_extract(data,mask,pixels,[{'label':'cloth','score':.8,'boxUV':[0,0,2,1]}])

    def test_transparent_reference_does_not_retain_hidden_background_rgb(self):
        data,_,pixels=fixture();mask=Image.new('L',(48,48),255)
        ImageDraw.Draw(mask).rectangle((0,0,7,47),fill=0)
        _,artifacts=self.run_extract(data,encode(mask),pixels)
        with Image.open(io.BytesIO(artifacts['foreground-reference.png'])) as im:
            self.assertEqual(im.getpixel((0,0)),(0,0,0,0))


if __name__=='__main__':unittest.main()
