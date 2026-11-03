"""Photo proportions with an immutable footprint, heading and support level."""
import math
from contract import number,require
from source_geometry import floor_y

SCAN='scan-bounds'
PHOTO='photo-proportions'


def fit(item,room,mode,extent):
    require(mode in (SCAN,PHOTO) and isinstance(extent,list) and len(extent)==3
            and all(number(v,100) and v>=.001 for v in extent))
    d=item['dimensions'];target=[d[0],d[2],d[1]];center=[0,0,0];applied=SCAN
    t=item['transform'];floor=floor_y(room)
    supported=(floor is not None and item['category'] in ('bed','chair','sofa','table','storage','toilet')
               and abs(t[5]-1)<.01 and abs(t[4])<.01 and abs(t[6])<.01
               and abs(t[13]-d[1]/2-floor)<=.20)
    if mode==PHOTO and supported:
        horizontal=math.sqrt(target[0]/extent[0]*target[1]/extent[1])
        top=min(d[1]*2.5,room['height']-(t[13]-d[1]/2-floor)-.15)
        if top>=d[1]*.75:
            target[2]=max(d[1]*.75,min(top,extent[2]*horizontal))
            center[2]=(target[2]-d[1])/2;applied=PHOTO
    return {'fitMode':applied,'localExtentsZUp':target,'localCenterZUp':center,'unfittedExtentsZUp':extent}


def validate_record(record,definition,item,room):
    # Historical exports have only the exact scan bounds and no fitting mode.
    if 'fitMode' not in record:
        require(definition.get('fitMode',SCAN)==SCAN)
        return
    expected=fit(item,room,definition.get('fitMode',SCAN),record.get('unfittedExtentsZUp'))
    for key,value in expected.items():
        actual=record.get(key)
        if isinstance(value,list):require(isinstance(actual,list) and len(actual)==3 and all(number(a,100) and abs(a-b)<1e-7 for a,b in zip(actual,value)))
        else:require(actual==value)
