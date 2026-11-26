import copy,unittest
from contract import Failure,canonical,sha
from test_furniture_photo_evidence import fixture
from furniture_reference_semantics import summarize


def sample():
    source,obj=fixture();p=source['photos'][0];q=copy.deepcopy(p);q['id']='second';q['digest']='c'*64;q['pose']['transform'][12]=1.5;source['photos'].append(q)
    report={'layoutDigest':sha(canonical(source['layout'])),'photosDigest':sha(canonical(source['photos'])),
            'objects':[{'sourceObjectID':obj['id'],'referenceProposal':{'selected':[{'photoID':p['id']},{'photoID':q['id']}]}}]}
    packet={'reportDigest':sha(canonical(report)),'items':[{'sourceObjectID':obj['id'],'photoID':v['id'],'photoDigest':v['digest'],'cropDigest':'a'*64} for v in (p,q)]}
    observed={'reportDigest':packet['reportDigest'],'provider':'AppleVision','requestRevision':2,
              'observations':[{**v,'status':'classified','labels':[{'identifier':'chair','confidence':.8}]} for v in packet['items']]}
    return source,report,packet,observed


class SemanticsTests(unittest.TestCase):
    def test_two_views_corroborate_category_not_instance_or_visibility(self):
        args=sample();before=copy.deepcopy(args);result=summarize(*args)
        self.assertEqual(result['objects'][0]['status'],'category-corroborated')
        self.assertFalse(result['assetSelectionAllowed']);self.assertFalse(result['objects'][0]['instanceIdentityVerified'])
        self.assertFalse(result['objects'][0]['visibilityVerified']);self.assertEqual(args,before)

    def test_one_view_and_unavailable_do_not_corroborate(self):
        args=sample();args[3]['observations'][1].update(status='unavailable',labels=[])
        self.assertEqual(summarize(*args)['objects'][0]['status'],'insufficient-category-evidence')

    def test_conflict_wins_and_unknown_labels_not_substring_matched(self):
        args=sample();args[3]['observations'][1]['labels']=[{'identifier':'bed','confidence':.9}]
        self.assertEqual(summarize(*args)['objects'][0]['status'],'conflicting-evidence')
        for v in args[3]['observations']:v['labels']=[{'identifier':'wheelchair','confidence':.99}]
        self.assertEqual(summarize(*args)['objects'][0]['status'],'insufficient-category-evidence')

    def test_stale_and_forged_observations_rejected(self):
        for key,value in [('reportDigest','wrong'),('provider','other'),('requestRevision',1)]:
            args=sample();args[3][key]=value
            with self.assertRaises(Failure):summarize(*args)
        for key,value in [('photoDigest','e'*64),('cropDigest','e'*64),('photoID','foreign')]:
            args=sample();args[3]['observations'][0][key]=value
            with self.assertRaises(Failure):summarize(*args)

    def test_missing_duplicate_and_invalid_labels_rejected(self):
        args=sample();args[3]['observations'].pop()
        with self.assertRaises(Failure):summarize(*args)
        args=sample();args[3]['observations'].append(args[3]['observations'][0])
        with self.assertRaises(Failure):summarize(*args)
        for value in (True,-1,1.1,float('nan')):
            args=sample();args[3]['observations'][0]['labels'][0]['confidence']=value
            with self.assertRaises(Failure):summarize(*args)

    def test_changed_source_and_repeated_view_do_not_count(self):
        args=sample();args[0]['layout']['rooms'][0]['height']=5
        with self.assertRaises(Failure):summarize(*args)
        args=sample();args[0]['photos'][1]['pose']['transform'][12]=0
        args[1]['photosDigest']=sha(canonical(args[0]['photos']))
        args[2]['reportDigest']=args[3]['reportDigest']=sha(canonical(args[1]))
        with self.assertRaises(Failure):summarize(*args)


if __name__=='__main__':unittest.main()
