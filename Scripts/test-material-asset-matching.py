#!/usr/bin/env python3
"""Offline material-to-asset experiment. Never modifies a room or calls an API."""
import argparse
import hashlib
import json
import os
import shutil
import sys
import time
from pathlib import Path
os.environ['HF_HUB_OFFLINE']='1'
os.environ['TRANSFORMERS_OFFLINE']='1'
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'Service'))
from contract import canonical,require,sha
from material_asset_matching import build,rank,CLIP_REVISION,VISUAL_PROFILE
from furniture_asset_retrieval import shortlist_standard_recipes


def write(path,value):
    path.parent.mkdir(parents=True,exist_ok=True);path.write_bytes(canonical(value))


def run(args):
    output=args.output.resolve();output.mkdir(parents=True,exist_ok=False)
    frozen=output/'source-material';frozen.mkdir()
    manifest=json.loads((args.material_root/'profile-manifest.json').read_bytes())
    old_index=json.loads((args.material_root/'asset-index.json').read_bytes());source_index={}
    for value,entry in old_index.items():
        src=(args.material_root/entry['path']).resolve();require(src.is_relative_to(args.material_root.resolve()))
        data=src.read_bytes();require(sha(data)==value)
        target=frozen/entry['path'];target.parent.mkdir(exist_ok=True);target.write_bytes(data)
        source_index[value]=dict(entry)
    # Full masks are immutable artifacts from earlier automatic segmentation,
    # not the accessory-excluded masks used to extract colours.
    masks={}
    for root in args.foreground_root:
        for path in sorted(root.rglob('foreground-mask.png')):
            data=path.read_bytes();value=sha(data);masks[value]=data
    rooms=[]
    for record in manifest['rooms']:
        p=json.loads((args.material_root/record['path']).read_bytes())
        require(sha(canonical(p))==record['profileDigest'])
        for obj in p['objects']:
            if obj['kind']!='furniture':continue
            for view in obj['observations']:
                evidence=json.loads((frozen/source_index[view['evidenceDigest']]['path']).read_bytes())
                value=evidence['proposal']['artifactDigests']['foreground-mask.png']
                if value in source_index:
                    data=(frozen/source_index[value]['path']).read_bytes();require(sha(data)==value)
                else:
                    require(value in masks,'缺少原先冻结的完整前景。')
                    target=frozen/'assets'/(value+'.png');target.write_bytes(masks[value])
                    source_index[value]={'path':str(target.relative_to(frozen)),'bytes':len(masks[value])}
        (frozen/record['path']).write_bytes((args.material_root/record['path']).read_bytes())
        src=args.material_root/record['sourceScanPath'];dst=frozen/record['sourceScanPath'];dst.parent.mkdir(exist_ok=True)
        require(sha(src.read_bytes())==record['sourceScanDigest']);shutil.copyfile(src,dst)
        rooms.append((record,p))
    write(frozen/'asset-index.json',source_index);write(frozen/'profile-manifest.json',manifest)
    cat_bytes=(args.library/'bounded-catalog-v1.json').read_bytes();catalog=json.loads(cat_bytes)
    (output/'catalog.json').write_bytes(cat_bytes)
    model_dir=output/'models';model_dir.mkdir()
    for asset in catalog.values():
        data=(args.library/'Models'/(asset['sha256']+'.glb')).read_bytes();require(sha(data)==asset['sha256'])
        (model_dir/(asset['sha256']+'.glb')).write_bytes(data)
    index=json.loads((args.views/'index.json').read_bytes());view_dir=output/'asset-views';view_dir.mkdir()
    for view in index['views']:
        src=(args.views/view['file']).resolve();require(src.is_relative_to(args.views.resolve()))
        data=src.read_bytes();require(sha(data)==view['digest'])
        (view_dir/view['file']).write_bytes(data)
    write(view_dir/'index.json',index)
    def reader(value):
        entry=source_index[value];path=(frozen/entry['path']).resolve()
        require(path.is_relative_to(frozen));data=path.read_bytes();require(sha(data)==value);return data
    packets=[];image_dir=output/'images';image_dir.mkdir()
    for n,(record,profile) in enumerate(rooms,1):
        packet,images=build(profile,profile['sourceGeometry'],record['profileDigest'],reader,cat_bytes,index,
            lambda v:(view_dir/v['file']).read_bytes(),lambda value:(model_dir/(value+'.glb')).read_bytes())
        for value,data in images.items():(image_dir/(value+'.png')).write_bytes(data)
        write(output/f'room-{n}-packet.json',packet);packets.append(packet)
        print('Prepared room',n,'observations',len(packet['observations']),'queries',len(packet['queries']),flush=True)
    frozen_protocol={'version':'HS-MATERIAL-ASSET-007','roomPacketDigests':[sha(canonical(p)) for p in packets],
        'modelRevision':CLIP_REVISION,'visualProfile':VISUAL_PROFILE,
        'shapeWeight':1,'aspectWeight':.25,'colourWeight':0,'unseenRooms':False,
        'acceptedMatchThreshold':None,'automaticAdoption':False,'sceneReplacements':0,
        'materialApplications':0,'externalInferenceCalls':0,'manualAssetIDs':False,'manualPhotoCrops':False}
    write(output/'protocol.json',frozen_protocol)
    receipt=json.loads((args.model/'download-receipt.json').read_bytes())
    require(receipt['repository']=='openai/clip-vit-base-patch32' and receipt['revision']==CLIP_REVISION)
    for item in receipt['files']:
        data=(args.model/item['file']).read_bytes();require(len(data)==item['bytes'] and sha(data)==item['sha256'])
    import torch
    from PIL import Image,ImageDraw,ImageFont
    from transformers import CLIPModel,CLIPProcessor
    torch.set_num_threads(2);torch.manual_seed(0)
    processor=CLIPProcessor.from_pretrained(args.model,local_files_only=True)
    model=CLIPModel.from_pretrained(args.model,local_files_only=True).eval()
    identifiers=sorted({item['digest'] for packet in packets for item in packet['queries']+packet['assets']})
    passes=[];durations=[]
    for repeat in range(2):
        vectors={};started=time.monotonic()
        with torch.inference_mode():
            for start in range(0,len(identifiers),4):
                keys=identifiers[start:start+4];images=[]
                for value in keys:
                    data=(image_dir/(value+'.png')).read_bytes();require(sha(data)==value)
                    with Image.open(image_dir/(value+'.png')) as image:images.append(image.convert('RGB'))
                embedding=model.get_image_features(**processor(images=images,return_tensors='pt'))
                embedding=embedding/embedding.norm(dim=-1,keepdim=True)
                vectors.update({k:v for k,v in zip(keys,embedding)})
                print('Pass',repeat+1,'encoded',min(start+4,len(identifiers)),'of',len(identifiers),flush=True)
        durations.append(time.monotonic()-started);passes.append(vectors)
    maximum_delta=max(float(torch.max(torch.abs(passes[0][k]-passes[1][k]))) for k in identifiers)
    results=[];feature_digests=[]
    for n,((record,profile),packet) in enumerate(zip(rooms,packets),1):
        f={'provider':'LocalCLIP','modelRepository':receipt['repository'],'modelRevision':receipt['revision'],
            'modelReceiptDigest':sha(canonical(receipt)), 'visualProfile':VISUAL_PROFILE,
            'distanceMetric':'normalised-embedding-L2','inputDigest':sha(canonical(packet)),
            'networkCallsDuringInference':0,'rows':[]}
        for q in packet['queries']:
            f['rows'].append({'queryID':q['id'],'queryDigest':q['digest'],'status':'compared',
                'distances':[{'assetViewID':a['id'],'distance':float(torch.linalg.vector_norm(passes[0][q['digest']]-passes[0][a['digest']]))}
                    for a in packet['assets'] if a['treatment']==q['treatment']]})
        write(output/f'room-{n}-features.json',f);feature_digests.append(sha(canonical(f)))
        result=rank(profile,profile['sourceGeometry'],record['profileDigest'],cat_bytes,packet,f,f['inputDigest'])
        write(output/f'room-{n}-ranking.json',result);results.append(result)
        source={'layout':{'rooms':[{'id':profile['roomID'],'sourceObjects':profile['sourceGeometry']}]},'photos':[]}
        write(output/f'room-{n}-ordinary-shortlist.json',shortlist_standard_recipes(source,args.library))
    objects=[o for result in results for o in result['objects']]
    summary={'experiment':'HS-MATERIAL-ASSET-007','rooms':len(rooms),'furnitureObjects':len(objects),
        'objectsWithPhotoEvidence':sum(o['availableViewCount']>0 for o in objects),
        'objectsWithCategoryCandidates':sum(bool(o['candidates']) for o in objects),
        'objectsWithVisualCandidates':sum(any(c['meanForegroundShapeDistance'] is not None for c in o['candidates']) for o in objects),
        'automaticMatches':0,'geometryEdits':0,'materialApplications':0,'sourceRoomOverrides':0,
        'catalogAssets':len(catalog),'renderedAssetViews':len(index['views']),'uniqueInferenceImages':len(identifiers),
        'twoPassInferenceSeconds':durations,'maximumRepeatedEmbeddingDelta':maximum_delta,
        'featureDigests':feature_digests,'model':receipt,'torchVersion':torch.__version__,
        'networkCallsDuringInference':0,'unseenHomesTested':False,'ordinaryAppMaterialMatchingEnabled':False,
        'needs':['independent semantic/shape evaluation','device asset verification','unseen-room validation',
                 'photo-to-material-slot assignment','normal App material-profile integration']}
    write(output/'summary.json',summary)
    # Static comparison board: automatically chosen first evidence and nearest
    # rendered view; ranks are intentionally labelled candidates, never matches.
    font=ImageFont.truetype('/System/Library/Fonts/Supplemental/Arial.ttf',20)
    small=ImageFont.truetype('/System/Library/Fonts/Supplemental/Arial.ttf',15)
    board=Image.new('RGB',(1400,180+len(objects)*280),'#f4f2ed');draw=ImageDraw.Draw(board)
    draw.text((24,18),'007 / RECORDED FURNITURE -> GENERAL LIBRARY CANDIDATES',font=font,fill='#232b31')
    draw.text((24,52),'No adopted assets. No geometry edits. Same familiar room, two independent scans.',font=small,fill='#555555')
    for x,label in [(24,'Recorded context'),(300,'Full foreground / grey'),(600,'Candidate 1'),(1000,'Candidate 2')]:
        draw.text((x,120),label,font=font,fill='#232b31')
    row=0
    for room_n,(packet,result) in enumerate(zip(packets,results),1):
        for obj in result['objects']:
            y=180+row*280;row+=1;oid=obj['sourceObjectID']
            draw.text((24,y),f"R{room_n} / {obj['category']} / {oid[:8]}",font=small,fill='#222222')
            qs=[q for q in packet['queries'] if q['sourceObjectID']==oid]
            if qs:
                for x,treatment in [(24,'colour'),(300,'shape')]:
                    q=next(q for q in qs if q['treatment']==treatment)
                    image=Image.open(image_dir/(q['digest']+'.png')).convert('RGB');image.thumbnail((240,210))
                    board.paste(image,(x,y+32))
            else:draw.text((24,y+80),'NO RELIABLE FOREGROUND',font=small,fill='#9a4a28')
            for x,candidate in zip((600,1000),obj['candidates'][:2]):
                draw.text((x,y+28),candidate['assetID'],font=small,fill='#333333')
                ev=candidate['viewEvidence'];key=next((v['nearestShapeView'] for v in ev if v['nearestShapeView']),None)
                asset=next((a for a in packet['assets'] if a['assetID']==candidate['assetID'] and a['treatment']=='colour'
                            and (key is None or a['assetViewID']==key)),None)
                if asset:
                    image=Image.open(image_dir/(asset['digest']+'.png')).convert('RGB');image.thumbnail((220,200));board.paste(image,(x,y+55))
                score=candidate['diagnosticCost'];draw.text((x+225,y+90),f'cost {score:.3f}' if score is not None else 'no visual score',font=small,fill='#555555')
    board.save(output/'candidate-board.jpg',quality=92)
    print(json.dumps({k:v for k,v in summary.items() if k not in ('model','featureDigests')},indent=2),flush=True)


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    for key in ('material-root','library','views','model','output'):p.add_argument('--'+key,type=Path,required=True)
    p.add_argument('--foreground-root',type=Path,action='append',default=[])
    run(p.parse_args())
