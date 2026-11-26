from pathlib import Path
import sys,json,os
config=json.loads(Path(os.environ['HS_INTERIOR_RUN']).read_bytes())
out=Path(config['output']); r=Path(__file__).resolve().parents[2];sys.path.insert(0,str(r/'Service'));sys.path.insert(0,str(r/'Scripts/Blender'))
lib=Path(config['library']);vdir=Path(config['views']);modeldir=Path(config['model'])
read=lambda p:json.loads(Path(p).read_bytes())
import base64,hashlib,math,statistics,io
from PIL import Image,ImageOps
from furniture_photo_evidence import build_report
from local_clip_features import compare

sha=lambda b:hashlib.sha256(b).hexdigest()
s=read(config['submission']); layout,photos=[json.loads(base64.b64decode(s[k])) for k in ('layoutData','photosData')]
assert all(sha(base64.b64decode(s[k+'Data']))==s['inputs'][k+'Digest'] for k in ('layout','photos'))
paths=read(config['photoPaths']);photosBy={p['id']:p for p in photos}
for p in photos:assert sha(Path(paths[p['id']]).read_bytes())==p['digest']
catalog=read(lib/'bounded-catalog-v1.json');views=read(vdir/'index.json')['views'];images={}
def record(im,id):
 im=ImageOps.pad(im.convert('L').convert('RGB'),(384,384),color=(135,135,135));f=io.BytesIO();im.save(f,format='PNG');b=f.getvalue();h=sha(b);images[h]=b;return dict(id=id,digest=h,treatment='grey')
assets={}
for v in views:
 p=vdir/v['file'];assert sha(p.read_bytes())==v['digest'] and v['assetSHA256']==catalog[v['assetID']]['sha256']
 im=Image.open(p).convert('RGBA');bg=Image.new('RGB',im.size,(135,135,135));bg.paste(im,mask=im.getchannel('A'));assets.setdefault(v['assetID'],[]).append(record(bg,v['file']))
e=build_report(dict(layout=layout,photos=photos));rows=[];packets=[]
for o in [o for room in layout['rooms'] for o in room['sourceObjects'] if o['kind']=='furniture']:
 keys=[k for k,a in catalog.items() if o['category'] in a['categories']];row=dict(object=o,options=keys,views=[],approxRGB=None);rows.append(row)
 if not keys:continue
 cs=next(rec['candidates'] for rec in e['objects'] if rec['sourceObjectID']==o['id']);queries=[];col=[]
 for c in [v for v in cs if v['rankingScore']>0][:3]:
  pid=c['photoID'];im=Image.open(paths[pid]).convert('RGB');rot=photosBy[pid]['pose']['displayRotation'];im=im.rotate(-rot,expand=True);poly=c['projectionPolygon'];xs,ys=zip(*poly);crop=im.crop((int(min(xs)*im.width),int(min(ys)*im.height),math.ceil(max(xs)*im.width),math.ceil(max(ys)*im.height)))
  queries.append(record(crop,pid));row['views'].append(pid)
  a=crop.resize((9,9));col.append([statistics.median(a.getpixel((i,j))[ch] for i in range(2,7) for j in range(2,7)) for ch in range(3)])
 if col:row['approxRGB']=[round(statistics.median(ch)) for ch in zip(*col)]
 row['packet']=len(packets);packets.append(dict(queries=queries,assets=sum((assets[k] for k in keys),[])))
results,_=compare(packets,images.__getitem__,modeldir)
for row in rows:
 if not row['options']:continue
 o=row['object'];scores={}
 for k in row['options']:
  logs=[math.log(a/b) for a,b in zip(o['dimensions'],catalog[k]['recipeDimensions'])];shape=statistics.pstdev(logs);ds=[min(d['distance'] for d in q['distances'] if d['assetViewID'] in {a['id'] for a in assets[k]}) for q in results[row['packet']]['rows']]
  scores[k]=.25*shape+(statistics.mean(ds) if ds else 0)
 row['scores']=scores;row['selected']=min(scores,key=scores.get)
(out/'choices.json').write_text(json.dumps(dict(inputs=s['inputs'],photoCount=len(photos),rows=rows),indent=2))
