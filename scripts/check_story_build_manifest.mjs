// Test the discovery regex extracted from the production Swift source.
// The specimens are strings. They are never imported, evaluated or fetched.
import {readFileSync} from 'node:fs';
import assert from 'node:assert/strict';

const swift=readFileSync(new URL('../Sources/ReaderDomain/StoryTavernBuildManifest.swift',import.meta.url),'utf8');
const pattern=swift.match(/pattern: #"(.*)"#/)[1];
assert.ok(pattern.startsWith('(?s)'));
const expression=new RegExp(pattern.slice(4),'gs');
let total=0;
function sample(script,...expected) {
  const actual=[];
  for(const match of script.matchAll(expression)){
    if(match[2])actual.push([match[1]?'helper':'fetch',match[2]]);
    if(match[3])actual.push(['worker',match[3]]);
    if(match[4])actual.push(['url',match[4]]);
  }
  assert.deepEqual(actual,expected);
  total++;
}
sample('async function load(){return v||=fetch(s("out/manifest.json"),{cache:"no-cache"})}',
       ['helper','out/manifest.json']);
sample('fetch ( asset ( `release/manifest.json` ) )', ['helper','release/manifest.json']);
sample("await fetch(helper.url('目录/asset-manifest.json'))", ['helper','目录/asset-manifest.json']);
sample("Promise.all([fetch('./build/manifest.json'),fetch(`view/manifest.json`)])",
       ['fetch','./build/manifest.json'],['fetch','view/manifest.json']);
sample("fetch(new URL('../manifest.json',import.meta.url))", ['url','../manifest.json']);
sample('new Worker(new URL("../assets/check-worker.js",import.meta.url),{type:"module"})',
       ['worker','../assets/check-worker.js']);
sample('new Worker(new URL(""+new URL("../assets/runtime.worker-test.js",import.meta.url).href,""+import.meta.url),{type:"module"})',
       ['worker','../assets/runtime.worker-test.js']);
sample("new SharedWorker( new URL(`../assets/compute.mjs`, import.meta.url) )", ['worker','../assets/compute.mjs']);
sample('new Worker("./assets/synthetic.js")', ['worker','./assets/synthetic.js']);
sample('const handler = new URL("./worker-mini.js",import.meta.url); new Worker(handler);', ['url','./worker-mini.js']);
sample('// fetch(asset("ignore/manifest.json"))\n/* new Worker("ignore.js") */ fetch("./only.json")', ['fetch','./only.json']);
sample("const note='fetch(asset(\"ignore/manifest.json\"))'; let other=`new Worker('ignore.js')`");
sample('fetch(config.name);new Worker(path);fetch(folder + "/manifest.json"); fetch("partial/manifest.json"+suffix)');
sample('let extensionfetch = other; extensionfetch("ignored/manifest.json"); const fetcher="fetch";');

// Apply the production declaration and URL expressions to the exact native
// fixture. RegExp.index and NSRegularExpression locations both use UTF-16.
const bindings = swift.split('private static let workerBindings = ')[1].match(/pattern: #"(.*)"#/)[1];
const bindingExpression = new RegExp(bindings.slice(4),'gs');
function boundWorker(script,...expected) {
  const blocks=[new Map()], offsets=new Set();
  for(const m of script.matchAll(bindingExpression)) {
    const block=blocks.at(-1);
    if(m[1]) block.set(m[1],m.index+m[0].length);
    else if(m[2] && block.has(m[2])) offsets.add(block.get(m[2]));
    else if(m[3]==='{') blocks.push(new Map());
    else if(m[3]==='}' && blocks.length>1) blocks.pop();
  }
  const paths=[...script.matchAll(expression)].filter(m=>m[4] && offsets.has(m.index)).map(m=>m[4]);
  assert.deepEqual(paths,expected);
  total++;
}
const native=readFileSync(new URL('../Tests/YueJingHostTests/StoryTavernBrowserTests.swift',import.meta.url),'utf8');
const lazy=native.split('"/sample/dist/shared/lazy.js": #"""')[1].split('"""#')[0];
boundWorker(lazy,'../assets/compute.js');
boundWorker('/* 🫧 */ const $src = new URL("./compute.mjs", import.meta.url); new SharedWorker($src.href);','./compute.mjs');
boundWorker('const a=new URL("./ordinary.js",import.meta.url); // new Worker(a)\n "new Worker(a)"');
boundWorker('function f(){const src=new URL("./unused.js",import.meta.url)} function g(src){new Worker(src)}');
boundWorker('let url=new URL("./changed.js",import.meta.url); url=other; new Worker(url);');
boundWorker('const url=new URL("./unused.js",import.meta.url); new Worker(url + suffix);');
boundWorker('const url=new URL("./unused.js",import.meta.url); new Worker(other);');
console.log('OFFLINE_BUILD_MANIFEST discovery='+total+' native=0 network=0 externalCode=0');
