// Black-box behavior in the same runtime used by both WebView hosts.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';
import {webcrypto} from 'node:crypto';

const read=path=>readFileSync(new URL('../'+path,import.meta.url),'utf8');
const contract=JSON.parse(read('scripts/story_tavern_context.json'));
const source=read('App/Story/StoryTavernBrowserRuntime.swift').split('static let javascript = #"""')[1].split('"""#')[0];
const program=new vm.Script(source,{filename:'StoryTavernBrowserRuntime.swift.js'});
const fixture=new vm.Script(read('scripts/story_tavern_context_fixture.js'));
function page(opts) {
  const events=new EventTarget();
  const world={document:{body:{dataset:{}},getElementById:()=>null},crypto:webcrypto,URL,Response,
    TextDecoder,TextEncoder,setTimeout,clearTimeout,atob,btoa,Event,AbortController,DOMException,
    MessageEvent,ReadableStream,TransformStream,Blob,navigator:{language:'en-US'},
    addEventListener:events.addEventListener.bind(events),dispatchEvent:events.dispatchEvent.bind(events)};
  world.window=world;vm.createContext(world);
  program.runInContext(world);fixture.runInContext(world);
  return {...world.mountTestTavern(opts),world};
}
let total=0;
function check(value,note){assert.ok(value,note);total++;}
function eq(value,expected,note){assert.deepEqual(value,expected,note);total++;}
const plain=x=>JSON.parse(JSON.stringify(x));
const {context:ctx,world:w,runtime,posts}=page();

// Named imports must exist as usable values. No parsing of the Swift
// dictionary for missing names, and no third-party code in this fixture.
eq(Object.keys(contract.helper.modules).length,22,'pinned Helper providers');
let namedTotal=0;
for(const [provider,fields] of Object.entries(contract.helper.modules)) {
  check(w[provider]!==null && typeof w[provider]==='object','Helper namespace '+provider);
  for(const [key,expected] of Object.entries(fields)) {
    const entry=w[provider][key];
    const actual=entry===null?'null':Array.isArray(entry)?'array':typeof entry;
    eq(actual,expected,provider+'.'+key+' value type');
    namedTotal++;
  }
}
eq(namedTotal,149,'pinned Helper named imports');
for(const item of [contract.helper,contract.ruby]){
  let uses=0;
  for(const [provider,fields] of Object.entries(item.dynamic)) {
    for(const [key,expected] of Object.entries(fields)){
      const value=w[provider][key];
      const type=value===null?'null':Array.isArray(value)?'array':typeof value;
      eq(type,expected,'dynamic '+provider+'.'+key);uses++;
    }
  }
  eq(uses,12,'pinned dynamic references for '+item.version);
}
{
  const version=await w.fetch('/version');
  const value=await version.json();
  check(version.ok && value.pkgVersion===contract.version && value.agent==='YueJing' &&
    value.compatibility && version.headers.get('X-Yuejing-Scope')==='tavern-api','local ST API level, not an app version');
  eq((await w.fetch('/version?ts=1',{method:'POST'})).status,405,'version read only');
  eq((await w.fetch('/version',{method:'HEAD'})).status,200,'version metadata');
  await assert.rejects(w.fetch('/version',{signal:AbortSignal.abort()}),{name:'AbortError'});total++;
  await assert.rejects(w.fetch('https://external.invalid/version'),/No transport/);total++;
}

const dataFields=new Set(('accountStorage chat characters groups name1 name2 characterId groupId chatId onlineStatus '+
  'maxContext chatMetadata streamingProcessor eventSource eventTypes tokenizers extensionPrompts ARGUMENT_TYPE '+
  'extensionSettings mainApi tags tagMap menuType createCharacterData event_types POPUP_TYPE POPUP_RESULT '+
  'chatCompletionSettings textCompletionSettings powerUserSettings macros messageFormatter loader swipe variables '+
  'CONNECT_API_MAP symbols constants').split(' '));
eq(new Set(contract.fields).size,146,'pinned contract includes all public context members');
for(const key of contract.fields) {
  if(dataFields.has(key))check(Object.hasOwn(ctx,key) && ctx[key]!==undefined,key+' value reachable');
  else eq(typeof ctx[key],'function',key+' callable with sample permissions');
}
for(const key of contract.swipe)eq(typeof ctx.swipe[key],'function','swipe.'+key);
for(const scope of ['local','global']) {
  const api=ctx.variables[scope];
  for(const key of contract.variables)eq(typeof api[key],'function',scope+'.'+key);
  api.set('score',scope==='local'?1:9);
  eq(api.inc('score'),scope==='local'?2:10,'increment');
  eq(api.decrement('score'),scope==='local'?1:9,'legacy decrement');
  eq(api.dec('score'),scope==='local'?0:8,'decrement');
  eq(api.increment('score'),scope==='local'?1:9,'legacy increment');
}
check(ctx.variables.local.del('score') && !ctx.variables.local.has('score'),'local deletion');
eq(ctx.variables.global.get('score'),9,'distinct scope');
check(ctx.variables.global.delete('score') && !ctx.variables.global.has('score'),'global deletion');
check(!page({config:{catalog:{}}}).context.writeExtensionField,'no field write grant inferred from the sample');
eq(ctx.symbols.ignore,w.__stConstantsModule.IGNORE_SYMBOL,'same sentinel');
eq(ctx.constants.unset,w.__stExtensionsModule.UNSET_VALUE,'same field removal value');
eq(ctx.isMobile,w.__stTimeModule.isMobile,'mobile utility is shared');
eq(ctx.getCurrentLocale(),'en-us','fixture locale');
ctx.addLocaleData('en-us',{'Morning':'Dawn'});
eq(ctx.translate('Morning'),'Dawn','installed translations');
eq(ctx.t(['Morning']),'Dawn','tagged translation');
eq(ctx.translate('Other'),'Other','untranslated fallback');
eq(page().context.translate('Morning'),'Morning','other page locale unaffected');
check(/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(ctx.uuidv4()),'uuid v4');
eq(ctx.humanizedDateTime(new Date(2021,0,2,3,4,5,6)),'2021-01-02@03h04m05s006ms','padded date and time');
eq(ctx.ModuleWorkerWrapper,w.__stMutexModule.SimpleMutex,'legacy mutex name');
{
  let finish,calls=[];
  const mutex=new ctx.ModuleWorkerWrapper(id=>{calls.push(id);return new Promise(res=>{finish=res;});});
  const first=mutex.update('first');
  check(mutex.isBusy,'active until work finishes');
  await mutex.update('concurrent');
  eq(calls,['first'],'no overlapping updates');
  finish();await first;
  check(!mutex.isBusy,'mutex opens after completion');
  mutex.callback=()=>{throw new Error('isolated failure');};
  await assert.rejects(mutex.update(),/isolated/);total++;
  check(!mutex.isBusy,'mutex opens on failure');
}
{
  const record={id:'abc',folder:'My-Ext',name:'Example',manifest:{name:'Example',dependencies:['lib'],version:'0.1'},
    source:'not part of the manifest'};
  const branch=page({items:[record]}).context;
  const clone=branch.getExtensionManifest('third-party/MY-EXT');
  eq(plain(clone),record.manifest,'read dependencies without script bodies');
  clone.dependencies.length=0;
  eq(plain(branch.getExtensionManifest('example').dependencies),['lib'],'deep defensive copy');
  eq(ctx.getExtensionManifest('abc'),null,'registry is local to an active session');
  eq(ctx.getExtensionManifest(''),null,'unnamed requests get no manifest');
}
{
  const {loader}=ctx;
  eq(loader,w.__stActionLoaderModule.loader,'module shares all handles');
  const trace=[];
  const a=loader.show({slug:'fetch',onStop:async()=>trace.push('stop'),onHide:()=>trace.push('unexpected')});
  const b=loader.show({blocking:false,toastMode:loader.ToastMode.NONE,onHide:()=>trace.push('hide')});
  check(loader.get(a.id)===a && a.isActive && a.slug==='fetch' && a.isBlocking,'blocking handle');
  check(loader.active().length===2 && loader.isBlocking() && !b.isBlocking,'parallel nonblocking task');
  await Promise.all([a.stop(),a.stop()]);
  check(!loader.isBlocking() && b.isActive && !a.isActive,'stop only one action');
  check(!await loader.hide(a) && await loader.hide() && !await loader.hide(),'hide semantics');
  eq(trace,['stop','hide'],'callbacks exactly once');
  ctx.showLoader();ctx.showLoader();
  eq(loader.active().length,1,'repeated legacy calls share a handle');
  await ctx.hideLoader();
  eq(loader.active().length,0,'legacy hide');
  const late=loader.show({onHide:()=>trace.push('stale')});
  runtime.setPanelPresented(false);
  await late.hide();
  eq(trace,['stop','hide'],'panel retirement avoids stale callbacks');
}
{
  const {messageFormatter:f}=ctx;
  eq(f,w.__stFormatterModule.MessageFormatter,'same formatter through context and module');
  const trace=[];
  let frozen=false;
  f.addHook((s,info)=>{trace.push('late');return s+'!';},{stage:f.stage.AFTER_REGEX,order:f.order.LATE});
  f.addHook((s,info)=>{trace.push('early');return s+'?';},{stage:f.stage.AFTER_REGEX,order:f.order.EARLY});
  f.addHook(()=>{throw new Error('one failed hook');},{stage:f.stage.AFTER_REGEX});
  f.addHook(s=>false,{stage:f.stage.AFTER_REGEX});
  f.addHook((s,info)=>{trace.push(info.stage);frozen=Object.isFrozen(info) && info.ch_name==='Anne' && info.messageId===1;
    return 'second';},{stage:f.stage.BEFORE_REGEX});
  f.addHook(s=>s+'<div onclick="bad()">x</div>');
  eq(ctx.messageFormatting('original','Anne',false,false,1),'replacement?!&lt;div onclick=&quot;bad()&quot;&gt;x&lt;/div&gt;',
    'hooks around the real regex and escaped fallback without libraries');
  eq(trace,['beforeRegex','early','late'],'stable stages and hook order');
  check(frozen,'unmodifiable hook context');
  assert.throws(()=>f.addHook(async s=>s),/synchronous/);total++;
  assert.throws(()=>f.addHook(s=>s,{stage:'unknown'}),/stage/);total++;
  eq(page().context.messageFormatter.format('second','Anne',false,false,1),'replacement','no hook leakage');
  check(posts.some(row=>JSON.stringify(row).includes('messageFormatting')),'hook failure recorded without leaking payload');
}
{
  const responses=['',false,1,null],native=[];
  const {context:c}=page({popup:async (html,type,input,opts)=>{native.push([html,type,input]);return responses.shift();}});
  const before=c.Popup.util.popups.length;
  eq(await c.Popup.show.input('A','B','x'),'','empty string is an affirmative answer');
  eq(await c.Popup.show.confirm('A','B'),c.POPUP_RESULT.NEGATIVE,'negative result');
  eq(await c.callGenericPopup('A',c.POPUP_TYPE.CONFIRM),c.POPUP_RESULT.AFFIRMATIVE,'native confirmation');
  eq(await c.callPopup('A','input'),c.POPUP_RESULT.CANCELLED,'native cancellation');
  eq(native.map(x=>x[1]),[3,2,2,3],'native kinds');
  eq(c.Popup.util.popups.length,before,'settled popups release state');
  let resolve;
  const background=page({popup:()=>new Promise(r=>{resolve=r;})});
  const waiting=background.context.Popup.show.confirm('A','B');
  background.world.dispatchEvent(new Event('pagehide'));
  resolve(1);
  eq(await waiting,null,'dismissal precedes a late native approval');
}
{
  let finish;
  const {runtime:live,context:c,calls}=page({call:message=>new Promise(resolve=>{finish=resolve;})});
  const address='https://example.invalid/pkg';
  await assert.rejects(c.openThirdPartyExtensionMenu(address),/active story/);total++;
  live.setPanelPresented(true);
  const result=c.openThirdPartyExtensionMenu(' '+address+' ');
  eq(plain(calls),[{type:'openThirdPartyExtensionMenu',session:'synthetic',url:address}],'suggestion only, no direct network');
  await assert.rejects(c.openThirdPartyExtensionMenu(address),/active story/);total++;
  finish(false);
  eq(await result,false,'dismissal is not installation');
  const chosen=c.openThirdPartyExtensionMenu();finish(true);
  eq(await chosen,true,'native receipt');
  for(const input of [{manual:true},{rewinding:true}]) {
    const denied=page({config:input});
    denied.runtime.setPanelPresented(true);
    await assert.rejects(denied.context.openThirdPartyExtensionMenu(address),/active story/);total++;
    eq(denied.calls.length,0,'no inactive route');
  }
}

{
  const {ToolManager:T}=ctx;
  eq(T,w.__stToolsModule.ToolManager,'manager shared between module and context');
  const invoked=[];
  ctx.registerFunctionTool({name:'greet',displayName:'Hello',description:'A greeting',parameters:{type:'object'},
    action:args=>{invoked.push(args.name);return {hello:args.name};},formatMessage:args=>'Greetings '+args.name});
  T.registerFunctionTool({name:'hidden',stealth:true,shouldRegister:async()=>false,action:()=>42});
  T.registerFunctionTool('legacy','Old call',[],async()=> 'ok');
  eq(T.tools.length,3,'same tool registry for both APIs');
  eq(await T.invokeFunctionTool('legacy',''),'ok','legacy registration');
  eq(T.isStealthTool('hidden'),true,'stealth flag');
  eq(T.getDisplayName('greet'),'Hello','display name');
  eq(await T.formatToolCallMessage('greet','{"name":"Anne"}'),'Greetings Anne','formatted message');
  const req={};
  await T.registerFunctionToolsOpenAI(req);
  eq(plain(req.tools).map(x=>x.function.name),['greet','legacy'],'asynchronous registration condition');
  eq(req.tool_choice,'auto','automatic selection');
  const disabled={tool_choice:'none'};
  await T.registerFunctionToolsOpenAI(disabled);
  check(!disabled.tools,'explicit choice none');
  for(const kind of ['quiet','impersonate','continue'])check(!ctx.canPerformToolCalls(kind),kind+' disabled');
  check(ctx.canPerformToolCalls('normal') && !T.canPerformToolCalls('normal',{function_calling:false}),'tool settings');
  const chunks=[];
  const delta=(fn,id)=>({choices:[{index:0,delta:{tool_calls:[{index:0,id,type:'function',function:fn}]}}]});
  T.parseToolCalls(chunks,delta({name:'greet',arguments:'{"name":"An'},'abc'));
  T.parseToolCalls(chunks,delta({arguments:'ne"}'}),{abc:'test-signature'});
  check(T.hasToolCalls(chunks) && !T.hasToolCalls({content:'text'}),'assembled OpenAI tool calls');
  const answer=await T.invokeFunctionTools(chunks,{reasoningText:'synthetic'});
  eq(plain(answer.invocations),[{id:'abc',displayName:'Hello',name:'greet',parameters:'{"name":"Anne"}',
    result:'{"hello":"Anne"}',error:false,signature:'test-signature',reasoning:'synthetic'}],'streaming arguments and signature');
  eq(invoked,['Anne'],'one action after assembly');
  const unknown=await T.invokeFunctionTools({message:{tool_calls:[{function:{name:'notThere',arguments:'{}'}}]}});
  check(unknown.errors.length===1 && unknown.invocations[0].error,'unknown tool returns a failed invocation');
  const invalid=await T.invokeFunctionTool('greet','not-json');
  eq(invalid.cause,'greet','invalid arguments do not run a handler');
  const quiet=await T.invokeFunctionTools({responseContent:{parts:[{functionCall:{name:'hidden',args:{}}}]}});
  eq(plain(quiet.stealthCalls),['hidden'],'stealth invocation excluded from normal result');
  eq(quiet.invocations.length,0,'no output from stealth');
  const other=[];
  T.parseToolCalls(other,{index:0,content_block:{type:'tool_use',name:'greet',input:{},id:'toolu'}});
  T.parseToolCalls(other,{index:0,delta:{partial_json:'{"name":"B"}'}});
  eq((await T.invokeFunctionTools(other)).invocations[0].result,'{"hello":"B"}','structured provider deltas');
  eq(invoked,['Anne','B'],'malformed calls stay uninvoked');
  check(T.unregisterFunctionTool('greet') && !ctx.getFunctionTools().find(t=>t.name==='greet'),'unregister');
  const off=page({config:{toolMode:false}}).context;
  off.registerFunctionTool({name:'test',action:()=>{throw Error('should never run');}});
  check(!off.canPerformToolCalls('normal') && !off.isToolCallingSupported(),'master off');
  eq((await off.ToolManager.invokeFunctionTool('test','{}')).message,'Tool unavailable','tool cannot bypass master switch');
  eq(page().context.ToolManager.tools.length,0,'no registration survives into another session');
}
eq(contract.libraries.length,25,'library inventory');
console.log('OFFLINE_CONTEXT_SURFACE checks='+total+' fields='+contract.fields.length+' native=0 network=0');
