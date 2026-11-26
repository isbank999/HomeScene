// Pure, auditable phrase-span decoding. Scores are uncalibrated model evidence.
import crypto from 'node:crypto';
export const sha=value=>crypto.createHash('sha256').update(value).digest('hex');
export const canonical=value=>JSON.stringify(sort(value));
function sort(value){return Array.isArray(value)?value.map(sort):value&&typeof value==='object'?Object.fromEntries(Object.keys(value).sort().map(k=>[k,sort(value[k])])):value;}
function require(value,message){if(!value)throw Error(message);}

export function compilePhrases(tokenizer,spec){
 const entries=[];for(const group of ['category','parts','accessories'])for(const text of spec[group])entries.push({group,text});
 const caption=entries.map(e=>e.text).join(' '),ids=tokenizer.encode(caption);
 const cls=tokenizer.encode(''),flat=[cls[0]];let offset=1;
 for(const entry of entries){
  const tokens=tokenizer.encode(entry.text,{add_special_tokens:false});
  const article=entry.text.startsWith('an ')?'an':entry.text.startsWith('a ')?'a':null;
  const prefix=article?tokenizer.encode(article,{add_special_tokens:false}).length:0;
  const period=tokenizer.encode('.',{add_special_tokens:false});
  require(period.length===1&&tokens.at(-1)===period[0],'Registered phrase must end with a separate period');
  entry.start=offset;entry.end=offset+tokens.length;
  entry.contentIndices=Array.from({length:tokens.length-prefix-1},(_,i)=>offset+prefix+i);
  require(entry.contentIndices.length>0,'Empty phrase content');flat.push(...tokens);offset+=tokens.length;
 }
 flat.push(cls.at(-1));require(canonical(flat)===canonical(ids),'Phrase token spans do not reproduce full caption');
 require(ids.length<=256,'Registered caption would be truncated');
 return {caption,ids,entries,version:'registered-content-token-spans-v1'};
}

export function sigmoid(value){
 require(!Number.isNaN(value)&&value!==Infinity,'Invalid detector logit');
 return value>=0?1/(1+Math.exp(-value)):Math.exp(value)/(1+Math.exp(value));
}

export function decodeSpans(logits,boxes,logitDims,boxDims,plan,size,{threshold=.15,ambiguityMargin=.05}={}){
 require(logitDims.length===3&&logitDims[0]===1&&boxDims.length===3&&boxDims[0]===1&&boxDims[1]===logitDims[1]&&boxDims[2]===4,'Unexpected detector shape');
 const queries=logitDims[1],width=logitDims[2];require(queries>0&&queries<=2000&&width===256&&plan.ids.length<=width,'Unsupported detector tensor size');
 require(logits.length===queries*width&&boxes.length===queries*4,'Truncated detector tensors');
 const groups=Object.fromEntries(['category','parts','accessories'].map(name=>[name,{name,labels:plan.entries.filter(e=>e.group===name).map(e=>e.text),detections:[]} ]));
 const stats={ambiguousAssignments:0,belowThreshold:0,queryCount:queries};
 for(let q=0;q<queries;q++){
  const scores=plan.entries.map(entry=>{
   const values=entry.contentIndices.map(i=>sigmoid(logits[q*width+i]));
   return {entry,score:Math.min(...values),meanContentScore:values.reduce((a,b)=>a+b,0)/values.length};
  });
  const [cx,cy,w,h]=Array.from(boxes.slice(q*4,q*4+4));
  require([cx,cy,w,h].every(Number.isFinite),'Invalid detector box');if(w<=0||h<=0)continue;
  const bounds={xmin:Math.floor((cx-w/2)*size[0]),ymin:Math.floor((cy-h/2)*size[1]),xmax:Math.floor((cx+w/2)*size[0]),ymax:Math.floor((cy+h/2)*size[1])};
  if(bounds.xmin>=bounds.xmax||bounds.ymin>=bounds.ymax)continue;
  for(const name of Object.keys(groups)){
   const ranked=scores.filter(s=>s.entry.group===name).sort((a,b)=>b.score-a.score||a.entry.text.localeCompare(b.entry.text));
   if(!ranked.length||ranked[0].score<threshold){stats.belowThreshold++;continue;}
   const best=ranked[0],gap=ranked.length>1?best.score-ranked[1].score:null;
   if(gap!==null&&gap<ambiguityMargin){stats.ambiguousAssignments++;continue;}
   groups[name].detections.push({label:best.entry.text,score:best.score,minimumContentScore:best.score,meanContentScore:best.meanContentScore,
    phraseMargin:gap,queryIndex:q,contentTokenIndices:best.entry.contentIndices,
    box:bounds});
  }
 }
 for(const group of Object.values(groups))group.detections.sort((a,b)=>b.score-a.score||a.queryIndex-b.queryIndex);
 return {groups:Object.values(groups),stats};
}

export function cacheKey(input){return sha(canonical(input));}
export function validateCache(record,input,files){
 require(record.version==='grounded-raw-tensors-v1'&&record.key===cacheKey(input)&&canonical(record.input)===canonical(input),'Stale raw tensor cache');
 for(const field of ['logits','boxes']){
  const meta=record[field],data=files[field];require(meta.dtype==='float32-le'&&Array.isArray(meta.dims)&&meta.dims.length===3,'Unsupported cached tensor');
  require(meta.dims.every(n=>Number.isInteger(n)&&n>0)&&meta.dims.reduce((a,b)=>a*b,1)*4===data.length&&data.length<=4_000_000&&sha(data)===meta.sha256,'Changed raw tensor bytes');
  for(let offset=0;offset<data.length;offset+=4){
   const value=data.readFloatLE(offset);
   require(field==='logits'?(!Number.isNaN(value)&&value!==Infinity):Number.isFinite(value),'Invalid cached tensor value');
  }
 }
 require(record.logits.dims[0]===1&&record.logits.dims[2]===256&&record.boxes.dims[0]===1&&record.boxes.dims[1]===record.logits.dims[1]&&record.boxes.dims[2]===4,'Incompatible cached tensor shapes');
 return true;
}
