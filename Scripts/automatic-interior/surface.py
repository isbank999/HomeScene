from pathlib import Path
import sys,json,os
config=json.loads(Path(os.environ['HS_INTERIOR_RUN']).read_bytes())
out=Path(config['output']); r=Path(__file__).resolve().parents[2];sys.path.insert(0,str(r/'Service'));sys.path.insert(0,str(r/'Scripts/Blender'))
lib=Path(config['library']);vdir=Path(config['views']);modeldir=Path(config['model'])
read=lambda p:json.loads(Path(p).read_bytes())
import numpy as np,base64,hashlib
from PIL import Image
choices=read(out/'selected.json');submission=read(config['submission'])
assert choices['inputs']==submission['inputs']
photos={p['id']:p for p in json.loads(base64.b64decode(submission['photosData']))};paths=read(config['photoPaths'])
reports=[]
for key,entry in read(out/'derived.json').items():
 if entry['category']!='storage':continue
 row=choices['rows'][int(key)];o=row['object'];width,h,depth=o['dimensions'];m=np.array(o['transform']).reshape(4,4,order='F');W=768;H=min(1024,max(64,round(W*h/width)));Y,X=np.mgrid[:H,:W];x=((X+.5)/W-.5)*width;y=(.5-(Y+.5)/H)*h
 runs=np.zeros_like(x,dtype=bool)
 for a,b in entry['runs']:runs|=(x>=a)&(x<=b)
 vals=[];sides=[];used=[]

 from furniture_photo_evidence import candidate
 layout=json.loads(base64.b64decode(submission['layoutData']));room=next(r for r in layout['rooms'] if any(z['id']==o['id'] for z in r['sourceObjects']))
 ranks=sorted(((candidate(layout,room,p,o)['rankingScore'],pid) for pid,p in photos.items() if p['roomID']==room['id']),reverse=True)
 for rank,pid in ranks[:24]:
  if rank<=0:continue
  p=photos[pid];path=Path(paths[pid]);assert hashlib.sha256(path.read_bytes()).hexdigest()==p['digest']
  t=np.array(p['pose']['transform']).reshape(4,4,order='F');loc=(t[:3,3]-m[:3,3])@m[:3,:3];side=np.sign(loc[2])
  if abs(loc[2])<depth/2+.1:continue
  if sides and side!=sides[0]:continue
  sides.append(side);used.append(pid)
  world=m[:3,3]+x[:,:,None]*m[:3,0]+y[:,:,None]*m[:3,1]+side*depth/2*m[:3,2];cam=(world-t[:3,3])@t[:3,:3];z=-cam[:,:,2];k=p['pose']['intrinsics']
  u=k[0]*cam[:,:,0]/np.maximum(z,.001)+k[6];v=k[7]-k[4]*cam[:,:,1]/np.maximum(z,.001)
  im=np.asarray(Image.open(path).convert('RGB'));hh,ww=im.shape[:2];assert (ww,hh)==(p['width'],p['height'])
  valid=(z>.1)&(u>=1)&(u<ww-1)&(v>=1)&(v<hh-1)&runs
  rgb=im[np.clip(v.astype(int),0,hh-1),np.clip(u.astype(int),0,ww-1)].astype('float32');rgb[~valid]=np.nan;vals.append(rgb)
 if len(vals)<2:continue
 import warnings
 with warnings.catch_warnings():
  warnings.simplefilter('ignore',RuntimeWarning);med=np.nanmedian(vals,axis=0)
 # Permit texture only when two independent images agree at the projected position.
 arr=np.stack(vals);consensus=np.sum(np.max(abs(arr-med),axis=3)<=24,axis=0)>=2
 # Fill unobserved pixels with a low-contrast material estimate, never replicate photographed handles or full doors.
 print("support", len(vals),[int(np.isfinite(v[:,:,0]).sum()) for v in vals],int(consensus.sum()),int(runs.sum()))
 if consensus.sum()<.05*runs.sum():
  # Sparse evidence cannot texture the entire facade in-place. Search a contiguous
  # repeatable patch, not a global colour picked from disjoint observations.
  candidates=[]
  for yy in range(0,H-48,4):
   for xx in range(0,W-32,4):
    support=consensus[yy:yy+48,xx:xx+32].mean()
    if support>=.90:candidates.append((support,yy,xx))
  if not candidates:
   # Require a fully photographed swatch, some corroboration, modest variation
   # and primarily vertical grain, to avoid copying a sharp frame or handle.
   good=[]
   for frame,vdata in enumerate(vals):
    for yy in range(0,H-48,8):
     for xx in range(0,W-32,8):
      pp=vdata[yy:yy+48,xx:xx+32]
      if not np.isfinite(pp).all():continue
      same=consensus[yy:yy+48,xx:xx+32] & (np.max(abs(pp-med[yy:yy+48,xx:xx+32]),axis=2)<=24)
      share=same.mean()
      if share<.10:continue
      gray=pp.mean(axis=2);dx=np.abs(np.diff(gray,axis=1));dy=np.abs(np.diff(gray,axis=0))
      if not (2<gray.std()<20 and dx.mean()>dy.mean() and np.percentile(dx,98)<20):continue
      good.append((share,frame,yy,xx))
   if not good:continue
   share,frame,yy,xx=max(good);patch=vals[frame][yy:yy+48,xx:xx+32];col=np.median(patch,axis=(0,1))
   patch=np.vstack([patch,patch[::-1]]);patch=np.hstack([patch,patch[:,::-1]])
   Image.fromarray(patch.astype('uint8')).save(out/f'{key}-tile.png')
   reports.append(dict(key=key,mode='single-frame-grain-with-partial-corroboration',patchSupport=float(share),fraction=consensus.sum()/runs.sum(),rgb=col.tolist(),photoID=used[frame],object=o,filename=f'{key}-tile.png',tileMetres=[64*width/W,96*h/H]));continue
  _,yy,xx=max(candidates)
  patch=med[yy:yy+48,xx:xx+32].copy();m2=consensus[yy:yy+48,xx:xx+32];col=np.median(patch[m2],axis=0);patch[~m2]=col
  patch=np.vstack([patch,patch[::-1]]);patch=np.hstack([patch,patch[:,::-1]])
  Image.fromarray(patch.astype('uint8')).save(out/f'{key}-tile.png')
  reports.append(dict(key=key,mode='repeating-photo-patch',patchSupport=float(m2.mean()),fraction=consensus.sum()/runs.sum(),rgb=col.tolist(),photos=used,object=o,filename=f'{key}-tile.png',tileMetres=[64*width/W,96*h/H]));continue
 rgb=np.nanmedian(med[consensus],axis=0);fill=np.broadcast_to(rgb,med.shape).copy()
 fill[consensus]=med[consensus];img=Image.fromarray(np.uint8(np.clip(fill,0,255)));img.save(out/f'{key}.png')
 Image.fromarray(np.uint8(consensus)*255).save(out/f'{key}-mask.png')
 reports.append(dict(key=key,side=float(sides[0]),fraction=consensus.sum()/runs.sum(),rgb=rgb.tolist(),photos=used,object=o,filename=f'{key}.png'))
(out/'atlas.json').write_text(json.dumps(reports,indent=2));print([(v['fraction'],v['rgb']) for v in reports])
