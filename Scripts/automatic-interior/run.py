"""Trusted local CLI. Input describes an existing structural shell and its anchor map."""
import argparse,base64,hashlib,json,os,struct,subprocess,sys,time
from pathlib import Path
def digest(p):return hashlib.sha256(Path(p).read_bytes()).hexdigest()
def run(config_path,out):
 c=json.loads(config_path.read_bytes());s=json.loads(Path(c['submission']).read_bytes())
 if digest(c['shell'])!=c['shellSHA256'] or hashlib.sha256(base64.b64decode(s['layoutData'])).hexdigest()!=c['layoutDigest'] or s['inputs']['layoutDigest']!=c['layoutDigest']:raise ValueError('Shell/layout receipt mismatch')
 if len(set(c['anchors'].values()))!=len(c['anchors']):raise ValueError('Duplicate anchor')
 out.mkdir(parents=True,exist_ok=False);c['output']=str(out.resolve());cfg=out/'run.json';cfg.write_text(json.dumps(c));logs=[]
 env={**os.environ,'HS_INTERIOR_RUN':str(cfg.resolve()),'HF_HUB_OFFLINE':'1','TRANSFORMERS_OFFLINE':'1'}
 for stage in ('choose','chair','assemble','surface','grain','finish'):
  script=Path(__file__).resolve().with_name(stage+'.py');cmd=([c['blender'],'-b','--python-exit-code','1','-P'] if stage in ('assemble','finish') else [c['python']])+[str(script)]
  start=time.monotonic()
  with (out/(stage+'.log')).open('w') as log:subprocess.run(cmd,env=env,stdout=log,stderr=subprocess.STDOUT,check=True)
  logs.append({'stage':stage,'seconds':round(time.monotonic()-start,2),'scriptSHA256':digest(script)})
 b=(out/'automatic.glb').read_bytes()
 if b[:4]!=b'glTF' or len(b)!=struct.unpack_from('<I',b,8)[0]:raise ValueError('Invalid export')
 j=json.loads(b[20:20+struct.unpack_from('<I',b,12)[0]])
 if not j.get('meshes'):raise ValueError('Empty scene')
 (out/'complete.json').write_text(json.dumps(dict(stages=logs,layoutDigest=c['layoutDigest'],shellSHA256=c['shellSHA256'],glbSHA256=digest(out/'automatic.glb'),meshCount=len(j['meshes']),productAdoption=False),indent=2))
if __name__=='__main__':
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('config',type=Path);p.add_argument('output',type=Path);a=p.parse_args();run(a.config,a.output)
