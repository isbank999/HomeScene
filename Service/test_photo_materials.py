import io,unittest
from PIL import Image,ImageDraw,ImageStat
from contract import Failure,sha
from photo_materials import extract,perspective,validate,normalize_illuminant
from test_service import uid

class PhotoMaterialTests(unittest.TestCase):
    def setUp(self):
        self.room=uid();image=Image.new('RGB',(400,300),'#765032');d=ImageDraw.Draw(image)
        for x in range(0,400,9):d.line((x,0,x,300),fill='#643F26',width=2)
        b=io.BytesIO();image.save(b,format='JPEG',quality=98);self.data=b.getvalue()
        self.photo={'id':uid(),'roomID':self.room,'digest':sha(self.data),'width':400,'height':300}
        self.spec={'materialID':'walnut','photoID':self.photo['id'],'quad':[[.1,.1],[.9,.1],[.9,.9],[.1,.9]],'quarterTurns':0,'lighting':'preserve'}
    def test_portable_png_retains_real_photo_variation_and_bound_source(self):
        data,r=extract(self.spec,self.room,[self.photo],lambda p:self.data)
        with Image.open(io.BytesIO(data)) as im:
            self.assertEqual(im.size,(1024,1024));self.assertEqual(im.format,'PNG');self.assertEqual(im.mode,'RGB')
            self.assertGreater(im.getextrema()[0][1]-im.getextrema()[0][0],8)
        self.assertEqual(r['sourceDigest'],self.photo['digest']);self.assertEqual(r['digest'],sha(data));self.assertEqual(r['imageGenerationCalls'],0)
    def check_corners(self,q,size):
        a,b,c,d,e,f,g,h=perspective(q,400,300,size)
        for (x,y),want in zip([(0,0),(size-1,0),(size-1,size-1),(0,size-1)],q):
            self.assertAlmostEqual((a*x+b*y+c)/(g*x+h*y+1),want[0]*399,places=6)
            self.assertAlmostEqual((d*x+e*y+f)/(g*x+h*y+1),want[1]*299,places=6)
    def test_rectangle_homography_preserves_all_corners(self):self.check_corners(self.spec['quad'],1024)
    def test_trapezoid_rectifies_all_corners(self):self.check_corners([[.2,.1],[.9,.2],[.8,.9],[.1,.8]],512)
    def test_foreign_source_changed_bytes_and_extra_paths_are_rejected(self):
        with self.assertRaises(Failure):extract(self.spec,uid(),[self.photo],lambda p:self.data)
        with self.assertRaises(Failure):extract(self.spec,self.room,[self.photo],lambda p:self.data+b'x')
        with self.assertRaises(Failure):validate({**self.spec,'path':'/private/photo.jpg'},self.room,[self.photo])
    def test_crossed_reversed_nonfinite_and_tiny_patches_are_rejected(self):
        for q in ([[0,0],[1,1],[1,0],[0,1]],list(reversed(self.spec['quad'])),[[0,0],[float('nan'),0],[1,1],[0,1]],[[0,0],[.001,0],[.001,.001],[0,.001]]):
            with self.assertRaises(Failure):validate({**self.spec,'quad':q},self.room,[self.photo])
    def test_display_orientation_and_grain_rotation_are_distinct(self):
        p={**self.photo,'pose':{'displayRotation':90}}
        a,r=extract(self.spec,self.room,[p],lambda p:self.data,size=256)
        b,_=extract({**self.spec,'quarterTurns':1},self.room,[p],lambda p:self.data,size=256)
        self.assertEqual(r['displaySourceSize'],[300,400]);self.assertNotEqual(a,b)
    def test_dark_patch_and_unbounded_output_are_rejected(self):
        b=io.BytesIO();Image.new('RGB',(400,300),'black').save(b,format='JPEG');data=b.getvalue();p={**self.photo,'digest':sha(data)}
        with self.assertRaises(Failure):extract({**self.spec,'lighting':'flatten-broad-shading'},self.room,[p],lambda p:data)
        with self.assertRaises(Failure):extract(self.spec,self.room,[self.photo],lambda p:self.data,size=4096)
    def test_optional_shading_flatten_keeps_source_color_family(self):
        data,r=extract({**self.spec,'lighting':'flatten-broad-shading'},self.room,[self.photo],lambda p:self.data,size=256)
        with Image.open(io.BytesIO(data)) as im:
            red,green,blue=im.getpixel((80,80));self.assertGreater(red,green);self.assertGreater(green,blue)
        self.assertTrue(r['approximateAlbedo'])
    def test_shadowed_texture_can_be_relit_without_erasing_photographed_grain(self):
        data,_=extract(self.spec,self.room,[self.photo],lambda p:self.data,size=256)
        result,receipt=normalize_illuminant(data,'#96704B')
        with Image.open(io.BytesIO(result)) as im:
            median=ImageStat.Stat(im).median
            for got,want in zip(median,(150,112,75)):self.assertLess(abs(got-want),4)
            self.assertGreater(im.getextrema()[0][1]-im.getextrema()[0][0],10)
        self.assertEqual(receipt['sourcePatchDigest'],sha(data));self.assertTrue(receipt['approximateAlbedo'])
    def test_color_correction_rejects_dark_unrelated_or_oversized_inputs(self):
        for size,color in [((256,256),'black'),((4096,256),'#96704B')]:
            b=io.BytesIO();Image.new('RGB',size,color).save(b,format='PNG')
            with self.assertRaises(Failure):normalize_illuminant(b.getvalue(),'#96704B')
        data,_=extract(self.spec,self.room,[self.photo],lambda p:self.data,size=256)
        with self.assertRaises(Failure):normalize_illuminant(data,'not-a-color')
        with self.assertRaises(Failure):normalize_illuminant(data,'#FF0101')

if __name__=='__main__':unittest.main()
