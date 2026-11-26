"""Pinned, offline CLIP features. No provider API, download or asset adoption."""
import io
import json
import os
import time
from pathlib import Path
from contract import canonical,require,sha
from material_asset_matching import CLIP_REVISION,VISUAL_PROFILE


def compare(packets,read_image,model_directory,current=lambda:True):
    os.environ['HF_HUB_OFFLINE']='1';os.environ['TRANSFORMERS_OFFLINE']='1'
    os.environ['HF_HUB_DISABLE_TELEMETRY']='1'
    model_directory=Path(model_directory).resolve()
    receipt=json.loads((model_directory/'download-receipt.json').read_bytes())
    require(receipt['repository']=='openai/clip-vit-base-patch32' and receipt['revision']==CLIP_REVISION)
    names={'config.json','preprocessor_config.json','tokenizer_config.json','special_tokens_map.json',
           'vocab.json','merges.txt','pytorch_model.bin'}
    require({r['file'] for r in receipt['files']}==names and len(receipt['files'])==len(names))
    require(next(r['sha256'] for r in receipt['files'] if r['file']=='pytorch_model.bin')==
            'a63082132ba4f97a80bea76823f544493bffa8082296d62d71581a4feff1576f')
    for record in receipt['files']:
        path=model_directory/record['file'];require(path.is_file() and not path.is_symlink())
        data=path.read_bytes();require(len(data)==record['bytes'] and sha(data)==record['sha256'])
    import torch
    from PIL import Image
    from transformers import CLIPModel,CLIPProcessor
    torch.set_num_threads(2);torch.manual_seed(0);started=time.monotonic()
    processor=CLIPProcessor.from_pretrained(model_directory,local_files_only=True)
    model=CLIPModel.from_pretrained(model_directory,local_files_only=True).eval()
    keys=sorted({item['digest'] for p in packets for item in p['queries']+p['assets']})
    vectors={}
    with torch.inference_mode():
        for start in range(0,len(keys),4):
            require(current(),'本地检索已停止。');batch=keys[start:start+4];images=[]
            for value in batch:
                data=read_image(value);require(sha(data)==value)
                with Image.open(io.BytesIO(data)) as image:
                    require(image.mode=='RGB' and image.size==(384,384));images.append(image.copy())
            value=model.get_image_features(**processor(images=images,return_tensors='pt'))
            value=value/value.norm(dim=-1,keepdim=True)
            vectors.update(zip(batch,value))
    results=[]
    for packet in packets:
        rows=[]
        for query in packet['queries']:
            rows.append({'queryID':query['id'],'queryDigest':query['digest'],'status':'compared',
                'distances':[{'assetViewID':asset['id'],'distance':float(torch.linalg.vector_norm(vectors[query['digest']]-vectors[asset['digest']]))}
                             for asset in packet['assets'] if asset['treatment']==query['treatment']]})
        results.append({'provider':'LocalCLIP','modelRepository':receipt['repository'],'modelRevision':CLIP_REVISION,
            'modelReceiptDigest':sha(canonical(receipt)),'inputDigest':sha(canonical(packet)),
            'visualProfile':VISUAL_PROFILE,'distanceMetric':'normalised-embedding-L2','rows':rows,
            'networkCallsDuringInference':0,'assetSelectionAllowed':False})
    return results,{'images':len(keys),'seconds':time.monotonic()-started,'providerRequests':0,
                    'torchVersion':torch.__version__,'semanticIdentityVerified':False}
