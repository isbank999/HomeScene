import test from 'node:test';
import assert from 'node:assert/strict';
import {compilePhrases,decodeSpans,cacheKey,validateCache,sha} from './grounded_phrase_decoder.mjs';

const vocab={a:1,an:2,chair:3,seat:4,backrest:5,pillow:6,'.':7};
const tokenizer={encode(text,options={}){const ids=(text.match(/[a-z]+|\./g)||[]).map(s=>vocab[s]);return options.add_special_tokens===false?ids:[101,...ids,102];}};
const spec={category:['a chair.'],parts:['a chair seat.','a chair backrest.'],accessories:['a pillow.']};
const logit=p=>Math.log(p/(1-p));

test('phrase spans exactly reproduce full caption and exclude article/separator tokens',()=>{
 const p=compilePhrases(tokenizer,spec);assert.equal(p.entries.length,4);
 assert.deepEqual(p.entries[1].contentIndices.map(i=>p.ids[i]),[vocab.chair,vocab.seat]);
 assert.equal(p.ids.at(-1),102);assert.ok(p.entries[0].end<=p.entries[1].start);
 assert.throws(()=>compilePhrases(tokenizer,{...spec,parts:['a chair seat']}),/period/);
});

test('known phrase scores use every content token and retain original box',()=>{
 const p=compilePhrases(tokenizer,spec),data=new Float32Array(256).fill(-20),boxes=new Float32Array([.5,.5,.5,.5]);
 const seat=p.entries[1];data[seat.contentIndices[0]]=logit(.8);data[seat.contentIndices[1]]=logit(.9);
 const r=decodeSpans(data,boxes,[1,1,256],[1,1,4],p,[100,100]);
 const d=r.groups.find(g=>g.name==='parts').detections[0];assert.equal(d.label,'a chair seat.');
 assert.ok(Math.abs(d.score-.8)<1e-6);assert.ok(Math.abs(d.meanContentScore-.85)<1e-6);assert.deepEqual(d.box,{xmin:25,ymin:25,xmax:75,ymax:75});
});

test('competing part labels abstain instead of joining unrelated phrases',()=>{
 const p=compilePhrases(tokenizer,spec),data=new Float32Array(256).fill(-20);
 for(const e of p.entries.filter(e=>e.group==='parts'))for(const i of e.contentIndices)data[i]=logit(.8);
 const r=decodeSpans(data,new Float32Array([.5,.5,.5,.5]),[1,1,256],[1,1,4],p,[100,100]);
 assert.equal(r.groups.find(g=>g.name==='parts').detections.length,0);assert.equal(r.stats.ambiguousAssignments,1);
});

test('a shared parent word alone cannot become a high confidence part',()=>{
 const p=compilePhrases(tokenizer,spec),data=new Float32Array(256).fill(-20);
 data[p.entries[1].contentIndices[0]]=logit(.9);data[p.entries[1].contentIndices[1]]=logit(.01);
 const detections=decodeSpans(data,new Float32Array([.5,.5,.5,.5]),[1,1,256],[1,1,4],p,[100,100]).groups[1].detections;
 assert.equal(detections.length,0);
});

function fixture(){
 const input={cropDigest:'a'.repeat(64),caption:'a chair.',pixels:800,model:'fixed'};
 const logits=Buffer.from(new Float32Array(256).fill(-20).buffer),boxes=Buffer.from(new Float32Array([.5,.5,.5,.5]).buffer);
 const r={version:'grounded-raw-tensors-v1',key:cacheKey(input),input,
  logits:{dims:[1,1,256],dtype:'float32-le',sha256:sha(logits)},boxes:{dims:[1,1,4],dtype:'float32-le',sha256:sha(boxes)}};
 return {input,r,files:{logits,boxes}};
}

test('cache binds exact pixels, caption, preprocessing and model',()=>{
 const {input,r,files}=fixture();assert.equal(validateCache(r,input,files),true);
 for(const key of ['cropDigest','caption','pixels','model'])assert.throws(()=>validateCache(r,{...input,[key]:'different'},files),/Stale/);
 files.boxes[0]^=1;assert.throws(()=>validateCache(r,input,files),/Changed/);
});

test('even self-rehashed malformed or nonfinite cache is refused',()=>{
 const {input,r,files}=fixture();files.logits.writeFloatLE(NaN,0);r.logits.sha256=sha(files.logits);
 assert.throws(()=>validateCache(r,input,files),/Invalid/);
 const x=fixture();x.r.boxes.dims=[1,2,2];assert.throws(()=>validateCache(x.r,x.input,x.files),/shapes/);
});

test('nonfinite box and truncated tensors cannot reach downstream coordinates',()=>{
 const p=compilePhrases(tokenizer,spec),data=new Float32Array(256).fill(-20);
 assert.throws(()=>decodeSpans(data,new Float32Array([NaN,.5,.5,.5]),[1,1,256],[1,1,4],p,[100,100]),/Invalid/);
 assert.throws(()=>decodeSpans(data.slice(1),new Float32Array(4),[1,1,256],[1,1,4],p,[100,100]),/Truncated/);
});
