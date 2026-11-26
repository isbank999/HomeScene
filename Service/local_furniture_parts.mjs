// Fixed local detector. No downloads or residential image uploads are possible.
import fs from 'node:fs/promises';
import path from 'node:path';
import crypto from 'node:crypto';
import {pathToFileURL,fileURLToPath} from 'node:url';

const args={};for(let i=2;i<process.argv.length;i+=2)args[process.argv[i]]=process.argv[i+1];
for(const key of ['--runtime','--models','--packet','--output'])if(!args[key])throw Error('Missing '+key);
const sha=value=>crypto.createHash('sha256').update(value).digest('hex');
const protocolBytes=await fs.readFile(path.join(path.dirname(fileURLToPath(import.meta.url)),'furniture_part_protocol.json'));
const protocol=JSON.parse(protocolBytes),packetBytes=await fs.readFile(args['--packet']),packet=JSON.parse(packetBytes);
const maximumImages=Number(args['--max-items']??64);
if(!Number.isInteger(maximumImages)||maximumImages<1||maximumImages>64)throw Error('Invalid detector budget');
if(packet.version!==1||!Array.isArray(packet.items)||packet.items.length>64)throw Error('Unsupported detector packet');
if(protocol.modelID!=='onnx-community/grounding-dino-tiny-ONNX'||protocol.modelRevision!=='ff690b0a8050566c290287545bd059350f3e9096')throw Error('Unpinned model');
for(const item of protocol.modelFiles){
 const data=await fs.readFile(path.join(args['--models'],'grounding-dino-tiny',item.file));
 if(data.length!==item.bytes||sha(data)!==item.sha256)throw Error('Model file changed: '+item.file);
}
const runtime=path.resolve(args['--runtime']),info=JSON.parse(await fs.readFile(path.resolve(path.dirname(runtime),'../package.json')));
if(info.version!=='3.8.1')throw Error('Unexpected Transformers.js runtime');
const {pipeline,env,RawImage}=await import(pathToFileURL(runtime));
env.allowRemoteModels=false;env.allowLocalModels=true;env.localModelPath=path.resolve(args['--models'])+path.sep;
globalThis.fetch=async()=>{throw Error('Network disabled in furniture part inference');};
const started=performance.now(),model=packet.items.length?await pipeline('zero-shot-object-detection','grounding-dino-tiny',{
 dtype:'q8',device:'cpu',session_options:{intraOpNumThreads:2,interOpNumThreads:1}}):null;
const observations=[];
try{
 for(const [index,item] of packet.items.entries()){
  const bytes=await fs.readFile(item.path);if(sha(bytes)!==item.cropDigest)throw Error('Source crop changed');
  const image=await RawImage.read(item.path),spec=protocol.categories[item.sourceCategory];
  if(item.cropImageSize&&(image.width!==item.cropImageSize[0]||image.height!==item.cropImageSize[1]))throw Error('Source crop size changed');
  const row={sourceObjectID:item.sourceObjectID,photoID:item.photoID,photoDigest:item.photoDigest,cropDigest:item.cropDigest,
   sourceCategory:item.sourceCategory,cropImageSize:[image.width,image.height],status:spec?'detected':'unsupported-category',groups:[]};
  if(index>=maximumImages)row.status='not-evaluated-budget';
  if(spec&&index<maximumImages)for(const name of ['category','parts','accessories']){
   const labels=spec[name],begin=performance.now();
   const detections=await model(image,[labels.join(' ')],{threshold:protocol.outputThreshold});
   row.groups.push({name,labels,detections,seconds:(performance.now()-begin)/1000});
  }
  observations.push(row);console.log('Detected',index+1,'of',packet.items.length,flushHint(row));
 }
}finally{if(model)await model.dispose();}
function flushHint(row){return row.groups.map(g=>g.name+':'+g.detections.length).join(' ');}
await fs.writeFile(args['--output'],JSON.stringify({version:protocol.version,protocolDigest:sha(protocolBytes),
 packetDigest:sha(packetBytes),modelID:protocol.modelID,modelRevision:protocol.modelRevision,
 runtime:'transformers.js 3.8.1 CPU q8',provider:'LocalGroundingDINO',observations,
 maximumImages,evaluatedImages:Math.min(maximumImages,packet.items.length),
 seconds:(performance.now()-started)/1000,networkCalls:0,semanticIdentityVerified:false,
 thresholdsCalibratedOnUnseenHomes:false,automaticApplicationAllowed:false},null,2),{flag:'wx'});
