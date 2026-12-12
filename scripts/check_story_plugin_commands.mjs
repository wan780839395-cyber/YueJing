// Standalone, synthetic tests of the command-sheet WebKit entry point.
// No imported script, user preset, service, or model is loaded.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';

const path = new URL('../App/Story/StoryPersistentWebHost.swift', import.meta.url);
const source = readFileSync(path, 'utf8');
const bridge = source.match(/\(function bindReviewedCommands[\s\S]*?runtime\.drainWrites\);/)?.[0];
const storage = source.match(/let lsFlushTimer = null;[\s\S]*?(?=const safeStorage =)/)?.[0];
const dispatch = source.match(/"(return await window\.__yjReviewedCommands\([^"]+;)"/)?.[1];
assert.ok(bridge && dispatch && storage, 'production handlers are present');
const install = new vm.Script('(function(){const persistedStorage={};'+storage+'window.queueTestStorage=flushLS;'+bridge+'})();');
const invoke = new vm.Script('(async (command,rawArguments) => {' + dispatch + '})');
let checks = 0;
function verify(value, note) { assert.ok(value, note); ++checks; }
function bind(box) {
  box.window = box;
  if(!vm.isContext(box))vm.createContext(box);
  install.runInContext(box);
  const call = invoke.runInContext(box);
  return async (item, raw='') => JSON.parse(await call(item ? JSON.stringify(item) : '', raw));
}

const original = {
  registrationID:'one', name:'sample', aliases:['alt'], source:'demo',
  arguments:['key=','value'], help:'<em>untrusted help</em>'
};
let current = {...original};
const received = [], order = [];
let storageSaves = 0, timers = 0;
const box = {
  setTimeout() { timers++; return timers; },
  clearTimeout() { timers--; },
  postBridge(row) { assert.equal(row.type,'syncWebStorage'); assert.equal(order.at(-1),'drained'); storageSaves++; },
  __yjPluginCommands: () => current ? [{...current, privateData:'omit', callback:()=>assert.fail()}] : [],
  __yjRunPluginCommand: async (name, raw, id) => {
    order.push('start');
    box.queueTestStorage();
    box.queueTestStorage();
    received.push({name, raw, id});
    assert.equal(id,current.registrationID);
    await Promise.resolve();
    order.push('end');
    if (raw==='throws') throw new Error('synthetic failure');
    return {pipe:raw, isError:raw==='error', isAborted:raw==='stop', errorMessage:raw==='error'?'failed':''};
  },
  runtime:{async drainWrites() { await Promise.resolve(); order.push('drained'); }}
};
const call = bind(box);
const page = await call(null);
verify(page.rows.length===1 && page.rows[0].name==='sample' && !('privateData' in page.rows[0]) &&
  !('callback' in page.rows[0]) && page.rows[0].help===original.help, 'list exposes only declared metadata');
const review=page.rows[0];
await call(null,'/sample');
verify(!received.length && !order.length,'opening, refreshing or displaying does not call a command');
box.__yjPluginCommands=()=>assert.fail('registry replaced after boot');
box.__yjRunPluginCommand=()=>assert.fail('executor replaced after boot');
box.runtime.drainWrites=()=>assert.fail('drain replaced after boot');
verify((await call(null)).rows[0].name==='sample','registration lookup is captured before plugin startup');
const payload='"\n</script> ${window.touched=true} \\ quoted | still data';
const result=await call(Object.fromEntries(Object.entries(review).reverse()),payload);
verify(result.result.pipe===payload && !box.touched && received.length===1 &&
  received[0].name===original.name && received[0].id===original.registrationID && received[0].raw===payload,
  'only string values cross the bridge and the exact registration ID reaches the runtime');
verify(order.join()==='start,end,drained','result waits for pending writes');
verify(storageSaves===1&&timers===0,'command flushes coalesced page storage before replying');
for (const difference of [{name:'other'}, {help:'other'}, {source:'other'}, {aliases:[]},
  {arguments:[]}, {registrationID:'two'}, null]) {
  current = difference ? {...original,...difference} : null;
  verify((await call(review)).changed===true && received.length===1,
    'stale command review rejected after '+(difference?Object.keys(difference)[0]:'removal'));
}
current={...original,registrationID:''};
verify((await call(current)).changed && received.length===1,'missing registration ID cannot authorize execution');
current={...original};
verify((await call(review)).result.pipe==='' && received.length===2,'empty argument stays empty');
verify((await call(review,'stop')).result.isAborted,'abort result is preserved');
const failure=await call(review,'error');
verify(failure.result.isError && failure.result.errorMessage==='failed','plugin error stays a result');
await assert.rejects(call(review,'throws'),/synthetic failure/);
verify(received.length===5 && order.slice(-3).join()==='start,end,drained','thrown commands drain and never retry');
verify(storageSaves===5&&timers===0,'aborts and failures flush storage once without leaving a deferred save');
const unloaded=bind({runtime:{drainWrites(){assert.fail();}}});
verify((await unloaded(null)).unavailable && (await unloaded(review)).unavailable,
  'missing runtime does not fall back to the normal input area');

// Use the actual ST registration and parser surface as well as the controlled
// failures above. The synthetic plugin is registered after the binder, as on iOS.
const runtimeSource=readFileSync(new URL('StoryTavernBrowserRuntime.swift',path),'utf8')
  .split('static let javascript = #"""')[1].split('"""#')[0];
async function makeDocument(){
  const events={on(){},off(){},once(){},async emit(){}};
  const context={eventSource:events,event_types:{},extensionSettings:{},chat:[],name1:'Reader',name2:'Artist'};
  const messages=[];
  const doc={
    TextDecoder,TextEncoder,atob,btoa,URL,Event,DOMException,setTimeout,clearTimeout,
    document:{getElementById:()=>null,querySelectorAll:()=>[]},
    SillyTavern:{getContext:()=>context},TavernHelper:{getVariables:()=>({}),replaceVariables:()=>assert.fail()},
    __stScriptModule:{},__stEventSource:events,count:0, fetch:()=>assert.fail('no networking')
  };
  doc.window=doc;
  vm.createContext(doc);
  new vm.Script(runtimeSource).runInContext(doc);
  const fixture=[
    "registerSlashCommand('testread',async (options,value)=>{",
    "window.count++;await Promise.resolve();return options.tag+'='+value;",
    "},['sample-alias'],'<em>Sample message</em>');"
  ].join('\n');
  doc.runtime=doc.__yjInstall({session:'test',automatic:false},[],[
    {id:'fixture',name:'Synthetic',source:fixture}
  ], item=>messages.push(item),async ()=>assert.fail('unexpected native call'));
  const run=bind(doc);
  verify((await run(null)).rows.length===0,'no registration before extension startup');
  await doc.runtime.boot();
  return {doc,run,messages};
}
const {doc,run,messages}=await makeDocument();
const listed=await run(null);
const item=listed.rows[0];
verify(listed.rows.length===1 && item.name==='testread' && item.aliases.join()==='sample-alias' &&
  item.help==='Sample message' && item.registrationID && !doc.count,'lists actual registered metadata with no callback');
const completed=await run(item,'tag=hello "A | B"');
verify(!completed.result.isError && !completed.result.isAborted && completed.result.pipe==='hello=A | B' &&
  doc.count===1 && !messages.some(m=>m.type==='composeInput'),'single command with a quoted pipe returns text only');
for (const data of ['one | /testread two','{: /testread forbidden :}()']) {
  const denied=await run(item,data);
  verify(denied.result.isError && doc.count===1, 'top-level pipes and embedded closures never call the plugin');
}
doc.SlashCommandParser.commands.testread.callback=()=>assert.fail('replaced callback executed');
verify((await run(item,'replaced')).changed && doc.count===1,'runtime callback replacement invalidates the reviewed row');
const next=await makeDocument();
verify(!next.doc.count && next.doc!==doc && next.messages.length===messages.length,
  'independent documents do not replay past invocations');
console.log('OFFLINE_PLUGIN_COMMAND_ENTRY synthetic checks='+checks+' native=0 network=0');
