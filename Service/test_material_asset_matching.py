import copy
import io
import json
import tempfile
import unittest
from pathlib import Path
from PIL import Image, ImageDraw
from contract import canonical, sha, Failure
from room_material_evidence import build as build_material
from material_asset_matching import build, rank, visual, encode, CLIP_REVISION, VISUAL_PROFILE
from bounded_library import prepare_general_selection, prepare_selection
from bounded_appearance import VERSION as SELECTION_VERSION
from test_room_material_evidence import fixture as material_fixture
from furniture_asset_retrieval import shortlist_standard_recipes


def fixture():
    geometry, views, resources = material_fixture()
    views[0]['photoID']='photo'
    # Colour sampling deliberately has a hole; full shape must keep this pixel.
    full=encode(Image.new('L',(48,48),255));resources[sha(full)]=full
    colour=Image.new('L',(48,48),255);ImageDraw.Draw(colour).rectangle((24,24,47,47),fill=0)
    colour=encode(colour);resources[sha(colour)]=colour;views[0]['maskDigest']=sha(colour)
    evidence=canonical({'proposal':{'sourceDigest':views[0]['imageDigest'],
        'artifactDigests':{'foreground-mask.png':sha(full),'colour-mask.png':sha(colour)}}})
    resources[sha(evidence)]=evidence;views[0]['evidenceDigest']=sha(evidence)
    profile,patches=build_material('room','session',geometry,views,resources.__getitem__);resources.update(patches)
    raw=Image.new('RGBA',(384,384),(0,0,0,0));ImageDraw.Draw(raw).rectangle((80,80,300,300),fill=(140,80,50,255))
    data=encode(raw);resources[sha(data)]=data
    model=b'glTFfixture';resources[sha(model)]=model
    catalog={'generic-table':{'revision':'1','sha256':sha(model),'categories':['table'],
        'recipeDimensions':[1,1,1],'finishSlots':{},'fitPolicy':{'scale':'uniform','anchor':'source-floor'},'approvalScope':'general-library',
        'mobileBudgetVerified':False,'deviceLoadVerified':False,'automaticUseApproved':False}}
    cat=canonical(catalog)
    index={'catalogDigest':sha(cat),'profile':'neutral-asset-retrieval-alpha-v2','transparentBackground':True,
        'views':[{'assetID':'generic-table','viewIndex':0,'assetRevision':'1','assetSHA256':sha(model),
                  'digest':sha(data),'extentsZUp':[1,1,1],'yawDegrees':0}]}
    return profile,geometry,resources,cat,index


def prepare(args):
    profile,geometry,resources,cat,index=args
    return build(profile,geometry,sha(canonical(profile)),resources.__getitem__,cat,index,
                 lambda v:resources[v['digest']],resources.__getitem__)


def features(packet):
    return {'inputDigest':sha(canonical(packet)),'provider':'LocalCLIP',
        'modelRepository':'openai/clip-vit-base-patch32','modelRevision':CLIP_REVISION,
        'visualProfile':VISUAL_PROFILE,'distanceMetric':'normalised-embedding-L2',
        'rows':[{'queryID':q['id'],'queryDigest':q['digest'],'status':'compared',
                 'distances':[{'assetViewID':a['id'],'distance':.2} for a in packet['assets']
                              if a['treatment']==q['treatment']]} for q in packet['queries']]}


def ranking(args,packet=None,feature=None,expected=None):
    packet=packet if packet is not None else prepare(args)[0]
    return rank(args[0],args[1],sha(canonical(args[0])),args[3],packet,
                feature if feature is not None else features(packet),expected or sha(canonical(packet)))


class MaterialMatchingTests(unittest.TestCase):
    def test_full_foreground_is_not_colour_sampling_mask(self):
        args=fixture();packet,images=prepare(args)
        obs=packet['observations'][0]
        self.assertNotEqual(obs['fullForegroundMaskDigest'],obs['colourSamplingMaskDigest'])
        query=next(q for q in packet['queries'] if q['treatment']=='shape')
        image=Image.open(io.BytesIO(images[query['digest']]))
        self.assertNotEqual(image.getpixel((300,300)),(128,128,128))
        self.assertFalse(packet['shapeUsesColourSamplingMask'])

    def test_prepare_is_deterministic_and_never_mutates_geometry_or_material(self):
        args=fixture();before=copy.deepcopy(args);one=prepare(args);two=prepare(args)
        self.assertEqual(one,two);self.assertEqual(args,before)
        result=ranking(args)['objects'][0]
        self.assertIsNone(result['selectedAssetID'])
        self.assertEqual(result['materialEvidence']['slotAssignments'],[])
        self.assertFalse(result['materialEvidence']['applicationAllowed'])
        self.assertIn('mobile-budget-unverified',result['candidates'][0]['adoptionBlockers'])

    def test_context_colour_does_not_change_shape_ranking_score(self):
        args=fixture();packet,_=prepare(args);f=features(packet)
        a=ranking(args,packet,f)['objects'][0]['candidates'][0]['diagnosticCost']
        next(row for row in f['rows'] if row['queryID'].endswith(':colour'))['distances'][0]['distance']=1.9
        b=ranking(args,packet,f)['objects'][0]['candidates'][0]['diagnosticCost']
        self.assertEqual(a,b)

    def test_stale_geometry_profile_catalogue_and_model_are_refused(self):
        for field in ('geometry','profile','catalogue','model','view','mask'):
            with self.subTest(field=field):
                args=list(fixture());p,g,r,c,i=args;expected=sha(canonical(p))
                if field=='geometry':g[0]['dimensions'][0]=99
                if field=='profile':p['objects'][0]['observedColour']='#FFFFFF'
                if field=='catalogue':args[3]=c+b' '
                if field=='model':r[json.loads(c)['generic-table']['sha256']]=b'glTFtamper'
                if field=='view':r[i['views'][0]['digest']]=b'tamper'
                if field=='mask':
                    e=json.loads(r[p['objects'][0]['observations'][0]['evidenceDigest']]);r[e['proposal']['artifactDigests']['foreground-mask.png']]=b'tamper'
                with self.assertRaises((Failure,KeyError)):
                    build(p,g,expected,r.__getitem__,args[3],i,lambda v:r[v['digest']],r.__getitem__)

    def test_missing_category_and_no_photos_are_explicit_fallbacks(self):
        args=list(fixture());p,g,r,c,i=args
        p,_=build_material('room','session',g,[],r.__getitem__);args[0]=p
        result=ranking(args)['objects'][0]
        self.assertIn('no-observed-foreground',result['adoptionBlockers'])
        self.assertIsNone(result['selectedAssetID'])
        c=json.loads(c);c['generic-table']['categories']=['bed'];args[3]=canonical(c);i['catalogDigest']=sha(args[3])
        result=ranking(args)['objects'][0]
        self.assertEqual(result['candidates'],[])
        self.assertIn('category-not-covered-by-general-library',result['adoptionBlockers'])

    def test_sample_scope_cannot_win_even_with_perfect_visual_score(self):
        args=list(fixture());c=json.loads(args[3]);c['generic-table'].update(approvalScope='current-room-sample-only',
            mobileBudgetVerified=True,deviceLoadVerified=True,automaticUseApproved=True)
        args[3]=canonical(c);args[4]['catalogDigest']=sha(args[3]);packet,_=prepare(args);f=features(packet)
        for row in f['rows']:row['distances'][0]['distance']=0
        result=ranking(args,packet,f)['objects'][0]
        self.assertEqual(result['candidates'],[]);self.assertIsNone(result['selectedAssetID'])
        self.assertIn('not-general-library',result['excludedAssets'][0]['reasons'])

    def test_packet_and_feature_tampering_or_partial_rows_are_refused(self):
        for field in ('packet','revision','distance','missing-view','repeated-row'):
            with self.subTest(field=field):
                args=fixture();packet,_=prepare(args);expected=sha(canonical(packet));f=features(packet)
                if field=='packet':packet['queries'][0]['digest']='f'*64
                if field=='revision':f['modelRevision']='unpinned'
                if field=='distance':f['rows'][0]['distances'][0]['distance']=float('nan')
                if field=='missing-view':f['rows'][0]['distances']=[]
                if field=='repeated-row':f['rows'].append(copy.deepcopy(f['rows'][0]))
                with self.assertRaises(Failure):ranking(args,packet,f,expected)


class GeneralApprovalTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.library=Path(self.temp.name)
        self.args=fixture();self.source={'layout':{'rooms':[{'sourceObjects':self.args[1]}]},'photos':[{'id':'photo'}]}
        c=json.loads(self.args[3]);self.asset=c['generic-table'];self.catalog=c
        self.selection={'version':SELECTION_VERSION,'structureRevision':sha(canonical(self.source['layout'])),
            'objects':[{'sourceObjectID':'desk','assetID':'generic-table','assetRevision':'1',
                'evidencePhotoIDs':['photo'],'finishes':{}}]}
        (self.library/'Models').mkdir()
        (self.library/'Models'/(self.asset['sha256']+'.glb')).write_bytes(self.args[2][self.asset['sha256']])

    def tearDown(self):self.temp.cleanup()
    def save(self):(self.library/'bounded-catalog-v1.json').write_bytes(canonical(self.catalog))

    def test_general_scope_and_each_device_approval_are_required(self):
        self.asset.update(mobileBudgetVerified=True,deviceLoadVerified=True,automaticUseApproved=True)
        for flag,value in [('approvalScope','current-room-sample-only'),('sourceScope',{'sourceObjectID':'desk'}),
                           ('mobileBudgetVerified',False),('deviceLoadVerified',False),('automaticUseApproved',False)]:
            with self.subTest(flag=flag):
                old=copy.deepcopy(self.asset.get(flag));self.asset[flag]=value;self.save()
                with self.assertRaises(Failure):prepare_general_selection(self.source,self.selection,library=self.library)
                if old is None:self.asset.pop(flag)
                else:self.asset[flag]=old

    def test_reviewed_general_binding_uses_source_geometry_and_old_manual_path_remains(self):
        self.asset.update(mobileBudgetVerified=True,deviceLoadVerified=True,automaticUseApproved=True);self.save()
        result=prepare_general_selection(self.source,self.selection,library=self.library)
        self.assertEqual(result['snapshot']['binding']['objects'][0]['transform'],self.args[1][0]['transform'])
        self.asset['approvalScope']='current-room-sample-only';self.save()
        prepare_selection(self.source,self.selection,library=self.library)

    def test_normal_job_shortlist_reports_category_coverage_without_adoption(self):
        self.save();result=shortlist_standard_recipes(self.source,self.library)
        self.assertEqual(result['categoryCoverageCount'],1)
        self.assertFalse(result['objects'][0]['visualMatchingPerformed'])
        self.assertIsNone(result['objects'][0]['selectedAssetID'])


if __name__=='__main__':unittest.main()
