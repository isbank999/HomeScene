import json
import tempfile
import unittest
from pathlib import Path
from contract import Failure,sha,canonical
from bounded_library import prepare_selection
from bounded_appearance import VERSION


class LibraryTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.addCleanup(self.temp.cleanup)
        self.root=Path(self.temp.name);(self.root/'Models').mkdir()
        self.data=b'glTFtest-fixture';self.digest=sha(self.data)
        self.path=self.root/'Models'/(self.digest+'.glb');self.path.write_bytes(self.data)
        self.catalog={'chair':{'sha256':self.digest,'revision':'1','categories':['chair'],
                              'finishSlots':{},'fitPolicy':{'assetYawRadians':0}}}
        (self.root/'bounded-catalog-v1.json').write_text(json.dumps(self.catalog))
        self.source={'layout':{'rooms':[{'sourceObjects':[{'id':'source','kind':'furniture','category':'chair',
                          'dimensions':[1,1,1],'transform':list(range(16))}]}]},'photos':[{'id':'photo'}]}
        self.selection={'version':VERSION,'structureRevision':sha(canonical(self.source['layout'])),'objects':[
            {'sourceObjectID':'source','assetID':'chair','assetRevision':'1','evidencePhotoIDs':['photo'],'finishes':{}}]}

    def prepare(self):return prepare_selection(self.source,self.selection,library=self.root)

    def test_prepares_registered_content_and_detaches_selection(self):
        result=self.prepare();self.assertEqual(result['snapshot']['assets']['chair']['sha256'],self.digest)
        result['payload']['selection']['objects'].clear()
        self.assertEqual(len(self.selection['objects']),1)

    def test_changed_bytes_or_missing_asset_fails(self):
        self.path.write_bytes(b'glTFchanged')
        with self.assertRaises(Failure):self.prepare()
        self.path.unlink()
        with self.assertRaises(Failure):self.prepare()

    def test_unregistered_path_like_id_fails(self):
        self.selection['objects'][0]['assetID']='../../private'
        with self.assertRaises(Failure):self.prepare()

    def test_symlink_asset_fails_even_if_bytes_match(self):
        target=self.root/'other.glb';target.write_bytes(self.data)
        self.path.unlink();self.path.symlink_to(target)
        with self.assertRaises(Failure):self.prepare()


if __name__=='__main__':unittest.main()
