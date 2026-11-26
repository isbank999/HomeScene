from pathlib import Path
import sys,json,os
config=json.loads(Path(os.environ['HS_INTERIOR_RUN']).read_bytes())
out=Path(config['output']); r=Path(__file__).resolve().parents[2];sys.path.insert(0,str(r/'Service'));sys.path.insert(0,str(r/'Scripts/Blender'))
lib=Path(config['library']);vdir=Path(config['views']);modeldir=Path(config['model'])
read=lambda p:json.loads(Path(p).read_bytes())
from PIL import Image
import numpy as np
for rec in read(out/'atlas.json'):
 if 'tileMetres' not in rec:continue
 a=np.asarray(Image.open(out/rec['filename'])).astype(float)
 # Preserve column-wise wood variation, discard captured lighting gradients that tile into squares.
 base=np.median(a,axis=(0,1));cols=np.median(a,axis=0);low=sum(np.roll(cols,i,axis=0) for i in range(-8,9))/17
 Image.fromarray(np.uint8(np.clip(np.broadcast_to(base+cols-low,a.shape),0,255))).save(out/(rec['key']+'-grain.png'))
