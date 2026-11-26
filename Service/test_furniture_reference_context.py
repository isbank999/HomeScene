import copy,io,unittest
from PIL import Image
from contract import Failure,sha
from furniture_reference_context import build,verify
from test_furniture_surface_support import fixture

class FurnitureReferenceContextTests(unittest.TestCase):
    def test_complete_frame_retains_pixels_outside_obb_without_attributing_them(self):
        photo,obj,item,depth=fixture();image=Image.new('RGB',(400,400),'red')
        before=copy.deepcopy((photo,obj));record,data=build(photo,obj,image)
        self.assertEqual(record['contextImageSize'],[400,400]);self.assertEqual(record['contextDigest'],sha(data))
        with Image.open(io.BytesIO(data)) as encoded:
            rgb=encoded.convert('RGB');self.assertEqual(record['contextPixelDigest'],sha(b'400x400:RGB:'+rgb.tobytes()))
        self.assertFalse(record['pixelsOutsideTargetAttributed']);self.assertFalse(record['materialSamplingAllowed'])
        verify(record,photo,obj,image,data);self.assertEqual((photo,obj),before)

    def test_foreign_geometry_photo_and_image_bytes_do_not_verify(self):
        photo,obj,_,_=fixture();image=Image.new('RGB',(400,400),'red');r,data=build(photo,obj,image)
        for mode in ('source','geometry','bytes','polygon'):
            p=copy.deepcopy(photo);o=copy.deepcopy(obj);record=copy.deepcopy(r);b=data
            if mode=='source':p['digest']='d'*64
            if mode=='geometry':o['transform'][12]+=.2
            if mode=='bytes':b=data[:-1]+bytes([data[-1]^1])
            if mode=='polygon':record['projectionPolygon'][0][0]+=.1
            with self.assertRaises(Failure):verify(record,p,o,image,b)

if __name__=='__main__':unittest.main()
