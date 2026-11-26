#!/usr/bin/env python3
"""Combine ABO plain geometry with matching WebP-tier textures as PNG.

Both variants must have identical material/sampler bindings and texture source
indices. Geometry bytes remain untouched. Output is an isolated pilot asset.
"""
import io
import json
import struct
import urllib.request
from pathlib import Path
import sys
import hashlib
from PIL import Image


def unpack(data):
    magic,version,total=struct.unpack_from('<4sII',data)
    if magic!=b'glTF' or version!=2 or total!=len(data):raise ValueError('Invalid GLB')
    size,kind=struct.unpack_from('<I4s',data,12)
    if kind!=b'JSON':raise ValueError('Missing JSON')
    document=json.loads(data[20:20+size]);offset=20+size
    count,kind=struct.unpack_from('<I4s',data,offset)
    if kind!=b'BIN\0' or offset+8+count!=len(data):raise ValueError('Missing BIN')
    return document,data[offset+8:]


def convert(engine,web):
    doc,binary=unpack(engine);reference,web_binary=unpack(web)
    if doc.get('materials')!=reference.get('materials') or doc.get('samplers')!=reference.get('samplers'):
        raise ValueError('Material bindings differ between tiers')
    if len(doc['textures'])!=len(reference['textures']):raise ValueError('Texture count differs')
    for a,b in zip(doc['textures'],reference['textures']):
        original=a['extensions']['KHR_texture_basisu']['source'];source=b['extensions']['EXT_texture_webp']['source']
        if original!=source or a.get('sampler')!=b.get('sampler'):raise ValueError('Texture source differs')
        a.pop('extensions');a['source']=source
    if len(doc['images'])!=len(reference['images']):raise ValueError('Image count differs')
    original_bytes=binary
    for index,image in enumerate(reference['images']):
        view=reference['bufferViews'][image['bufferView']]
        if view.get('buffer',0)!=0 or image['mimeType']!='image/webp':raise ValueError('Unsupported reference image')
        start=view.get('byteOffset',0);raw=web_binary[start:start+view['byteLength']]
        with Image.open(io.BytesIO(raw)) as decoded:
            if max(decoded.size)>8192:raise ValueError('Texture too large')
            out=io.BytesIO();decoded.save(out,format='PNG');png=out.getvalue()
        binary+=b'\0'*((-len(binary))%4);offset=len(binary);binary+=png
        doc['bufferViews'].append({'buffer':0,'byteOffset':offset,'byteLength':len(png)})
        doc['images'][index]={'mimeType':'image/png','bufferView':len(doc['bufferViews'])-1}
    for field in ('extensionsUsed','extensionsRequired'):
        if field in doc:doc[field]=[x for x in doc[field] if x!='KHR_texture_basisu']
    doc['buffers'][0]['byteLength']=len(binary)
    encoded=json.dumps(doc,separators=(',',':')).encode();encoded+=b' '*((-len(encoded))%4)
    binary+=b'\0'*((-len(binary))%4)
    result=struct.pack('<4sII',b'glTF',2,28+len(encoded)+len(binary))+struct.pack('<I4s',len(encoded),b'JSON')+encoded+struct.pack('<I4s',len(binary),b'BIN\0')+binary
    if binary[:len(original_bytes)]!=original_bytes:raise ValueError('Geometry data changed')
    return result


if __name__=='__main__':
    root=Path(sys.argv[1]);rows=json.loads((root/'selected.json').read_bytes());out=root/'adapted-input';out.mkdir(exist_ok=False)
    result=[]
    for row in rows:
        web=root/(row['id']+'-web.glb')
        if not web.exists():
            url='https://huggingface.co/datasets/codepawl/abo-glb/resolve/'+row['sourceRevision']+'/'+row['file']
            with urllib.request.urlopen(url,timeout=40) as stream:data=stream.read(12_000_001)
            if len(data)>12_000_000:raise ValueError('Download exceeds pilot budget')
            web.write_bytes(data)
        converted=convert((root/(row['id']+'.glb')).read_bytes(),web.read_bytes())
        (out/(row['id']+'.glb')).write_bytes(converted)
        result.append({**row,'sha256':hashlib.sha256(converted).hexdigest(),'originalEngineSHA256':row['sha256'],
                       'webTierSHA256':hashlib.sha256(web.read_bytes()).hexdigest(),'adaptation':'same-asset-webp-to-png'})
    (out/'selected.json').write_text(json.dumps(result,indent=2))
    print('Adapted',len(result),'assets; original geometry buffers preserved')
