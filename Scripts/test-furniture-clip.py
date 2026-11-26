#!/usr/bin/env python3
"""Offline CLIP comparison with fixed material/part hypotheses.

Hypothesis scores are model estimates. They do not verify object visibility or
measured parts, and this experiment cannot adopt assets in HomeScene.
"""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import re
import time

os.environ['HF_HUB_OFFLINE'] = '1'
os.environ['TRANSFORMERS_OFFLINE'] = '1'

import torch
from PIL import Image
from transformers import CLIPModel, CLIPProcessor


GROUPS = {
    'chair': {
        'material': ['leather upholstery', 'mesh fabric', 'woven fabric upholstery', 'wood', 'plastic'],
        'arms': ['armrests', 'no armrests'],
        'base': ['a swivel base with wheels', 'four fixed legs', 'a pedestal base without wheels'],
        'back': ['a high back with a headrest', 'a medium height back', 'a low back'],
    },
    'storage': {
        'form': ['a tall wardrobe', 'a low sideboard cabinet', 'a wall mounted hanging cabinet', 'an open bookshelf', 'a coat rack panel'],
        'front': ['solid wooden doors', 'glass doors', 'open shelves without doors', 'drawers'],
    },
    'table': {
        'base': ['four fixed legs', 'a pedestal base', 'storage cabinets underneath'],
        'top': ['a wooden top', 'a glass top', 'a metal top', 'a stone top'],
    },
}


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':'), ensure_ascii=False).encode()


def sha(data):
    return hashlib.sha256(data).hexdigest()


def catalogue_materials(catalog):
    result = {}
    for identifier, asset in catalog.items():
        if asset['categories'] != ['chair']:
            continue
        title = asset.get('title','')
        leather = bool(re.search(r'\bleather\b',title,re.I))
        mesh = bool(re.search(r'\bmesh\b',title,re.I))
        if leather == mesh:
            continue
        result[identifier] = {'hypothesis':'leather upholstery' if leather else 'mesh fabric',
                              'basis':'explicit-source-catalogue-title','sourceText':title}
    return result


def run(root, model_directory, output, catalog_path=None):
    output.mkdir(exist_ok=False)
    packet_bytes = (root/'features-input.json').read_bytes()
    packet = json.loads(packet_bytes)
    protocol = json.loads((root/'protocol.json').read_bytes())
    assert sha(canonical(protocol)) == packet['protocolDigest']
    categories = {case['queryID']:case['category'] for case in protocol['cases']}
    stated_materials = catalogue_materials(json.loads(catalog_path.read_bytes())) if catalog_path else {}
    for view in packet['assets']:
        categories[view['id']] = protocol['assetCategories'][protocol['assetMap'][view['id']]]
    frozen = {'groups':GROUPS, 'minimumCosineMargin':.03, 'penaltyPerConflict':.30,
              'inputDigest':sha(packet_bytes), 'protocolDigest':packet['protocolDigest'],
              'catalogueMaterialStatements':stated_materials,
              'model':json.loads((model_directory/'download-receipt.json').read_bytes())}
    (output/'protocol.json').write_bytes(canonical(frozen))
    torch.set_num_threads(2)
    torch.manual_seed(0)
    started = time.monotonic()
    processor = CLIPProcessor.from_pretrained(model_directory, local_files_only=True)
    model = CLIPModel.from_pretrained(model_directory, local_files_only=True).eval()
    text_features = {}
    with torch.inference_mode():
        for category, groups in GROUPS.items():
            noun = 'cabinet' if category=='storage' else category
            for name, labels in groups.items():
                descriptions = [f'a photo of a {noun} with {label}' for label in labels]
                inputs = processor(text=descriptions, return_tensors='pt', padding=True)
                embedding = model.get_text_features(**inputs)
                text_features[(category,name)] = embedding / embedding.norm(dim=-1,keepdim=True)
        records = packet['queries'] + packet['assets']
        vectors = {}
        for start in range(0,len(records),4):
            batch = records[start:start+4]
            images = []
            for record in batch:
                data = Path(record['path']).read_bytes()
                assert sha(data)==record['digest']
                with Image.open(record['path']) as image:
                    images.append(image.convert('RGB'))
            values = processor(images=images,return_tensors='pt')
            embedding = model.get_image_features(**values)
            embedding = embedding / embedding.norm(dim=-1,keepdim=True)
            vectors.update({record['id']:feature for record,feature in zip(batch,embedding)})
            print('Encoded',min(start+4,len(records)),'of',len(records),flush=True)
    properties = {}
    for identifier, vector in vectors.items():
        category = categories[identifier]
        properties[identifier] = {}
        for group, labels in GROUPS.get(category,{}).items():
            similarities = (text_features[(category,group)] @ vector).tolist()
            ranked = sorted(zip(similarities,labels),reverse=True)
            margin = ranked[0][0]-ranked[1][0]
            properties[identifier][group] = {'hypothesis':ranked[0][1], 'cosineMargin':margin,
                'usableForExperiment':margin>=.03, 'scores':dict(zip(labels,similarities)),
                'verifiedPhysicalProperty':False}
    baseline_rows = []
    constrained_rows = []
    conflicts = []
    for query in packet['queries']:
        plain = []
        constrained = []
        for asset in packet['assets']:
            qid,aid = query['id'],asset['id']
            distance = float(torch.linalg.vector_norm(vectors[qid]-vectors[aid]))
            disagreement = []
            if categories[qid]==categories[aid]:
                for group,left in properties[qid].items():
                    right = properties[aid][group]
                    if left['usableForExperiment'] and right['usableForExperiment'] and left['hypothesis']!=right['hypothesis']:
                        disagreement.append(group)
                asset_id = protocol['assetMap'][aid]
                statement = stated_materials.get(asset_id)
                material = properties[qid].get('material')
                if statement and material and material['usableForExperiment']:
                    disagreement = [g for g in disagreement if g!='material']
                    if material['hypothesis']!=statement['hypothesis']:
                        disagreement.append('catalogue-material')
            plain.append({'assetViewID':aid,'distance':distance})
            constrained.append({'assetViewID':aid,'distance':distance+.30*len(disagreement)})
            if disagreement:
                conflicts.append({'queryID':qid,'assetViewID':aid,'groups':disagreement})
        common = {'queryID':query['id'],'queryDigest':query['digest'],'status':'compared'}
        baseline_rows.append({**common,'distances':plain})
        constrained_rows.append({**common,'distances':constrained})
    common = {'version':1,'provider':'LocalCLIP','inputDigest':sha(packet_bytes),
              'failedAssetViews':[],'seconds':time.monotonic()-started,'networkCallsDuringInference':0,
              'unseenHomesTested':False,'assetSelectionAllowed':False}
    (output/'baseline-features.json').write_bytes(canonical({**common,'rows':baseline_rows}))
    (output/'constrained-features.json').write_bytes(canonical({**common,'rows':constrained_rows}))
    (output/'properties.json').write_bytes(canonical(properties))
    (output/'conflicts.json').write_bytes(canonical(conflicts))
    print(json.dumps({'images':len(vectors),'conflictingPairs':len(conflicts),'seconds':common['seconds']}))


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    for key in ('root','model','output'):
        parser.add_argument('--'+key,type=Path,required=True)
    parser.add_argument('--catalog',type=Path)
    args=parser.parse_args()
    run(args.root,args.model,args.output,args.catalog)
