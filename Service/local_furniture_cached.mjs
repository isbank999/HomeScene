// Experimental immutable tensor cache; no implicit production-contract promotion.
import fs from 'node:fs/promises';
import path from 'node:path';
import os from 'node:os';
import {fileURLToPath,pathToFileURL} from 'node:url';
import {sha,canonical,compilePhrases,decodeSpans,cacheKey,validateCache} from './grounded_phrase_decoder.mjs';

export async function run(args){
 const wallStart=performance.now();
 for(const key of ['--runtime','--models','--packet','--output','--cache'])if(!args[key])throw Error('Missing '+key);
 const size=Number(args['--size']??800);
 if(size!==800)throw Error('Pinned ONNX export has fixed 800x800 input; a smaller input requires a separately validated export');
 if(os.endianness()!=='LE')throw Error('Unsupported cache byte order');
 const replayOnly=args['--replay-only']==='true';
 const mode=args['--caption-mode']??'separate';
 if(!['combined','separate'].includes(mode))throw Error('Unsupported caption mode');
 const maximumImages=Number(args['--max-items']??64);
 if(!Number.isInteger(maximumImages)||maximumImages<1||maximumImages>64)throw Error('Invalid detector budget');
 const protocolBytes=await fs.readFile(path.join(path.dirname(fileURLToPath(import.meta.url)),'furniture_part_protocol.json'));
 const protocol=JSON.parse(protocolBytes),packetBytes=await fs.readFile(args['--packet']),packet=JSON.parse(packetBytes);
 if(packet.version!==1||!Array.isArray(packet.items)||packet.items.length>64)throw Error('Unsupported input packet');
 if(protocol.modelID!=='onnx-community/grounding-dino-tiny-ONNX'||protocol.modelRevision!=='ff690b0a8050566c290287545bd059350f3e9096')throw Error('Unpinned detector');
 for(const record of protocol.modelFiles){
  const data=await fs.readFile(path.join(args['--models'],'grounding-dino-tiny',record.file));
  if(data.length!==record.bytes||sha(data)!==record.sha256)throw Error('Model file changed: '+record.file);
 }
 const runtime=path.resolve(args['--runtime']),info=JSON.parse(await fs.readFile(path.resolve(path.dirname(runtime),'../package.json')));
 if(info.version!=='3.8.1')throw Error('Unexpected runtime version');
 const {AutoTokenizer,AutoProcessor,AutoModelForZeroShotObjectDetection,RawImage,Tensor,env}=await import(pathToFileURL(runtime));
 env.allowRemoteModels=false;env.allowLocalModels=true;env.localModelPath=path.resolve(args['--models'])+path.sep;
 globalThis.fetch=async()=>{throw Error('Network disabled in local detector');};
 const cache=path.resolve(args['--cache']);await fs.mkdir(cache,{recursive:true});
 const start=performance.now();
 const tokenizer=await AutoTokenizer.from_pretrained('grounding-dino-tiny');
 const processor=await AutoProcessor.from_pretrained('grounding-dino-tiny');
 processor.image_processor.size={width:size,height:size};processor.image_processor.pad_size={width:size,height:size};
 const runtimeDigest=sha(await fs.readFile(runtime));let model=null,hits=0,misses=0,totalForward=0;
 const observations=[],stockObservations=[],rawRecords=[];
 try{
  for(const [index,item] of packet.items.entries()){
   const bytes=await fs.readFile(item.path);if(sha(bytes)!==item.cropDigest)throw Error('Source crop changed');
   const image=await RawImage.read(item.path),spec=protocol.categories[item.sourceCategory];
   if(image.width!==item.cropImageSize[0]||image.height!==item.cropImageSize[1])throw Error('Source image size changed');
   const base={sourceObjectID:item.sourceObjectID,photoID:item.photoID,photoDigest:item.photoDigest,
    cropDigest:item.cropDigest,sourceCategory:item.sourceCategory,cropImageSize:[image.width,image.height]};
   if(index>=maximumImages||!spec){
    const status=index>=maximumImages?'not-evaluated-budget':'unsupported-category';
    observations.push({...base,status,groups:[]});stockObservations.push({...base,status,groups:[]});continue;
   }
   const rowGroups=[],stockGroups=[],unrouted=[],decoderStats=[];
   const passes=mode==='combined'?['combined']:['category','parts','accessories'];
   for(const pass of passes){
   const planSpec=pass==='combined'?spec:Object.fromEntries(['category','parts','accessories'].map(g=>[g,g===pass?spec[g]:[]]));
   const plan=compilePhrases(tokenizer,planSpec);
   const input={cropDigest:item.cropDigest,cropImageSize:[image.width,image.height],caption:plan.caption,tokenIDs:plan.ids,
    preprocessing:{width:size,height:size},modelRevision:protocol.modelRevision,modelFiles:protocol.modelFiles.map(f=>[f.file,f.sha256]),
    runtimeVersion:info.version,runtimeDigest,node:process.version,platform:process.platform,arch:process.arch,threads:2,
    forwardProfile:pass==='combined'?'single-image-all-registered-phrases-v1':'single-image-registered-group-v1:'+pass,
    protocolDigest:sha(protocolBytes)};
   const key=cacheKey(input),recordPath=path.join(cache,key+'.json');let record,data,boxes,cacheHit=false;
   try{
    record=JSON.parse(await fs.readFile(recordPath));
    const files={logits:await fs.readFile(path.join(cache,key+'-logits.f32')),boxes:await fs.readFile(path.join(cache,key+'-boxes.f32'))};
    validateCache(record,input,files);data=toFloats(files.logits);boxes=toFloats(files.boxes);cacheHit=true;hits++;
   }catch(error){
    if(error.code!=='ENOENT')throw error;
    // A partial cache is an error, never an implicit model replay.
    if(await exists(recordPath)||await exists(path.join(cache,key+'-logits.f32'))||await exists(path.join(cache,key+'-boxes.f32')))throw Error('Incomplete immutable cache');
    if(replayOnly)throw Error('Raw tensor cache miss in replay-only mode');
    const prepared=await processor([image]);
    if(canonical(prepared.pixel_values.dims)!==canonical([1,3,size,size]))throw Error('Unexpected image tensor dimensions');
    if(model===null)model=await AutoModelForZeroShotObjectDetection.from_pretrained('grounding-dino-tiny',{
     dtype:'q8',device:'cpu',session_options:{intraOpNumThreads:2,interOpNumThreads:1}});
    const tokens=tokenizer([plan.caption],{padding:true,truncation:false}),begin=performance.now();
    const output=await model({...tokens,pixel_values:prepared.pixel_values});const seconds=(performance.now()-begin)/1000;
    totalForward+=seconds;data=Float32Array.from(output.logits.data);boxes=Float32Array.from(output.pred_boxes.data);
    const logBytes=Buffer.from(data.buffer),boxBytes=Buffer.from(boxes.buffer);
    record={version:'grounded-raw-tensors-v1',key,input,forwardSeconds:seconds,
     logits:{dims:output.logits.dims,dtype:'float32-le',sha256:sha(logBytes)},boxes:{dims:output.pred_boxes.dims,dtype:'float32-le',sha256:sha(boxBytes)}};
    validateCache(record,input,{logits:logBytes,boxes:boxBytes});
    await fs.writeFile(path.join(cache,key+'-logits.f32'),logBytes,{flag:'wx'});
    await fs.writeFile(path.join(cache,key+'-boxes.f32'),boxBytes,{flag:'wx'});
    await fs.writeFile(recordPath,canonical(record),{flag:'wx'});misses++;
   }
   const decoded=decodeSpans(data,boxes,record.logits.dims,record.boxes.dims,plan,[image.width,image.height],{threshold:protocol.outputThreshold});
   for(const group of decoded.groups){group.rawDetectionCount=group.detections.length;group.detections=group.detections.slice(0,300);}
   rowGroups.push(...decoded.groups.filter(g=>pass==='combined'||g.name===pass));decoderStats.push({pass,...decoded.stats});
   const ids=tokenizer([plan.caption],{padding:true,truncation:false}).input_ids;
   const legacy=processor.post_process_grounded_object_detection({logits:new Tensor('float32',data,record.logits.dims),pred_boxes:new Tensor('float32',boxes,record.boxes.dims)},ids,
    {box_threshold:protocol.outputThreshold,text_threshold:protocol.outputThreshold,target_sizes:[[image.height,image.width]]})[0];
   const groups=['category','parts','accessories'].filter(g=>pass==='combined'||g===pass).map(name=>({name,labels:spec[name],detections:[]}));
   for(let i=0;i<legacy.labels.length;i++){
    const [xmin,ymin,xmax,ymax]=legacy.boxes[i].map(Math.floor);if(xmin>=xmax||ymin>=ymax)continue;
    const detection={label:legacy.labels[i],score:legacy.scores[i],box:{xmin,ymin,xmax,ymax}};
    const group=groups.find(g=>g.labels.some(v=>clean(v)===clean(detection.label)));
    (group?group.detections:unrouted).push(detection);
   }
   for(const group of groups){group.rawDetectionCount=group.detections.length;group.detections=group.detections.slice(0,300);}
   stockGroups.push(...groups);
   rawRecords.push({sourceObjectID:item.sourceObjectID,photoID:item.photoID,pass,key,caption:plan.caption,plan,
    forwardSeconds:record.forwardSeconds,cacheHit,logits:record.logits,boxes:record.boxes});
   console.log(mode,pass,size,index+1,'of',packet.items.length,cacheHit?'cached':record.forwardSeconds.toFixed(2)+'s');
   }
   observations.push({...base,status:'detected',groups:rowGroups,decoderStats});
   stockObservations.push({...base,status:'detected',groups:stockGroups,unrouted});
  }
 }finally{if(model)await model.dispose();}
 const result={version:mode==='combined'?'furniture-parts-single-pass-experimental-v1':'furniture-parts-cached-experimental-v1',protocolDigest:sha(protocolBytes),
  packetDigest:sha(packetBytes),provider:'LocalGroundingDINO',modelID:protocol.modelID,modelRevision:protocol.modelRevision,
  inferenceProfile:{passesPerImage:mode==='combined'?1:3,pixels:size,captionGroupsCombined:mode==='combined',decoder:'content-token-span-min-v1',ambiguityMargin:.05},
  maximumImages,evaluatedImages:Math.min(maximumImages,packet.items.length),
  observations,stockObservations,rawRecords,seconds:(performance.now()-start)/1000,
  secondsScope:'after model-file verification and runtime import',
  endToEndSeconds:(performance.now()-wallStart)/1000,totalForwardSeconds:totalForward,
  cacheHits:hits,cacheMisses:misses,modelLoaded:model!==null,networkCalls:0,semanticIdentityVerified:false,
  automaticApplicationAllowed:false,thresholdsCalibratedOnUnseenHomes:false};
 await fs.writeFile(args['--output'],JSON.stringify(result,null,2),{flag:'wx'});return result;
}
function toFloats(buffer){return new Float32Array(buffer.buffer.slice(buffer.byteOffset,buffer.byteOffset+buffer.byteLength));}
async function exists(file){try{await fs.access(file);return true;}catch(e){if(e.code==='ENOENT')return false;throw e;}}
function clean(s){return s.trim().toLowerCase().replace(/\.$/,'').replace(/^(a|an) /,'');}

if(process.argv[1]&&path.resolve(process.argv[1])===fileURLToPath(import.meta.url)){
 const args={};for(let i=2;i<process.argv.length;i+=2)args[process.argv[i]]=process.argv[i+1];await run(args);
}
