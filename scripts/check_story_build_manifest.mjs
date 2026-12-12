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
console.log('OFFLINE_BUILD_MANIFEST discovery='+total+' native=0 network=0 externalCode=0');
