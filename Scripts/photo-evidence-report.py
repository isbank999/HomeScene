#!/usr/bin/env python3
"""Local-only evidence report. Reads an App-exported packet; never sends photos.

Overlays are diagnostic illustrations of measured projection, not edited assets
or manually chosen crops for generation. Original images are never overwritten.
"""
import argparse
import collections
import html
import json
import sys
from pathlib import Path

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'Service'))
from contract import canonical, sha, require, Failure
from furniture_photo_evidence import build_report
from furniture_photo_quality import enrich
from photo_materials import display_image
from PIL import ImageDraw


def run(source, paths, output):
    output=Path(output);output.mkdir(parents=True,exist_ok=False)
    report=enrich(build_report(source),source,lambda p:Path(paths[p['id']]).read_bytes())
    photos={p['id']:p for p in source['photos']}
    types={o['id']:o['category'] for r in source['layout']['rooms'] for o in r['sourceObjects'] if o['kind']=='furniture'}
    cards=[];grades=collections.Counter();depths=collections.Counter();errors=[]
    for index,obj in enumerate(report['objects']):
        for candidate in obj['candidates']:
            grades[candidate['grade']]+=1;depths[candidate['depthStatus']]+=1
        proposed=[v['photoID'] for v in obj['referenceProposal']['selected']]
        selected=[next(c for c in obj['candidates'] if c['photoID']==ident) for ident in proposed]
        for order,c in enumerate(selected):
            try:
                photo=photos[c['photoID']];path=Path(paths[photo['id']]);data=path.read_bytes()
                require(sha(data)==photo['digest'],'Photo bytes differ from the App submission.')
                image=display_image(photo,data).convert('RGB');image.thumbnail((960,960))
                draw=ImageDraw.Draw(image)
                polygon=[(u*image.width,v*image.height) for u,v in c['projectionPolygon']]
                draw.line(polygon+[polygon[0]],fill=(255,145,20),width=3)
                name=f'object-{index:03d}-view-{order}.jpg';image.save(output/name,quality=91)
                label=f"{types[obj['sourceObjectID']]} / {obj['sourceObjectID']} / {c['grade']}"
                cards.append(f'<figure><img src="{name}"><figcaption>{html.escape(label)}<br>Photo: {html.escape(c["photoID"])}<br>{html.escape(c["reason"])}</figcaption></figure>')
            except (Failure,ValueError,KeyError,OSError) as error:
                errors.append({'sourceObjectID':obj['sourceObjectID'],'photoID':c['photoID'],'errorType':type(error).__name__})
    (output/'report.json').write_bytes(canonical(report))
    summary={'objectCount':len(report['objects']),'photoCount':len(photos),'grades':dict(grades),
             'depthStatuses':dict(depths),'unevaluatedPairs':report['unevaluatedPairs'],'overlayCount':len(cards),
             'overlayErrors':errors,'networkCalls':0,'aiCalls':0,'sampleOnlyNotGeneralization':True}
    summary['referenceRanking']=report['referenceRanking']
    summary['objectsWithProposedReferences']=sum(bool(o['referenceProposal']['selected']) for o in report['objects'])
    (output/'summary.json').write_bytes(canonical(summary))
    (output/'index.html').write_text('<!doctype html><meta charset="utf-8"><title>Photo evidence diagnostic</title>'
        '<style>body{font:15px system-ui;max-width:1100px;margin:30px auto;background:#faf9f6}figure{display:inline-block;width:45%;vertical-align:top;margin:2%}img{width:100%}figcaption{overflow-wrap:anywhere}</style>'
        '<h1>照片—家具投影诊断</h1><p>橙线是扫描包围盒投影，不是识别轮廓。空间支持不证明家具身份。无 AI 调用。</p>'
        +''.join(cards),encoding='utf-8')
    return summary


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source',type=Path,required=True)
    parser.add_argument('--paths',type=Path,required=True)
    parser.add_argument('--output',type=Path,required=True)
    args=parser.parse_args()
    print(json.dumps(run(json.loads(args.source.read_bytes()),json.loads(args.paths.read_bytes()),args.output)))
