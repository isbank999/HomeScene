"""Resolve server-owned appearance assets by registered digest, never AI paths."""
import base64
import copy
import json
from pathlib import Path
from contract import require, digest, sha, canonical
from bounded_appearance import freeze_task

LIBRARY = Path(__file__).resolve().parents[1] / 'Assets/MiniatureLibrary'
GENERAL_LIBRARY = Path(__file__).resolve().parents[1] / 'Assets/GeneralFurnitureLibrary'


def prepare_selection(source, selection, *, library=LIBRARY, require_general_approval=False):
    library=Path(library).resolve()
    catalog=json.loads((library/'bounded-catalog-v1.json').read_bytes())
    require(type(selection) is dict and type(selection.get('objects')) is list)
    selected=selection['objects']; require(len(selected)<=512)
    ids=[]
    for item in selected:
        require(type(item) is dict and type(item.get('assetID')) is str and item['assetID'] in catalog,
                '请求的家具款式尚未登记。')
        if require_general_approval:
            asset=catalog[item['assetID']]
            require(asset.get('approvalScope')=='general-library' and not asset.get('sourceScope'),
                    '该资产仅用于原样板或试验，不能用于其他住宅。')
            require(all(asset.get(flag) is True for flag in
                        ('mobileBudgetVerified','deviceLoadVerified','automaticUseApproved')),
                    '候选资产尚未通过端上与自动采用验证，原扫描保留。')
        if item['assetID'] not in ids:ids.append(item['assetID'])
    assets={};total=0
    for asset_id in ids:
        value=catalog[asset_id]['sha256'];require(digest(value))
        path=library/'Models'/(value+'.glb')
        require(path.is_file() and not path.is_symlink() and path.resolve().is_relative_to(library),
                '家具资源未安装，原小屋保留。')
        require(0<path.stat().st_size<=30_000_000)
        total+=path.stat().st_size;require(total<=60_000_000,'家具资源超过本次任务限制。')
        data=path.read_bytes();require(data[:4]==b'glTF' and sha(data)==value,'家具资源版本校验失败。')
        assets[asset_id]=data
    snapshot=freeze_task(selection,structure_revision=sha(canonical(source['layout'])),
                         source_objects=[o for r in source['layout']['rooms'] for o in r['sourceObjects']],
                         catalog=catalog,photo_ids=[p['id'] for p in source['photos']],assets=assets)
    return {'payload':{'selection':copy.deepcopy(selection),'assets':{k:base64.b64encode(v).decode() for k,v in assets.items()}},
            'snapshot':snapshot}


def prepare_general_selection(source, selection, *, library=GENERAL_LIBRARY):
    """Strict scope/device boundary for a separately approved general selection.

    Retrieval rank is not approval: the caller must first obtain a validated
    selection. This function never picks a candidate or calibrates a threshold.
    Legacy explicitly reviewed sample-room jobs keep their existing path.
    """
    return prepare_selection(source,selection,library=library,require_general_approval=True)
