from pathlib import Path
import sys,json,os
config=json.loads(Path(os.environ['HS_INTERIOR_RUN']).read_bytes())
out=Path(config['output']); r=Path(__file__).resolve().parents[2];sys.path.insert(0,str(r/'Service'));sys.path.insert(0,str(r/'Scripts/Blender'))
lib=Path(config['library']);vdir=Path(config['views']);modeldir=Path(config['model'])
read=lambda p:json.loads(Path(p).read_bytes())
import torch,base64,math
from PIL import Image
from transformers import CLIPModel,CLIPProcessor
from furniture_photo_evidence import project_box
data=read(out/'choices.json');s=read(config['submission']);photos={p['id']:p for p in json.loads(base64.b64decode(s['photosData']))};paths=read(config['photoPaths']);reports=[]
for row in data['rows']:
 if row['object']['category']!='chair' or len(row['views'])<2:continue
 prompts=['a high-back swivel office chair with armrests','a four-legged chair without armrests','an upholstered office chair on a caster base','an upholstered dining chair on four legs']
 torch.set_num_threads(2);model=CLIPModel.from_pretrained(modeldir,local_files_only=True).eval();processor=CLIPProcessor.from_pretrained(modeldir,local_files_only=True)
 ims=[]
 for pid in row['views']:
  p=photos[pid];im=Image.open(paths[pid]).convert('RGB').rotate(-p['pose']['displayRotation'],expand=True);poly,_=project_box(p,row['object']);xs,ys=zip(*poly);ims.append(im.crop((int(min(xs)*im.width),int(min(ys)*im.height),math.ceil(max(xs)*im.width),math.ceil(max(ys)*im.height))))
 with torch.inference_mode(): logits=model(**processor(text=prompts,images=ims,return_tensors='pt',padding=True)).logits_per_image.tolist()
 ds=[[x[0]-x[1],x[2]-x[3]] for x in logits]
 result=dict(prompts=prompts,views=row['views'],pairMargins=ds,allAgreeSwivel=all(min(p)>0 for p in ds),calibrated=False)
 
 
 # Match a consensus query to independently classified library renders.
 views=read(vdir/'index.json')['views'];families={}
 for aid in row['options']:
  refs=[]
  for v in views:
   if v['assetID']!=aid:continue
   im=Image.open(vdir/v['file']).convert('RGBA');bg=Image.new('RGB',im.size,(135,135,135));bg.paste(im,mask=im.getchannel('A'));refs.append(bg)
  with torch.inference_mode(): vals=model(**processor(text=prompts,images=refs,return_tensors='pt',padding=True)).logits_per_image.tolist()
  families[aid]=[sum(v[a]-v[b]>0 for v in vals) for a,b in [(0,1),(2,3)]]
 scores=row['scores'];best=min(scores.values());agree=lambda sign:len(ds)>=2 and all(min([sign*m for m in pair])>0 for pair in ds)
 sign=1 if agree(1) else -1 if agree(-1) else 0
 eligible=[k for k,v in families.items() if scores[k]-best<=.02 and sign and all((n>=3 if sign==1 else n<=1) for n in v)]
 chosen=min(eligible,key=scores.get) if eligible else row['selected']
 reports.append(dict(source=row['object']['id'],before=row['selected'],after=chosen,votes=families,margins=ds));row['selected']=chosen
(out/'selected.json').write_text(json.dumps(data));(out/'chair-votes.json').write_text(json.dumps(reports))
