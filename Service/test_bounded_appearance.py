import copy
import unittest
from contract import Failure
from bounded_appearance import bind_selection, freeze_task, verify_task, VERSION
from contract import sha


class BoundedAppearanceTests(unittest.TestCase):
    def setUp(self):
        self.source = [{'id': 'chair', 'kind': 'furniture', 'category': 'chair',
                        'dimensions': [.7, 1.1, .8], 'transform': list(range(16))}]
        self.catalog = {'leather-chair': {'revision': '1', 'sha256': 'b' * 64,
                        'categories': ['chair'], 'finishSlots': {'seat': ['leather']},
                        'fitPolicy': {'scale': 'uniform', 'anchor': 'source-floor'}}}
        self.selection = {'version': VERSION, 'structureRevision': 'a' * 64,
                          'objects': [{'sourceObjectID': 'chair', 'assetID': 'leather-chair',
                                       'assetRevision': '1', 'evidencePhotoIDs': ['photo'],
                                       'finishes': {'seat': {'color': '#A36532', 'material': 'leather'}}}]}

    def bind(self):
        return bind_selection(self.selection, structure_revision='a' * 64,
                              source_objects=self.source, catalog=self.catalog, photo_ids=['photo'])

    def test_geometry_is_bound_from_source_and_detached(self):
        value = self.bind()
        self.assertEqual(value['objects'][0]['transform'], self.source[0]['transform'])
        value['objects'][0]['transform'][0] = 999
        self.assertEqual(self.source[0]['transform'][0], 0)

    def test_rejects_geometry_and_executable_fields(self):
        for field in ['walls', 'camera', 'transform', 'dimensions', 'script', 'roomID']:
            with self.subTest(field=field):
                self.selection['objects'][0][field] = []
                with self.assertRaises(Failure): self.bind()
                del self.selection['objects'][0][field]

    def test_rejects_changed_structure_and_asset_revision(self):
        self.selection['structureRevision'] = 'c' * 64
        with self.assertRaises(Failure): self.bind()
        self.selection['structureRevision'] = 'a' * 64
        self.selection['objects'][0]['assetRevision'] = '2'
        with self.assertRaises(Failure): self.bind()

    def test_rejects_cross_category_and_structure_targets(self):
        self.source[0]['category'] = 'bed'
        with self.assertRaises(Failure): self.bind()
        self.source[0]['category'] = 'chair'
        self.source[0]['kind'] = 'wall'
        with self.assertRaises(Failure): self.bind()

    def test_rejects_unknown_duplicate_objects_assets_photos(self):
        original = copy.deepcopy(self.selection)
        for field, value in [('sourceObjectID', 'unknown'), ('assetID', 'unknown'),
                             ('evidencePhotoIDs', ['other-room']), ('evidencePhotoIDs', [])]:
            self.selection = copy.deepcopy(original)
            self.selection['objects'][0][field] = value
            with self.assertRaises(Failure): self.bind()
        self.selection = original
        self.selection['objects'].append(copy.deepcopy(self.selection['objects'][0]))
        with self.assertRaises(Failure): self.bind()

    def test_rejects_unknown_material_slots_and_attributes(self):
        self.selection['objects'][0]['finishes']['seat']['roughness'] = .2
        with self.assertRaises(Failure): self.bind()
        del self.selection['objects'][0]['finishes']['seat']['roughness']
        self.selection['objects'][0]['finishes']['seat']['material'] = 'glass'
        with self.assertRaises(Failure): self.bind()

    def test_empty_selection_retains_scene_and_is_deterministic(self):
        self.selection['objects'] = []
        self.assertEqual(self.bind()['unselectedPolicy'], 'retain-original')
        self.assertEqual(self.bind()['bindingDigest'], self.bind()['bindingDigest'])

    def test_scoped_builtin_cannot_be_used_in_another_structure(self):
        self.catalog['leather-chair']['sourceScope']={'sourceObjectID':'chair','structureRevision':'a'*64}
        self.bind()
        self.catalog['leather-chair']['sourceScope']['structureRevision']='b'*64
        with self.assertRaises(Failure):self.bind()

    def test_task_snapshot_rejects_changed_material_catalog_and_bytes(self):
        asset = b'fixture-asset'
        self.catalog['leather-chair']['sha256'] = sha(asset)
        context = dict(structure_revision='a'*64, source_objects=self.source,
                       catalog=self.catalog, photo_ids=['photo'], assets={'leather-chair':asset})
        snapshot = freeze_task(self.selection, **context)
        self.assertEqual(verify_task(snapshot, **context), snapshot)
        tampered = copy.deepcopy(snapshot)
        tampered['selection']['objects'][0]['finishes']['seat']['color'] = '#000000'
        with self.assertRaises(Failure): verify_task(tampered, **context)
        self.catalog['leather-chair']['finishBindings'] = {'seat':['NewMaterial']}
        with self.assertRaises(Failure): verify_task(snapshot, **context)
        del self.catalog['leather-chair']['finishBindings']
        context['assets'] = {'leather-chair': b'changed'}
        with self.assertRaises(Failure): verify_task(snapshot, **context)


if __name__ == '__main__':
    unittest.main()
