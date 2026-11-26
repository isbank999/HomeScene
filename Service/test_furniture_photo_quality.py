import copy
import io
import unittest
from PIL import Image,ImageDraw,ImageFilter
from contract import sha
from furniture_photo_quality import region_quality,enrich
from furniture_photo_evidence import build_report
from test_furniture_photo_evidence import fixture


class QualityTests(unittest.TestCase):
    def test_blur_and_exposure_measurements_do_not_mean_visibility(self):
        image=Image.new('L',(128,128),100);d=ImageDraw.Draw(image)
        for x in range(0,128,8):d.rectangle((x,0,x+3,127),fill=180)
        poly=[(0,0),(1,0),(1,1),(0,1)]
        sharp=region_quality(image,poly);blur=region_quality(image.filter(ImageFilter.GaussianBlur(4)),poly)
        self.assertGreater(sharp['laplacianVariance'],blur['laplacianVariance'])
        self.assertGreater(sharp['score'],blur['score'])
        self.assertEqual(region_quality(Image.new('L',(128,128),255),poly)['score'],0)
        self.assertEqual(region_quality(Image.new('L',(128,128),0),poly)['score'],0)
        self.assertTrue(sharp['sharpnessIsTextureDependent'])

    def test_projection_edge_and_external_detail_do_not_inflate_sharpness(self):
        image=Image.new('L',(128,128),0);ImageDraw.Draw(image).rectangle((32,32,96,96),fill=120)
        q=region_quality(image,[(.25,.25),(.75,.25),(.75,.75),(.25,.75)])
        self.assertEqual(q['laplacianVariance'],0)
        self.assertEqual(region_quality(image,[(0,0),(.01,0),(.01,.01),(0,.01)])['status'],'insufficient-pixels')

    def data(self):
        source,obj=fixture();buffer=io.BytesIO();Image.new('RGB',(400,400),(100,120,130)).save(buffer,format='JPEG')
        data=buffer.getvalue();source['photos'][0]['digest']=sha(data)
        report=build_report(source)
        return source,report,data

    def test_duplicates_and_camera_turning_in_place_are_not_new_views(self):
        source,report,data=self.data();p=source['photos'][0];c=report['objects'][0]['candidates'][0]
        buffer=io.BytesIO();Image.new('RGB',(400,400),(110,120,130)).save(buffer,format='JPEG');pan=buffer.getvalue()
        for ident in ('same','pan'):
            q=copy.deepcopy(p);q['id']=ident
            if ident=='pan':
                q['pose']['transform'][:12]=[0,0,1,0,0,1,0,0,-1,0,0,0]
                q['digest']=sha(pan)
            source['photos'].append(q);report['objects'][0]['candidates'].append({**copy.deepcopy(c),'photoID':ident})
        result=enrich(report,source,lambda p:pan if p['id']=='pan' else data)
        proposal=result['objects'][0]['referenceProposal']
        self.assertEqual(len(proposal['selected']),1)
        self.assertEqual(len(proposal['excludedRedundant']),2)
        self.assertIn('insufficient-object-view-separation',{v['reason'] for v in proposal['excludedRedundant']})
        self.assertFalse(proposal['completeCoverageVerified'])
        self.assertFalse(proposal['semanticConsistencyVerified'])

    def test_distinct_position_and_image_can_add_reference_without_upgrade(self):
        source,report,data=self.data();q=copy.deepcopy(source['photos'][0]);q['id']='side';q['pose']['transform'][12]=1.5
        buffer=io.BytesIO();Image.new('RGB',(400,400),(120,110,100)).save(buffer,format='JPEG');other=buffer.getvalue();q['digest']=sha(other)
        source['photos'].append(q);report['objects'][0]['candidates'].append({**copy.deepcopy(report['objects'][0]['candidates'][0]),'photoID':'side'})
        original=copy.deepcopy(source)
        result=enrich(report,source,lambda p:other if p['id']=='side' else data)
        self.assertEqual(len(result['objects'][0]['referenceProposal']['selected']),2)
        self.assertTrue(all(not c['visibilityVerified'] for c in result['objects'][0]['candidates']))
        self.assertEqual(source,original)

    def test_corrupt_photo_not_ranked(self):
        source,report,_=self.data();result=enrich(report,source,lambda _:b'wrong')
        self.assertEqual(result['referenceRanking']['failedPhotos'],1)
        self.assertEqual(result['objects'][0]['referenceProposal']['selected'],[])


if __name__=='__main__':unittest.main()
