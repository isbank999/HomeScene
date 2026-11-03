import base64,io,unittest
from unittest.mock import Mock
from PIL import Image,ImageDraw
from contract import Failure
from miniature_local_revision import prepare,compose,edit_payload
from provider import OpenAIProvider


def png(image):
    data=io.BytesIO();image.save(data,format='PNG');return data.getvalue()


class MiniatureLocalRevisionTests(unittest.TestCase):
    def setUp(self):
        self.original=Image.new('RGB',(320,256),'#806040')
        ImageDraw.Draw(self.original).rectangle((0,0,45,255),fill='#EEDDBB')
        self.baseline=png(self.original);mask=Image.new('L',self.original.size,0)
        ImageDraw.Draw(mask).rectangle((100,80,180,160),fill=255);self.mask=png(mask)
        self.receipt=prepare(self.baseline,self.mask)
    def test_candidate_that_redraws_entire_home_cannot_change_protected_pixels(self):
        candidate=png(Image.new('RGB',self.original.size,'#1144EE'))
        data,report=compose(self.baseline,self.mask,candidate,self.receipt)
        with Image.open(io.BytesIO(data)) as result:
            self.assertEqual(result.getpixel((120,120)),(17,68,238))
            for y in range(256):
                for x in range(320):
                    if not (100<=x<=180 and 80<=y<=160):self.assertEqual(result.getpixel((x,y)),self.original.getpixel((x,y)))
        self.assertTrue(report['protectedPixelsUnchanged']);self.assertFalse(report['formal2DApproval'])
        self.assertFalse(report['spatialQualityVerified']);self.assertEqual(report['externalCalls'],0)
    def test_blank_full_or_canvas_edge_masks_are_rejected(self):
        for mask in [Image.new('L',self.original.size,0),Image.new('L',self.original.size,255)]:
            with self.assertRaises(Failure):prepare(self.baseline,png(mask))
        mask=Image.new('L',self.original.size,0);ImageDraw.Draw(mask).rectangle((0,10,20,20),fill=255)
        with self.assertRaises(Failure):prepare(self.baseline,png(mask))
    def test_changed_basis_or_candidate_size_is_rejected_without_resizing(self):
        candidate=png(Image.new('RGB',(320,320),'blue'))
        with self.assertRaises(Failure):compose(self.baseline,self.mask,candidate,self.receipt)
        other=png(Image.new('RGB',self.original.size,'red'))
        with self.assertRaises(Failure):compose(other,self.mask,other,self.receipt)
    def test_transparent_candidate_does_not_erase_original(self):
        transparent=png(Image.new('RGBA',self.original.size,(255,0,0,0)))
        data,_=compose(self.baseline,self.mask,transparent,self.receipt)
        with Image.open(io.BytesIO(data)) as result:self.assertEqual(result.tobytes(),self.original.tobytes())

    def provider(self,enabled=True):
        p=OpenAIProvider({'HOMESCENE_GENERATION_POLICY':'miniature_scene_pilot',
            'HOMESCENE_MINIATURE_LOCAL_REVISION_ENABLED':'1' if enabled else '0'})
        p.request=Mock(return_value={'data':[{'b64_json':base64.b64encode(
            png(Image.new('RGB',self.original.size,'blue'))).decode()}],'usage':{'fixture':True}})
        return p

    def test_payload_mask_targets_baseline_first_and_preserves_scope_without_a_call(self):
        mask=Image.open(io.BytesIO(self.mask)).copy();mask.putpixel((105,105),1)
        payload,receipt=edit_payload(self.baseline,png(mask),self.baseline,'Rotate only the bed',model='test')
        decode=lambda item:base64.b64decode(item['image_url'].split(',',1)[1])
        self.assertEqual(decode(payload['images'][0]),self.baseline)
        with Image.open(io.BytesIO(decode(payload['mask']))) as m:
            self.assertEqual(m.size,self.original.size)
            self.assertEqual(m.getpixel((10,10))[3],255)
            self.assertEqual(m.getpixel((120,120))[3],0)
            self.assertEqual(m.getpixel((105,105))[3],0)
        self.assertEqual(payload['n'],1);self.assertEqual(payload['size'],'auto')
        self.assertFalse(receipt['grantsGenerationAuthorization']);self.assertEqual(receipt['externalCalls'],0)

    def test_api_ignoring_mask_cannot_change_other_rooms(self):
        p=self.provider();record=Mock();record.archive_image_result=Mock()
        (image,report),usage,response=p.miniature_revision(self.baseline,self.mask,self.baseline,'Only bed',record)
        self.assertEqual(p.request.call_count,1);record.archive_image_result.assert_called_once()
        with Image.open(io.BytesIO(image)) as result:
            self.assertEqual(result.getpixel((10,10)),self.original.getpixel((10,10)))
            self.assertEqual(result.getpixel((120,120)),(0,0,255))
        self.assertEqual(report['externalCalls'],1);self.assertEqual(usage,{'fixture':True});self.assertIsNone(response)
        self.assertFalse(report['formal2DApproval']);self.assertFalse(report['seamsVerified'])

    def test_changed_canvas_is_archived_and_rejected_without_retry(self):
        p=self.provider();p.request.return_value={'data':[{'b64_json':base64.b64encode(png(Image.new('RGB',(400,300)))).decode()}]}
        record=Mock();record.archive_image_result=Mock()
        with self.assertRaises(Failure):p.miniature_revision(self.baseline,self.mask,self.baseline,'Only bed',record)
        self.assertEqual(p.request.call_count,1);record.archive_image_result.assert_called_once()

    def test_disabled_revision_and_invalid_mask_make_no_request(self):
        p=self.provider(False)
        with self.assertRaises(Failure):p.miniature_revision(self.baseline,self.mask,self.baseline,'Only bed',Mock())
        p.request.assert_not_called()
        p=self.provider()
        with self.assertRaises(Failure):p.miniature_revision(self.baseline,png(Image.new('L',self.original.size,255)),self.baseline,'Only bed',Mock())
        p.request.assert_not_called()

    def test_transport_failure_is_not_retried_or_converted_into_success(self):
        p=self.provider();p.request.side_effect=Failure('outcome_unknown','Fixture timeout',502)
        with self.assertRaises(Failure) as caught:p.miniature_revision(self.baseline,self.mask,self.baseline,'Only bed',Mock())
        self.assertEqual(caught.exception.code,'outcome_unknown');self.assertEqual(p.request.call_count,1)


if __name__=='__main__':unittest.main()
