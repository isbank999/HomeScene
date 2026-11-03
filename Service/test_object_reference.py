import io,json,tempfile,unittest,subprocess
from pathlib import Path
from unittest.mock import patch
from types import SimpleNamespace
from PIL import Image,ImageDraw
from contract import Failure,sha
from object_reference import candidates,context_bounds,LocalReferencePreparer,collect
from test_service import uid


def fixture():
    image=Image.new('RGB',(600,800),'#9A704D');draw=ImageDraw.Draw(image)
    draw.rectangle((180,120,419,419),fill='#AD7454')
    draw.line((210,420,160,600),fill='#82868A',width=9);draw.line((390,420,440,600),fill='#82868A',width=9)
    draw.ellipse((150,590,170,610),fill='#202020');draw.ellipse((430,590,450,610),fill='#202020')
    raw=io.BytesIO();image.save(raw,format='JPEG',quality=99);data=raw.getvalue()
    photo={'id':uid(),'roomID':uid(),'width':600,'height':800,'digest':sha(data)}
    mask=Image.new('RGBA',image.size,(0,0,0,0));mask.paste(image,(0,0));mask.putalpha(0)
    alpha=Image.new('L',image.size,0);ImageDraw.Draw(alpha).rectangle((180,120,419,419),fill=255);mask.putalpha(alpha)
    output=io.BytesIO();mask.save(output,format='PNG')
    meta={'prepared':True,'sourceDigest':sha(data),'classifications':[{'identifier':'chair','confidence':.8}],'categoryScore':.8,'targetSelection':'automatic category-weighted foreground'}
    return photo,data,output.getvalue(),meta


class ReferenceCandidatesTests(unittest.TestCase):
    def test_original_context_keeps_observed_thin_legs_missing_from_cutout(self):
        photo,data,mask,meta=fixture();context,isolated,receipt=candidates(photo,data,mask,meta,'chair')
        with Image.open(io.BytesIO(context)) as image:
            x=440-receipt['contextBoundsPixels'][0];y=600-receipt['contextBoundsPixels'][1]
            self.assertLess(y,image.height);self.assertLess(x,image.width);self.assertLess(max(image.getpixel((x,y))),70)
        with Image.open(io.BytesIO(isolated)) as image:self.assertEqual(image.height,300)
        self.assertNotEqual(receipt['contextBoundsPixels'],[0,0,600,800])
        self.assertEqual(receipt['preferredReference'],'context.jpg');self.assertTrue(receipt['thinPartsMayBeMissing']);self.assertFalse(receipt['objectIdentityVerified'])
        self.assertFalse(receipt['newPhotosRequired']);self.assertEqual(receipt['generationCalls'],0)
    def test_foreign_or_wrong_size_mask_does_not_get_assigned_to_source_photo(self):
        photo,data,mask,meta=fixture()
        with self.assertRaises(Failure):candidates(photo,data,mask,{**meta,'sourceDigest':'0'*64},'chair')
        output=io.BytesIO();Image.new('RGBA',(20,20),'white').save(output,format='PNG')
        with self.assertRaises(Failure):candidates(photo,data,output.getvalue(),meta,'chair')
    def test_context_bounds_stay_inside_original_and_expand_bottom_for_thin_parts(self):
        box=(120,80,280,280)
        a=context_bounds(box,(400,500),'chair');b=context_bounds(box,(400,500),'storage')
        self.assertGreater(a[3],b[3]);self.assertGreaterEqual(a[0],0);self.assertLessEqual(a[2],400);self.assertLessEqual(a[3],500)
    def test_tiny_subject_uses_original_instead_of_forcing_new_photos_or_upscaling(self):
        photo,data,_,meta=fixture();mask=Image.new('RGBA',(600,800),(0,0,0,0));ImageDraw.Draw(mask).rectangle((100,100,120,120),fill=(120,80,30,255));out=io.BytesIO();mask.save(out,format='PNG')
        context,_,receipt=candidates(photo,data,out.getvalue(),meta,'chair')
        self.assertEqual(receipt['contextBoundsPixels'],[0,0,600,800]);self.assertFalse(receipt['newPhotosRequired'])


class LocalPreparerFallbackTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.root=Path(self.temp.name);self.helper=self.root/'helper';self.helper.write_text('controlled fixture helper')
        self.preparer=LocalReferencePreparer(self.root/'cache',self.helper);self.photo,self.data,_,_=fixture()
    def tearDown(self):self.temp.cleanup()
    def test_native_unavailable_falls_back_to_existing_photo_and_cache_has_no_api_key(self):
        with patch('object_reference.subprocess.run',return_value=SimpleNamespace(returncode=1)) as run:
            path,receipt=self.preparer.prepare(self.photo,self.data,'chair')
            again,stored=self.preparer.prepare(self.photo,self.data,'chair')
            self.assertEqual(run.call_count,1);self.assertNotIn('OPENAI_API_KEY',run.call_args.kwargs['env']);self.assertNotIn('TRIPO_API_KEY',run.call_args.kwargs['env'])
        self.assertEqual(path,again);self.assertEqual(receipt,stored);self.assertEqual(receipt['fallback'],'original-upright-photo');self.assertFalse(receipt['newPhotosRequired'])
        self.assertEqual((path/'isolated.png').read_bytes(),b'');self.assertTrue((path/'context.jpg').read_bytes().startswith(b'\xff\xd8\xff'))
    def test_timeout_does_not_restart_native_or_require_retake(self):
        with patch('object_reference.subprocess.run',side_effect=subprocess.TimeoutExpired(['fixture'],1)) as run:
            _,r=self.preparer.prepare(self.photo,self.data,'chair');self.assertEqual(run.call_count,1)
        self.assertEqual(r['fallback'],'original-upright-photo');self.assertFalse(r['newPhotosRequired'])
    def test_changed_source_or_corrupt_cache_cannot_silently_reuse_candidate(self):
        with patch('object_reference.subprocess.run',return_value=SimpleNamespace(returncode=1)):
            path,_=self.preparer.prepare(self.photo,self.data,'chair')
            (path/'context.jpg').write_bytes(b'corrupt')
            _,repaired=self.preparer.prepare(self.photo,self.data,'chair');self.assertTrue(repaired['cacheRepaired'])
        with self.assertRaises(Failure):self.preparer.prepare(self.photo,self.data+b'x','chair')


class ReferenceCollectionTests(unittest.TestCase):
    def test_existing_room_photos_are_ranked_without_user_points_or_foreign_room_leak(self):
        from unittest.mock import Mock
        room=uid();obj=uid();other=uid();a=uid();b=uid();foreign=uid()
        source={'inputDigest':'a'*64,'layout':{'rooms':[{'id':room,'sourceObjects':[{'id':obj,'kind':'furniture','category':'chair'}]}]},
                'photos':[{'id':a,'roomID':room},{'id':b,'roomID':room},{'id':foreign,'roomID':other}]}
        preparer=Mock()
        preparer.prepare.side_effect=lambda photo,data,category:(Path('/controlled')/photo['id'],{'sourcePhotoID':photo['id'],'rankingScore':.9 if photo['id']==b else .2})
        loaded=[]
        def load(photo):loaded.append(photo['id']);return b'fixture'
        value=collect(source,room,obj,load,preparer)
        self.assertEqual(value['preferredPhotoID'],b);self.assertEqual(set(loaded),{a,b});self.assertNotIn(foreign,loaded)
        self.assertFalse(value['objectIdentityVerified']);self.assertFalse(value['canAutoSubmitGeneration']);self.assertFalse(value['newPhotosRequired'])
        self.assertEqual(value['generationCalls'],0);self.assertEqual(value['similarScannedObjectCount'],1)

if __name__=='__main__':unittest.main()
