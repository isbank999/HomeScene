#!/usr/bin/env python3
import argparse,json,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'Service'))
from contract import canonical,sha,require
from furniture_foreground_evidence import score

p=argparse.ArgumentParser(description='Local measured checks for foreground candidates; no external calls.')
for key in ('source','packet','segmentation','output'):p.add_argument('--'+key,type=Path,required=True)
a=p.parse_args();source=json.loads(a.source.read_bytes());packet=json.loads(a.packet.read_bytes())
folder=a.segmentation.resolve();observed=json.loads((folder/'observations.json').read_bytes())
require(observed['packetDigest']==sha(a.packet.read_bytes()) and observed['reportDigest']==packet['reportDigest'])
expected={(v['sourceObjectID'],v['photoID']):v for v in packet['items']};seen=set();results=[]
def load(mask):
    path=folder/mask['file'];require(path.is_file() and not path.is_symlink() and path.resolve().parent==folder)
    require(path.stat().st_size<=2048*2048);return path.read_bytes()
for observation in observed['observations']:
    key=(observation['sourceObjectID'],observation['photoID']);require(key in expected and key not in seen);seen.add(key)
    results.append(score(source,expected[key],observation,load))
require(seen==set(expected))
result={'version':1,'observations':results,'sourceDigest':sha(canonical(source)),
        'reportDigest':packet['reportDigest'],'networkCalls':0,'assetSelectionAllowed':False}
with a.output.open('xb') as f:f.write(canonical(result))
from collections import Counter
print(dict(Counter(r['status'] for r in results)))
