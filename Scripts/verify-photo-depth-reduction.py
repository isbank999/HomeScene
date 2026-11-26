#!/usr/bin/env python3
"""Independently compare App-exported reduced depth with a local source archive.

No source changes or network access. This diagnostic needs original depth bytes;
the ordinary service cannot claim this verification from a digest alone.
"""
import argparse
import base64
import json
from pathlib import Path
import struct
import sys
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'Service'))
from contract import require,sha,canonical
from photo_depth_evidence import inspect


def verify(source, references):
    originals={p['id']:p for p in references['photos']};results=[]
    for p in source['photos']:
        receipt=p.get('depthEvidence')
        if receipt is None:continue
        report,decoded=inspect(p,source['layout']);require(decoded is not None)
        old=originals[p['id']];raw=old['pose']['depth'];w,h=raw['width'],raw['height']
        data=base64.b64decode(raw['millimeters'],validate=True)
        require(sha(f'{w}x{h}:'.encode()+data)==receipt['sourceDepthDigest'])
        require(old['digest']==p['digest'] and old['pose']['timestamp']==receipt['timestamp'])
        values=struct.unpack('<'+'H'*(w*h),data);nw,nh,actual=decoded;expected=[]
        if receipt['reduction']=='none':expected=list(values)
        else:
            for y in range(nh):
                for x in range(nw):
                    x0,x1=x*w//nw,(x+1)*w//nw;y0,y1=y*h//nh,(y+1)*h//nh
                    block=[values[yy*w+xx] for yy in range(y0,y1) for xx in range(x0,x1)]
                    center=values[((y0+y1-1)//2)*w+(x0+x1-1)//2]
                    agrees=all(180<=v<=6000 for v in block) and max(block)-min(block)<=max(35,center*.015)+1e-6
                    expected.append(center if agrees else 0)
        require(tuple(expected)==actual,'Reduced depth differs from independently computed source cells.')
        results.append({'photoID':p['id'],'sourceDigestVerified':True,'reducedBytesVerified':True})
    return {'photos':len(source['photos']),'depthsVerified':len(results),'checks':results,'networkCalls':0}


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source',type=Path,required=True)
    parser.add_argument('--references',type=Path,required=True)
    parser.add_argument('--output',type=Path,required=True)
    args=parser.parse_args()
    result=verify(json.loads(args.source.read_bytes()),json.loads(args.references.read_bytes()))
    with args.output.open('xb') as stream:stream.write(canonical(result))
    print(json.dumps({k:v for k,v in result.items() if k!='checks'}))
