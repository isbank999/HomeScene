#!/usr/bin/env python3
"""Version general-library material slots; retain every previous GLB."""
import argparse,json,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'Service'))
from contract import canonical,sha,require
from asset_part_slots import normalize,VERSION


def run(library,expected,receipt):
    path=library/'bounded-catalog-v1.json';before=path.read_bytes();require(sha(before)==expected)
    catalog=json.loads(before);result={};rows=[]
    for asset_id,asset in sorted(catalog.items()):
        require(asset.get('partSlotsVersion') is None,'已登记材质槽，拒绝覆盖。')
        source=library/'Models'/(asset['sha256']+'.glb');require(not source.is_symlink())
        entry,data,audit=normalize(asset,source.read_bytes())
        target=library/'Models'/(entry['sha256']+'.glb');target.write_bytes(data)
        result[asset_id]=entry;rows.append({'assetID':asset_id,'before':asset['sha256'],'after':entry['sha256'],**audit})
    require(path.read_bytes()==before,'资产目录在登记过程中变化。')
    pending=path.with_name(path.name+'.pending');pending.write_text(json.dumps(result,indent=2,sort_keys=True)+'\n');pending.replace(path)
    receipt.write_bytes(canonical({'version':VERSION,'previousCatalogDigest':expected,'catalogDigest':sha(path.read_bytes()),
        'assets':rows,'sourceRoomInputs':0,'sceneReplacements':0,'oldModelsDeleted':0}))


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--library',type=Path,required=True)
    p.add_argument('--expected-catalog',required=True);p.add_argument('--receipt',type=Path,required=True);a=p.parse_args()
    run(a.library.resolve(),a.expected_catalog,a.receipt.resolve())
