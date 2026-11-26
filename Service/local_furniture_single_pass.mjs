// Combined-caption compatibility entry point; the legacy detector is unchanged.
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {run as cachedRun} from './local_furniture_cached.mjs';
export async function run(args){
 if(args['--caption-mode']&&args['--caption-mode']!=='combined')throw Error('Single-pass entry point requires combined captions');
 return cachedRun({...args,'--caption-mode':'combined'});
}
if(process.argv[1]&&path.resolve(process.argv[1])===fileURLToPath(import.meta.url)){
 const args={};for(let i=2;i<process.argv.length;i+=2)args[process.argv[i]]=process.argv[i+1];await run(args);
}
