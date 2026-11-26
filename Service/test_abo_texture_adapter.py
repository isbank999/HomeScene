import importlib.util
import io
import json
from pathlib import Path
import struct
import unittest
from PIL import Image

spec=importlib.util.spec_from_file_location('abo_adapter',Path(__file__).resolve().parents[1]/'Scripts/prepare-abo-blender-pilot.py')
adapter=importlib.util.module_from_spec(spec);spec.loader.exec_module(adapter)


def archive(document, binary):
    encoded=json.dumps(document).encode();encoded+=b' '*((-len(encoded))%4)
    binary+=b'\0'*((-len(binary))%4)
    return struct.pack('<4sII',b'glTF',2,28+len(encoded)+len(binary))+struct.pack('<I4s',len(encoded),b'JSON')+encoded+struct.pack('<I4s',len(binary),b'BIN\0')+binary


class AdapterTests(unittest.TestCase):
    def fixtures(self):
        image=io.BytesIO();Image.new('RGB',(4,4),(40,80,120)).save(image,format='WEBP',lossless=True)
        def doc(extension,mime,count):
            return {'asset':{'version':'2.0'},'buffers':[{'byteLength':count}],
                    'bufferViews':[{'buffer':0,'byteOffset':0,'byteLength':count}],
                    'images':[{'bufferView':0,'mimeType':mime}],
                    'textures':[{'extensions':{extension:{'source':0}},'sampler':0}],
                    'materials':[{'pbrMetallicRoughness':{'baseColorTexture':{'index':0}}}],
                    'samplers':[{}],'extensionsRequired':[extension],'extensionsUsed':[extension]}
        return archive(doc('KHR_texture_basisu','image/ktx2',4),b'GEOM'),archive(doc('EXT_texture_webp','image/webp',len(image.getvalue())),image.getvalue())

    def test_geometry_bytes_and_bindings_preserved(self):
        engine,web=self.fixtures();old,_=adapter.unpack(engine)
        result,binary=adapter.unpack(adapter.convert(engine,web))
        self.assertEqual(binary[:4],b'GEOM');self.assertEqual(result['materials'],old['materials'])
        self.assertEqual(result['images'][0]['mimeType'],'image/png')
        self.assertEqual(result['textures'][0]['source'],0)
        self.assertNotIn('KHR_texture_basisu',result['extensionsRequired'])

    def test_different_material_binding_refused(self):
        engine,web=self.fixtures();doc,binary=adapter.unpack(web)
        doc['materials'][0]['pbrMetallicRoughness']['baseColorTexture']['index']=1
        with self.assertRaises(ValueError):adapter.convert(engine,archive(doc,binary))


if __name__=='__main__':unittest.main()
