"""Keep the footprint fixed while permitting registered furniture tall details."""
from contract import require,number
from source_geometry import floor_y


def envelope(source, binding):
    dx,dy,dz=binding['dimensions'];policy=binding['fitPolicy']
    mode=policy.get('heightMode','scan-bounds')
    require(mode in ('scan-bounds','asset-proportions','source-placement'))
    if mode=='scan-bounds':return [dx,dz,dy]
    if mode=='source-placement':
        bounds=policy.get('assetBoundsZUp')
        require(policy.get('preserveSourcePlacement') is True and type(bounds) is list and len(bounds)==2)
        require(all(type(v) is list and len(v)==3 and all(number(x,100) for x in v) for v in bounds))
        require(all(bounds[0][i]<bounds[1][i] for i in range(3)) and bounds[0][2]>=-1e-5)
        require(all(-limit/2-1e-5<=bounds[0][i] and bounds[1][i]<=limit/2+1e-5 for i,limit in enumerate((dx,dz))))
        room=next(r for r in source['layout']['rooms'] if any(o['id']==binding['sourceObjectID'] for o in r['sourceObjects']))
        floor=floor_y(room);require(floor is not None)
        height=max(dy,bounds[1][2]);base=binding['transform'][13]-dy/2
        require(base+height<=floor+room['height']-.15,'原部件超出可用净高。')
        return [dx,dz,height]
    extent=policy.get('assetExtentsZUp')
    require(type(extent) is list and len(extent)==3 and all(number(v,100) and v>.001 for v in extent))
    rooms=[r for r in source['layout']['rooms'] if any(o['id']==binding['sourceObjectID'] for o in r['sourceObjects'])]
    require(len(rooms)==1);room=rooms[0];floor=floor_y(room);require(floor is not None)
    base=binding['transform'][13]-dy/2
    available=room['height']-(base-floor)-.15
    require(available>=dy,'家具扫描高度超出房间可用净高，不能自动适配。')
    height=max(dy,min(available,extent[2]*min(dx/extent[0],dz/extent[1])))
    return [dx,dz,height]
