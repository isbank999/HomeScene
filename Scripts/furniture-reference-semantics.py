#!/usr/bin/env python3
"""Prepare automatic crops or summarize local Vision output. Never call AI APIs."""
import argparse,json,math,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'Service'))
from contract import canonical,sha,require
from photo_materials import display_image
from furniture_reference_semantics import summarize


def prepare(source,report,paths,out):
    out.mkdir(parents=True,exist_ok=False);photos={p['id']:p for p in source['photos']};items=[]
    require(report['layoutDigest']==sha(canonical(source['layout'])) and report['photosDigest']==sha(canonical(source['photos'])))
    for obj in report['objects']:
        for selected in obj['referenceProposal']['selected']:
            c=next(c for c in obj['candidates'] if c['photoID']==selected['photoID']);photo=photos[c['photoID']]
            image=display_image(photo,Path(paths[photo['id']]).read_bytes())
            poly=c['projectionPolygon'];w,h=image.size
            box=(max(0,math.floor(min(p[0] for p in poly)*w)),max(0,math.floor(min(p[1] for p in poly)*h)),
                 min(w,math.ceil(max(p[0] for p in poly)*w)),min(h,math.ceil(max(p[1] for p in poly)*h)))
            require(box[2]>box[0] and box[3]>box[1])
            crop=image.crop(box);crop.thumbnail((768,768));path=out/f'candidate-{len(items):04d}.jpg';crop.save(path,quality=94)
            items.append({'sourceObjectID':obj['sourceObjectID'],'photoID':photo['id'],'photoDigest':photo['digest'],
                          'cropDigest':sha(path.read_bytes()),'path':str(path.resolve()),
                          'uprightCropRect':list(box),'uprightImageSize':[w,h],
                          'projectionPolygon':poly})
    packet={'version':1,'reportDigest':sha(canonical(report)),'items':items}
    (out/'packet.json').write_bytes(canonical(packet));return {'prepared':len(items),'networkCalls':0}


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('mode',choices=['prepare','summarize'])
    for name in ('source','report','output'):p.add_argument('--'+name,type=Path,required=True)
    for name in ('paths','packet','observations'):p.add_argument('--'+name,type=Path)
    a=p.parse_args();source=json.loads(a.source.read_bytes());report=json.loads(a.report.read_bytes())
    if a.mode=='prepare':print(prepare(source,report,json.loads(a.paths.read_bytes()),a.output))
    else:
        result=summarize(source,report,json.loads(a.packet.read_bytes()),json.loads(a.observations.read_bytes()))
        with a.output.open('xb') as f:f.write(canonical(result))
        from collections import Counter
        print(dict(Counter(o['status'] for o in result['objects'])))
