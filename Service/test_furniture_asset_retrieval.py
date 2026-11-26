import copy,unittest
from contract import Failure,canonical,sha
from test_furniture_photo_evidence import fixture
from furniture_asset_retrieval import rank,aspect_penalty,exclusions


def sample():
    source,_=fixture()
    catalog={'chair-a':{'revision':'v1','sha256':'a'*64,'categories':['chair'],'approvalScope':'general-library','mobileBudgetVerified':True}}
    index={'views':[{'assetID':'chair-a','viewIndex':0,'assetSHA256':'a'*64,'assetRevision':'v1','digest':'b'*64,'extentsZUp':[1,1,1]}]}
    packet={'queries':[{'id':'q','sourceObjectID':'chair','digest':'c'*64}], 'assets':[{'id':'chair-a:0','digest':'b'*64}],
            'layoutDigest':sha(canonical(source['layout'])),'photosDigest':sha(canonical(source['photos']))}
    features={'inputDigest':sha(canonical(packet)),'provider':'AppleVisionFeaturePrint','requestRevision':2,
        'rows':[{'queryID':'q','queryDigest':'c'*64,'status':'compared','distances':[{'assetViewID':'chair-a:0','distance':.3}]}]}
    return source,catalog,index,packet,features


class RetrievalTests(unittest.TestCase):
    def test_uniform_scale_does_not_change_aspect_score(self):
        self.assertEqual(aspect_penalty([2,2,2],[1,1,1]),0)
        self.assertGreater(aspect_penalty([2,1,4],[1,1,1]),0)
        with self.assertRaises(Failure):aspect_penalty([2,2,2],[0,1,1])

    def test_sample_asset_and_unverified_mobile_never_selected(self):
        args=sample();args[1]['chair-a'].update(approvalScope='current-room-sample-only',mobileBudgetVerified=False)
        result=rank(*args)['objects'][0]
        self.assertEqual(result['reason'],'no-approved-compatible-assets')
        self.assertIsNone(result['selectedAssetID'])
        self.assertIn('not-approved-for-general-rooms',result['candidates'][0]['exclusionReasons'])

    def test_even_general_assets_do_not_bypass_uncalibrated_visual_gate(self):
        args=sample();before=copy.deepcopy(args);result=rank(*args)
        self.assertFalse(result['automaticSelectionEnabled'])
        self.assertEqual(result['objects'][0]['reason'],'uncalibrated-retrieval')
        self.assertAlmostEqual(result['objects'][0]['candidates'][0]['visualDistance'],.3)
        self.assertEqual(args,before)

    def test_source_scope_and_category_are_hard_exclusions(self):
        asset=sample()[1]['chair-a'];asset['sourceScope']={'sourceObjectID':'another','structureRevision':'a'*64}
        self.assertIn('source-scope-mismatch',exclusions(asset,'chair','chair','a'*64))
        self.assertIn('category-mismatch',exclusions(asset,'bed','chair','a'*64))

    def test_stale_assets_and_forged_features_rejected(self):
        args=sample();args[0]['layout']['rooms'][0]['height']=5
        with self.assertRaises(Failure):rank(*args)
        args=sample();args[1]['chair-a']['sha256']='d'*64
        with self.assertRaises(Failure):rank(*args)
        args=sample();args[4]['inputDigest']='d'*64
        with self.assertRaises(Failure):rank(*args)
        for value in (True,-1,float('nan')):
            args=sample();args[4]['rows'][0]['distances'][0]['distance']=value
            with self.assertRaises(Failure):rank(*args)


if __name__=='__main__':unittest.main()
