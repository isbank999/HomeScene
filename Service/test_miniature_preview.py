"""Composite-preview transport/state tests; fixtures are not visual acceptance."""
import base64,copy,io,json,tempfile,unittest
from pathlib import Path
from unittest.mock import Mock
from PIL import Image
from contract import Failure,canonical,sha,validate_submission
from engine import Engine
from provider import OpenAIProvider
from test_service import fixture,FixtureProvider,uid
from miniature_preview import MODE,VERSION,REFERENCE_VERSION,blueprint,layout_guide,references,prompt,normalize_candidate


def png(size=(1536,1024)):
    b=io.BytesIO();Image.new('RGB',size,'#BCA58C').save(b,format='PNG');return b.getvalue()


class MiniatureFixture(FixtureProvider):
    name='openai'
    def pricing(self):return .12,0
    def capability(self):return {**super().capability(),'generationMode':MODE}
    def miniature_scene(self,guide,pages,photos,instruction,record):
        assert guide.startswith(b'\x89PNG') and pages and len(pages)+len(photos)+2<=16
        assert 'oblique cutaway' in instruction
        self.calls+=1;record('fixture-miniature');return png(),{'fixture':True},None
    def analyze(self,*args):raise AssertionError('No per-room analysis prerequisite')
    def sprite(self,*args):raise AssertionError('No per-furniture images')
    def geometry_recipe(self,*args):raise AssertionError('No primitive recipe')


class MiniaturePreviewTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.root=Path(self.temp.name)
        self.provider=MiniatureFixture();self.engine=Engine(self.root,self.provider);self.value,self.photo,self.image=fixture()
    def tearDown(self):self.temp.cleanup()
    def prepare(self,value=None):
        value=copy.deepcopy(value or self.value);layout,photos,count=validate_submission(value)
        q=self.engine.estimate({'inputDigest':value['request']['inputDigest'],'roomCount':len(layout['rooms']),'objectCount':count,
            'photoCount':len(photos),'photoBytes':sum(p['bytes'] for p in photos),'supportsMiniatureScene':VERSION})
        value.update(estimateID=q['id'],acceptedEstimateUSD=q['estimatedUSD'],consent={'upload':True,'providerProcessing':True,'estimatedUSD':q['estimatedUSD']})
        self.engine.create(value);return value,q
    def complete(self):
        value,q=self.prepare();job=value['request']['id'];self.engine.put_photo(job,self.photo['id'],self.image);self.engine.commit(job);self.engine.run_next()
        return value,q,self.engine.status(job)
    def test_whole_scene_is_one_image_call_and_keeps_approval_separate(self):
        value,q,status=self.complete();self.assertEqual(status['status'],'done');self.assertEqual(self.provider.calls,1)
        self.assertEqual(q['maximumProviderCalls'],1);self.assertEqual(q['imageCount'],1)
        self.assertIsNone(status.get('approvalID'))
        design=json.loads(self.engine.artifact(value['request']['id'],'design.json'))
        self.assertEqual(design['generationMode'],MODE);self.assertFalse(design['threeDGenerated']);self.assertFalse(design['spatialQualityVerified'])
        self.assertEqual(design['referencePhotoIDs'],[self.photo['id']]);self.assertTrue(design['requiresHumanReview'])
        with Image.open(io.BytesIO(self.engine.artifact(value['request']['id'],'preview.png'))) as image:self.assertEqual(image.size,(1536,1024))
    def test_repeated_submission_commit_queries_do_not_generate_again(self):
        value,q,status=self.complete();job=value['request']['id']
        self.engine.create(value);self.engine.commit(job);self.engine.status(job);self.assertFalse(self.engine.run_next());self.assertEqual(self.provider.calls,1)
    def test_previous_reference_stays_readable_but_cannot_gain_new_approval(self):
        value,q,status=self.complete();job=value['request']['id'];q['sceneReferenceVersion']='miniature-reference-v1'
        with self.engine.db() as db:db.execute('update jobs set quote=? where id=?',(canonical(q),job))
        image=self.engine.artifact(job,'preview.png')
        with self.assertRaises(Failure):self.engine.approve(job,{**status['result'],'explicitConfirmation':True})
        self.assertEqual(self.engine.artifact(job,'preview.png'),image);self.assertEqual(self.provider.calls,1)
        self.assertIsNone(self.engine.status(job).get('approvalID'))
    def test_furniture_count_does_not_increase_calls_or_price(self):
        body={'inputDigest':'a'*64,'roomCount':3,'objectCount':1,'photoCount':3,'photoBytes':1000,'supportsMiniatureScene':VERSION}
        a=self.engine.estimate(body);body['objectCount']=250;b=self.engine.estimate(body)
        self.assertEqual((a['maximumProviderCalls'],a['estimatedUSD']),(b['maximumProviderCalls'],b['estimatedUSD']))
        self.assertEqual(b['sceneGenerationUnit'],'home')
    def test_unknown_client_version_or_changed_purpose_is_rejected_before_call(self):
        with self.assertRaises(Failure):self.engine.estimate({'inputDigest':'a'*64,'roomCount':1,'objectCount':1,'photoCount':1,'photoBytes':100})
        value,q=self.prepare();q['maximumProviderCalls']=2
        with self.assertRaises(Failure):self.engine.check_configuration(q)
        self.assertEqual(self.provider.calls,0)
    def test_unknown_proxy_cost_requires_explicit_acknowledgement_for_this_scope(self):
        self.provider.pricing=lambda:None;self.provider.unpriced_proxy=True
        old_capability=self.provider.capability
        self.provider.capability=lambda:{**old_capability(),'billingMode':'proxy_unpriced','providerRoute':'local-proxy'}
        layout,photos,count=validate_submission(self.value)
        body={'inputDigest':self.value['request']['inputDigest'],'roomCount':len(layout['rooms']),'objectCount':count,
              'photoCount':len(photos),'photoBytes':sum(p['bytes'] for p in photos),'supportsMiniatureScene':VERSION}
        with self.assertRaises(Failure):self.engine.estimate(body)
        body['supportsUnpricedProxy']=True;q=self.engine.estimate(body);self.assertIsNone(q['estimatedUSD'])
        value=copy.deepcopy(self.value);value.update(estimateID=q['id'],acceptedEstimateUSD=None,consent={'upload':True,'providerProcessing':True,'estimatedUSD':None})
        with self.assertRaises(Failure):self.engine.create(value)
        value['consent']['acknowledgeUnpricedProxy']=True;self.engine.create(value)
        self.assertEqual(self.engine.status(value['request']['id'])['status'],'uploading');self.assertEqual(self.provider.calls,0)
    def test_invalid_success_response_is_preserved_without_automatic_retry(self):
        self.provider.miniature_scene=lambda *args:(b'bad candidate bytes',{},None)
        value,q=self.prepare();job=value['request']['id'];self.engine.put_photo(job,self.photo['id'],self.image);self.engine.commit(job);self.engine.run_next()
        self.assertEqual(self.engine.status(job)['status'],'failed')
        self.assertEqual((self.root/'jobs'/job/'miniature/provider-candidate.bin').read_bytes(),b'bad candidate bytes')
        self.assertFalse(self.engine.run_next())
    def test_wide_candidate_is_not_stretched_or_rejected_for_not_being_square(self):
        data,report=normalize_candidate(png((1448,1086)))
        with Image.open(io.BytesIO(data)) as image:self.assertEqual(image.size,(1448,1086))
        self.assertTrue(report['aspectRatioPreserved']);self.assertFalse(report['spatialQualityVerified'])
    def test_reference_overviews_include_all_existing_images_without_retake_gate(self):
        layout,photos,_=validate_submission(self.value)
        more=[{**photos[0],'id':uid()} for _ in range(85)]
        pages,originals,receipt=references(layout,more,lambda p:self.image)
        self.assertEqual(len(receipt['allPhotoIDs']),85);self.assertEqual(len(pages),3);self.assertEqual(len(originals),8)
        self.assertFalse(receipt['newPhotosRequired']);self.assertLessEqual(len(pages)+len(originals)+2,16)
    def test_prompt_requests_complete_oblique_scene_and_not_legacy_rigid_top_view(self):
        layout,photos,_=validate_submission(self.value);plan=blueprint(layout)
        text=prompt(plan,{'selectedLabels':['R1/P1']})
        self.assertIn('whole scene together',text);self.assertIn('Allow miniature proportions',text)
        self.assertTrue(text.startswith('NON-NEGOTIABLE GEOMETRY:'))
        self.assertIn('world layout is fixed',text)
        self.assertIn("Use this home's actual photos",text)
        self.assertNotIn('strict overhead',text);self.assertNotIn('no isometric view',text)
        self.assertTrue(layout_guide(layout).startswith(b'\x89PNG'));self.assertFalse(plan['requiresOneToOneDimensions'])
    def test_provider_sends_one_composite_edit_with_style_and_layout_and_no_per_item_calls(self):
        file=self.root/'style.png';file.write_bytes(png((320,320)))
        provider=OpenAIProvider({'HOMESCENE_GENERATION_POLICY':'miniature_scene_pilot','HOMESCENE_STYLE_REFERENCE':str(file)})
        provider.request=Mock(return_value={'data':[{'b64_json':base64.b64encode(png()).decode()}]})
        provider.miniature_scene(png(),[self.image],[self.image],'whole miniature scene',lambda _:None)
        args=provider.request.call_args.args;self.assertEqual(args[0],'images/edits');self.assertEqual(args[1]['n'],1)
        self.assertEqual(len(args[1]['images']),4);self.assertEqual(args[1]['size'],'1536x1024');self.assertEqual(provider.request.call_count,1)
    def test_unexpected_image_result_is_archived_before_parse_and_never_retried(self):
        file=self.root/'style.png';file.write_bytes(png((320,320)))
        provider=OpenAIProvider({'HOMESCENE_GENERATION_POLICY':'miniature_scene_pilot','HOMESCENE_STYLE_REFERENCE':str(file)})
        result={'data':[{'unexpected_image_field':'fixture-result'}]};provider.request=Mock(return_value=result)
        def record(_):pass
        record.archive_image_result=Mock()
        with self.assertRaises(Failure):provider.miniature_scene(png(),[self.image],[self.image],'whole miniature scene',record)
        record.archive_image_result.assert_called_once_with(result);self.assertEqual(provider.request.call_count,1)


if __name__=='__main__':unittest.main()
