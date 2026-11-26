#!/usr/bin/env python3
"""Prepare neutral references / rank local distances. Never adopt assets."""
import argparse,json,sys
from pathlib import Path
from PIL import Image
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'Service'))
from contract import canonical,sha,require
from furniture_asset_retrieval import rank


def prepare(source,queries,views,library,out):
    out.mkdir(parents=True,exist_ok=False)
    index=json.loads((views/'index.json').read_bytes());catalog_bytes=(library/'bounded-catalog-v1.json').read_bytes()
    require(index['catalogDigest']==sha(catalog_bytes));catalog=json.loads(catalog_bytes)
    assets=[]
    for v in index['views']:
        path=(views/v['file']).resolve();require(path.parent==views.resolve() and sha(path.read_bytes())==v['digest'])
        require(v['assetSHA256']==catalog[v['assetID']]['sha256'] and v['assetRevision']==catalog[v['assetID']]['revision'])
        assets.append({'id':f"{v['assetID']}:{v['viewIndex']}",'path':str(path),'digest':v['digest']})
    # Use the actual standard-view corner color for the transparent query's
    # background, keeping the silhouette and original observed pixels intact.
    with Image.open(assets[0]['path']) as image:background=image.convert('RGB').getpixel((0,0))
    photos={p['id']:p for p in source['photos']};items=[]
    for q in queries['items']:
        require(q['inputTreatment']=='automatic-foreground-region' and q['photoDigest']==photos[q['photoID']]['digest'])
        path=Path(q['path']);require(sha(path.read_bytes())==q['cropDigest'])
        with Image.open(path) as original:
            rgba=original.convert('RGBA');image=Image.new('RGB',rgba.size,background);image.paste(rgba,mask=rgba.getchannel('A'))
            image.thumbnail((768,768));dest=out/f'query-{len(items)}.png';image.save(dest)
        items.append({'id':q['sourceObjectID']+'/'+q['photoID'],'sourceObjectID':q['sourceObjectID'],
            'photoID':q['photoID'],'path':str(dest.resolve()),'digest':sha(dest.read_bytes()),'sourceRegionDigest':q['cropDigest']})
    packet={'queries':items,'assets':assets,'layoutDigest':sha(canonical(source['layout'])),
            'photosDigest':sha(canonical(source['photos']))}
    (out/'features-input.json').write_bytes(canonical(packet))
    return {'queries':len(items),'assetViews':len(assets),'backgroundRGB':background,'networkCalls':0}


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('mode',choices=('prepare','rank'))
    for key in ('source','views','library','output'):p.add_argument('--'+key,type=Path,required=True)
    for key in ('queries','packet','features'):p.add_argument('--'+key,type=Path)
    a=p.parse_args();source=json.loads(a.source.read_bytes())
    if a.mode=='prepare':print(prepare(source,json.loads(a.queries.read_bytes()),a.views,a.library,a.output))
    else:
        index=json.loads((a.views/'index.json').read_bytes());catalog_data=(a.library/'bounded-catalog-v1.json').read_bytes()
        require(index['catalogDigest']==sha(catalog_data))
        result=rank(source,json.loads(catalog_data),index,json.loads(a.packet.read_bytes()),json.loads(a.features.read_bytes()))
        with a.output.open('xb') as f:f.write(canonical(result))
        from collections import Counter
        print(dict(Counter(o['reason'] for o in result['objects'])))
