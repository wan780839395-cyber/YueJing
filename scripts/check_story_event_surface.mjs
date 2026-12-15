// Execute the app's embedded event sources only. Each page gets a separate
// JS realm, a synthetic host channel and original in-memory sample callbacks.
import assert from 'node:assert/strict';
import {webcrypto} from 'node:crypto';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';

const read=name=>readFileSync(new URL('../App/Story/'+name+'.swift',import.meta.url),'utf8');
const program=new vm.Script(read('StoryTavernBrowserRuntime').split('static let javascript = #"""')[1].split('"""#')[0]);
const resident=read('StoryPersistentWebHost'), manual=read('StoryGameplayEnhancementSheets');
let checks=0;
function check(value,label){assert.ok(value,label);checks++;}
const settled=()=>new Promise(resolve=>setImmediate(resolve));
function gate(){
  let release;
  const promise=new Promise(resolve=>{release=resolve;});
  return {release,promise};
}
function host(source) {
  const log=[], lifecycle=new EventTarget();
  const w={URL,TextDecoder,TextEncoder,Event,MessageEvent,setTimeout,clearTimeout,atob,btoa,
    AbortController,DOMException,ReadableStream,TransformStream,Blob,Response,crypto:webcrypto,
    addEventListener:lifecycle.addEventListener.bind(lifecycle),__stOpenAIModule:{oai_settings:{}},__stScriptModule:{},
    document:{body:{dataset:{}},getElementById(){return null;}},
    TavernHelper:{getVariables:()=>({}),replaceVariables:v=>v}};
  w.window=w;vm.createContext(w);
  const part=pattern=>{const match=source.match(pattern);assert.ok(match,pattern);return match[0];};
  const setup=[
    part(/const eventListeners = Object\.create\(null\);/),
    part(/const stEventTypes = \{[^}]+\};/),
    part(/const stEventSource = \{events:eventListeners,[^}]+\};\s+window\.__stEventSource = stEventSource;/),
    'window.initialTypes=stEventTypes;'
  ];
  if(source===resident)setup.push(part(/window\.__yjReceiveHostEvent = [^;]+;/));
  new vm.Script(setup.join('\n')).runInContext(w);
  const context={chat:[],name1:'Player',name2:'Pilot',extensionSettings:{},eventSource:w.__stEventSource,event_types:w.initialTypes};
  w.SillyTavern={getContext:()=>context};
  program.runInContext(w);
  const rt=w.__yjInstall({session:'room',manual:source===manual,automatic:source===resident},[],[],
    item=>log.push(structuredClone(item)),()=>assert.fail('no native service'));
  const start=source===resident?
    'Promise.resolve()'+part(/\.then\(\(\)=>stEventSource\.emit\(stEventTypes\.APP_INITIALIZED\)\)\s+\.then\(\(\)=>stEventSource\.emit\(stEventTypes\.APP_READY\)\);/):
    '(async()=>{'+part(/const hostEvents = window\.__stEventSource, hostTypes = window\.tavern_events;/)+
      part(/await hostEvents\.emit\(hostTypes\.APP_INITIALIZED\);\s+await hostEvents\.emit\(hostTypes\.APP_READY\);/)+'})()';
  return {w,rt,log,lifecycle,source:context.eventSource,ready:()=>new vm.Script(start).runInContext(w)};
}

function inline(enabled) {
  const all=read('StoryHTMLBlockWebView').split('static func stscriptBridgeUserScript(')[1];
  const invocations=all.split('invokeBody = """').slice(1).map(part=>part.split('"""')[0]);
  const code=all.split('return """')[1].split('"""')[0]
    .replace('\\(invokeBody)',invocations[enabled?0:1]).replace(/\\\\|\\n|\\r|\\t|\\"/g,m=>JSON.parse('"'+m+'"'))
    .replace('\\(enabled ? "true" : "false")',String(enabled))
    .replaceAll('\\(StorySandboxedWKWebView.stscriptMessageName)','yjSTscript')
    .replace('\\(initialChatJSON)','{}').replace('\\(initialGlobalJSON)','{}')
    .replace('\\(contextPayload)','{}').replace('\\(initialFloorValue)','0').replaceAll('\\(initialTheme)','light');
  const posted=[], hooks={};
  const w={__yjInlineMount:'card',Event,
    document:{readyState:'loading',getElementById(){return null;},addEventListener(name,fn){(hooks[name]??=[]).push(fn);},
      createElement(){return {style:{},setAttribute(){},addEventListener(){}};}},
    webkit:{messageHandlers:{yjSTscript:{postMessage:msg=>posted.push(structuredClone(msg))}}}};
  w.window=w;vm.createContext(w);new vm.Script(code).runInContext(w);
  return {w,posted,ready:()=>Promise.all(hooks.DOMContentLoaded.map(fn=>fn()))};
}


for(const file of [resident,manual]) {
  const page=host(file), {w,rt,log,source:bus,ready,lifecycle}=page;
  const names=w.tavern_events;
  const imported=await w.__yjImportHost('/scripts/events.js');
  check(bus===w.eventSource && bus===w.SillyTavern.getContext().eventSource && bus===w.__stEventSource &&
    bus===imported.eventSource && imported.event_types===names,'one bus for global, context and dynamic imports');
  check(names.CHAT_CHANGED==='chat_id_changed' && names.GENERATION_AFTER_COMMANDS==='GENERATION_AFTER_COMMANDS' &&
    names.CHARACTER_DELETED==='characterDeleted' && names.SMOOTH_STREAM_TOKEN_RECEIVED==='stream_token_received',
    'canonical event names');
  const boot=[];
  w.eventOn(names.APP_INITIALIZED,()=>boot.push('init'));
  w.TavernHelper.eventOnce(names.APP_READY,()=>boot.push('ready'));
  await ready();
  check(boot.join()==='init,ready','actual page startup runs init then ready');
  check(bus.autoFireLastArgs.has(names.APP_INITIALIZED) && bus.autoFireLastArgs.has(names.APP_READY),'startup replay state');
  function lateInit(){boot.push('late-init');}
  w.eventOn(names.APP_INITIALIZED,lateInit);
  bus.makeFirst(names.APP_INITIALIZED,lateInit);
  w.eventMakeLast(names.APP_INITIALIZED,lateInit);
  const once=w.eventOnce(names.APP_READY,()=>boot.push('late-ready'));
  check(boot.join()==='init,ready,late-init,late-ready','late registration invokes immediately once and moving does not replay');
  check(!bus.events[names.APP_READY]?.length,'late once has already unsubscribed');
  once.stop();once.unsubscribe();once();
  if(file===resident) {
    await w.__yjReceiveHostEvent(names.APP_INITIALIZED,['synthetic']);
    check(boot.length===4 && !bus.autoFireLastArgs.get(names.APP_INITIALIZED).length,'relay cannot repeat or replace startup');
  }
  check(!log.some(v=>v.type==='inlineEvent'),'startup never relayed');
  let beforePrompt=0;
  bus.on('generation_after_commands',()=>beforePrompt++);
  await bus.emit(names.GENERATION_AFTER_COMMANDS,{prompt:'private'});
  check(beforePrompt===1 && log.some(v=>v.type==='eventReceipt' && v.event==='generation_after_commands') &&
    !log.some(v=>v.type==='inlineEvent'),'canonical generation name keeps the native receipt phase and local prompt');

  let seen=[];
  function record(value){seen.push([value,this]);}
  const handle=w.eventOn('chat_changed',record);
  bus.on(names.CHAT_CHANGED,record);
  await bus.emit(names.CHAT_CHANGED,'room');
  check(seen.length===1 && seen[0][0]==='room' && seen[0][1]===bus,'legacy alias and current name share listener and receiver');
  handle.unsubscribe(); handle(); handle.stop();
  await bus.emit('chat_changed','off');
  check(seen.length===1,'all subscription handle forms release the listener');
  const fresh=w.eventOn(names.CHAT_CHANGED,record);
  handle.stop(); await w.eventEmit('chat_changed','again');
  check(seen.length===2 && seen[1][0]==='again','stale stop cannot cancel a newer registration');
  fresh.stop();
  for(const [add,remove] of [[bus.once,bus.removeListener],[w.eventOnce,w.eventOff],[w.eventOnce,w.eventRemoveListener]]) {
    add('cancel',record);remove('cancel',record);
    await bus.emit('cancel','must not run');
    check(seen.length===2,'once is removable by original callback');
  }
  bus.on('replacement',record);bus.off('replacement');
  const again=w.eventOn('replacement',record);
  bus.off('replacement',record);
  w.eventOn('replacement',record);
  again.stop();await bus.emit('replacement',3);
  check(seen.length===3 && seen[2][0]===3,'direct off and new helper registration do not leave a stale handle');

  const sequence=[], latch=gate();
  const tail=()=>sequence.push('tail'), added=()=>sequence.push('added');
  const first=async()=>{sequence.push('start');bus.off('snapshot',tail);bus.on('snapshot',added);await latch.promise;sequence.push('done');};
  bus.on('snapshot',tail);bus.makeFirst('snapshot',first);
  const pending=bus.emit('snapshot');
  check(sequence.join()==='start','emit awaits listeners in order');
  latch.release(); await pending;
  check(sequence.join()==='start,done,tail','snapshot survives concurrent removal and excludes new registration');
  await bus.emit('snapshot');
  check(sequence.join()==='start,done,tail,start,done,added','next emit sees the new registration');
  const concurrent=gate();
  let calls=0;
  bus.on('overlap',()=>concurrent.promise);
  bus.once('overlap',()=>{calls++;});
  const both=Promise.all([bus.emit('overlap'),bus.emit('overlap')]);
  concurrent.release();await both;
  check(calls===1,'overlapping async emissions still call once exactly once');

  const timeline=[], waiting=gate();
  log.length=0;
  w.eventOn('privateProbe',async()=>{timeline.push(1);await waiting.promise;throw new Error('sensitive_error');});
  w.eventOn('privateProbe',()=>{timeline.push(2);throw new Error('sensitive_error');});
  w.eventMakeLast('privateProbe',()=>timeline.push(3));
  const result=w.eventEmitAndWait('privateProbe',42);
  check(result===undefined && timeline.join()==='1,2,3','emitAndWait starts all listeners synchronously despite pending and failed callbacks');
  waiting.release();await settled();
  const receipts=log.filter(v=>v.type==='eventReceipt');
  check(receipts.length===1 && receipts[0].event==='custom' && receipts[0].listeners===3 && receipts[0].failed===2 &&
    !JSON.stringify(receipts).includes('sensitive_error'),'one redacted error receipt with both failures');
  const messages=log.filter(v=>v.type==='inlineEvent');
  check(messages.length===(file===resident?1:0) && (!messages.length || messages[0].args[0]===42),'custom relay only from resident');
  let actions=0;
  const unsubscribeButton=w.eventOnButton('pick',()=>actions++);
  await bus.emit(w.getButtonEvent('pick'));
  unsubscribeButton.stop();await bus.emit(w.getButtonEvent('pick'));
  check(actions===1,'button helper and event name match');

  const {EventEmitter}=await w.__yjImportHost('/lib/eventemitter.js');
  const local=new EventEmitter(['online']), second=new EventEmitter();
  let hits=0;
  const incr=()=>hits++;
  log.length=0;
  await local.emit('online',8);
  local.once('online',value=>hits+=value);
  check(hits===8 && !local.events.online?.length,'standalone replay and once');
  local.on('__proto__',incr);local.on('__proto__',incr);
  await local.emit('__proto__');
  local.removeListener('__proto__',incr);
  await local.emit('__proto__');
  await second.emit('__proto__');
  check(hits===11 && log.length===0,'independent emitters keep standalone duplicate subscriptions and have no native side effects');


  let received=0;
  bus.on('message_received',()=>received++);
  await bus.emit('message_received',4,{payload:'body'});
  bus.on('chat_completion_prompt_ready',()=>{});
  await bus.emit('chat_completion_prompt_ready',{prompt:'body'});
  bus.on('stream_token_received',()=>{});
  await bus.emit('stream_token_received','body');
  const relayed=log.filter(item=>item.type==='inlineEvent');
  check(!JSON.stringify(log).includes('body') &&
    !log.some(item=>item.event==='stream_token_received'),'no incoming prompt, message body or token leakage');
  check(file===manual?relayed.length===0:
    relayed.length===1 && relayed[0].event==='message_received' && JSON.stringify(relayed[0].args)==='[4]',
    'message relay carries only index');
  if(file===resident) {
    log.length=0;
    await w.__yjReceiveHostEvent('message_received',[1]);
    check(received===2 && !log.some(item=>item.type==='inlineEvent'),'incoming relay is never echoed');
  }

  w.results=[];
  const script=(id,body)=>rt.execute({id,scope:'preset',commands:body},body);
  await script('A',[
    'window.old=getContext().eventSource;',
    'const module=await window.__yjImportHost("/scripts/events.js");',
    'window.same=module.eventSource===window.old && eventSource===window.old;',
    'module.eventSource.on("room",()=>window.results.push("old"));'
  ].join('\n'));
  check(w.same && !w.old.deliver,'scoped context and imports share one cancellable bus with no internal relay');
  await script('B','eventOn("room",()=>window.results.push("B"));window.clearB=eventClearAll;');
  await script('A',[
    'function dispatch(){window.results.push(this===getContext().eventSource?"A":"unscoped");}',
    'eventOn("room",dispatch);eventMakeFirst("room",dispatch);',
    'window.alias=()=>window.results.push("alias");',
    'eventOn("chat_changed",window.alias);eventOn(tavern_events.CHAT_CHANGED,window.alias);',
    'eventOn("removed",window.alias);eventOff("removed",window.alias);',
    'window.clearA=eventClearEvent;window.removeA=eventClearListener;',
    'window.addA=eventOn;window.frontA=eventMakeFirst;window.endA=eventMakeLast;',
    'window.dispatchA=dispatch;window.current=getContext().eventSource;'
  ].join('\n'));
  w.old.on('room',()=>w.results.push('stale'));
  await w.old.emit('room');await bus.emit('removed');await bus.emit('room');
  check(w.results.join()==='A,B','rerun removes old listeners, cancels late operations and preserves peers');
  w.endA('room',w.dispatchA);w.results.length=0;
  await bus.emit('room');await bus.emit(names.CHAT_CHANGED,'other');
  check(w.results.join()==='B,A,alias','moving to last keeps peer and aliases deduplicate for a task');
  w.clearA('chat_changed');
  w.addA('side',w.dispatchA);w.removeA(w.dispatchA);
  w.results.length=0;
  await bus.emit('side');await bus.emit('room');await bus.emit(names.CHAT_CHANGED);
  check(w.results.join()==='B','eventClearListener and eventClearEvent stay with this script');
  w.addA('room',w.dispatchA);w.clearB();w.results.length=0;
  await bus.emit('room');
  check(w.results.join()==='A','eventClearAll is scoped to caller');
  w.eventOn('room',()=>w.results.push('page'));
  w.eventClearEvent('room');w.eventClearEvent('room');
  w.results.length=0;
  await bus.emit('room');
  check(w.results.join()==='A','clearing page helper subscriptions never drops a mounted script');
  for(const first of ['once','on']) {
    let calls=0;
    const fn=()=>calls++;
    const second=first==='once'?'on':'once';
    const u=w.current[first]('both',fn),v=w.current[second]('both',fn);
    w.current[first]('both',fn);
    await bus.emit('both');await bus.emit('both');
    check(calls===3 && u!==v,'one regular and one once subscription survive in either order without duplicating '+first);
    w.current.off('both',fn);await bus.emit('both');
    check(calls===3,'off removes this listener after the once entry has fired');
  }
  const failed=script('broken',[
    'const imported=await window.__yjImportHost("/scripts/events.js");',
    'imported.eventSource.on("room",()=>window.results.push("failed"));',
    'window.__yjWatchHostValue("name1",()=>window.results.push("failed-binding"));',
    'window.late=eventOn;throw new Error("failed task");'
  ].join('\n'));
  await assert.rejects(failed,/failed task/);
  w.late('room',()=>w.results.push('late'));
  w.results.length=0;
  rt.refreshHostBindings('name1');
  await bus.emit('room');
  check(w.results.join()==='A','failure revokes the task, its live imports and late callbacks only');
  const cached=new Event('pagehide');
  Object.defineProperty(cached,'persisted',{value:true});
  lifecycle.dispatchEvent(cached);
  w.results.length=0;
  await bus.emit('room');
  check(w.results.join()==='A','a cached document keeps the listener until actual disposal');
  lifecycle.dispatchEvent(new Event('pagehide'));
  w.addA('room',w.dispatchA);await bus.emit('room');
  check(w.results.join()==='A','page disposal revokes task registrations and late callbacks');
}

for(const enabled of [true,false]) {
  const {w,posted,ready}=inline(enabled),bus=w.eventSource,t=w.tavern_events;
  check(w.SillyTavern.getContext().eventSource===bus && w.event_types===t,'inline context has the same bus as globals');
  const fired=[];
  w.eventOnce(t.APP_INITIALIZED,()=>fired.push('init'));
  w.eventOn(t.APP_READY,()=>fired.push('ready'));
  await ready();
  w.eventOnce(t.APP_READY,()=>fired.push('late'));
  await w.__yjReceiveHostEvent(t.APP_INITIALIZED,['forged']);
  check(fired.join()==='init,ready,late' && !posted.some(v=>v.relayEvent),'inline startup with no extra relay');
  let local=0;
  function listener(value) { if(this===bus)local+=value; }
  const cancel=w.eventOn(t.CHAT_CHANGED,listener);
  bus.on('chat_changed',listener);
  bus.emitAndWait(t.CHAT_CHANGED,1);
  check(local===1,'inline alias with receiver and immediate emitAndWait');
  await w.__yjReceiveHostEvent('chat_changed',[4]);
  cancel.stop();cancel.unsubscribe();
  const outbound=posted.filter(v=>v.relayEvent);
  check(local===(enabled?5:1) && (enabled?
    outbound.length===1 && outbound[0].relayEvent==='chat_changed' && outbound[0].args[0]===1:!outbound.length),
    'inline relay follows permission and never echoes');
  await bus.emit(t.CHAT_CHANGED,8);
  check(local===(enabled?5:1),'inline cancellation');
  const block=gate();let once=0;
  bus.makeFirst('pending',()=>block.promise);
  bus.once('pending',()=>once++);
  const both=Promise.all([bus.emit('pending'),bus.emit('pending')]);
  block.release();await both;
  check(once===1,'inline concurrent once');
  const counter=()=>once++;
  w.eventOnce('a',counter);w.eventOn('b',counter);w.eventClearListener(counter);
  await bus.emit('a');await bus.emit('b');
  check(once===1,'inline eventClearListener covers both regular and once');
}
console.log('OFFLINE_EVENT_SURFACE checks='+checks+' native=0 network=0');
