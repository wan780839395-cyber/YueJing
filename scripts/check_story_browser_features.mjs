// Remove individual APIs in a disposable VM so that modern Node cannot hide
// a dependency on newer WebKit. This is not an iOS JS engine simulation.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';
const source=readFileSync(new URL('story_tavern_compat.js',import.meta.url),'utf8');
const init=new vm.Script(source);
const world=vm.createContext({AbortController,AbortSignal:class {},DOMException,setTimeout});
const run=code=>vm.runInContext(code,world);
run('delete Object.hasOwn; delete Object.groupBy; delete Map.groupBy; delete Promise.withResolvers; '+
  'for (const k of ["findLastIndex","findLast","toReversed","toSorted","toSpliced","with"]) delete Array.prototype[k]');
init.runInContext(world);
let n=0;
function equal(actual,expected,label){assert.deepEqual(structuredClone(actual),expected,label);n++;}
equal(run('Object.hasOwn({x:1},"x") && !Object.hasOwn({},"valueOf")'),true,'own keys');
equal(run('Array.from(Map.groupBy([{id:2},{id:1},{id:2}],e=>e.id))'),
  [[2,[{id:2},{id:2}]],[1,[{id:1}]]],'prompt viewer sections and stable insertion order');
equal(run('const owner={};Map.groupBy([1,3,5],(v,i)=>i===1?1:owner).get(owner)'),[1,5],'object identity and index');
equal(run('const groups=Object.groupBy("aab",x=>x==="b"?x:"__proto__"); [Object.getPrototypeOf(groups),groups.__proto__,groups.b]'),
  [null,['a','a'],['b']],'safe object grouping');
assert.throws(()=>run('Map.groupBy([],null)'),/callback/);n++;
equal(run('const xs=[2,3,1,3];xs.toSorted((a,b)=>a-b)'),[1,2,3,3],'sorted copy');
equal(run('xs.toReversed()'),[3,1,3,2],'reverse copy');
equal(run('xs.toSpliced(1,2,10)'),[2,10,3],'splice copy');
equal(run('xs.toSpliced(-2)'),[2,3],'omitted delete count');
equal(run('xs.toSpliced()'),[2,3,1,3],'no arguments');
equal(run('xs.with(-1,7)'),[2,3,1,7],'negative replacement');
assert.throws(()=>run('xs.with(4,2)'),/index/);n++;
equal(run('[xs.findLastIndex(e=>e===3),xs.findLast(e=>e<3),xs.findLastIndex(()=>false),xs.findLast(()=>false)]'),
  [3,1,-1,undefined],'reverse lookup');
equal(run('xs'),[2,3,1,3],'source not edited');
equal(run('Object.keys(Array.prototype).includes("toSpliced")'),false,'non-enumerable shims');
const gate=run('Promise.withResolvers()');
gate.resolve('ok');
equal(await gate.promise,'ok','promise resolution');
const a=new AbortController(),b=new AbortController();
const mix=world.AbortSignal.any([a.signal,b.signal,b.signal]);
equal(mix.aborted,false,'pending compound signal');
b.abort('stop');a.abort('late');
equal([mix.aborted,mix.reason],[true,'stop'],'first abort only');
equal(world.AbortSignal.any([a.signal,b.signal]).reason,'late','already revoked');
const timeout=world.AbortSignal.timeout(1);
await new Promise(ok=>timeout.addEventListener('abort',ok,{once:true}));
equal(timeout.reason.name,'TimeoutError','timeout');
const keep=run('Map.groupBy');
init.runInContext(world);
assert.strictEqual(run('Map.groupBy'),keep);n++;
const fresh=vm.createContext({});
vm.runInContext('Map.groupBy=()=>51;Array.prototype.toSorted=()=>52;',fresh);
init.runInContext(fresh);
equal(vm.runInContext('[Map.groupBy(),[].toSorted()]',fresh),[51,52],'never replace resident implementations');
console.log('OFFLINE_BROWSER_FEATURES checks='+n+' native=0 network=0');
