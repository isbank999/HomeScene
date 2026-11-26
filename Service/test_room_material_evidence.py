import copy,io,unittest
from PIL import Image
from contract import canonical,sha,Failure
from room_material_evidence import build,texture,verify

I=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
def encode(image):
    out=io.BytesIO();image.save(out,format='PNG');return out.getvalue()
def fixture():
    image=encode(Image.new('RGB',(48,48),'#9f653a'));mask=encode(Image.new('L',(48,48),255));region=encode(Image.new('RGBA',(48,48),'#9f653aff'))
    evidence=canonical({'fixture':'source-bound-observation'});assets={sha(image):image,sha(mask):mask,sha(region):region,sha(evidence):evidence}
    geometry=[{'id':'desk','kind':'furniture','category':'table','dimensions':[1,1,1],'transform':I.copy()}]
    v={'id':'v1','roomID':'room','coordinateSessionID':'session','geometryDigest':sha(canonical(geometry)),'sourceObjectID':'desk',
        'frameKey':'f1','sourcePhotoDigest':sha(image),'evidenceDigest':sha(evidence),'cameraTransform':I.copy(),
        'observedColour':'#9F653A','imageSize':[48,48],'imageDigest':sha(image),'maskDigest':sha(mask),'regionMapDigest':sha(region),
        'supportedPixels':[[x,y] for x,y in [(10,10),(20,10),(10,20),(20,20)]],'method':'fixture'}
    return geometry,[v],assets

class RoomMaterialTests(unittest.TestCase):
    def test_unknown_has_no_default_colour_or_material_and_geometry_is_preserved(self):
        geometry,_,assets=fixture();before=copy.deepcopy(geometry)
        r,_=build('room','session',geometry,[],assets.__getitem__)
        self.assertIsNone(r['objects'][0]['observedColour']);self.assertIsNone(r['objects'][0]['materialType'])
        self.assertEqual(geometry,before);self.assertEqual(r['geometryOverrides'],[])

    def test_foreign_room_session_or_geometry_is_refused(self):
        for key in ['roomID','coordinateSessionID','geometryDigest']:
            g,v,a=fixture();v[0][key]='b'*64
            with self.assertRaises(Failure):build('room','session',g,v,a.__getitem__)

    def test_repeated_frame_cannot_create_two_view_consensus(self):
        g,v,a=fixture()
        with self.assertRaises(Failure):build('room','session',g,v+copy.deepcopy(v),a.__getitem__)
        other=copy.deepcopy(v[0]);other.update(id='v2',frameKey='f2')
        r,_=build('room','session',g,v+[other],a.__getitem__)
        self.assertEqual(r['objects'][0]['independentViewCount'],1)

    def test_conflicting_colours_do_not_disappear_by_dropping_an_outlier(self):
        g,v,a=fixture();other=copy.deepcopy(v[0]);other.update(id='v2',frameKey='f2',observedColour='#1010FF');other['cameraTransform'][12]=.3
        r,_=build('room','session',g,v+[other],a.__getitem__)
        self.assertEqual(r['objects'][0]['status'],'conflicting-observations');self.assertEqual(len(r['objects'][0]['observations']),2)
        other['cameraTransform'][12]=0
        r,_=build('room','session',g,v+[other],a.__getitem__)
        self.assertEqual(r['objects'][0]['colourEvidenceStatus'],'conflicting-observations')

    def test_texture_is_anchored_unmodified_source_pixels(self):
        g,v,a=fixture();r,patches=build('room','session',g,v,a.__getitem__);p=r['objects'][0]['textureCandidates'][0]
        self.assertGreaterEqual(p['measuredAnchorCount'],4)
        with Image.open(io.BytesIO(patches[p['digest']])) as im:self.assertEqual(im.getpixel((0,0)),(159,101,58))
        self.assertFalse(p['sourcePixelsModified']);self.assertFalse(p['uvMappingVerified'])

    def test_texture_refuses_sparse_or_changed_evidence(self):
        g,v,a=fixture();v[0]['supportedPixels']=[]
        r,_=build('room','session',g,v,a.__getitem__);self.assertEqual(r['objects'][0]['textureCandidates'],[])
        with self.assertRaises(Failure):build('room','session',g,v,lambda _:b'changed')

    def test_wall_samples_cannot_be_applied_to_whole_wall(self):
        g,v,a=fixture();g[0]['kind']='wall';g[0]['category']='wall';v[0]['geometryDigest']=sha(canonical(g))
        r,_=build('room','session',g,v,a.__getitem__)
        self.assertEqual(r['objects'][0]['status'],'regional-observations-only');self.assertFalse(r['objects'][0]['applyToWholeObjectAllowed'])

    def test_frozen_input_verification_rejects_different_geometry_and_version(self):
        g,v,a=fixture();profile,patches=build('room','session',g,v,a.__getitem__);a.update(patches);expected=sha(canonical(profile))
        result=verify(profile,g,expected,a.__getitem__);self.assertEqual(result['sourcePatchPixelsVerified'],1)
        changed=copy.deepcopy(g);changed[0]['transform'][12]=1
        with self.assertRaises(Failure):verify(profile,changed,expected,a.__getitem__)
        with self.assertRaises(Failure):verify(profile,g,'0'*64,a.__getitem__)

    def test_source_patch_repaint_and_foreign_reference_are_rejected(self):
        g,v,a=fixture();profile,patches=build('room','session',g,v,a.__getitem__);a.update(patches)
        patch=profile['objects'][0]['textureCandidates'][0]
        repainted=encode(Image.new('RGB',tuple(patch['nativePatchSize']),'#123456'));a[sha(repainted)]=repainted;patch['digest']=sha(repainted)
        with self.assertRaises(Failure):verify(profile,g,sha(canonical(profile)),a.__getitem__)
        profile,_=build('room','session',g,v,a.__getitem__);profile['objects'][0]['textureCandidates'][0]['sourceObservationID']='foreign'
        with self.assertRaises(Failure):verify(profile,g,sha(canonical(profile)),a.__getitem__)

    def test_observation_packet_cannot_carry_geometry_override(self):
        g,v,a=fixture();profile,patches=build('room','session',g,v,a.__getitem__);a.update(patches)
        profile['objects'][0]['transform']=I.copy()
        with self.assertRaises(Failure):verify(profile,g,sha(canonical(profile)),a.__getitem__)

if __name__=='__main__':unittest.main()
