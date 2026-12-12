// Exercise only the two production Promise adapters. No installed scripts,
// WebKit, native credential lookup, network or model call is involved.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';

let checks = 0;
for (const host of ['StoryPersistentWebHost', 'StoryGameplayEnhancementSheets']) {
  const source = readFileSync(new URL('../App/Story/' + host + '.swift', import.meta.url), 'utf8');
  const bridge = source.match(/\(payload,progress,signal\) => new Promise\(\(resolve,reject\)=>\{[\s\S]*?postBridge\(\{\.\.\.payload,callId\}\);\s*\}\)/)?.[0];
  const resolve = source.match(/window\.__stResolveHostCall = function\(callId,[\s\S]*?\n\s*\};/)?.[0];
  const progress = source.match(/window\.__yjTaskProgress=\(id,text,streaming\)=>[^\n]*;/)?.[0];
  assert.ok(bridge && resolve && progress, host);
  const posts = [];
  const env = {window:{}, hostPageID:'synthetic', DOMException, postBridge:event=>posts.push(event)};
  vm.runInNewContext('const pendingHostCalls={};let nextHostCallId=1;\n' + resolve + '\n' + progress +
    '\nwindow.call=' + bridge + ';\nwindow.pending=()=>Object.keys(pendingHostCalls).length;', env);
  const api = env.window;
  const calls = ['generateRaw', 'serviceFetch'];
  if (host === 'StoryPersistentWebHost') calls.push('agentToolRequest');
  for (const type of calls) {
    const payload = {type, messages:[{role:'user',content:'local'}], parameters:{max_tokens:50}};
    const sent = posts.length;
    const early = new AbortController();
    early.abort();
    await assert.rejects(api.call(payload, undefined, early.signal), {name:'AbortError'});
    assert.equal(posts.length, sent);
    assert.equal(api.pending(), 0);
    checks += 3;
    const a = new AbortController(), b = new AbortController();
    const values = [];
    const first = api.call(payload, (text, stream)=>values.push([text,stream]), a.signal);
    const second = api.call(payload, (text, stream)=>values.push([text,stream]), b.signal);
    const [one, two] = posts.slice(sent).map(m => m.callId);
    assert.notEqual(one, two);
    api.__yjTaskProgress(one, 'partial', true);
    a.abort();
    a.abort();
    await assert.rejects(first, {name:'AbortError'});
    assert.equal(api.pending(), 1);
    assert.equal(posts.at(-1).type, 'abortServiceFetch');
    assert.equal(posts.at(-1).callId, one);
    api.__yjTaskProgress(one, 'late', true);
    api.__stResolveHostCall(one, 'late', null);
    api.__yjTaskProgress(two, 'done', false);
    api.__stResolveHostCall(two, 'complete', null);
    assert.equal(await second, 'complete');
    b.abort();
    assert.equal(posts.length, sent + 3);
    assert.deepEqual(values, [['partial',true],['done',false]]);
    assert.equal(api.pending(), 0);
    checks += 9;
  }
}
console.log('SYNTHETIC_HOST_CALLS checks=' + checks + ' native=0 network=0');
