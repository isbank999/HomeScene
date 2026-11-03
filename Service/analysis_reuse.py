"""Reuse completed source-bound understanding, never a rejected design.

The quote carries only photo-record fingerprints, not poses/JPEGs. The complete
submission is checked again after consent. Missing/tampered reuse never silently
falls back to a new provider call outside the accepted estimate.
"""
import json
import math
import struct
from contract import Failure, STYLE_DIGEST, canonical, digest, identity, require, sha, validate_appearance, validate_submission
import appearance_atlas as atlas
import photo_selection
import source_context

VERSION='retained-analysis-v1'
ANALYSIS_VERSION='source-context-analysis-v1'


def photo_fingerprint(value):
    """Language-independent JSON identity (numbers encoded as IEEE754 bits).
    Foundation/Python JSON decimal spelling need not be the same. All photo
    metadata keys are ASCII; UTF8 byte lengths preserve string identity.
    """
    def encode(v):
        if v is None:return b'z'
        if type(v) is bool:return b'b1' if v else b'b0'
        if type(v) in (int,float):
            require(math.isfinite(v));return b'n'+struct.pack('!d',float(v) if v else 0.).hex().encode()
        if isinstance(v,str):
            raw=v.encode();return b's'+str(len(raw)).encode()+b':'+raw
        if isinstance(v,list):return b'a'+str(len(v)).encode()+b':'+b''.join(encode(x) for x in v)
        require(isinstance(v,dict) and all(isinstance(k,str) and k.isascii() for k in v))
        return b'o'+str(len(v)).encode()+b':'+b''.join(encode(k)+encode(v[k]) for k in sorted(v))
    return sha(b'photo-record-v1|'+encode(value))


def proof_for_submission(value):
    layout,photos,_=validate_submission(value)
    return {'version':VERSION,'inputs':value['inputs'],'roomIDs':[r['id'] for r in layout['rooms']],
            'photos':[{'id':p['id'],'roomID':p['roomID'],'recordDigest':photo_fingerprint(p)} for p in sorted(photos,key=lambda p:p['id'])]}


def validate_proof(proof,body):
    require(isinstance(proof,dict) and set(proof)=={'version','inputs','roomIDs','photos'} and proof['version']==VERSION)
    inputs=proof['inputs'];require(isinstance(inputs,dict) and set(inputs)=={'projectID','layoutDigest','photosDigest','styleDigest'})
    identity(inputs['projectID']);require(inputs['styleDigest']==STYLE_DIGEST and all(digest(inputs[k]) for k in ('layoutDigest','photosDigest','styleDigest')))
    require(sha(canonical(inputs))==body['inputDigest'])
    rooms=proof['roomIDs'];require(isinstance(rooms,list) and len(rooms)==body['roomCount'] and all(isinstance(r,str) for r in rooms) and len(set(rooms))==len(rooms))
    for rid in rooms:require(identity(rid)==rid)
    photos=proof['photos'];require(isinstance(photos,list) and len(photos)==body['photoCount'])
    ids=[]
    for p in photos:
        require(isinstance(p,dict) and set(p)=={'id','roomID','recordDigest'} and isinstance(p['id'],str))
        require(identity(p['id'])==p['id'] and p['roomID'] in rooms and digest(p['recordDigest']));ids.append(p['id'])
    require(len(set(ids))==len(ids) and ids==sorted(ids))
    return proof


def candidate(engine,row,room_id,proof):
    """A done analysis call can survive its later rejected image/task."""
    try:
        require(row['status'] in ('done','failed','needs_review','superseded'))
        value=json.loads(row['submission']);layout,photos,_=validate_submission(value);quote=json.loads(row['quote'])
        require(all(value['inputs'][k]==proof['inputs'][k] for k in ('projectID','layoutDigest','styleDigest')))
        require([r['id'] for r in layout['rooms']]==proof['roomIDs'])
        require(quote.get('generationMode')=='experimental-room-atlas' and quote['provider']==engine.provider.name and quote['visionModel']==engine.provider.vision)
        require(quote.get('providerRoute','official')==engine.provider.capability().get('providerRoute','official'))
        require(quote.get('sourceContextVersion')==source_context.VERSION and quote.get('photoSelectionVersion')==photo_selection.VERSION and quote.get('appearanceRepresentationVersion')==atlas.REPRESENTATION_VERSION)
        room=next(r for r in layout['rooms'] if r['id']==room_id)
        old=[p for p in photos if p['roomID']==room_id];known={p['id']:p for p in proof['photos'] if p['roomID']==room_id}
        require(old and all(p['id'] in known and photo_fingerprint(p)==known[p['id']]['recordDigest'] for p in old))
        with engine.db() as db:
            call=db.execute("select status from calls where job=? and step=?",(row['id'],'room/'+room_id)).fetchone()
        require(call is not None and call['status']=='done')
        path=engine.root/'jobs'/row['id']/'analysis'/(room_id+'.json')
        require(path.is_file() and not path.is_symlink() and 0<path.stat().st_size<=200_000)
        raw=path.read_bytes();saved=json.loads(raw)
        require(saved['inputDigest']==row['input_digest'] and saved['roomID']==room_id)
        # Legacy source-context-v1 records predate this explicit marker; accept
        # that known protocol only, never unknown future/older representations.
        require(saved.get('analysisProtocolVersion',ANALYSIS_VERSION)==ANALYSIS_VERSION and saved.get('reusedFrom') is None)
        refs=saved['referencePhotoIDs'];require(isinstance(refs,list) and all(isinstance(x,str) for x in refs) and len(refs)==len(set(refs)) and set(refs)<={p['id'] for p in old})
        validate_appearance(room,saved['appearance']);atlas.validate_representations(room,saved['appearance'],refs)
        receipt={'roomID':room_id,'sourceJobID':row['id'],'sourceInputDigest':row['input_digest'],'analysisDigest':sha(raw),
                 'referencePhotoIDs':refs,'retainedPhotoCount':len(old)}
        return receipt,saved['appearance']
    except (Failure,ValueError,TypeError,KeyError,StopIteration,OSError):return None


def select(engine,proof):
    with engine.db() as db:
        rows=db.execute("select * from jobs where project_id=? and status in ('done','failed','needs_review','superseded') order by rowid desc limit 64",(proof['inputs']['projectID'],)).fetchall()
    result=[]
    for room_id in proof['roomIDs']:
        for row in rows:
            found=candidate(engine,row,room_id,proof)
            if found is not None:result.append(found[0]);break
    return result


def verify(engine,quote,value):
    if quote.get('analysisReuseVersion') is None:
        require(all(quote.get(k) is None for k in ('analysisReuses','analysisCallCount','analysisProofDigest')))
        return {}
    require(quote['analysisReuseVersion']==VERSION)
    proof=proof_for_submission(value)
    require(sha(canonical(proof))==quote['analysisProofDigest'],'资料已变化，请重新查看生成范围与费用；原资料保留。')
    reuses=quote['analysisReuses'];require(isinstance(reuses,list) and len(reuses)<=quote['roomCount'])
    result={}
    for receipt in reuses:
        require(isinstance(receipt,dict) and set(receipt)=={'roomID','sourceJobID','sourceInputDigest','analysisDigest','referencePhotoIDs','retainedPhotoCount'})
        rid=receipt['roomID'];require(rid in proof['roomIDs'] and rid not in result)
        row=engine.get(receipt['sourceJobID']);found=candidate(engine,row,rid,proof)
        require(found is not None and found[0]==receipt,'保留的理解资料已变化，请重新查看范围与费用；没有额外调用。')
        result[rid]=(found[1],receipt)
    require(quote['analysisCallCount']==quote['roomCount']-len(result))
    return result
