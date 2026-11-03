import copy
import io
import json
import base64
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from PIL import Image,ImageDraw
from contract import Failure,sha
from photo_selection import bundle,select,VERSION
from provider import OpenAIProvider
from test_service import fixture,FixtureProvider
from contract import validate_submission
import appearance_atlas as atlas
import source_context


class PhotoSelectionTests(unittest.TestCase):
    def album(self,count):
        photos=[];images={}
        for index in range(count):
            image=Image.new('RGB',(120,160),(30+index*13,180-index*8,50+index*9))
            ImageDraw.Draw(image).rectangle((index*3,15,index*3+30,120),fill='white')
            output=io.BytesIO();image.save(output,format='JPEG');data=output.getvalue();key=f'photo-{index:03}'
            photos.append({'id':key,'digest':sha(data),'pose':None});images[key]=data
        return photos,images

    def test_album_keeps_every_source_but_bounds_reference_image_count(self):
        photos,images=self.album(11);original=copy.deepcopy(photos)
        chosen,overview,proof=bundle(photos,lambda p:images[p['id']])
        self.assertLessEqual(len(chosen),7);self.assertEqual(proof['referenceImageCount'],len(chosen)+1)
        self.assertEqual({p['id'] for p in overview['photos']},{p['id'] for p in photos})
        self.assertEqual(proof['overviewPhotoIDs'],[p['id'] for p in photos]);self.assertFalse(proof['completeCoverageVerified'])
        self.assertEqual(proof['overviewDigest'],sha(overview['data']));self.assertEqual(proof['version'],VERSION)
        with Image.open(io.BytesIO(overview['data'])) as image:self.assertLessEqual(max(image.size),4096)
        self.assertEqual(photos,original)

    def test_visual_selection_is_deterministic_and_not_an_input_order_prefix(self):
        photos,images=self.album(11);load=lambda p:images[p['id']]
        a,pa=select(photos,load);b,pb=select(list(reversed(photos)),load)
        self.assertEqual(a,b);self.assertEqual(pa,pb)
        self.assertNotEqual({p['id'] for p in a},{p['id'] for p in photos[:8]})
        self.assertEqual(pa['positionedPhotoCount'],0);self.assertTrue(all(p['pose'] is None for p in a))

    def test_duplicates_do_not_fill_detail_slots_and_changed_sources_fail(self):
        photos,images=self.album(1);same=[{**photos[0],'id':f'copy-{i}'} for i in range(10)]
        chosen,proof=select(same,lambda _:images[photos[0]['id']])
        self.assertEqual(len(chosen),1);self.assertFalse(proof['completeCoverageVerified'])
        with self.assertRaises(Failure):select(photos,lambda _:b'changed-photo')

    def test_real_positions_are_used_without_inventing_unpositioned_poses(self):
        photos,images=self.album(1);data=images[photos[0]['id']];views=[]
        for index,x in enumerate([0,.01,.02,3,6,9]):
            transform=[1,0,0,0,0,1,0,0,0,0,1,0,x,1,0,1]
            views.append({**photos[0],'id':str(index),'pose':{'transform':transform,'displayRotation':0}})
        selected,_=select(views,lambda _:data,limit=3)
        self.assertGreaterEqual(max(p['pose']['transform'][12] for p in selected),3)
        self.assertEqual(len(selected),3)

    def test_small_albums_need_no_overview_and_keep_all_distinct_sources(self):
        photos,images=self.album(4);chosen,overview,proof=bundle(photos,lambda p:images[p['id']])
        self.assertIsNone(overview);self.assertEqual(len(chosen),4);self.assertEqual(proof['overviewPhotoIDs'],[])

    def test_provider_payload_includes_album_source_map_without_more_reference_images(self):
        photos,images=self.album(11);chosen,overview,_=bundle(photos,lambda p:images[p['id']]);references=[(p,images[p['id']]) for p in chosen]
        room=validate_submission(fixture()[0])[0]['rooms'][0]
        appearance=FixtureProvider().analyze(room,references,lambda _:None)[0]
        completed={'status':'completed','output':[{'content':[{'type':'output_text','text':json.dumps(appearance)}]}]}
        with tempfile.TemporaryDirectory() as directory:
            style=Path(directory)/'style.png';Image.new('RGB',(32,32),'white').save(style)
            provider=OpenAIProvider({'HOMESCENE_GENERATION_POLICY':'room_atlas_pilot','HOMESCENE_STYLE_REFERENCE':str(style)})
            with patch.object(provider,'request',return_value=completed) as request:
                provider.analyze(room,references,lambda _:None,overview)
                payload=request.call_args.args[1];content=payload['input'][0]['content']
                # Up to eight residential references plus one source position guide.
                self.assertLessEqual(sum(c['type']=='input_image' for c in content),9)
                self.assertIn(base64.b64encode(overview['data']).decode(),json.dumps(payload))
                for photo in photos:self.assertIn(photo['id'],json.dumps(payload))
            guide,spec=atlas.guide(atlas.furniture(room),appearance)
            spec['sourceContext']=source_context.context(room);spec['sourceContextGuide']=source_context.diagram(room,spec['sourceContext'])
            returned={'data':[{'b64_json':base64.b64encode(style.read_bytes()).decode()}]}
            with patch.object(provider,'request',return_value=returned) as request:
                provider.atlas_image(atlas.furniture(room),appearance,references,guide,spec,lambda _:None,overview)
                payload=request.call_args.args[1];self.assertLessEqual(len(payload['images']),10)
                self.assertTrue(payload['images'][-1]['image_url'].endswith(base64.b64encode(overview['data']).decode()))
                self.assertIn('Photo',payload['prompt'])
                self.assertIn('ONE CAMERA FOR THE ENTIRE SHEET: orthographic vertical overhead',payload['prompt'])
                self.assertNotIn('flat orthographic front elevation',payload['prompt'])
            # The alternative front-plane request contains no overhead directive.
            front_appearance=copy.deepcopy(appearance)
            front_appearance['objects'][0]['representation']['kind']='wall_facade'
            front_guide,front_spec=atlas.guide(atlas.furniture(room),front_appearance)
            front_spec['sourceContext']=spec['sourceContext']
            with patch.object(provider,'request',return_value=returned) as request:
                provider.atlas_image(atlas.furniture(room),front_appearance,references,front_guide,front_spec,lambda _:None,overview)
                prompt=request.call_args.args[1]['prompt']
                self.assertIn('ONE CAMERA FOR THE ENTIRE SHEET: flat orthographic front elevation',prompt)
                self.assertNotIn('looking straight DOWN',prompt)
