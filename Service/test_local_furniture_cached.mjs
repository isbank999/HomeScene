import test from 'node:test';
import assert from 'node:assert/strict';
import {run} from './local_furniture_cached.mjs';
import {run as single} from './local_furniture_single_pass.mjs';

const args={'--runtime':'not-loaded','--models':'not-loaded','--packet':'not-loaded',
 '--output':'not-written','--cache':'not-created'};
test('fixed ONNX dimensions are rejected before loading models or touching outputs',async()=>{
 for(const size of [512,640,NaN])await assert.rejects(run({...args,'--size':String(size)}),/fixed 800x800/);
});
test('budget and caption mode are validated before reading residential inputs',async()=>{
 await assert.rejects(run({...args,'--caption-mode':'custom'}),/Unsupported caption mode/);
 for(const n of [0,-1,65,1.2,NaN])await assert.rejects(run({...args,'--max-items':String(n)}),/Invalid detector budget/);
});
test('single-pass entry point cannot silently select three-pass semantics',async()=>{
 await assert.rejects(single({...args,'--caption-mode':'separate'}),/requires combined/);
});
