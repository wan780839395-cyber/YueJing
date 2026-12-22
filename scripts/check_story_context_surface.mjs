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
  eq(page({config:{preset:'other'}}).context.messageFormatter.format('second','Anne',false,false,1),'second',
    'the same preset name with another version does not inherit a display replacement');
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
  const target={tools:[{type:'function',function:{name:'already'}}],tool_choice:{type:'function',function:{name:'already'}}};
  await T.registerFunctionToolsOpenAI(target);
  await T.registerFunctionToolsOpenAI(target);
  eq(plain(target.tools).map(t=>t.function.name),['already','greet','legacy'],'keep pre-existing tools once');
  eq(target.tool_choice.function.name,'already','keep explicit choices');
  const old={functions:[{name:'already'}],function_call:{name:'legacy'}};
  await T.registerFunctionToolsOpenAI(old);
  eq(plain(old.functions).map(t=>t.name),['already','greet','legacy'],'add helpers in legacy shape');
  check(!old.tools && !old.tool_choice && old.function_call.name==='legacy','legacy choice preserved');
  const oldReply=await T.invokeFunctionTools({message:{function_call:{name:'legacy',arguments:'{}'}}});
  eq(oldReply.invocations[0].result,'ok','legacy reply handled once');
  await assert.rejects(T.registerFunctionToolsOpenAI({tools:[],function_call:'auto'}),/Mixed tool protocols/);total++;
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
  const badBatch=await T.invokeFunctionTools({message:{tool_calls:[
    {id:'x',function:{name:'greet',arguments:'{"name":"no"}'}},
    {id:'y',function:{name:'notThere',arguments:'{}'}}]}});
  check(badBatch.errors.length===2 && invoked.length===2,'one unknown handler prevents partial callbacks');
  check(quiet.errors.length===1,'stealth does not grant access to a disabled handler');
  for(const later of [{id:'y',function:{name:'hidden',arguments:'{}'}},{id:'y',function:{arguments:'{}'}},
    {id:'x',function:{name:'legacy',arguments:'{}'}},{id:'y',function:{name:'greet',arguments:'{'}},null]) {
    const checked=await T.invokeFunctionTools({message:{tool_calls:[
      {id:'x',function:{name:'greet',arguments:'{"name":"no"}'}},later]}});
    check(checked.errors.length>0 && invoked.length===2,'preflight all calls before invoking any handler');
  }
  // A valid earlier operation must not run if a later edit targets an invalid character.
  const changes=[];
  T.registerFunctionTool({name:'rename_card',parameters:{type:'object',required:['person'],properties:{
    person:{$ref:'#/$defs/actor'},note:{type:['null','string'],minLength:1},mode:{enum:[true,'keep']}},
    $defs:{actor:{type:'object',required:['ids'],additionalProperties:false,properties:{
      ids:{type:'array',minItems:1,uniqueItems:true,items:{type:'integer',minimum:1,exclusiveMaximum:9}}}}},
    'x-provider-note':'kept'},action:args=>{changes.push(args);return 'done';}});
  const good={person:{ids:[1,8]},mode:true,note:null,custom:true};
  const call=(id,params)=>({id,function:{name:'rename_card',arguments:JSON.stringify(params)}});
  for(const later of [{person:{}},{person:{ids:[]}},{person:{ids:[1,1]}},{person:{ids:[1,9]}},{person:{ids:[0]}},
    {person:{ids:[true]}},{person:{ids:[1,'2']}},{person:{ids:[2],other:true}},{...good,mode:1},{...good,note:''}]) {
    const failed=await T.invokeFunctionTools({message:{tool_calls:[call('one',good),call('two',later)]}});
    check(failed.errors.length===2 && !changes.length,'all nested arguments checked before the first action');
  }
  check((await T.invokeFunctionTool('rename_card',{person:{}})).message==='Invalid tool arguments' &&
    !changes.length,'single call uses the registered schema');
  const valid=await T.invokeFunctionTools({message:{tool_calls:[call('one',good),call('two',{person:{ids:[2]},mode:'keep'})]}});
  check(!valid.errors.length && changes.length===2 && changes[0].custom && changes[0].note===null,'valid extensible batch and optional fields');
  const formEdits=[];
  T.registerFunctionTool('field_editor','local row',[{name:'cast',type:'array',required:true,
    privateEditorValue:'local only',uniqueItems:true,items:{type:'object',properties:{id:{type:'integer'}}}}],
    args=>{formEdits.push(args.cast.length);return 'ok';});
  const formWire=T.tools.find(x=>x.name==='field_editor').toFunctionOpenAI();
  check(!JSON.stringify(formWire).includes('local only') && formWire.function.parameters.required[0]==='cast',
    'legacy editor metadata never joins the wire');
  for(const cast of [[{id:1,title:'one'},{title:'one',id:1}],[{id:1},{id:'2'}]]) {
    check((await T.invokeFunctionTool('field_editor',{cast})).message==='Invalid tool arguments' && !formEdits.length,
      'the local form enforces nested constraints even with its compact wire shape');
  }
  const ensemble=Array.from({length:4096},(_,id)=>({id}));
  check(await T.invokeFunctionTool('field_editor',{cast:ensemble})==='ok' && formEdits[0]===ensemble.length,
    'a large valid distinct array is passed intact');
  // A generated declaration can point through many shallow definitions.
  // Keep constraints on the referring field and on the final target.
  const defs={}, chainCalls=[];
  for(let i=0;i<4096;i++)defs['v'+i]=i===4095?{type:'integer',maximum:5}:{$ref:'#/$defs/v'+(i+1)};
  T.registerFunctionTool({name:'linked_value',parameters:{type:'object',required:['v'],
    properties:{v:{$ref:'#/$defs/v0',minimum:2}},$defs:defs},
    action:args=>{chainCalls.push(args.v);return 'accepted';}});
  for(const v of [1,6,3.5]) {
    check((await T.invokeFunctionTool('linked_value',{v})).message==='Invalid tool arguments' && !chainCalls.length,
      'linked parameter checks both endpoints before dispatch');
  }
  check(await T.invokeFunctionTool('linked_value',{v:3})==='accepted' && chainCalls.join()==='3',
    'a valid linked parameter reaches its handler once');
  T.registerFunctionTool({name:'recursive_alias',parameters:{properties:{v:{$ref:'#/$defs/one'}},
    $defs:{one:{$ref:'#/$defs/two'},two:{$ref:'#/$defs/one'}}},
    action:()=>{chainCalls.push(0);return 'wrong';}});
  check((await T.invokeFunctionTool('recursive_alias',{v:3})).message==='Invalid tool arguments' && chainCalls.join()==='3',
    'a cycle at the same value cannot reach an action');
  T.registerFunctionTool('greet','duplicate',[],()=>invoked.push('wrong'));
  check((await T.invokeFunctionTool('greet','{}')).message==='Tool unavailable' && invoked.length===2,
    'direct tool manager also refuses conflicting registrations');
  check(T.unregisterFunctionTool('greet') && !ctx.getFunctionTools().find(t=>t.name==='greet'),'unregister');
  const off=page({config:{toolMode:false}}).context;
  off.registerFunctionTool({name:'test',action:()=>{throw Error('should never run');}});
  check(!off.canPerformToolCalls('normal') && !off.isToolCallingSupported(),'master off');
  eq((await off.ToolManager.invokeFunctionTool('test','{}')).message,'Tool unavailable','tool cannot bypass master switch');
  eq(page().context.ToolManager.tools.length,0,'no registration survives into another session');
}
eq(contract.libraries.length,25,'library inventory');
console.log('OFFLINE_CONTEXT_SURFACE checks='+total+' fields='+contract.fields.length+' native=0 network=0');
