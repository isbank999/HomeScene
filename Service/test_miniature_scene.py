import copy,io,json,tempfile,unittest,uuid
from pathlib import Path
from PIL import Image
from unittest.mock import Mock
from contract import Failure,sha,canonical
from test_generated_asset import fixture,encode
from test_scene_recipe import sample
from miniature_scene import scene_context,study_packet,independent_light_coordinate
from tripo_asset import prepare,submit


class MiniatureSceneTests(unittest.TestCase):
    def setUp(self):
        _,self.source,_,_=sample();self.room=self.source['layout']['rooms'][0]
    def test_composite_room_has_no_furniture_mesh_or_dimension_requirement(self):
        context=scene_context(self.source,scope='room',room_id=self.room['id'],reference_kind='room-miniature')
        doc,binary=fixture();packet=study_packet(self.source,context,encode(doc,binary))
        self.assertEqual(packet['roomIDs'],[self.room['id']])
        self.assertEqual(packet['asset']['meshes'],1)
        self.assertFalse(packet['requiresSeparateFurnitureMeshes']);self.assertFalse(packet['requiresOneToOneDimensions'])
        self.assertFalse(packet['adoptable']);self.assertFalse(packet['geometryAndLayoutFidelityVerified'])
    def test_home_binds_all_rooms_without_object_inventory(self):
        source=copy.deepcopy(self.source)
        for room in source['layout']['rooms']:room['sourceObjects']=[o for o in room['sourceObjects'] if o['kind']!='furniture']
        context=scene_context(source,scope='home',reference_kind='home-miniature')
        self.assertEqual(context['roomIDs'],[r['id'] for r in source['layout']['rooms']])
        self.assertTrue(context['completeRoomReference'])
    def test_corner_reference_cannot_claim_complete_room_or_whole_home(self):
        context=scene_context(self.source,scope='room',room_id=self.room['id'],reference_kind='corner-study')
        self.assertFalse(context['completeRoomReference'])
        with self.assertRaises(Failure):scene_context(self.source,scope='home',reference_kind='corner-study')
    def test_composite_home_preserves_two_room_ids_and_world_light_frame(self):
        source=copy.deepcopy(self.source);second=copy.deepcopy(source['layout']['rooms'][0]);second['id']=str(uuid.uuid4())
        for v in second['plan']['vertices']:v['x']+=5
        source['layout']['rooms'].append(second)
        context=scene_context(source,scope='home',reference_kind='home-miniature')
        self.assertEqual(len(context['roomIDs']),2)
        a=context['anchorYUp'];point=[a[0]+.5,a[1]+1,a[2]-.5]
        self.assertEqual(independent_light_coordinate(context,second['id'],point),[.5,.5,1])
    def test_foreign_room_or_changed_source_cannot_attach_scene(self):
        with self.assertRaises(Failure):scene_context(self.source,scope='room',room_id=str(uuid.uuid4()),reference_kind='room-miniature')
        context=scene_context(self.source,scope='room',room_id=self.room['id'],reference_kind='room-miniature')
        changed=copy.deepcopy(self.source);changed['layout']['rooms'][0]['plan']['vertices'][0]['x']+=.1
        doc,binary=fixture()
        with self.assertRaises(Failure):study_packet(changed,context,encode(doc,binary))
    def test_scene_does_not_require_source_furniture_ids(self):
        source=copy.deepcopy(self.source);source['layout']['rooms'][0]['sourceObjects']=[o for o in self.room['sourceObjects'] if o['kind']!='furniture']
        context=scene_context(source,scope='room',room_id=self.room['id'],reference_kind='room-miniature')
        doc,binary=fixture();self.assertEqual(study_packet(source,context,encode(doc,binary))['asset']['meshes'],1)
    def test_light_coordinate_survives_no_mesh_identity_and_rejects_foreign_room(self):
        c=scene_context(self.source,scope='room',room_id=self.room['id'],reference_kind='room-miniature');a=c['anchorYUp']
        self.assertEqual(independent_light_coordinate(c,self.room['id'],[a[0]+1,a[1]+2,a[2]+3]),[1,-3,2])
        with self.assertRaises(Failure):independent_light_coordinate(c,str(uuid.uuid4()),a)
    def test_nonfinite_footprint_and_repeated_room_identity_fail(self):
        source=copy.deepcopy(self.source);source['layout']['rooms'][0]['plan']['vertices'][0]['x']=float('nan')
        with self.assertRaises(Failure):scene_context(source,scope='home',reference_kind='home-miniature')
        source=copy.deepcopy(self.source);source['layout']['rooms'].append(copy.deepcopy(source['layout']['rooms'][0]))
        with self.assertRaises(Failure):scene_context(source,scope='home',reference_kind='home-miniature')
    def test_home_request_is_one_generation_not_one_request_per_furniture(self):
        image=io.BytesIO();Image.new('RGB',(320,320),'ivory').save(image,format='PNG')
        with tempfile.TemporaryDirectory() as folder:
            root=Path(folder)/'pilot'
            spec=prepare(root,image.getvalue(),room_id=None,source_id=self.source['layout']['id'],source_digest=self.source['inputDigest'],scope='developer-home-scene-pilot')
            self.assertEqual(spec['listedCredits'],30);self.assertEqual(spec['maximumGenerationCalls'],1)
            self.assertIsNone(spec['roomID']);self.assertEqual(json.loads((root/'state.json').read_text())['uploadAttempts'],0)
            client=Mock()
            with self.assertRaises(Failure):submit(root,client,{})
            client.upload.assert_not_called();client.create.assert_not_called()


if __name__=='__main__':unittest.main()
