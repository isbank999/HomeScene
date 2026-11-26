import base64,copy,struct,unittest
from contract import Failure,sha
from test_photo_depth_evidence import depth_fixture
from furniture_foreground_evidence import score


def sample():
    source=depth_fixture();p=source['photos'][0];raw=struct.pack('<81H',*([2100]*81));digest=sha(b'9x9:'+raw)
    p['pose']['depth']={'width':9,'height':9,'millimeters':base64.b64encode(raw).decode()}
    p['depthDigest']=digest;p['depthEvidence'].update(depthDigest=digest,sourceDepthDigest=digest,sourceWidth=9,sourceHeight=9)
    from furniture_photo_evidence import project_box
    obj=next(o for o in source['layout']['rooms'][0]['sourceObjects'] if o['id']=='chair')
    poly,_=project_box(p,obj)
    item={'sourceObjectID':'chair','photoID':'photo','photoDigest':p['digest'],'cropDigest':'c'*64,
          'uprightCropRect':[100,100,300,300],'uprightImageSize':[400,400],'projectionPolygon':poly}
    data=bytes([1]*1024)
    observation={**{k:item[k] for k in ('sourceObjectID','photoID','photoDigest','cropDigest')},'status':'segmented',
                 'mask':{'width':32,'height':32,'digest':sha(data)},'instances':[{'id':1,'status':'exported'}]}
    return source,item,observation,data


class ForegroundTests(unittest.TestCase):
    def test_proposes_region_but_never_verifies_instance(self):
        source,item,o,data=sample();before=copy.deepcopy(source)
        result=score(source,item,o,lambda _:data)
        self.assertEqual(result['status'],'proposed-region');self.assertEqual(result['selectedInstance'],1)
        self.assertFalse(result['instanceIdentityVerified']);self.assertFalse(result['assetSelectionAllowed'])
        self.assertEqual(source,before)

    def test_competing_masks_abstain_not_largest_wins(self):
        source,item,o,_=sample();data=bytes([1,2]*512);o['mask']['digest']=sha(data);o['instances'].append({'id':2,'status':'exported'})
        result=score(source,item,o,lambda _:data)
        self.assertEqual(result['status'],'ambiguous-instances');self.assertIsNone(result['selectedInstance'])

    def test_no_depth_and_unknown_zero_depth_abstain(self):
        for mode in ('missing','zero'):
            source,item,o,data=sample()
            if mode=='missing':source['photos'][0].pop('depthEvidence')
            else:
                p=source['photos'][0];raw=bytes(162);digest=sha(b'9x9:'+raw)
                p['pose']['depth']['millimeters']=base64.b64encode(raw).decode();p['depthDigest']=digest
                p['depthEvidence'].update(depthDigest=digest,sourceDepthDigest=digest)
            self.assertEqual(score(source,item,o,lambda _:data)['status'],'insufficient-measured-support')

    def test_tampering_and_manual_crop_rejected(self):
        source,item,o,data=sample()
        with self.assertRaises(Failure):score(source,item,o,lambda _:data+b'bad')
        item['uprightCropRect'][0]=99
        with self.assertRaises(Failure):score(source,item,o,lambda _:data)

    def test_unavailable_empty_and_unexported_masks_do_not_select(self):
        source,item,o,data=sample();o['status']='unavailable'
        self.assertEqual(score(source,item,o,lambda _:self.fail('Do not read mask'))['status'],'segmentation-unavailable')
        o['status']='segmented';o['instances']=[]
        self.assertEqual(score(source,item,o,lambda _:data)['status'],'insufficient-measured-support')
        data=bytes(1024);o['mask']['digest']=sha(data)
        self.assertEqual(score(source,item,o,lambda _:data)['candidates'],[])


if __name__=='__main__':unittest.main()
