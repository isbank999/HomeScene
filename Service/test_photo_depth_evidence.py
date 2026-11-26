import base64
import copy
import struct
import unittest
from contract import sha
from photo_depth_evidence import inspect, VERSION
from test_furniture_photo_evidence import fixture
from furniture_photo_evidence import build_report, depth_observation


def depth_fixture(values=None):
    source,_=fixture();p=source['photos'][0];p['pose']['timestamp']=12.5
    raw=struct.pack('<4H',*(values or [2000,2100,0,2050]))
    digest=sha(b'2x2:'+raw)
    p['pose']['depth']={'width':2,'height':2,'millimeters':base64.b64encode(raw).decode()}
    p['depthDigest']=digest
    p['depthEvidence']={'version':VERSION,'frameID':'00000000-0000-0000-0000-000000000009',
        'photoDigest':p['digest'],'depthDigest':digest,'timestamp':12.5,'coordinateSessionID':'session',
        'imageWidth':400,'imageHeight':400,'orientation':'raw-sensor',
        'sourceDepthDigest':digest,'sourceWidth':2,'sourceHeight':2,'reduction':'none'}
    return source


class DepthEvidenceTests(unittest.TestCase):
    def test_little_endian_fingerprint_and_no_visibility_claim(self):
        s=depth_fixture();before=copy.deepcopy(s)
        report,data=inspect(s['photos'][0],s['layout'])
        self.assertEqual(report['status'],'validated-transport')
        self.assertEqual(data,(2,2,(2000,2100,0,2050)))
        self.assertEqual(report['validSampleFraction'],.75)
        candidate=build_report(s)['objects'][0]['candidates'][0]
        self.assertEqual(candidate['depthStatus'],'validated-transport')
        self.assertFalse(candidate['visibilityVerified']);self.assertEqual(s,before)

    def test_binding_corruption_abstains(self):
        for key,value in [('photoDigest','a'*64),('depthDigest','a'*64),('timestamp',13),
                          ('coordinateSessionID','different'),('imageWidth',800),
                          ('orientation','upright'),('version','future'),('frameID','invalid')]:
            s=depth_fixture();s['photos'][0]['depthEvidence'][key]=value
            r,data=inspect(s['photos'][0],s['layout'])
            self.assertEqual(r['status'],'invalid-depth-evidence',key);self.assertIsNone(data)

    def test_invalid_bytes_and_dimensions(self):
        for key,value in [('millimeters','???'),('millimeters','AA=='),('width',True),('width',257)]:
            s=depth_fixture();s['photos'][0]['pose']['depth'][key]=value
            self.assertEqual(inspect(s['photos'][0],s['layout'])[0]['status'],'invalid-depth-evidence')
        s=depth_fixture([1,2000,0,0])
        self.assertEqual(inspect(s['photos'][0],s['layout'])[0]['status'],'invalid-depth-evidence')

    def test_zero_unknown_and_legacy(self):
        s=depth_fixture([0,0,0,0]);p=s['photos'][0]
        self.assertEqual(inspect(p,s['layout'])[0]['status'],'no-valid-samples')
        del p['depthEvidence']
        self.assertEqual(inspect(p,s['layout'])[0]['status'],'unverified-legacy-depth')
        del p['pose']['depth']
        self.assertEqual(inspect(p,s['layout'])[0]['status'],'unavailable')

    def test_rotation_does_not_rotate_raw_depth_bytes(self):
        s=depth_fixture();p=s['photos'][0]
        expected=inspect(p,s['layout'])[1]
        for rotation in (90,180,270):
            p['pose']['displayRotation']=rotation
            self.assertEqual(inspect(p,s['layout'])[1],expected)

    def test_depth_uses_whole_box_interval_not_front_face(self):
        source,obj=fixture();p=source['photos'][0]
        for millimeters,expected in ((1000,'foreground'),(3000,'within-target-volume'),(5000,'background')):
            self.assertEqual(depth_observation(p,obj,[.5,.5],(9,9,(millimeters,)*81)),expected)

    def test_unknown_edges_and_registration_do_not_support(self):
        source,obj=fixture();p=source['photos'][0]
        self.assertEqual(depth_observation(p,obj,[.5,.5],(9,9,(0,)*81)),'unknown')
        pixels=[3000]*81;pixels[41]=1000
        self.assertEqual(depth_observation(p,obj,[.5,.5],(9,9,pixels)),'depth-edge')
        p['poseAlignment']['rmsResidual']=.06
        self.assertEqual(depth_observation(p,obj,[.5,.5],(9,9,(3000,)*81)),'alignment-uncertain')

    def test_display_rotation_samples_correct_raw_pixel(self):
        source,obj=fixture();p=source['photos'][0]
        pixels=[3000]*81
        for y in range(2,7):
            for x in range(2,5):pixels[y*9+x]=1000
        from photo_surfaces import displayed
        for rotation in (0,90,180,270):
            p['pose']['displayRotation']=rotation
            self.assertEqual(depth_observation(p,obj,displayed((.4,.5),rotation),(9,9,pixels)),'foreground')

    def test_complete_report_support_is_not_identity_and_foreground_stays_candidate(self):
        # A broad surface just behind the box's front fills its projection.
        # A mid-box plane would legitimately miss oblique silhouette rays.
        for value,grade in ((2100,'partial-spatial-support'),(1000,'projection-candidate')):
            s=depth_fixture();p=s['photos'][0];raw=struct.pack('<'+('H'*81),*([value]*81))
            digest=sha(b'9x9:'+raw)
            p['pose']['depth']={'width':9,'height':9,'millimeters':base64.b64encode(raw).decode()}
            p['depthDigest']=p['depthEvidence']['depthDigest']=digest
            p['depthEvidence'].update(sourceWidth=9,sourceHeight=9,sourceDepthDigest=digest)
            c=build_report(s)['objects'][0]['candidates'][0]
            self.assertEqual(c['grade'],grade)
            self.assertFalse(c['visibilityVerified']);self.assertFalse(c['semanticIdentityVerified'])


if __name__=='__main__':unittest.main()
