import base64,copy,io,json,struct,tempfile,unittest,uuid
from PIL import Image
from pathlib import Path
from unittest.mock import Mock
from contract import Failure,canonical,sha
from generated_asset import inspect_glb,study_packet
from tripo_asset import prepare,submit,poll,CREDITS
from test_scene_recipe import sample


def fixture():
    positions=struct.pack('<9f',0,0,0,1,0,0,0,1,0);uv=struct.pack('<6f',0,0,1,0,0,1)
    # A valid embedded PNG and real triangle/UVs; not an AI-generated fixture.
    image=base64.b64decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aDWQAAAAASUVORK5CYII=')
    binary=positions+uv+image;binary+=b'\0'*((-len(binary))%4)
    doc={'asset':{'version':'2.0'},'buffers':[{'byteLength':len(positions)+len(uv)+len(image)}],
       'bufferViews':[{'buffer':0,'byteOffset':0,'byteLength':len(positions)},{'buffer':0,'byteOffset':len(positions),'byteLength':len(uv)},{'buffer':0,'byteOffset':len(positions)+len(uv),'byteLength':len(image)}],
       'accessors':[{'bufferView':0,'componentType':5126,'count':3,'type':'VEC3'},{'bufferView':1,'componentType':5126,'count':3,'type':'VEC2'}],
       'images':[{'bufferView':2,'mimeType':'image/png'}],'textures':[{'source':0}],
       'materials':[{'pbrMetallicRoughness':{'baseColorTexture':{'index':0}}}],
       'meshes':[{'primitives':[{'attributes':{'POSITION':0,'TEXCOORD_0':1},'material':0}]}],
       'nodes':[{'mesh':0}],'scenes':[{'nodes':[0]}],'scene':0}
    return doc,binary


def encode(doc,binary):
    js=canonical(doc);js+=b' '*((-len(js))%4)
    return struct.pack('<4sII',b'glTF',2,28+len(js)+len(binary))+struct.pack('<I4s',len(js),b'JSON')+js+struct.pack('<I4s',len(binary),b'BIN\0')+binary


class GeneratedAssetTests(unittest.TestCase):
    def test_real_embedded_textured_triangle_is_recognized_but_not_visually_approved(self):
        doc,bin=fixture();result=inspect_glb(encode(doc,bin))
        self.assertEqual(result['trianglesBeforeInstanceExpansion'],1);self.assertEqual(result['embeddedImages'],1)
        self.assertFalse(result['visualAcceptance']);self.assertFalse(result['adoptable']);self.assertFalse(result['actualGeometryEvaluated'])
    def test_truncation_foreign_uri_or_missing_geometry_and_uv_do_not_become_assets(self):
        doc,bin=fixture()
        with self.assertRaises(Failure):inspect_glb(encode(doc,bin)[:-2])
        for change in ('image','buffer','uv','position','color'):
            d=copy.deepcopy(doc)
            if change=='image':d['images'][0]['uri']='https://untrusted/image.png'
            if change=='buffer':d['buffers'][0]['uri']='../../private.bin'
            if change=='uv':del d['meshes'][0]['primitives'][0]['attributes']['TEXCOORD_0']
            if change=='position':d['meshes'][0]['primitives'][0]['attributes']['POSITION']=999
            if change=='color':d['materials'][0]={}
            with self.assertRaises(Failure):inspect_glb(encode(d,bin))
    def test_solid_metal_part_does_not_need_unused_uv(self):
        doc,bin=fixture();doc['materials'].append({});doc['meshes'][0]['primitives'].append({'attributes':{'POSITION':0},'material':1})
        self.assertEqual(inspect_glb(encode(doc,bin))['trianglesBeforeInstanceExpansion'],2)
    def test_alternate_uv_and_supported_physical_material_are_accepted(self):
        doc,bin=fixture();attrs=doc['meshes'][0]['primitives'][0]['attributes'];attrs['TEXCOORD_1']=attrs.pop('TEXCOORD_0')
        doc['materials'][0]['pbrMetallicRoughness']['baseColorTexture']['texCoord']=1;doc['extensionsRequired']=['KHR_materials_clearcoat']
        self.assertEqual(inspect_glb(encode(doc,bin))['embeddedImages'],1)
    def test_accessor_cannot_claim_geometry_beyond_the_file(self):
        doc,bin=fixture();doc['accessors'][0]['count']=3000000
        with self.assertRaises(Failure):inspect_glb(encode(doc,bin))
    def test_cycle_nonfinite_or_unsupported_compression_is_rejected(self):
        doc,bin=fixture()
        for change in ('cycle','nan','decode'):
            d=copy.deepcopy(doc)
            if change=='cycle':d['nodes'][0]['children']=[0]
            if change=='nan':d['nodes'][0]['scale']=[1,float('inf'),1]
            if change=='decode':d['extensionsRequired']=['EXT_meshopt_compression']
            if change=='nan':
                # Use explicit JSON Infinity to exercise decoder rejection.
                js=json.dumps(d,separators=(',',':')).encode();js+=b' '*((-len(js))%4)
                data=struct.pack('<4sII',b'glTF',2,28+len(js)+len(bin))+struct.pack('<I4s',len(js),b'JSON')+js+struct.pack('<I4s',len(bin),b'BIN\0')+bin
            else:data=encode(d,bin)
            with self.assertRaises(Failure):inspect_glb(data)
    def test_study_keeps_source_anchor_and_does_not_force_generated_height(self):
        _,source,_,_=sample();doc,bin=fixture();room=source['layout']['rooms'][0];item=room['sourceObjects'][0]
        packet=study_packet(source,room['id'],item['id'],encode(doc,bin),canonical_yaw=90)
        self.assertEqual(packet['sourceTransformYUp'],item['transform']);self.assertEqual(packet['scalePolicy'],'uniform-fit-footprint')
        self.assertEqual(packet['heightPolicy'],'preserve-generated-proportions');self.assertFalse(packet['adoptable'])


class AssetPilotSubmissionTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.root=Path(self.temp.name)/'pilot'
        photo=io.BytesIO();Image.new('RGB',(320,320),'#A76E4C').save(photo,format='JPEG')
        self.spec=prepare(self.root,photo.getvalue(),room_id=str(uuid.uuid4()),source_id=str(uuid.uuid4()),source_digest='a'*64)
        self.client=Mock();self.client.upload.return_value='file_fixture';self.client.create.return_value='task_fixture'
        self.consent={'requestDigest':sha(canonical(self.spec)),'upload':True,'providerProcessing':True,'maximumCredits':CREDITS,'maximumGenerationCalls':1,'humanAuthorized':True}
    def tearDown(self):self.temp.cleanup()
    def test_preparation_makes_no_calls_and_poll_cannot_start_one(self):
        self.client.create.assert_not_called()
        with self.assertRaises(Failure):poll(self.root,self.client)
        self.client.create.assert_not_called();self.client.upload.assert_not_called()
    def test_only_one_explicit_submission_and_later_queries_reuse_same_task(self):
        state=submit(self.root,self.client,self.consent);self.assertEqual(state['taskID'],'task_fixture')
        with self.assertRaises(Failure):submit(self.root,self.client,self.consent)
        self.client.status.return_value={'task_id':'task_fixture','status':'running','progress':40}
        self.assertEqual(poll(self.root,self.client)['progress'],40)
        self.assertEqual(self.client.upload.call_count,1);self.assertEqual(self.client.create.call_count,1)
    def test_missing_changed_or_increased_consent_never_uploads(self):
        for c in ({},{**self.consent,'requestDigest':'b'*64},{**self.consent,'maximumGenerationCalls':2},{**self.consent,'humanAuthorized':False}):
            with self.assertRaises(Failure):submit(self.root,self.client,c)
        self.client.upload.assert_not_called();self.client.create.assert_not_called()
    def test_lost_generation_response_is_not_resent_after_restart(self):
        self.client.create.side_effect=TimeoutError('fixture')
        with self.assertRaises(TimeoutError):submit(self.root,self.client,self.consent)
        state=json.loads((self.root/'state.json').read_bytes());self.assertEqual(state['status'],'outcome_unknown');self.assertEqual(state['generationAttempts'],1)
        with self.assertRaises(Failure):submit(self.root,self.client,self.consent)
        self.assertEqual(self.client.create.call_count,1)
    def test_source_change_or_concurrent_submit_prevents_network(self):
        (self.root/'reference.jpg').write_bytes(b'\xff\xd8\xffchanged')
        with self.assertRaises(Failure):submit(self.root,self.client,self.consent)
        self.client.upload.assert_not_called()
        (self.root/'submit.lock').touch()
        with self.assertRaises(Failure):submit(self.root,self.client,self.consent)
        self.client.upload.assert_not_called()
    def test_expired_request_does_not_upload(self):
        spec={**self.spec,'expiresAt':0};(self.root/'request.json').write_bytes(canonical(spec))
        with self.assertRaises(Failure):submit(self.root,self.client,{**self.consent,'requestDigest':sha(canonical(spec))})
        self.client.upload.assert_not_called();self.client.create.assert_not_called()

if __name__=='__main__':unittest.main()
