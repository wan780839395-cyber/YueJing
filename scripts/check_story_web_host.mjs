// Runs only YueJing's embedded runtime with original, synthetic fixtures.
// No imported preset, third-party code, network, private book or credential is read.
import {readFileSync} from 'node:fs';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import {TextDecoder, TextEncoder} from 'node:util';
import {webcrypto} from 'node:crypto';
import {gzipSync, gunzipSync} from 'node:zlib';

const source = file => readFileSync(new URL('../App/Story/'+file+'.swift',import.meta.url),'utf8');
const raw = source('StoryTavernBrowserRuntime').split('static let javascript = #"""')[1].split('"""#')[0];
const install = new vm.Script(raw,{filename:'StoryTavernBrowserRuntime.swift.js'});
const posts=[], calls=[], captured=[], fields={};
const box={TextDecoder,TextEncoder,atob,btoa,window:null,setTimeout,clearTimeout,Event,DOMException,AbortController,
  document:{getElementById:()=>({value:'',dispatchEvent(){}})}};
box.window=box;
vm.createContext(box);
install.runInContext(box);
let count=0;
const verify=(value,note)=>{assert.ok(value,note);count++;};
const events={events:Object.create(null),
  on(k,fn){(this.events[k] ||= []).push(fn);return ()=>this.off(k,fn);},
  once(k,fn){const unsub=this.on(k,async (...args)=>{unsub();await fn(...args);});return unsub;},
  off(k,fn){this.events[k]=fn?(this.events[k]||[]).filter(f=>f!==fn):[];},
  async emit(k,...args){for (const fn of [...(this.events[k]||[])]) await fn(...args);}
};
const types={CHAT_COMPLETION_PROMPT_READY:'prompt',CHAT_COMPLETION_SETTINGS_READY:'settings'};
const ctx={eventSource:events,event_types:types,extensionSettings:{},chat:[],name1:'Player',name2:'Actor'};
box.SillyTavern={getContext:()=>ctx};
box.TavernHelper={
  getVariables:()=>({...fields}),replaceVariables:vars=>Object.assign(fields,vars),
  appendInexistentScriptButtons:b=>captured.push(...b)
};
box.__stScriptModule={};
box.__stEventSource=events;
box.order=[];
const roleInput='sys={trace};user={branch};assistant={choice}';
const top64=Buffer.from(roleInput).toString('base64url');
const task={id:'track',name:'Track',scope:'preset',autoRuns:true,autoEnabled:true,triggerTiming:'any_message',tpl:{scaffold:[{text:'trace'}]},
            commands:'<<taskjs>> const result=await STscript("/xbgenraw top64='+top64+'"); await STscript("/setvar key=track index=step "+result); <</taskjs>>'};
const panel={id:'panel',name:'Panel',scope:'preset',autoRuns:true,autoEnabled:true,presetStart:true,buttonActivated:true,
             commands:'<<taskjs>> window.order.push("start"); <</taskjs>>'};
const helper=(id,number)=>({id,scope:'preset',autoRuns:true,autoEnabled:true,name:id,triggerTiming:'chat_changed',
  helper:{id,data:{number},button:{enabled:true,buttons:[{name:id,visible:true}]}},
  commands:'<<taskjs>> const mine=getScriptId(); eventOn("later",async()=>{ await Promise.resolve(); window.order.push([mine,getVariables({type:"script"}).number]); }); <</taskjs>>'});
const disabled={...helper('off',12),autoRuns:false,disabled:true,helper:{id:'off',enabled:false,data:{number:12}}};
const binding={enabled:true,valid:true,code:'return {name:"describe",description:"description",parameters:{type:"object"},action:async args=>args.value+"!"}'};
const settings={session:'story',preset:'story-preset',presetVariables:{initial:1},bindings:{id:binding,paused:{...binding,enabled:false,code:'throw 1'}},
  processors:{FinalRequestProcessing:{enabled:true,script:'request.messages.push({role:"system",content:"last"});return request;'},
    OutputPreprocessing:{enabled:true,script:'return output.toUpperCase();',consumeToolCalls:true,
      toolCallFormatter:{enabled:true,script:'return content + tool_calls.map(t=>t.result).join(" ");'}}}};
const items=[
  {id:'child',name:'Child',source:'window.order.push("child");window.hook=async chat=>{chat[0].mes+=" ready";};',manifest:{loadingOrder:1,dependencies:['base'],interceptor:'hook'}},
  {id:'base',name:'Base',source:'window.order.push("base");',manifest:{loadingOrder:10}},
  {id:'missing',source:'window.order.push("blocked");',manifest:{requires:['unknown']}},
  {id:'cyclic',source:'window.order.push("cycle");',manifest:{dependencies:['cyclic']}},
  {id:'left',source:'window.order.push("left");',manifest:{dependencies:['right']}},
  {id:'right',source:'window.order.push("right");',manifest:{dependencies:['left']}}
];
const helperPayload=gzipSync('({id:getScriptId(),owner:frameElement.dataset.scriptId,field:getVariables({type:"script"}).number})').toString('base64');
const inflations=[];
const runtime=box.__yjInstall(settings,[task,panel,helper('a',3),helper('b',5),disabled],items,
  payload=>posts.push(payload),async payload=>{
    if(payload.type==='inflateHelper'){
      inflations.push(payload.taskID);
      if(payload.taskID!=='a'||payload.payload!==helperPayload)return null;
      return {data:gunzipSync(Buffer.from(helperPayload,'base64')).toString('base64')};
    }
    calls.push(payload);return 'done';
  });
await runtime.boot();
await Promise.all([runtime.boot(),runtime.boot()]);
await runtime.runDue([{id:'a',scope:'preset'}],'turn-with-helper');
verify(box.order.join(',')==='base,child,start','load dependencies before target and boot presetStart button once');
verify(posts.filter(p=>p.kind==='dependency').length===4,'unmet, self and pairwise cyclic dependencies skipped');
verify(['left','right'].every(id=>posts.some(p=>p.kind==='dependency'&&p.pluginID===id)),'cycles reported on both dependencies');
// Imported tasks can mix slash commands with JS. The line after a tagged
// block is not JavaScript, and may not be silently dropped by a manual panel.
{
  const host={SillyTavern:{getContext:()=>local},TavernHelper:{},__stScriptModule:{},__stEventSource:events,
    URL,trace:[],toastr:{info:value=>host.trace.push(value)}};
  const local={...ctx,chat:[],extensionSettings:{}};
  host.window=host;
  vm.createContext(host);
  install.runInContext(host);
  const entry={...task,id:'harbor',name:'Harbor',triggerTiming:'plugin_init',
    commands:'<<taskjs>>await Promise.resolve();window.trace.push("loaded");<</taskjs>>\n/echo ready'};
  const log=[], requests=[];
  const hostTask=host.__yjInstall({session:'local'},[entry],[],m=>log.push(m),async m=>{
    requests.push(m);throw new Error('Consent denied');
  });
  await Promise.all([hostTask.boot(),hostTask.boot()]);
  verify(host.trace.join()==='loaded,ready' && !log.some(m=>m.type==='runtimeIssue') && !requests.length,
    'the tagged startup script and following command both run once, with no generation');
  const mixed={...entry,id:'departure',commands:'/echo A\n<<TASKJS>>window.trace.push("B");return "keep";<</TASKJS>>\n'+
    '/echo C\n<<taskjs>>await Promise.resolve();window.trace.push("D");<</taskjs>>\n/echo E'};
  await hostTask.executeTask({...mixed,manual:true},
    'window.trace.push("B");return "keep";<</TASKJS>>\n/echo C\n<<taskjs>>await Promise.resolve();window.trace.push("D");');
  verify(host.trace.join()==='loaded,ready,A,B,C,D,E' && !requests.length,
    'manual and rewritten mixed tasks run in authored order, including code after a returned block');
  const malformed={...entry,commands:'/echo wrong\n<<taskjs>>let = ;<</taskjs>>\n/echo wrong'};
  await assert.rejects(hostTask.executeTask(malformed),{name:'SyntaxError'});
  verify(!host.trace.includes('wrong'),'a broken script is still rejected before any side effect');
  const literal={...entry,commands:'<<taskjs>>return "<</taskjs>> <<taskjs>>";<</taskjs>>'};
  verify(await hostTask.executeTask(literal)==='<</taskjs>> <<taskjs>>','literal delimiters inside a valid script survive');
  const restricted={...entry,commands:'<<taskjs>>return "done";<</taskjs>>\n/gen draft'};
  await assert.rejects(hostTask.executeTask(restricted),/Consent denied/);
  verify(requests.length===1 && requests[0].taskID==='harbor' && requests[0].scope==='preset',
    'a trailing generation command uses the task grant and never retries as an unbound request');
}
{
  const local={...ctx,modules:['foundation'],chat:[],extensionSettings:{}};
  const host={SillyTavern:{getContext:()=>local},TavernHelper:{},__stScriptModule:{},__stEventSource:events,
    URL,trace:[],alreadyGlobal:true};
  host.window=host;
  vm.createContext(host);
  install.runInContext(host);
  const failures=[];
  const ext=(id,manifest,extra={})=>({id,source:'window.trace.push("'+id+'")',manifest,...extra});
  const lifecycle=host.__yjInstall({session:'s',extras:{id:'probe',apiUrl:'https://extras.invalid',modules:['extras-present']}},[],[
    ext('dependent',{dependencies:['third-party/Folder','third-party/Repo.git'],loadingOrder:-10}),
    ext('foundation',{repositoryAlias:'Repo'},{folder:'Folder'}),
    ext('extra-enabled',{requires:['extras-present'],optional:['missing-optional']}),
    ext('needs-service',{requires:['foundation']}),
    ext('needs-plugin',{dependencies:['extras-present']}),
    ext('fake',{dependencies:['alreadyGlobal']}),
    ext('off',{}, {disabled:true}),
    ext('needs-disabled',{dependencies:['off']})
  ],m=>failures.push(m),()=>assert.fail('dependency checks should not call native services'));
  await lifecycle.boot();
  verify(host.trace.join()==='foundation,dependent,extra-enabled','folder, repository alias and optional Extras resolve independently');
  verify(failures.filter(m=>m.reason==='extras').map(m=>m.pluginID).join()==='needs-service',
    'a package name cannot satisfy a required Extras module');
  verify(failures.filter(m=>m.reason!=='extras').map(m=>m.pluginID).sort().join()==='fake,needs-disabled,needs-plugin',
    'window globals, disabled extensions and Extras modules never satisfy extension dependencies');
  const api=await host.__yjImportHost('/scripts/extensions.js');
  verify(api.modules.join()==='extras-present'&&host.getContext().modules===api.modules,
    'available Extras modules are exposed independently of local package names');
}
{
  const bus={...events,events:Object.create(null)},names={CHAT_COMPLETION_PROMPT_READY:'prompt',CHAT_COMPLETION_SETTINGS_READY:'settings'};
  const local={...ctx,eventSource:bus,event_types:names,chat:[],extensionSettings:{},maxContext:6800};
  const host={SillyTavern:{getContext:()=>local},TavernHelper:{},__stScriptModule:{},__stEventSource:bus,URL};
  host.window=host;
  vm.createContext(host);
  install.runInContext(host);
  const failures=[],trace=[];
  const ext=id=>({id,source:'void 0',manifest:{interceptor:id}});
  const hooks=host.__yjInstall({session:'s'},[],[ext('lateFirst'),ext('lateSecond')],m=>failures.push(m),()=>assert.fail('no native calls'));
  await hooks.boot();
  verify(!failures.some(m=>m.kind==='interceptor'),'delayed registration is not reported as a boot failure');
  host.lateFirst=(chat,tokens,_abort,type)=>{
    trace.push([tokens,type].join(':'));
    chat.reverse();
    chat[0].mes+='!';
    chat[1].is_user=false;
    chat[1].is_system=true;
  };
  host.lateSecond=async chat=>{await Promise.resolve();trace.push(chat[0].mes+':'+chat[1].role);};
  bus.on(names.GENERATE_BEFORE_COMBINE_PROMPTS,()=>trace.push('combine'));
  bus.on('prompt',data=>{trace.push('ready');data.chat[0].content+=' ready';});
  bus.on('generate_after_data',(data,dry)=>{
    trace.push(data.prompt[0].content+':'+dry);
    data.prompt=[...data.prompt,{role:'system',content:'extra'}];
  });
  bus.on('settings',req=>trace.push(req.messages.at(-1).content));
  const input={messages:[{role:'user',content:'first'},{role:'assistant',content:'second'}],type:'continue',max_tokens:800};
  const output=await hooks.prepareRequest(input);
  verify(trace.join('|')==='6000:continue|second!:system|combine|ready|second! ready:false|extra',
    'late hooks see input budget and type before assembly, GENERATE_AFTER_DATA sees final chat before settings');
  verify(output.messages.length===3&&input.messages.length===2&&input.messages[0].content==='first',
    'replacing the event prompt updates only the outbound copy');
  trace.length=0;
  host.lateFirst=(_chat,_tokens,abort)=>abort(false);
  await assert.rejects(hooks.prepareRequest(input),/Generation aborted/);
  verify(trace.join()==='first:assistant','normal abort still lets remaining interceptors observe the turn');
  trace.length=0;
  host.lateFirst=(_chat,_tokens,abort)=>abort(true);
  await assert.rejects(hooks.prepareRequest(input),/Generation aborted/);
  verify(!trace.length,'immediate abort skips all later interceptors and request events');
  delete host.lateFirst;
  await hooks.prepareRequest(input);
  await hooks.prepareRequest(input);
  verify(failures.filter(m=>m.kind==='interceptor'&&m.pluginID==='lateFirst').length===1,
    'a missing entry is diagnosed on first use, without duplicate reports');
  host.lateFirst=chat=>chat[0].mes='fresh';
  await hooks.prepareRequest(input);
  verify(trace.includes('fresh:assistant'),'a new binding recovers even after a prior miss');
}
verify(!await box.XBTasks.setProps('off',{disabled:false,autoEnabled:true})&&box.XBTasks.find('off').task.disabled,
  'a disabled helper cannot be reenabled through XBTasks');
verify(captured.map(b=>b.name).join(',')==='a,b','enabled helper buttons');
verify(calls.length===0,'scaffold is never executed during boot');
await events.emit('later');
verify(JSON.stringify(box.order.slice(-2))==='[["a",3],["b",5]]','late callbacks retain script ownership');
verify(box.TavernHelper.getScriptTrees({type:'preset'}).length===3,'helper tree retains disabled records');
verify(box.getVariables({type:'script',script_id:'a'}).number===3,'explicit script variables');
box.replaceVariables({number:7},{type:'script',script_id:'a'});
verify(box.getVariables({type:'script',script_id:'a'}).number===7 && !fields.number && posts.some(p=>p.type==='scriptVariables'&&p.id==='a'),'script write stays local');
verify(box.getVariables({type:'preset'}).initial===1,'preset variables');
const simultaneous=[];
box.record=(...row)=>simultaneous.push(row);
const deferred='await Promise.resolve(); eventOnce("overlap",async()=>{await Promise.resolve(); window.record(getScriptId(),window.TavernHelper.getScriptId(),window.getVariables("script").number);});';
await Promise.all([runtime.execute(helper('a',3),deferred),runtime.execute(helper('b',5),deferred)]);
await events.emit('overlap');
verify(JSON.stringify(simultaneous)==='[["a","a",7],["b","b",5]]' && !box.getScriptId(),'overlapping owner callbacks and global state are isolated');
verify(!Object.keys(box.getVariables({type:'script',script_id:'missing'})).length,'unknown script data never falls back to chat');
const tree=box.getScriptTrees('preset');
tree[0].data.active=true;
box.replaceScriptTrees(tree,'preset');
verify(box.getVariables({type:'script',script_id:tree[0].id}).active,'script tree data writes through the same scope');
tree[0].enabled=false;
assert.throws(()=>box.replaceScriptTrees(tree,'preset'));
verify(box.getScriptTrees('preset')[0].enabled,'script tree cannot silently change authorization');
await runtime.execute(helper('a',3),'await Promise.resolve(); window.owner=window.parent.TavernHelper.getVariables({type:"script",script_id:getScriptId()}).number');
verify(box.owner===7,'window parent helper sees the same script owner');
box.setVariable('panel.open',true,{type:'script',script_id:'a'});
verify(box.getVariable('panel.open',{type:'script',script_id:'a'})===true
  &&box.getVariable('panel.open',{type:'script',script_id:'b'})===undefined,'nested helper settings stay in script data');
assert.throws(()=>box.setVariable('panel.__proto__.invalid',true,{type:'script',script_id:'a'}));
verify(box.deleteVariable('panel.open',{type:'script',script_id:'a'}).delete_occurred,'nested script settings can be deleted');
// Each synthetic frame owns a separate JS realm. No WebKit or third-party
// script is involved, and the only injected transport is the parent double.
const mounted=[], frameCallbacks=[];
let frameStreams={};
box.document.body={appendChild(element){mounted.push(element);}};
box.document.createElement=tag=>{
  assert.equal(tag,'iframe');
  const element={dataset:{},style:{},setAttribute(key,value){this[key]=value;},remove(){this.removed=true;}};
  const win={frameElement:element,document:{body:{style:{}}},parent:box,...frameStreams};
  win.window=win;
  vm.createContext(win);
  win.Function=vm.runInContext('Function',win);
  element.contentWindow=win;
  return element;
};
box.onFrame=(...v)=>frameCallbacks.push(v);
let frameFetch=0;
box.fetch=async()=>{frameFetch++;return 'parent';};
const childProgram='window.marker="child";window.frameElement.style.height="10px";'+
  'eventOn("frame-event",()=>parent.onFrame(getScriptId(),window.marker));'+
  'parent.getContext().eventSource.on("frame-source",()=>parent.onFrame(getScriptId(),"ctx"));'+
  'const mod=await window.__yjImportHost("/script.js");mod.eventSource.on("frame-module",()=>parent.onFrame(getScriptId(),"mod"));'+
  'const esm=await window.__yjImportHost("../../st-context.js");'+
  'if(esm.default!==esm.getContext||esm.default().getScriptId()!==getScriptId())throw new Error("context");'+
  'esm.default().eventSource.on("frame-default",()=>parent.onFrame(getScriptId(),"default"));'+
  'window.__stExtensionsModule.getContext().eventSource.on("frame-ext",()=>parent.onFrame(getScriptId(),"ext"));'+
  'return [parent.document!==document,window.parent.document===parent.window.document,frameElement.dataset.scriptId,'+
  'window.parent.TavernHelper.getScriptId(),await fetch("/fixture")]';
const childResult=await runtime.execute(helper('a',3),childProgram);
verify(JSON.stringify(childResult)==='[true,true,"a","a","parent"]'&&!box.marker&&frameFetch===1,'real child realm has separate globals, frame element and parent bridge');
verify(mounted[0].style.height==='10px'&&mounted[0].sandbox==='allow-same-origin allow-scripts'&&!mounted[0].src,'no network navigation when mounting a helper');
mounted[0].contentWindow.document.body.scrollHeight=42;
box.xiaobaix.refreshIframeHeights();
verify(mounted[0].style.height==='42px'&&posts.at(-1).type==='refreshIframeHeights',
  'explicit layout refresh remeasures the loaded helper and asks native to remeasure this session');
await runtime.execute(helper('a',3),childProgram);
await events.emit('frame-event');
verify(mounted[0].removed&&JSON.stringify(frameCallbacks)==='[["a","child"]]','rerunning a helper removes the old frame and its event callbacks');
await events.emit('frame-source');
await events.emit('frame-module');
verify(JSON.stringify(frameCallbacks.slice(1))==='[["a","ctx"],["a","mod"]]','context and script-module callbacks expire with their frame');
await events.emit('frame-default');
await events.emit('frame-ext');
verify(JSON.stringify(frameCallbacks.slice(3))==='[["a","default"],["a","ext"]]','default st-context and named extensions imports retain only the new owner');
await assert.rejects(mounted[0].contentWindow.__yjImportHost('/scripts/st-context.js'));
verify(frameCallbacks.length===5,'a detached frame cannot reacquire the current host context');
await assert.rejects(mounted[0].contentWindow.fetch('/fixture'));
verify(frameFetch===2,'a removed helper cannot issue a late bridge fetch');
await assert.rejects(runtime.execute(helper('b',5),'window.frameElement.style.height="0"; throw new Error("test")'));
verify(mounted[2].removed,'failed helper removes only its own frame');
// Gzip data and source are generated above by this test. The native fallback
// is a transport double here. Swift tests cover the real zlib admission path.
const compressed='const compressed=Uint8Array.from(atob("'+helperPayload+'"),v=>v.charCodeAt(0));'+
  'const unpack=new DecompressionStream("gzip");const writer=unpack.writable.getWriter();'+
  'writer.write(compressed.slice(0,9));writer.write(compressed.slice(9));writer.close();'+
  'return eval(await new Response(unpack.readable).text());';
frameStreams={atob,btoa,Uint8Array,Response,ReadableStream,WritableStream,DecompressionStream};
const gzipNative=await runtime.execute(helper('a',3),compressed);
verify(gzipNative.id==='a'&&gzipNative.owner==='a'&&gzipNative.field===7&&inflations.length===0,
  'the child uses its own working gzip stream, Response, eval and bound helper data');
const wrapper='const startup=true; (async function(){'+compressed.replace('return eval(','return (0,eval)(')+'})();';
const asyncGzip=await runtime.execute(helper('a',3),wrapper);
verify(asyncGzip.id==='a'&&asyncGzip.owner==='a'&&asyncGzip.field===7&&inflations.length===0,
  'startup awaits a bare async gzip loader and indirect eval sees the child helper APIs');
const probe=()=>posts.filter(m=>m.type==='helperProbe').at(-1);
verify(!probe().fallback&&!probe().Worker&&!probe().IndexedDB,'probe reports missing optional interfaces separately from gzip');
frameStreams.DecompressionStream=class {constructor(){throw new Error('no gzip');}};
const gzipLocal=await runtime.execute(helper('a',3),wrapper);
verify(gzipLocal.id==='a'&&gzipLocal.owner==='a'&&gzipLocal.field===7&&inflations.join()==='a'&&probe().fallback,
  'broken native constructor uses the single-task mock fallback');
verify(!box.DecompressionStream&&frameStreams.DecompressionStream!==mounted.at(-1).contentWindow.DecompressionStream,
  'gzip fallback never modifies the parent global');
await assert.rejects(runtime.execute(helper('b',5),compressed));
verify(inflations.join()==='a,b'&&posts.at(-1).kind==='gzip'&&mounted.at(-1).removed,
  'rejected embedded gzip cannot become executable bytes');
frameStreams={atob,btoa,Uint8Array};
await runtime.execute(helper('a',3),compressed);
verify(posts.at(-1).kind==='gzip'&&mounted.at(-1).removed&&inflations.join()==='a,b',
  'missing Response support stops the wrapper before any execution or transport');
frameStreams={};
verify(box.XBTasks.find('Track').task.tpl.scaffold.length===1,'template is available to TaskJS');
await box.XBTasks.setProps('Track',{x:{LittleWhiteBox:{historyDepth:22}}});
verify(box.XBTasks.find('track').task.historyDepth===22 && posts.some(p=>p.type==='setProps'&&p.scope==='preset'),'setProps reaches native persistence');
await runtime.runDue([{id:'track',scope:'preset'}],'turn');
await runtime.runDue([{id:'track',scope:'preset'}],'turn');
verify(calls.length===1 && fields['track.step']==='done','once per committed turn');
verify(calls[0].messages.map(m=>m.role).join(',')==='system,user,assistant','top64 preserves roles');
box.__xbManualRunTasks['task:track']=Date.now();
verify(typeof box.__xbManualRunTasks==='object' && calls.length===1,'timestamp alone cannot start another request');
await box.STscript('/xbqte task:track');
verify(calls.length===2,'manual slash invokes same JS task');
await assert.rejects(box.STscript('/xbqte task:missing'));
verify(calls.length===2,'no arbitrary fallback to first available model task');
box.registerSlashCommand('shout',(_args,value)=>value.toUpperCase());
verify((await box.STscript('/pass "a|b" | /shout {{pipe}}'))==='A|B','quoted pipes and custom slash');
await box.STscript('/setvar mood "Warm | Happy"');
verify(await box.STscript('/xbgetvar mood')==='Warm | Happy','unnamed key and slash alias');
ctx.chat=[{name:'guide',is_system:true,mes:'note'},{name:'actor',mes:'aside'}, {name:'player',is_user:true,mes:'action'}];
verify(box.getChatMessages('-2--1',{role:'assistant'})[0].message_id===1,'negative message range preserves original IDs');
verify(box.getChatMessages(0)[0].role==='system','system page messages retain their role');
verify(box.getChatMessages('last-0',{hide_state:'hidden'}).map(m=>m.message_id).join()==='0' &&
  box.getChatMessages('0-last',{hide_state:'unhidden',role:'user'})[0].message_id===2,
  'hidden filtering, role and reversed ranges preserve original floor IDs');
box.setExtensionPrompt('fixture','note',1,2,false,0);
verify(box.getContext().extensionPrompts.fixture.value==='note','extension prompts visible in context');
await box.STscript('/send draft');
verify(posts.some(p=>p.type==='composeInput' && p.value==='draft') && calls.length===2,'no automatic send');
let once=0;
box.eventOnce('one',()=>once++);
await events.emit('one');await events.emit('one');
verify(once===1,'once event');
box.eventOn('prompt',data=>data.chat.push({role:'user',content:'prompt'}));
box.eventOn('settings',req=>req.temperature=0.4);
verify(runtime.hasRequestWork(),'preset-only bridge');
const request=await runtime.prepareRequest({messages:[{role:'user',content:'first'}],tools:[{function:{name:'native'}}]});
verify(request.messages.map(m=>m.content).join(',')==='first ready,prompt,last' && request.temperature===0.4,'interceptor and request phases act on final messages');
verify(request.tools.map(t=>t.function.name).join(',')==='native,describe','native tools retained');
const callsIn=[{id:'one',name:'describe',arguments:'{"value":"moon"}'},{id:'two',name:'native',arguments:'{}'}];
const result=await runtime.processReply('light ',callsIn,['native']);
verify(result.text==='LIGHT MOON!' && result.handled.join(',')==='one','script action, formatter, output and native fallback');
settings.processors.FinalRequestProcessing.script='async ({request}) => {await Promise.resolve(); request.temperature=0.8; return {request};};';
settings.processors.OutputPreprocessing.toolCallFormatter.script='({calls,defaultText}) => calls[0].name + ":" + defaultText';
settings.processors.OutputPreprocessing.script='({buffer, final, state={}}) => {state.seen=(state.seen||0)+1;return {output:final?buffer+"#"+state.seen:"waiting"}}';
const shaped=await runtime.prepareRequest({messages:[{role:'user',content:'callback'}]});
verify(shaped.temperature===0.8&&shaped.request===undefined,'destructured request callback returns a draft');
const shapedOutput=await runtime.processReply('start',callsIn,['native']);
verify(shapedOutput.text==='describe:start\nmoon!#1'&&shapedOutput.handled.join(',')==='one','destructured formatter and output callbacks run with final buffer');
verify((await runtime.processReply('next',[],[])).text==='next#1','processor state is private to a reply');
await assert.rejects(runtime.processReply('',[{id:'other',name:'unknown',arguments:'{}'}],[]));
{
  const legacy={messages:[{role:'user',content:'old'}],functions:[{name:'native'}],function_call:'auto'};
  const old=await runtime.prepareRequest(legacy);
  verify(!old.tools && old.functions.map(fn=>fn.name).join(',')==='native,describe','legacy continuation uses only functions');
  verify((await runtime.processReply('start',[callsIn[0]],['native'])).handled.join(',')==='one','legacy script function runs once through the registered handler');
  await assert.rejects(runtime.prepareRequest({...legacy,tools:[{function:{name:'native'}}]}),/Mixed tool protocols/);
  for (const disabled of [{...legacy,function_call:'none'}, {messages:legacy.messages,tool_choice:'none'}]) {
    const wire=await runtime.prepareRequest(disabled);
    verify(!(wire.functions||wire.tools||[]).some(fn=>(fn.function?.name||fn.name)==='describe'),'explicit none prevents script tool registration in either protocol');
    await assert.rejects(runtime.processReply('',[callsIn[0]],['native']),/No handler/);
  }
  const before=settings.processors.FinalRequestProcessing.script;
  settings.processors.FinalRequestProcessing.script='request.function_call="none";return request';
  const blocked=await runtime.prepareRequest(legacy);
  verify(blocked.function_call==='none' && blocked.functions.map(t=>t.name).join(',')==='native','final processor disable removes previously registered script tools');
  await assert.rejects(runtime.processReply('',[callsIn[0]],['native']),/No handler/);
  settings.processors.FinalRequestProcessing.script=before;
}
verify(calls.length===2,'no model round from tool completion or unsupported call');
verify(await box.XBTasks.setProps('missing',{})===false,'unknown props target');
{
  let actions=0;
  const old=settings.processors.FinalRequestProcessing.script;
  const cfg=settings.processors.OutputPreprocessing;
  const formatter=cfg.toolCallFormatter.script;
  const ctx=box.getContext();
  const one={name:'pulse',parameters:{type:'object'},action:()=>{actions++;return 'live';}};
  ctx.registerFunctionTool(one);
  ctx.registerFunctionTool({name:'sleepy',shouldRegister:async()=>false,action:()=>{actions++;}});
  const active=runtime.newReply();
  await runtime.prepareRequest({messages:[{role:'user',content:'go'}]},active);
  verify(active.tools.has('pulse') && !active.tools.has('sleepy'),'only live registrations are frozen');
  const good={id:'a',name:'pulse',arguments:'{}'};
  await assert.rejects(runtime.processReply('',[good,{id:'b',name:'sleepy',arguments:'{}'}],[],active));
  await assert.rejects(runtime.processReply('',[good,{...good,id:'b',arguments:'{'}],[],active));
  await assert.rejects(runtime.processReply('',[good,good],[],active));
  verify(actions===0,'bad later call or duplicate id prevents the first action');
  await runtime.processReply('',[good],[],active);
  await assert.rejects(runtime.processReply('',[good],[],active));
  verify(actions===1,'a duplicate delivery cannot invoke the callback twice');
  ctx.registerFunctionTool({...one,action:()=>actions+=10});
  const conflict=runtime.newReply();
  await runtime.prepareRequest({messages:[{role:'user',content:'go'}]},conflict);
  await assert.rejects(runtime.processReply('',[good],[],conflict));
  verify(conflict.conflicts.has('pulse') && !conflict.tools.has('pulse') && actions===1,
    'two handlers with one name cannot silently replace one another');
  ctx.unregisterFunctionTool('pulse');
  ctx.unregisterFunctionTool('sleepy');
  settings.processors.FinalRequestProcessing.script='request.tools.push({type:"function",function:{name:"caption",parameters:{type:"object",properties:{line:{type:"string"}},required:["line"]}}});return request;';
  cfg.toolCallFormatter.script='return tool_calls[0].args.line;';
  const pure=runtime.newReply();
  await runtime.prepareRequest({messages:[{role:'user',content:'go'}]},pure);
  const wrapper={id:'cover',name:'caption',arguments:'{"line":"Story"}'};
  await assert.rejects(runtime.processReply('',[wrapper],[],pure));
  const printed=await runtime.processReply('',[wrapper],[],pure,['caption']);
  verify(printed.text==='Story#1' && printed.handled.join()==='cover' && actions===1,
    'a local formatter can explicitly consume a text wrapper without registering a tool action');
  settings.processors.FinalRequestProcessing.script=old;
  cfg.toolCallFormatter.script=formatter;
}
settings.processors.FinalRequestProcessing.script='throw new Error("private text")';
await assert.rejects(runtime.prepareRequest({messages:[{role:'user',content:'trigger'}]}), /Request processor failed/);
verify(!JSON.stringify(posts).includes('private text') && posts.some(p=>p.kind==='request'),'error receipt never includes source error');
const isolated={window:null,TextDecoder,TextEncoder,atob,btoa,order:[],__stScriptModule:{},__stEventSource:events,
  SillyTavern:{getContext:()=>({...ctx,eventSource:{...events,events:{}}})},TavernHelper:{getVariables:()=>({})}};
isolated.window=isolated;
vm.createContext(isolated);
install.runInContext(isolated);
const noTools=isolated.__yjInstall({toolMode:false,automatic:false,bindings:{id:binding}},[task,panel],[],
  payload=>posts.push(payload),async payload=>calls.push(payload));
await noTools.boot();
await noTools.runDue([{id:'track',scope:'preset'}],'turn-disabled');
verify(calls.length===2 && !isolated.order.length,'no automatic task when master off');
verify(!noTools.hasRequestWork() && !noTools.toolNames().length,'disabled tool mode never advertises handlers');
await assert.rejects(isolated.STscript('/xbgenraw top64='+top64));
{
  const fixture=()=>{
    const mock={window:null,TavernHelper:{},SillyTavern:{getContext:()=>ctx},__stScriptModule:{},__stEventSource:events,
      TextEncoder,TextDecoder,DOMException,atob,btoa};
    mock.window=mock;
    vm.createContext(mock);
    install.runInContext(mock);
    return mock;
  };
  const regex=fixture();
  const dollars="$& / $$ / $' / $\x60";
  const capture={scope:'preset',enabled:true,stages:['display'],placement:[2],min_depth:1,max_depth:2,
    find_regex:'/(?<name>xword)(-x)?/g',trimStrings:['x'],replace_string:dollars+' / x$0 / $1 / $2 / $123 / $<name> / $<missing> / {{MaTch}}'};
  regex.TavernHelper.getLoadedPresetName=()=>'Named';
  await regex.__yjInstall({preset:'approved',catalog:{presetRegexOwner:'approved',presetRegexes:[capture,{...capture,find_regex:'/^$/g',replace_string:'no'}]}},[],[],()=>{},async()=>{}).boot();
  const sample='left xword right';
  const rendered='left '+dollars+' / xword / word /  /  / word /  / word right';
  verify(regex.formatAsTavernRegexedString(sample)===rendered,'Tavern replacement keeps JS dollar literals and strips only matching captures');
  verify(regex.getRegexedString(sample,2,{isMarkdown:true,depth:'0'})===rendered&&
    regex.getRegexedString(sample,2,{isMarkdown:true,depth:0})===sample,'only numeric message depths constrain Tavern regexes');
  verify(regex.formatAsTavernRegexedString('','ai_output','display',{depth:1})==='','an empty input cannot trigger a zero-width replacement');
  const unplaced=fixture();
  unplaced.TavernHelper.getLoadedPresetName=()=>'Named';
  const empty={scope:'preset',enabled:true,stages:['display','promptHistory'],placement:[],empty_placement:true,
    tavern:true,find_regex:'/x/g',replace_string:'changed'};
  const inherited={scope:'preset',enabled:true,stages:['display'],placement:[],find_regex:'/old/g',replace_string:'legacy'};
  await unplaced.__yjInstall({preset:'approved',catalog:{presetRegexOwner:'approved',
    presetRegexes:[empty,inherited,{...inherited,stages:['source']},{...empty,placement:[2],empty_placement:false,find_regex:'/legacy/g'}]}},
    [],[],()=>{},async()=>{}).boot();
  const projected=unplaced.getTavernRegexes('preset');
  verify(projected[0].enabled&&Object.values(projected[0].source).every(v=>!v)&&projected[1].source.ai_output,
    'explicitly clearing placements does not switch off the rule or widen its displayed scope');
  verify(unplaced.getRegexedString('x old y',2,{isMarkdown:true})==='x changed y'&&
    unplaced.getRegexedString('x old y',1,{isMarkdown:true})==='x legacy y'&&
    unplaced.getRegexedString('x old y',1,{isPrompt:true})==='x old y'&&
    unplaced.getRegexedString('x old y',2)==='x old y','an implicit legacy display scope never grants source writes');
  const native=fixture();
  const nativeTask={id:'template',name:'client',scope:'preset',commands:'',autoEnabled:true};
  const host=native.__yjInstall({manual:true,session:'one'},[nativeTask],[],()=>{},async (request,progress)=>{
    assert.equal(request.type,'runTask');
    progress('model partial',true);
    progress('model result',false);
    return {field:'parsed variables'};
  });
  const result=await host.runTask('template');
  verify(result.field==='parsed variables'&&native.xiaobaixStreamingGeneration.getLastGeneration('task:template')==='model result',
    'template status holds the model result independently of extracted variables or UI notices');
  const supplied=fixture();
  const plugin={id:'provider',source:'window.xiaobaixStreamingGeneration={getStatus:()=>1};'+
    'window.xiaobaix=Object.freeze({refreshIframeHeights:()=>2});'+
    'window.promptManager={getPromptCollection:()=>3};'};
  await supplied.__yjInstall({session:'two'},[],[plugin],()=>{},async()=>{}).boot();
  verify(supplied.xiaobaixStreamingGeneration.getStatus()===1&&supplied.xiaobaix.refreshIframeHeights()===2&&
    supplied.SillyTavern.promptManager.getPromptCollection()===3,'a provider installed during startup retains all three interfaces');
}
verify(calls.length===2,'unbound generator cannot use default model');
// Evaluate the two real page programs with synthetic interpolation values and
// WebKit transport doubles. The native model transport is never invoked.
const pageProgram=(name,manual,replacements={})=>{
  const swift=source(name);
  const start=swift.indexOf(manual ? 'func makeHTML(turns:' : 'func makePersistentHostHTML(');
  const html=swift.slice(swift.indexOf('<!doctype html>',start)).split('</html>')[0];
  const shim=source('StoryGameplayEnhancementSheets').split('static func jQueryShimJS() -> String {')[1].split('"""')[1];
  const unescape=s=>s.replace(/\\\\|\\n|\\r|\\t|\\"/g,m=>JSON.parse('"'+m+'"'));
  const literal=(id)=>{
    if(id==='scriptBase64'&&Object.hasOwn(replacements,id))return replacements[id];
    if(Object.hasOwn(replacements,id))return JSON.stringify(replacements[id]);
    if(id==='StoryTavernBrowserRuntime.javascript')return raw;
    if(id==='jqShim')return unescape(shim);
    if(id==='scriptBase64')return Buffer.from('await STscript("/setvar key=manual yes");').toString('base64');
    if(id==='initialButtonsBase64')return Buffer.from('[]').toString('base64');
    if(id==='Self.jsonLiteral(parent.task.id)')return '"track"';
    if(id.startsWith('StoryTavernBrowserRuntime.configuration('))return JSON.stringify(replacements.runtimeConfig??{session:'s',preset:'approved'});
    if(id==='runtimeConfig')return JSON.stringify({session:'s',preset:'approved',bindings:{active:binding}});
    if(id==='metadataPayload')return JSON.stringify({revision:'rev-1',json:'{}'});
    if(id==='catalogPayload')return JSON.stringify({names:['Env','Scene','Cast'],global:['Env'],chat:['Scene'],character:['Cast'],persona:['Scene'],personaDescription:'first persona',
      cast:[{name:'Other',avatar:'visitor.png'},{name:'Test',avatar:'speaker.png',speaker:true}],
      card:{description:'Guide',scenario:'Forest'},regexRevision:'before',nativeRegexes:[
        {scope:'session',id:'row',native:true,enabled:true,find_regex:'(?i)first',replace_string:'second',stages:['display']},
        {scope:'global',id:'base',native:true,enabled:false,find_regex:'.',replace_string:'none',stages:['display']}
      ],presetRegexOwner:'approved',presetRegexes:[
        {scope:'preset',id:'p',enabled:true,find_regex:'/second:(\\w+)/g',replace_string:'$1-{{char}}',trimStrings:['x'],stages:['display'],placement:[2],min_depth:1,max_depth:2},
        {scope:'preset',id:'p1',enabled:true,find_regex:'/note/g',replace_string:'{{match}}!',stages:['promptHistory'],placement:[5],run_on_edit:true}
      ],cardRegexes:[{scope:'character',id:'c',enabled:true,find_regex:'/input/i',replace_string:'action',stages:['source'],placement:[1]}]});
    if(id==='tasksPayload')return JSON.stringify([task]);
    if(['scriptsArrayJSON','extraScriptsJSON','chatPayload','savedProfilesPayload','initialButtonsPayload','allPresetsPayloadJSON'].includes(id))return '[]';
    if(['persistedStoragePayload','variablesPayload','globalVarsPayload','persistedExtSettingsPayload','oaiSettingsPayload'].includes(id))return '{}';
    if(['name1JSON','name2JSON','presetNameJSON'].includes(id))return '"Test"';
    if(id==='pageID')return 'synthetic-page';
    if(['manualItemsPayload','initialPendingPayload'].includes(id))return '[]';
    if(id==='allowExtLiteral')return 'false';
    if(id==='tasksEnabledLiteral')return 'true';
    throw new Error('Unknown page interpolation '+id);
  };
  return [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(m=>unescape(m[1]).replace(/\\\((\w+(?:\.\w+)?(?:\([^)]*\))?)\)/g,(_,id)=>literal(id)));
};
for(const manual of [false,true]){
  await verifyPluginStartup(manual);
  await verifyHostSaveScopes(manual);
  await verifyPromptController(manual);
  await verifyPresetRegexConsent(manual);
  const messages=[];
  let serviceApproval = 'disabled';
  let modelApproval = false;
  let holdTaskCalls=false;
  let backendFixture;
  const taskCalls=[];
  const messageState=new Map();
  let metadata={revision:'a',json:JSON.stringify({note_prompt:'start',catgod_oracle:{mode:'one'},flags:[false,null]})};
  let metaSerial=0,lateAck;
  const metadataWrites=()=>messages.filter(m=>m.type==='saveMetadata');
  const sideKey=row=>row.turn_id+':'+!!row.is_user;
  const messageWrites=()=>messages.filter(m=>m.type==='replaceMessageVariables');
  const drain=()=>new Promise(resolve=>setTimeout(resolve,0));
  let regexApproval=false;
  const books=new Map([['Scene',[{uid:8,id:'local',content:'forest',_yjRevision:1}]],['Env',[{uid:4,id:'shared',content:'global'}]],['Cast',[]]]);
  const page={TextDecoder,TextEncoder,atob,btoa,Event,Response,ReadableStream,Request,Headers,URL,
    crypto:webcrypto,URLSearchParams,AbortController,DOMException,setTimeout,clearTimeout,
    document:{getElementById:()=>null,querySelectorAll:()=>[],body:null},
    MutationObserver:class {observe(){}},webkit:{messageHandlers:{xbTaskBridge:{postMessage(m){
      messages.push(m);
      const replyTo=(value,error=null)=>queueMicrotask(()=>page.__stResolveHostCall(m.callId,value,error));
      if(m.type==='syncExtensionSettings')replyTo({saved:true,pending:false});
      if(m.type==='saveMetadata'){
        const saved=metadata.revision===m.revision;
        const custom=JSON.parse(m.json);
        if(saved) metadata={revision:String(++metaSerial),json:JSON.stringify(custom)};
        const reply={saved,metadata};
        if(custom.defer)lateAck=()=>replyTo(reply);
        else replyTo(reply);
      }
      if(m.type==='replaceMessageVariables'){
        queueMicrotask(()=>{
          const key=sideKey(m);
          const before=messageState.get(key);
          const saved=JSON.stringify(before)===JSON.stringify(m.previous);
          if(saved)messageState.set(key,structuredClone(m.variables));
          page.__stResolveHostCall(m.callId,{saved,data:structuredClone(messageState.get(key))},null);
        });
      }
      if(m.type==='generateRaw') {
        if(holdTaskCalls && m.taskID){taskCalls.push(m);return;}
        if(modelApproval) replyTo('confirmed');
        else replyTo(null,'Consent denied');
      }
      if(m.type==='getWorldbook') replyTo(structuredClone(books.get(m.name) || []));
      if(m.type==='upsertWorldbookEntries') {
        if(m.name==='Env') replyTo(null,'Read only');
        else if (m.name==='Scene'&&m.entries[0]._yjRevision!==books.get(m.name)[0]._yjRevision) replyTo(null,'Stale');
        else {
          const rows=structuredClone(m.entries);
          if(m.name==='Scene')rows[0]._yjRevision++;
          books.set(m.name,rows);replyTo(true);
        }
      }
      if(m.type==='worldbookCatalog') replyTo({names:[...books.keys()],global:['Env'],chat:['Scene'],character:['Cast']});
      if(m.type==='replaceTavernRegexes') {
        if(!regexApproval||m.revision!=='before'||m.scope!=='session'||m.session!=='s') replyTo(null,'Rejected');
        else replyTo({revision:'after',rows:m.rows});
      }
      if(m.type==='serviceFetch'){
        const reply=serviceApproval==='allowed'?{status:200,mime:'application/json',data:Buffer.from('{"test":"ok"}').toString('base64')}:{failure:serviceApproval};
        queueMicrotask(()=>page.__stResolveHostCall(m.callId,reply,null));
      }
      if(m.type==='virtualBackendFetch'){
        if(backendFixture){backendFixture(m);return;}
        const index=messages.filter(p=>p.type===m.type&&p.turnReqId===m.turnReqId).length;
        queueMicrotask(()=>{
          if(index>1) { page.__stVirtualStreamError(m.reqId,'Additional request denied');return; }
          page.__stVirtualStreamHeaders(m.reqId,200,'application/json');
          page.__stVirtualStreamChunk(m.reqId,Buffer.from('{"reply":"synthetic"}').toString('base64'));
          page.__stVirtualStreamEnd(m.reqId);
        });
      }
    }}}}};
  if (manual)page.XMLHttpRequest=class extends EventTarget {
    open(method,url){this.nativeURL=url;}
    send(){throw new Error('Unexpected native XHR transport');}
  };
  page.window=page;
  vm.createContext(page);
  const greeting={turn_id:'session',sequence:0,role:'assistant',mes:'greeting',message:'greeting'};
  const inactiveGeminiSamplers={min_p:0,top_a:0,repetition_penalty:1,top_k:0,seed:-1};
  for(const program of pageProgram(manual?'StoryGameplayEnhancementSheets':'StoryPersistentWebHost',manual,{chatPayload:[greeting],metadataPayload:metadata,
    runtimeConfig:{session:'s',preset:'approved',bindings:{active:binding},
      inactivePresetSamplers:{chat:{top_k:0,seed:-1},gemini:inactiveGeminiSamplers}},
    oaiSettingsPayload:{openai_max_context:8192,openai_max_tokens:512,model:'fixture',openai_model:'fixture',
      chat_completion_source:'openai',temp_openai:0,top_p_openai:0.8,
      min_p:0.06,top_a_openai:0,repetition_penalty_openai:1.03,seed:-1}})){
    await new vm.Script(program,{filename:manual?'manual-host.js':'resident-host.js'}).runInContext(page);
  }
  verify(typeof page.__yjRuntime?.runTask==='function' && !!page.XBTasks.find('track'),'shared runtime installed');
  page.setChatMessage('replacement',0);
  verify(page.getChatMessages(-1)[0].message==='greeting'&&!messages.some(m=>m.type==='setChatMessages'),
    'opening is readable but immutable through the message editor');
  const varsAt=message_id=>({type:'message',message_id});
  page.replaceVariables({invalid:1},varsAt(0));
  page.replaceVariables({invalid:2},varsAt(-2));
  page.replaceVariables({invalid:3},varsAt('unknown'));
  verify(!messageWrites().length&&!Object.keys(page.getVariables(varsAt(0))).length,
    'invalid messages and the synthetic opening are read-only');
  const pair='00000000-0000-4000-8000-000000000001';
  const player={role:'user',is_user:true,turn_id:pair,sequence:1,mes:'question'};
  const speaker={role:'assistant',is_user:false,turn_id:pair,sequence:1,mes:'answer',swipe_id:2,
    extra:{nested:{model:'synthetic'}},send_date:'sample time'};
  const later={role:'assistant',is_user:false,turn_id:'00000000-0000-4000-8000-000000000002',sequence:2,mes:'later'};
  messageState.set(sideKey(player),{side:'player'});
  messageState.set(sideKey(speaker),{side:'speaker',state:{before:1},typed:[true,null,'123']});
  messageState.set(sideKey(later),{side:'later'});
  const snapshot=rows=>rows.map(m=>({...m,data:structuredClone(messageState.get(sideKey(m))||{})}));
  page.__yjReplaceChat(snapshot([greeting,player,speaker]));
  const activeContext=page.SillyTavern.getContext(),swipe=activeContext.chat[2];
  const beforeEmptyEdit=messages.length;
  for(const blank of ['', '   ', '\n\u0085\u200B']) {
    assert.throws(()=>page.setChatMessages([
      {message_id:1,message:'other draft',data:{partial:1}},
      {message_id:-1,message:blank,data:{partial:2}}
    ]),/empty/);
  }
  verify(activeContext.chat[1].mes==='question'&&swipe.mes==='answer'&&
    activeContext.chat[1].data.side==='player'&&swipe.data.side==='speaker'&&
    messages.slice(beforeEmptyEdit).some(m=>m.kind==='messageText')&&
    !messages.slice(beforeEmptyEdit).some(m=>m.type==='setChatMessages'||m.type==='replaceMessageVariables'),
    'a refused text edit leaves both the page and the entire batch of native writes untouched');
  const openai=await page.__yjImportHost('/scripts/openai.js');
  const presetManager=activeContext.getPresetManager();
  const editedPrompts=()=>messages.filter(m=>m.type==='extensionPromptEdit');
  const initialEditCount=editedPrompts().length;
  activeContext.setExtensionPrompt('preview-slot','before',1,2,false,0);
  const extensionMap=activeContext.extensionPrompts, savedPrompt={...extensionMap['preview-slot']};
  const scriptModule=await page.__yjImportHost('/script.js');
  scriptModule.setExtensionPrompt('preview-slot','draft',1,1,false,2);
  delete scriptModule.extension_prompts['preview-slot'];
  extensionMap['preview-slot']=savedPrompt;
  extensionMap.local={position:1,value:'private-only'};
  delete extensionMap.local;
  const promptEdits=editedPrompts().slice(initialEditCount);
  verify(promptEdits.map(row=>row.action).join()==='set,set,delete,restore' &&
    promptEdits.every(row=>row.id==='preview-slot' && (manual || row.pageID==='synthetic-page')) &&
    promptEdits[1].role==='assistant' && promptEdits[3].depth===2 && promptEdits[3].content==='before' &&
    !messages.some(row=>row.type==='injectPrompts' && row.items?.some(entry=>entry.id==='preview-slot')),
    'both host pages dispatch exactly one scoped extension prompt edit for each tracked mutation');
  delete extensionMap['preview-slot'];
  verify(presetManager.getSelectedPresetName()==='Test' && presetManager.getCurrentPresetName()==='Test' &&
    presetManager.getCompletionPresetByName('Test')===openai.oai_settings && presetManager.getCompletionPresetByName('other')===undefined &&
    presetManager.getPresetList().preset_names.Test===0,'only current preset data is resolved by name');
  verify(openai.getChatCompletionModel(openai.oai_settings)==='fixture' &&
    openai.getChatCompletionModel({google_model:'alternate',chat_completion_source:'makersuite'})==='alternate' &&
    openai.chat_completion_sources.OPENAI==='openai' && openai.chat_completion_sources.MAKERSUITE==='makersuite' &&
    openai.openai_settings[openai.openai_setting_names.Test].openai_model==='fixture' &&
    typeof openai.promptManager.getPromptCollection==='function' && openai.getChatCompletionModel()==='fixture',
    'active sampler projection, model selection and prompt facade');
  const ask=[{role:'user',content:'synthetic isolated request'}];
  const independent=(await openai.createGenerationParameters(openai.oai_settings,openai.getChatCompletionModel(),'quiet',ask)).generate_data;
  verify(independent.model==='fixture' && independent.max_tokens===512 && independent.temperature===0 &&
    independent.top_p===0.8 && independent.messages!==ask && independent.messages[0].content===ask[0].content &&
    !('custom_url' in independent),'standalone parameters keep numeric zero and messages only');
  verify(activeContext.maxContext===8192 && activeContext.chatCompletionSettings.openai_max_context===8192 &&
         activeContext.oai_settings.openai_max_tokens===512, 'declared prompt window and response are visible to both pages');
  verify(swipe.swipe_id===2 && Object.keys(swipe.variables).join()==='2' && swipe.data===swipe.variables[2] &&
    swipe.send_date==='sample time' && swipe.extra.nested.model==='synthetic' && activeContext.chat[0].swipe_id===0,
    'context exposes only active swipe variables, extra and timestamp');
  const cloned=page.getChatMessages('last')[0];
  const activeRows=page.getChatMessages('last-1',{include_swipes:true,role:'assistant'});
  verify(activeRows.length===1 && activeRows[0].message_id===2 && activeRows[0].swipes[2]==='answer' &&
    Object.keys(activeRows[0].swipes_data).join()==='2' && activeRows[0].swipes_info[2].nested.model==='synthetic',
    'manual and resident helpers read the same active candidate and keep its original index');
  cloned.extra.nested.model='mutated';
  cloned.variables[2]={isolated:true};
  verify(cloned.data.isolated && !swipe.data.isolated && swipe.extra.nested.model==='synthetic',
    'TavernHelper clones retain local data and active swipe aliases without changing the live row');
  const variables=page.getVariables(varsAt('latest'));
  variables.state.before=0;
  page.getChatMessages(-1)[0].data.typed[0]=false;
  verify(page.getVariables('message').state.before===1&&page.getVariables(varsAt('last')).typed[0]===true&&
    page.getVariables(varsAt(-2)).side==='player'&&page.getVariables(varsAt('-1')).side==='speaker',
    'visible message lookup uses last, latest and negative indices with deep copies');
  const earlierCandidate=page.updateVariablesWith(async d=>{await Promise.resolve();d.otherSwipe=true;},varsAt(-1));
  page.__yjReplaceChat(snapshot([greeting,player,{...speaker,swipe_id:3}]));
  await assert.rejects(earlierCandidate,/changed/);
  verify(!page.getVariables('message').otherSwipe&&!messageWrites().length,
    'same ID and data in a different candidate cannot accept a pending edit');
  page.__yjReplaceChat(snapshot([greeting,player,speaker]));
  page.setVariable('state.first',true,varsAt(-1));
  page.insertOrAssignVariables({state:{second:2}},varsAt('last'));
  page.setVariable('local','own',varsAt(1));
  page.__yjReplaceChat(snapshot([player,speaker,later]));
  verify(page.getVariables(varsAt(1)).state.second===2&&page.getVariables(varsAt(0)).local==='own'&&
    page.getVariables(varsAt(-1)).side==='later','pending writes follow stable IDs and roles across an index shift');
  await drain();
  const mutations=messageWrites();
  verify(mutations.length===3&&mutations.every(m=>m.turn_id===pair)&&
    mutations.map(m=>m.is_user).join(',')==='false,false,true'&&mutations[1].previous.state.first===true,
    'rapid edits chain through the side-specific last value');
  page.__yjReplaceChat(snapshot([greeting,player,speaker]));
  const restored=page.getVariables(varsAt(2));
  verify(restored.state.first&&restored.state.second===2&&restored.typed[1]===null&&restored.typed[2]==='123'&&
    page.getVariables(varsAt(1)).local==='own'&&!restored.local,'structured values survive a fresh projection');
  page.replaceVariables(restored,varsAt(2));
  verify(messageWrites().length===3,'identical snapshots do not enqueue writes');
  const slow=page.updateVariablesWith(async v=>{await Promise.resolve();v.pinned=true;},varsAt('last'));
  page.__yjReplaceChat(snapshot([greeting,player,speaker,later]));
  await slow;
  await drain();
  verify(messageState.get(sideKey(speaker)).pinned===true&&!messageState.get(sideKey(later)).pinned,
    'asynchronous updater cannot retarget a new last message');
  const staleVariables=page.updateVariablesWith(async v=>{await Promise.resolve();v.old=1;},varsAt(-1));
  page.setVariable('current',true,varsAt(-1));
  await assert.rejects(staleVariables,/changed/);
  await drain();
  verify(messageState.get(sideKey(later)).current===true&&!messageState.get(sideKey(later)).old,
    'a slow mutation cannot overwrite a newer update');
  messageState.set(sideKey(later),{external:9});
  page.replaceVariables({local:0},varsAt(-1));
  await drain();
  verify(page.getVariables(varsAt('last')).external===9&&messages.some(m=>m.kind==='messageState'),
    'stale native snapshot rejection restores the acknowledged value without replay');
  page.__yjApplyMessageEdits([{...player,message:'updated',data:{other:true}}]);
  messageState.set(sideKey(player),{other:true});
  verify(page.getChatMessages(1)[0].message==='updated'&&page.getVariables(varsAt(1)).other&&
    !page.getVariables(varsAt(2)).other,'cross-panel update targets a single message side');
  const syncBeforeEdit=page.__yjSyncChatDOM, projectedEdits=[];
  page.__yjSyncChatDOM=(rows,index)=>{
    projectedEdits.push([index,rows[index]?.mes]);
    return syncBeforeEdit?.(rows,index);
  };
  try { page.setChatMessage({message:'rewrite',data:{after:true}},1); }
  finally { page.__yjSyncChatDOM=syncBeforeEdit; }
  verify(projectedEdits.length===1&&projectedEdits[0][0]===1&&projectedEdits[0][1]==='rewrite',
    'both text setters project the edited floor once with the new value before returning');
  await drain();
  verify(messageState.get(sideKey(player)).after===true&&messages.some(m=>m.type==='setChatMessages'&&
    m.updates[0]?.turn_id===pair&&m.updates[0].is_user&&m.updates[0].message==='rewrite'),
    'setChatMessages routes text and data through the same stored identity');
  const reloadedChat=snapshot([greeting,player,speaker,later]);
  const reloaded={window:null,TextDecoder,TextEncoder,atob,btoa,__stScriptModule:{},__stEventSource:events,
    SillyTavern:{getContext:()=>({...ctx,chat:reloadedChat,eventSource:{...events,events:{}}})},
    TavernHelper:{getVariables:()=>({})}};
  reloaded.window=reloaded;
  vm.createContext(reloaded);
  install.runInContext(reloaded);
  reloaded.__yjInstall({session:'s',toolMode:false,automatic:false},[],[],
    ()=>assert.fail('reload made a write'),()=>assert.fail('reload invoked native API'));
  verify(reloaded.getVariables(varsAt(1)).after===true&&reloaded.getVariables(varsAt(-2)).pinned===true&&
    reloaded.getVariables(varsAt(-1)).external===9,'new page reads only the persisted side dictionaries');
  page.deleteVariable('external',varsAt('last'));
  await drain();
  verify(!Object.keys(messageState.get(sideKey(later))).length&&messageState.get(sideKey(speaker)).pinned===true,
    'clearing the last variable persists an empty dictionary without resetting adjacent messages');
  {
  const current=activeContext,live=current.chat[2],chatMeta=current.chatMetadata;
  verify(live.variables[2].pinned && current.chat[1].variables[0].after,
    'setChatMessage and variable writes update the active swipe view on each side');
  live.variables[2].written=5;
  verify(page.getVariables(varsAt(2)).written===5&&await current.saveChat()&&messageState.get(sideKey(speaker)).written===5,
    'direct active swipe changes persist using the pre-edit dictionary');
  verify(messageWrites().at(-1).swipe_id===2,
    'the selected reply travels with the native write even if two candidates have the same data');
  page.__yjApplyMessageEdits([{...speaker,swipe_id:1,data:{stale:1},message:'different candidate'}]);
  verify(live.data.written===5 && live.mes!=='different candidate',
    'a late notification from a different swipe cannot change the active text or variables');
  page.setChatMessages([{message_id:2,swipe_id:2,variables:[,,{selected:1}]}]);
  await drain();
  verify(live.data.selected===1&&live.data===live.variables[2]&&messageState.get(sideKey(speaker)).selected===1,
    'swipe-shaped setChatMessages writes back only the active entry');
  verify(current.powerUserSettings.persona_description==='first persona' && page.__stPowerUserModule.power_user===current.powerUserSettings &&
    chatMeta.note_prompt==='start' && chatMeta.catgod_oracle.mode==='one' && page.__stScriptModule.chat_metadata===chatMeta &&
    current.extensionSettings.variables.global===page.SillyTavern.extensionSettings.variables.global,
    'metadata, global dictionary and persona are available to processors and compatibility modules on first load');
  chatMeta.variables.nested={count:4};
  chatMeta.lastInContextMessageId=9;
  chatMeta.note_prompt='edited';
  const save1=page.__stExtensionsModule.saveMetadataDebounced();
  chatMeta.catgod_oracle.mode='two';
  delete chatMeta.flags;
  const save2=current.saveMetadataDebounced();
  verify(save1===save2 && await save1 && metadataWrites().length===1 && page.getVariables('chat').nested.count===4 &&
    JSON.parse(metadata.json).catgod_oracle.mode==='two' && Object.keys(JSON.parse(metadata.json)).sort().join()==='catgod_oracle,note_prompt',
    'debounced metadata encodes custom fields only, including deletions, while separately saving chat variables');
  verify(chatMeta.lastInContextMessageId===9 && chatMeta.world_info==='Scene' && chatMeta.variables.nested.count===4 &&
    await current.saveMetadata() && metadataWrites().length===1,'receipt preserves host-owned metadata without redundant writes');
  current.extensionSettings.variables.global.profile={value:9};
  await current.saveSettingsDebounced();
  verify(page.getVariables('global').profile.value===9&&messages.some(m=>m.type==='replaceGlobalVariables'&&m.variables.profile) &&
    !messages.filter(m=>m.type==='syncExtensionSettings').at(-1).data.variables?.global,
    'direct global edits use the variable store, never the shared extension preference blob');
  page.setGlobalVar('mode','public');
  verify(current.extensionSettings.variables.global.mode==='public','global setter and direct extensions view stay synchronized');
  chatMeta.defer=true;
  const firstWrite=current.saveMetadataDebounced();
  await drain();
  delete chatMeta.defer;
  chatMeta.note_prompt='latest';
  current.saveMetadataDebounced();
  lateAck();
  verify(await firstWrite && metadataWrites().length===3 && JSON.parse(metadata.json).note_prompt==='latest' &&
    metadataWrites().at(-1).revision==='2','queued edits wait for the preceding revision instead of clobbering it');
  metadata={revision:'external',json:JSON.stringify({note_prompt:'newer'})};
  chatMeta.note_prompt='stale';
  verify(!await current.saveMetadata() && chatMeta.note_prompt==='newer' && !chatMeta.catgod_oracle &&
    messages.some(m=>m.kind==='metadata') && chatMeta.variables.nested.count===4,
    'an unseen external commit rejects a stale save, refreshes custom data only and is never replayed');
  chatMeta.defer=true;
  const stale=current.saveMetadataDebounced();
  await drain();
  metadata={revision:'foreign',json:JSON.stringify({note_prompt:'broadcast',module:{nested:[false,null,2]}})};
  page.__yjReceiveMetadata(metadata);
  chatMeta.module.accepted=true;
  const followup=current.saveMetadata();
  lateAck();
  verify(!await stale && chatMeta.note_prompt==='broadcast' && chatMeta.module.nested[1]===null &&
    !chatMeta.defer && current.chatMetadata===chatMeta && current.chatMetadata.world_info==='Scene',
    'a peer update wins over a delayed local receipt without invalidating module references');
  verify(await followup && JSON.parse(metadata.json).module.accepted && metadataWrites().at(-1).revision==='foreign',
    'a fresh save queued before the stale receipt returns uses the peer revision and a separate result');
  const globalView=current.extensionSettings.variables.global,localView=chatMeta.variables;
  page.__yjRuntime.refresh(undefined,metadata,'revised persona');
  verify(page.power_user.persona_description==='revised persona' && page.chat_metadata.note_prompt==='broadcast' &&
    page.extension_settings.variables.global.mode==='public' && current.extensionSettings.variables.global===globalView &&
    chatMeta.variables===localView,'page reuse refreshes projected persona and metadata without breaking cached variable views');
  }
  await assert.rejects(page.generateRaw('isolated'),/Consent denied/);
  verify(messages.filter(m=>m.type==='generateRaw').length===1 &&
    !messages.some(m=>['serviceFetch','virtualExternalFetch','virtualBackendFetch'].includes(m.type)),
    'denial never falls back to another transport');
  modelApproval=true;
  verify(await page.generateRaw('confirmed request')==='confirmed','separate approval resolves only the requested generation');
  modelApproval=false;
  await assert.rejects(page.generateRaw('no shared grant'),/Consent denied/);
  holdTaskCalls=true;
  const monitor=page.xiaobaixStreamingGeneration;
  const invokeTask=async (id,alias)=>page.__yjRuntime.execute({...task,id,name:'task-'+id},
    'return await STscript("/xbgenraw id='+alias+' top64='+top64+'");');
  const a=invokeTask('first','job-a'), b=invokeTask('second','job-b');
  await drain();
  const firstID=taskCalls[0].callId,secondID=taskCalls[1].callId;
  verify(monitor.getStatus('job-a').status==='pending'&&!monitor.getStatus('job-a').isStreaming&&
    taskCalls[0].taskID==='first'&&taskCalls[1].taskID==='second'&&taskCalls[0].messages.length===3,
    'a job alias never selects a model profile or indicates consent while pending');
  page.__yjTaskProgress(firstID,'red',true);
  page.__yjTaskProgress(secondID,'blue',true);
  verify(monitor.getStatus('task:first').text==='red'&&monitor.getStatus('task:job-b').text==='blue'&&
    monitor.getStatus('task:task-first').isStreaming&&monitor.getLastGeneration('first')==='',
    'both previews track their actual call ID and the last result remains empty before completion');
  page.__stResolveHostCall(secondID,'blue-final',null);
  page.__stResolveHostCall(firstID,'red-final',null);
  verify(await a==='red-final'&&await b==='blue-final'&&monitor.getLastGeneration('job-b')==='blue-final'&&
    monitor.getStatus('job-a').text==='red-final'&&!monitor.getStatus('job-a').isStreaming,
    'task return and final lookup agree even in reverse completion order');
  page.__yjTaskProgress(firstID,'late',true);
  verify(monitor.getLastGeneration('job-a')==='red-final'&&!monitor.getStatus('other'),
    'a completed task ignores late native progress and unrelated names');
  const deniedTask=invokeTask('first','job-a');
  await drain();
  page.__stResolveHostCall(taskCalls.at(-1).callId,null,'rejected');
  await assert.rejects(deniedTask,/rejected/);
  verify(monitor.getLastGeneration('job-a')===''&&monitor.getStatus('job-a').status==='failed'&&
    monitor.getLastGeneration('job-b')==='blue-final','denial removes the old answer only for that task');
  const conflict=[invokeTask('left','overlap'),invokeTask('right','overlap')];
  await drain();
  for(const m of taskCalls.slice(-2)) page.__stResolveHostCall(m.callId,m.taskID,null);
  await Promise.all(conflict);
  const ownResult=await page.__yjRuntime.execute({...task,id:'left'},'return window.xiaobaixStreamingGeneration.getLastGeneration("overlap")');
  verify(monitor.getStatus('overlap')===null&&ownResult==='left',
    'colliding aliases require a matching task scope and never pick a random result');
  const late=invokeTask('first','after');
  await drain();
  page.__yjRuntime.resetTaskOutputs('another');
  page.__stResolveHostCall(taskCalls.at(-1).callId,'old-response',null);
  await assert.rejects(late);
  verify(!monitor.getStatus('after')&&monitor.getLastGeneration('job-b')==='',
    'a chat change disposes completed and pending task state');
  page.__yjRuntime.resetTaskOutputs('s');
  holdTaskCalls=false;
  const prompts=page.__stOpenAIModule.oai_settings;
  prompts.prompts=[{identifier:'other',content:'second',enabled:true},{identifier:'start',name:'first',content:'initial',role:'system',injection_depth:3}];
  prompts.prompt_order=[{order:[{identifier:'start',enabled:true},{identifier:'other',enabled:false}]}];
  const manager=page.SillyTavern.promptManager;
  const collection=manager.getPromptCollection();
  verify(manager===page.promptManager&&manager===page.getContext().promptManager&&
    collection.collection.map(p=>p.id).join()==='start,other'&&!collection.get('other').enabled&&
    collection.get('start').injection_depth===3,'prompt manager reads the active order, depth and enabled flags');
  collection.get('start').content='revised';
  collection.get('start').enabled=false;
  await manager.render(false);
  verify(prompts.prompts[1].content==='revised'&&!prompts.prompt_order[0].order[0].enabled&&!prompts.prompts[0].enabled,
    'render reconciles both prompt and order views with the live draft');
  const beforeSaves=messages.filter(m=>m.type==='syncExtensionSettings').length;
  await page.__yjRuntime.execute(helper('binding-test',1),
    'parent.SillyTavern.extensionSettings.regexBinding_scriptId=getScriptId();'+
    'await Promise.all([SillyTavern.saveSettingsDebounced(),window.SillyTavern.saveSettingsDebounced()]);');
  verify(page.SillyTavern.extensionSettings===page.getContext().extensionSettings&&
    page.SillyTavern.extensionSettings.regexBinding_scriptId==='binding-test'&&
    messages.filter(m=>m.type==='syncExtensionSettings').length===beforeSaves+1&&
    messages.filter(m=>m.type==='syncPresetEntries').at(-1).prompts[1].content==='revised',
    'parent binding helper and debounced API share the live settings and issue one save');
  const supplied={getLastGeneration:()=> 'provider'};
  page.xiaobaixStreamingGeneration=supplied;
  verify(await page.__yjRuntime.execute(task,'return window.xiaobaixStreamingGeneration.getLastGeneration("anything")')==='provider',
    'a supplied streaming provider keeps priority over scoped task compatibility');
  page.xiaobaixStreamingGeneration=monitor;
  const context=page.getContext(), world=page.__stWorldInfoModule;
  context.variables.local.set('score',3);
  context.variables.global.set('score',9);
  context.variables.local.increment('score');
  verify(Number(page.getVariable('score'))===4&&Number(page.getVariable('score','global'))===9,'context variables use independent scope stores');
  verify(context.variables.local.delete('score')&&!context.variables.local.has('score'),'context variable removal');
  verify((await page.__yjImportHost('/scripts/openai.js?rev=1')).getChatCompletionModel===context.getChatCompletionModel
    &&await page.__yjImportHost('../../scripts/world-info.js')===world,'computed host module import uses the same live module');
  verify(context.getPresetManager().getCurrentPresetName()==='Test'&&page.getLoadedPresetName()==='Test'
    &&page.getCharacterNames().join(',')==='Other,Test'&&page.__stScriptModule.getCharaFilename()==='speaker','character and preset context');
  verify(page.getCharData().data.description==='Guide'&&context.characters[1].scenario==='Forest'&&!context.characters[0].scenario,'only selected card fields available without original import bytes');
  verify(page.__stScriptModule.this_chid===1&&context.characterId===1&&context.groupId==='s'
    &&context.groups[0].members.join(',')==='visitor.png,speaker.png','group and current speaker indices use active cast order');
  const engine=await page.__yjImportHost('/scripts/extensions/regex/engine.js');
  verify(page.getTavernRegexes({enable_state:'enabled'}).length===4
    &&engine.getRegexScripts({scope:'global'})[0].disabled,'read-only global, preset, session and card regex projections');
  verify(page.formatAsTavernRegexedString('First:xxone','ai_output','display',{depth:1})==='one-Test'
    &&page.formatAsTavernRegexedString('First:xxone','ai_output','display',{depth:3})==='second:xxone','ordered regex, captures, trim, macro and depth filter');
  verify(engine.getRegexedString('Input',1)==='action'&&engine.getRegexedString('Input',2)==='Input'
    &&engine.getRegexedString('note',5,{isPrompt:true,isEdit:true})==='note!','source, placement, prompt and edit filters');
  const edits=page.getTavernRegexes({scope:'session'});
  edits[0].replace_string='third';
  await assert.rejects(page.replaceTavernRegexes([],{scope:'global'}));
  await assert.rejects(page.replaceTavernRegexes(page.getTavernRegexes(),{scope:'session'}));
  await assert.rejects(page.replaceTavernRegexes(edits,{scope:'session'}));
  verify(messages.filter(m=>m.type==='replaceTavernRegexes').length===1&&page.formatAsTavernRegexedString('first')==='second','unscoped, foreign and denied regex writes cannot change live rules');
  regexApproval=true;
  await page.replaceTavernRegexes(edits,{scope:'chat'});
  verify(page.formatAsTavernRegexedString('first')==='third'&&page.getTavernRegexes('preset').length===2,'only approved session rows change');
  await assert.rejects(page.replaceTavernRegexes([],{scope:'session'}));
  verify(messages.filter(m=>m.type==='replaceTavernRegexes').at(-1).revision==='after'&&page.getTavernRegexes('session').length===1,'subsequent replacement uses returned snapshot revision');
  verify(page.getWorldbookNames().join(',')==='Env,Scene,Cast'&&page.getGlobalWorldbookNames()[0]==='Env'
    &&page.getCharWorldbookNames().primary==='Cast'&&page.getChatWorldbookName()==='Scene'
    &&context.characters[context.characterId].data.extensions.world==='Cast'&&world.world_info.globalSelect[0]==='Env','initial catalog and character bindings');
  verify(page.getPersonaWorldbookName()==='Scene','player book is exposed by name without an owner identifier');
  const postLocal=(url,data)=>page.fetch(url,{method:'POST',headers:context.getRequestHeaders(),body:JSON.stringify(data)});
  const current=await (await postLocal('/api/worldinfo/get',{name:'Scene'})).json();
  verify(Object.keys(current.entries).join(',')==='8'&&current.entries[8].content==='forest','book request by name');
  let writes=0;
  page.eventOn(page.tavern_events.WORLDINFO_UPDATED,(name,book)=>{if(name==='Scene'&&book.entries[8].content==='ocean')writes++});
  current.entries[8].content='ocean';
  const saved=await postLocal('/api/worldinfo/edit',{name:'Scene',data:current});
  verify(saved.ok&&writes===1&&(await page.getLorebookEntries('Scene'))[0].content==='ocean','local edit and helper reflect committed rows');
  await page.updateWorldbookWith('Scene',async rows=>{rows[0].content='river';});
  verify((await world.loadWorldInfo('Scene')).entries[8].content==='river','module reads asynchronous helper update');
  const renewed=await world.loadWorldInfo('Scene');
  const stale=structuredClone(renewed);
  await world.saveWorldInfo('Scene',renewed);
  await world.saveWorldInfo('Scene',renewed);
  await assert.rejects(world.saveWorldInfo('Scene',stale));
  verify(renewed.entries[8]._yjRevision>stale.entries[8]._yjRevision,'updated book retains fresh revisions while stale copies fail');
  await assert.rejects(world.saveWorldInfo('Scene',{entries:{}}));
  const failed=await postLocal('/api/worldinfo/edit',{name:'Env',data:{entries:{4:{content:'changed'}}}});
  verify(!failed.ok&&books.get('Env')[0].content==='global'&&books.get('Scene')[0].content==='river','no implicit deletion or false success on denied write');
  const liveNames=world.world_names;
  verify(await page.createWorldbook('Local',[{uid:0,content:'new'}])&&liveNames.includes('Local'),'module list remains live after creation');
  const estimate=await (await postLocal('/api/tokenizers/openai/count?model=example',[{content:'note'}])).json();
  verify(estimate.estimated===true&&estimate.token_count>0&&await context.getTokenCountAsync('test')===1,'estimated token counts are explicitly marked');
  const probe=await postLocal('/api/backends/chat-completions/status',{});
  verify(!probe.ok&&!messages.some(m=>['serviceFetch','virtualExternalFetch','virtualBackendFetch'].includes(m.type)),'local APIs and status checks never reach server or model');
  await page.STscript('/pass "key=recheck | /send" | /setvar key=guard {{pipe}}');
  verify(page.getVariables('chat').guard==='key=recheck | /send'&&!messages.some(m=>m.type==='composeInput'),'pipe content cannot add arguments or commands');
  await page.STscript('/setvar key=items [7] | /setglobalvar key=items [2] | /addvar key=items 3 | /incvar items | /decglobalvar items');
  verify(JSON.stringify(page.getVariables('chat').items)==='[7,"3",1]'&&JSON.stringify(page.getVariables('global').items)==='[2,-1]'&&
    context.variables.local.get('items')==='[7,"3",1]'&&context.variables.global.get('items')==='[2,-1]',
    'slash actions preserve the two array scopes and distinguish explicit text from numeric steps');
  const label=await page.STscript('/setvar key=label red | /incvar label | /decvar label');
  verify(label==='red1-1'&&page.getVariables('chat').label===label,'a text variable keeps its prefix when a slash step is applied');
  await page.STscript('/setvar key=rank 0 | /setglobalvar key=rank 03.00 | /addvar key=rank 级 | /addglobalvar key=rank 级');
  verify(context.variables.local.get('rank')==='级' && context.variables.global.get('rank')==='3级',
    'slash add reads numeric prefixes just like the variables module');
  for (const type of ['chat','global']) {
    const opts={type};
    page.setVariable('boat','keep',opts);
    page.setVariable('boat.deck','A',opts);
    verify(page.getVariable('boat',opts)==='keep'&&page.getVariable('boat.deck',opts)==='A',
      'a dotted variable cannot replace a scalar parent in '+type);
    verify(page.deleteVariable('boat.deck',opts).delete_occurred&&page.getVariable('boat',opts)==='keep',
      'deleting the literal name leaves the original scalar in '+type);
  }
  await page.STscript('/pass note | /inject id=fixture position=chat depth=2');
  verify(messages.some(m=>m.type==='injectPrompts'&&m.items[0].position==='in_chat'&&m.items[0].content==='note'),'host injection pipe reaches native handler');
  const slashModule = await page.__yjImportHost('../../../slash-commands/SlashCommandArgument.js');
  const {SlashCommandParser:Parser,SlashCommand,SlashCommandArgument:Arg,SlashCommandNamedArgument:Named,
      SlashCommandScope:Scope,SlashCommandClosure:Closure,SlashCommandEnumValue:Choice,SlashCommandAbortController:Controller,
      ARGUMENT_TYPE:argType,enumTypes,commonEnumProviders} = slashModule;
  verify(slashModule===await page.__yjImportHost('/scripts/slash-commands/SlashCommandParser.js')
      && Parser===context.SlashCommandParser && context.ARGUMENT_TYPE.BOOLEAN==='bool','command registration API is shared by context and dynamic modules');
  const positional=Arg.fromProps({description:'name',typeList:[argType.STRING],isRequired:true});
  const named=Named.fromProps({name:'tag',typeList:[argType.STRING],acceptsMultiple:true,enumList:['red','blue']});
  verify(named instanceof Arg && named.enumList[0] instanceof Choice && String(named.enumList[0])==='red'
     && commonEnumProviders.boolean('onOffToggle')().length===3 && enumTypes.command==='command','argument constructors preserve enum metadata');
  let seenArgs,called=0;
  const command=SlashCommand.fromProps({name:'inspect',aliases:['look'],helpString:'<em>look here</em>',
     namedArgumentList:[named],unnamedArgumentList:[positional],splitUnnamedArgument:true,splitUnnamedArgumentCount:2,
     callback:async (args,values)=>{seenArgs=args;called++;await Promise.resolve();return [args.tag,values];}});
  Parser.addCommandObject(command);
  verify(new Parser().commands.look===command && Parser.commands.inspect===command,'registered object and alias share identity');
  const result=await context.executeSlashCommandsWithOptions('/look tag=red tag="blue sky" "main hall" a longer phrase');
  verify(!result.isError && result.pipe==='[["red","blue sky"],["main hall","a longer phrase"]]'
      && seenArgs._scope instanceof Scope && seenArgs._hasUnnamedArgument,'typed registration receives repeatable arguments, scope and unnamed split limit');
  const card=page.__yjPluginCommands().find(x=>x.name==='inspect');
  verify(card && card.registrationID && card.aliases[0]==='look'&& card.arguments.length===2 && card.help==='look here'
      && !JSON.stringify(card).includes('callback'),'native listing contains display metadata with a stable registration, not callback source');
  const allow=await page.__yjRunPluginCommand('inspect','tag=blue "a | b"',card.registrationID);
  verify(allow.pipe==='[["blue"],["a | b"]]' && !allow.isError && called===2,'native one-command entry accepts a quoted separator');
  verify((await page.__yjRunPluginCommand('inspect','x | /send second',card.registrationID)).isError
      && (await page.__yjRunPluginCommand('send','x')).isError && called===2,'native entry rejects chained and built-in invocations');
  verify((await page.__yjRunPluginCommand('inspect','{: /send unexpected :}()',card.registrationID)).isError
      && called===2,'native argument cannot start a nested script');
  const held=page.__yjRunPluginCommand('inspect','slow',card.registrationID);
  Parser.addCommandObject(SlashCommand.fromProps({name:'inspect',callback:()=>{called++;return 'changed';}}));
  const changed=page.__yjPluginCommands().find(x=>x.name==='inspect');
  verify(changed.registrationID!==card.registrationID && (await held).isError &&
       (await page.__yjRunPluginCommand('inspect','again',card.registrationID)).isError && called===2,
       'replace while parsing and after review invalidates both stale calls');
  const parent=new Scope();parent.letVariable('open','1');parent.setMacro('gate::*','east');
  const nested=new Scope(parent);nested.letVariable('list','{"key":"left"}');
  nested.setVariable('list','5','key','number');nested.setVariable('open','7');
  verify(parent.getVariable('open')===7 && nested.getVariable('list','key')===5 && !parent.existsVariable('list')
      && nested.getCopy().allVariableNames.length===2,'scope writes distinguish inherited and current variables');
  Parser.addCommand('mark',(args,v)=>{args._scope.setMacro('answer',v);return 'ok';});
  const scoped=await context.executeSlashCommandsWithOptions('/mark {{gate::port}} | /pass {{answer}}-{{var::open}}-{{pipe}}',{scope:nested});
  verify(!scoped.isError && scoped.pipe==='east-7-ok' && nested.pipe===scoped.pipe,'script invocation keeps local macros and pipe across calls');
  Parser.addCommand('evaluate',async (_args,v)=>v instanceof Closure?(await v.execute()).pipe:'bad');
  const evaluated=await new Parser().parse('/evaluate {: /let key=v 9 | /pass {{var::v}} :}').execute();
  verify(evaluated.pipe==='9' && !parent.existsVariable('v'),'nested closure runs with isolated lexical variables');
  const ctl=new Controller();
  Parser.addCommand('halt',args=>{args._abortController.abort('cancelled',true);return 'halt';});
  const cancelled=await page.executeSlashCommandsWithOptions('/halt | /send surprise',{abortController:ctl});
  verify(cancelled.isAborted && !cancelled.isError && cancelled.abortReason==='cancelled' &&
         ctl.signal.aborted && !messages.some(m=>m.type==='composeInput'),'callback cancellation stops the pipeline');
  verify(!page.__yjPluginCommands().some(x=>x.name==='send'),'built-in actions do not impersonate installed commands');
  {
    const libMod=await page.__yjImportHost('/lib.js?build=1');
    const libs=page.SillyTavern.libs;
    verify(libMod.default===libs && await page.__yjImportHost('../../../../lib.js')===libMod &&
           !('DOMPurify' in libs) && libMod.DOMPurify===undefined && !Object.keys(libs).includes('DOMPurify'),
           'absent libraries stay absent on both entrypoints');
    page._={name:'provider'};
    page.DOMPurify={marker:'fixture'};
    libs.yaml={name:'local'};
    verify(libMod.yaml===libs.yaml && libMod.lodash===page._ && libMod.DOMPurify===page.DOMPurify &&
           Object.keys(libs).includes('DOMPurify') && !('unknown' in libs),'late provider exports and global aliases are live');
    const loaded=page.DOMPurify;
    libs.DOMPurify={marker:'provided'};
    libMod.initLibraryShims();
    verify(page.DOMPurify===loaded && page.YAML===libs.yaml && libMod.DOMPurify.marker==='provided',
           'provider can override a shared export without replacing an existing global');
    delete libs.DOMPurify;
    delete libs.yaml;
    delete page.DOMPurify;
    delete page._;
    // initLibraryShims writes YAML inside the VM. Delete it in that realm too.
    vm.runInContext('delete window.YAML',page);
    verify(!('lodash' in libs) && !libMod.yaml && !libMod.DOMPurify,'removing a provider is reflected on the next lookup');
    const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
    context.registerMacro('ticket',token=>token);
    const [ticketA,ticketB]=context.substituteParams('{{ticket}};{{ticket}}').split(';');
    verify(uuid.test(ticketA) && uuid.test(ticketB) && ticketA!==ticketB,
           'legacy callback receives a unique UUID per expansion');
    page.crypto={getRandomValues:bytes=>webcrypto.getRandomValues(bytes)};
    verify(uuid.test(context.substituteParams('{{ticket}}')) && uuid.test(page.__stUtilsModule.uuidv4()),
           'getRandomValues supplies UUIDs in contexts without crypto.randomUUID');
    page.crypto=webcrypto;
    context.registerMacro('legacyError',()=>{throw new Error('private detail');});
    verify(context.substituteParams('A{{legacyError}}B')==='AB' && !JSON.stringify(messages).includes('private detail'),
           'throwing legacy macro expands to empty and does not disclose its runtime error');
    context.unregisterMacro('ticket');
    context.unregisterMacro('legacyError');
    const macroModule=await page.__yjImportHost('../../../macros/macro-system.js');
    const {macros:engine,MacrosParser:legacy,MacroValueType:valueType}=macroModule;
    verify(engine.registry===context.macros.registry && (await page.__yjImportHost('/scripts/macros.js')).MacrosParser===legacy,
        'legacy and new module paths use one registry per page');
    context.registerMacro('route',()=> 'west::pier','local route');
    verify(legacy.has('ROUTE') && legacy.get('route')()==='west::pier' && context.substituteParams('{{route}}')==='west::pier',
        'legacy registration, lookup and ordinary substitution');
    let last;
    engine.register('travel',{unnamedArgs:[{name:'goal',type:valueType.STRING}],list:{min:0,max:3},
        aliases:[{alias:'trip',visible:false}],handler:c=>{last=c;return c.unnamedArgs.join('')+'/'+c.list.join(',');}});
    const rendered=context.substituteParams('{{trip::{{route}}::x::y}}');
    verify(rendered==='west::pier/x,y' && last.rawArgs[0]==='{{route}}' && last.rawOriginal==='{{trip::{{route}}::x::y}}'
       && last.name==='trip','nested macro data containing separators is a single positional argument');
    verify(engine.registry.getPrimaryMacro('TRIP').name==='travel' &&
        !engine.registry.getAllMacros({excludeHiddenAliases:true}).some(m=>m.name==='trip') &&
        context.substituteParams('{{travel}}')==='{{travel}}','alias visibility and invalid arity leave the original token unchanged');
    engine.register('verse',{unnamedArgs:[{name:'body'}],handler:c=>c.isScoped?'['+c.trimContent(c.unnamedArgs[0])+']':'not scoped'});
    verify(context.substituteParams('{{verse}} {{verse}}line{{/verse}} {{/verse}}')==='[[line]]',
        'scoped macros match the correct close token and receive the inner text');
    engine.register('keep',{unnamedArgs:[{name:'body'}],delayArgResolution:true,handler:c=>c.rawArgs[0]});
    verify(engine.engine.evaluate('{{keep::{{route}}}}')==='{{route}}','lazy arguments and return values are not reinterpreted');
    engine.register('round',{handler:c=>c.resolve('{{round}}')});
    verify(context.substituteParams('{{round}}')==='{{round}}','an explicit recursive resolution cannot loop');
    engine.register('stamp',{handler:()=> 'pre-event'});
    const payload={messages:[{role:'system',content:'{{stamp}}'}, {role:'assistant',content:'{{unknown}}',tool_calls:[{raw:'{{stamp}}'}]},
        {role:'user',content:[{type:'text',text:'{{trip::A}}'},{type:'image_url',image_url:{url:'{{stamp}}'}}]},
        {role:'tool',content:'{{stamp}}'}]};
    const final=await page.__yjRuntime.prepareRequest(payload);
    verify(final.messages[0].content==='pre-event' && final.messages[1].content==='{{unknown}}'
        && final.messages[2].content[0].text==='A/' && payload.messages[0].content==='{{stamp}}',
        'custom macros expand in copied chat text and leave unknown templates untouched');
    verify(final.messages[2].content[1].image_url.url==='{{stamp}}' && final.messages[3].content==='{{stamp}}'
        && final.messages[1].tool_calls[0].raw==='{{stamp}}','media, tool messages and function arguments are opaque');
    verify(await page.STscript('/pass {{route}}')==='west::pier','registered macros are also available to page commands');
    context.unregisterMacro('route');
    verify(!legacy.has('route') && page.TavernHelper.substituteParams('{{route}}')==='{{route}}','unregistered names stop expanding');
    for(const name of ['travel','trip','round','keep','verse','stamp'])engine.registry.unregisterMacro(name);
  }
  const bad=await page.executeSlashCommandsWithOptions('/missing | /send unexpected');
  verify(bad.isError&&!messages.some(m=>m.type==='composeInput'),'unregistered shortcut never advances to send');
  const route='/api/plugins/fixture/query';
  const serviceOff=await page.fetch(route);
  verify(serviceOff.status===403&&(await serviceOff.json()).error==='disabled','server service disabled');
  serviceApproval='denied';
  const denied=await page.fetch(route,{method:'POST',headers:{Authorization:'fixture'},body:'{"mode":"status"}'});
  verify(denied.status===403&&(await denied.json()).error==='denied','rejected service authorization');
  serviceApproval='allowed';
  const approved=await page.fetch(route,{method:'POST',headers:{Authorization:'fixture'},body:'{"mode":"status"}'});
  verify(approved.status===200&&(await approved.json()).test==='ok','approved server plugin response');
  const serviceFrames=messages.filter(m=>m.type==='serviceFetch');
  verify(serviceFrames.length===3&&serviceFrames[0].body===null&&serviceFrames[2].body==='{"mode":"status"}'
    &&serviceFrames.every(m=>m.path===route&&m.headers===undefined&&!JSON.stringify(m).includes('Authorization')),'caller headers and implicit chat never forwarded');
  const latestService=()=>messages.filter(m=>m.type==='serviceFetch').at(-1);
  const sampleBody={messages:[{role:'user',content:'<test>request</test>'}],prompt:'fixture'};
  const input=new Request('https://localhost'+route+'?lang=zh',{method:'POST',body:JSON.stringify(sampleBody),
    headers:{Authorization:'sensitive',Cookie:'sensitive'}});
  const viaRequest=await page.fetch(input);
  verify(viaRequest.ok&&latestService().path===route+'?lang=zh'&&latestService().method==='POST'&&
    latestService().body===JSON.stringify(sampleBody)&&!JSON.stringify(latestService()).includes('sensitive'),
    'Request clones preserve only the explicit JSON and local route with its query');
  const beforeBlocked=messages.length;
  for(const url of ['https://outside.invalid','//outside.invalid','https://user:pass@localhost','http://localhost','https://localhost:444']) {
    const blocked=await page.fetch(url+route+'?lang=zh');
    verify(blocked.status===403,'foreign and URL-credential plugin request cannot escape to an external or local transport');
  }
  await assert.rejects(page.$.getJSON('//outside.invalid'+route));
  const rejectedXHR=new page.XMLHttpRequest();
  assert.throws(()=>rejectedXHR.open('GET',route,true,'user','pass'));
  assert.throws(()=>rejectedXHR.open('POST',route,false));
  verify(messages.length===beforeBlocked,'foreign, synchronous and credentialed requests cannot trigger native prompts or direct transport');
  let receivedValue;
  const viaJQuery=await page.$.getJSON(route+'?offset=2',{lang:'中 +&='},data=>{receivedValue=data;});
  verify(viaJQuery.test==='ok'&&receivedValue.test==='ok'&&latestService().method==='GET'&&latestService().body===null&&
    latestService().path===route+'?offset=2&lang=%E4%B8%AD+%2B%26%3D','jQuery encodes query values and leaves GET body empty');
  const viaAJAX=await page.$.ajax({url:route,type:'GET',data:'offset=7&lang=zh',headers:{Authorization:'sensitive'}});
  verify(JSON.parse(viaAJAX).test==='ok'&&latestService().path===route+'?offset=7&lang=zh'&&latestService().body===null,
    'preformatted AJAX parameters remain in the query');
  const viaPost=await page.$.post(route+'?lang=en',sampleBody,undefined,'json');
  verify(viaPost.test==='ok'&&latestService().path===route+'?lang=en'&&latestService().method==='POST'&&
    latestService().body===JSON.stringify(sampleBody),'jQuery POST keeps explicit JSON separate from the route');
  const postXHR=await new Promise((done,fail)=>{
    const x=new page.XMLHttpRequest();
    x.addEventListener('load',()=>done(x));x.addEventListener('error',fail);
    x.open('POST',route+'?lang=zh');x.responseType='json';x.setRequestHeader('Authorization','sensitive');
    x.send(JSON.stringify(sampleBody));
  });
  verify(postXHR.status===200&&postXHR.response.test==='ok'&&postXHR.getResponseHeader('content-type')==='application/json'&&
    latestService().body===JSON.stringify(sampleBody)&&!JSON.stringify(latestService()).includes('sensitive'),
    'service XHR preserves the JSON response, suppresses caller headers, and uses the same native request');
  if(manual){
    postXHR.open('GET','/assets/unrelated');
    verify(postXHR.nativeURL==='/assets/unrelated'&&!Object.hasOwn(postXHR,'send'),'manual unrelated XHR remains native after a service request');
  }
  serviceApproval='revoked';
  const revoked=await page.fetch(route+'?lang=zh');
  verify(revoked.status===403&&(await revoked.json()).error==='revoked','revocation in the native consent loop is visible to fetch');
  let deniedCallbacks=0;
  await assert.rejects(page.$.ajax(route,{data:{lang:'zh'},error:()=>{deniedCallbacks++;}}));
  verify(deniedCallbacks===1&&!messages.some(m=>m.type==='virtualExternalFetch'),'failed jQuery service never retries through another transport');
  serviceApproval='allowed';
  const firstController=new AbortController(),otherController=new AbortController();
  const abortedFetch=page.fetch(route,{signal:firstController.signal});
  const firstCall=latestService().callId;
  const successfulFetch=page.fetch(route,{signal:otherController.signal});
  firstController.abort();
  await assert.rejects(abortedFetch,{name:'AbortError'});
  verify((await successfulFetch).ok,'cancelling one native confirmation leaves another request untouched');
  otherController.abort();
  const cancelledRequests=()=>messages.filter(m=>m.type==='abortServiceFetch');
  verify(cancelledRequests().length===1&&cancelledRequests()[0].callId===firstCall,
    'only the still-pending request cancels its native operation');
  let abortedXHR=false,loadedXHR=false;
  const cancelXHR=new page.XMLHttpRequest();
  cancelXHR.addEventListener('abort',()=>{abortedXHR=true;});
  cancelXHR.addEventListener('load',()=>{loadedXHR=true;});
  cancelXHR.open('GET',route);cancelXHR.send();
  const xhrCall=latestService().callId;
  cancelXHR.abort();
  await drain();
  verify(abortedXHR&&!loadedXHR&&cancelledRequests().at(-1).callId===xhrCall,
    'XHR cancellation stops the matching approval and ignores late replies');
  page.eventOn('private-label',()=>{throw new Error('private-error');});
  page.eventOn('private-label',()=>{});
  await page.TavernHelper.eventEmit('private-label','private-payload');
  const receipt=messages.find(m=>m.type==='eventReceipt'&&m.listeners===2);
  verify(receipt?.failed===1&&receipt.event==='custom'&&!JSON.stringify(receipt).includes('private-'),'event counts never include payload, error or custom event name');
  {
    const projected={...speaker,mes:'reported only',is_hearing_projection:true,data:{privateState:1}};
    page.__yjReplaceChat(snapshot([greeting,player,speaker]));
    page.setVariable('outgoing',true,varsAt(-1));
    const asyncChange=page.updateVariablesWith(async v=>{await Promise.resolve();v.unseen=true;},varsAt(-1));
    const before=messages.length;
    page.__yjReplaceChat([greeting,structuredClone(projected)]);
    await asyncChange;
    await drain();
    const view=page.getChatMessages('last')[0];
    verify(page.getLastMessageId()===1&&view.message_id===1&&view.message==='reported only'&&view.turn_id===pair&&
      view.is_hearing_projection&&view.swipe_id===0&&!Object.keys(view.data).length&&!Object.keys(view.extra).length&&
      !Object.keys(page.getVariables(varsAt(-1))).length,
      'projected row occupies one visible index without raw swipe, extras or delayed variable replies');
    page.__yjApplyMessageEdits([{...speaker,message:'original reply',data:{secret:2}},
      {...player,message:'original player'}]);
    page.setChatMessage({message:'rewrite',data:{secret:3}},-1);
    page.replaceVariables({secret:4},varsAt(-1));
    page.setVariable('secret',5,varsAt(-1));
    const heard=page.SillyTavern.getContext().chat[1];
    heard.variables[0].secret=6;
    const saved=await page.SillyTavern.getContext().saveChat();
    verify(!saved&&heard.mes==='reported only'&&!heard.action&&!Object.keys(heard.data).length&&
      messages.slice(before).some(m=>m.kind==='hearing')&&
      !messages.slice(before).some(m=>m.type==='setChatMessages'||m.type==='replaceMessageVariables'),
      'cross-page changes, direct swipe writes and helper edits cannot mutate or repopulate a projected turn');
    page.__yjReplaceChat(snapshot([greeting,player,speaker]));
    page.setChatMessages([{...view,message_id:2,swipe_id:2,message:'stale edit'}]);
    verify(page.getChatMessages(-1)[0].message==='answer'&&page.getVariables(varsAt(-1)).outgoing===true&&
      !messages.slice(before).some(m=>m.type==='setChatMessages'||m.type==='replaceMessageVariables'),
      'read-only handles remain read-only when another speaker may read the original again');
  }
  if(manual){
    verify(messages.some(m=>m.type==='replaceVariables' && m.variables.manual==='yes'),'manual task through page bridge');
    let eventCount=0;
    page.eventOn('test',()=>eventCount++);
    await page.TavernHelper.eventEmit('test');
    verify(eventCount===1,'manual listener has no recursion');
    await page.STscript('/setglobalvar key=manual outside');
    page.replaceVariables({manual:'line'},{type:'message',message_id:1});
    verify(page.getVariables('chat').manual==='yes'&&page.getVariables('global').manual==='outside'&&page.getVariables({type:'message',message_id:1}).manual==='line','manual global, branch and message scopes differ');
    verify(messages.some(m=>m.type==='replaceGlobalVariables'&&m.variables.manual==='outside'),'manual global writeback');
    const saveBegin=messages.length;
    page.localStorage.setItem('manual-close','draft');
    page.localStorage.removeItem('manual-close');
    page.getContext().saveSettings();
    await Promise.resolve();
    const saving=messages.slice(saveBegin).filter(m=>['syncWebStorage','syncExtensionSettings'].includes(m.type));
    verify(saving.map(m=>m.type).join()==='syncWebStorage,syncExtensionSettings'&&!('manual-close' in saving[0].items),
      'manual explicit save flushes a deletion once and preserves the preference write');
    const begin=messages.length;
    page.localStorage.setItem('manual-close','first');
    page.localStorage.setItem('manual-close','last');
    await page.__yjCloseTaskPanel();
    const closing=messages.slice(begin).filter(m=>['syncWebStorage','closePanel'].includes(m.type));
    verify(closing.map(m=>m.type).join()==='syncWebStorage,closePanel'&&closing[0].items['manual-close']==='last',
      'manual panel close flushes its last synchronous batch before asking native to dismiss');
  } else {
    const lifecycle=[];
    page.eventOn('app_ready',()=>page.localStorage.setItem('boot-storage','ready'));
    page.eventOn('app_ready',()=>lifecycle.push('ready'));
    page.eventOn('chat_changed',()=>lifecycle.push('chat'));
    page.eventOn('generation_started',type=>lifecycle.push(type));
    page.eventOn('generation_ended',()=>lifecycle.push('end'));
    await Promise.all([page.__stBootPluginsOnce('boot'),page.__stBootPluginsOnce('warm')]);
    verify(lifecycle.join(',')==='ready','prewarm and first lifecycle drain use one startup promise');
    const bootStorage=messages.filter(m=>m.type==='syncWebStorage'&&m.items['boot-storage']==='ready');
    verify(bootStorage.length===1&&messages.indexOf(bootStorage[0])<messages.findIndex(m=>m.type==='hookDone'),
      'coalesced boot writes precede both phase receipts');
    const xhr=await new Promise((done,fail)=>{const request=new page.XMLHttpRequest();
      request.open('GET',route);request.onload=()=>done(request);request.onerror=fail;request.send();});
    verify(xhr.status===200&&JSON.parse(xhr.responseText).test==='ok','XHR goes through the same plugin service policy');
    verify((await page.$.getJSON(route)).test==='ok','service data via jQuery');
    verify(messages.every(m=>m.type!=='virtualExternalFetch'),'service failures do not fall back to another network path');
    await page.__stDispatchHostPhase(JSON.stringify({phase:'chat_changed',chatID:'s'}),'change');
    verify(messages.filter(m=>m.type==='hookDone').length===3&&lifecycle.join(',')==='ready,chat',
      'both boot waiters finish before chat change');
    page.__yjReplaceChat([{turn_id:'a',name:'speaker',role:'assistant',mes:'one'},{turn_id:'b',name:'actor',is_user:true,role:'user',mes:'two'}]);
    page.setChatMessage('changed',-1);
    const edit=messages.find(m=>m.type==='setChatMessages'&&m.updates[0]?.turn_id==='b').updates[0];
    verify(edit.turn_id==='b'&&edit.is_user&&page.getChatMessages('last')[0].message==='changed','single-sided message edit uses visible role and ID');
    verify(messages.every(m=>m.pageID==='synthetic-page'),'resident messages identify their page');
    let received;
    page.eventOn('custom',(...args)=>received=args);
    await page.__yjReceiveHostEvent('custom',[1,'card']);
    verify(JSON.stringify(received)==='[1,"card"]'&&!messages.some(m=>m.type==='inlineEvent'&&m.event==='custom'),'resident receives card events without a loop');
    await page.eventEmit('custom',false,{from:'host'});
    verify(messages.some(m=>m.type==='inlineEvent'&&m.event==='custom'&&m.args[1].from==='host'),'resident forwards custom events');
    await page.eventEmit('chat_completion_settings_ready',{private:true});
    verify(!messages.some(m=>m.type==='inlineEvent'&&m.event==='chat_completion_settings_ready'),'wire settings are not mirrored to inline cards');
    const delivered=[];
    for (const type of ['message_sent','user_message_rendered','message_received']) page.eventOn(type,idx=>delivered.push(type+idx));
    const lastTurn=JSON.stringify([{turn_id:'x'},{turn_id:'y',is_user:true},{turn_id:'y',is_user:false}]);
    await page.__stDispatchHostPhase(JSON.stringify({phase:'pre_generation'}),'prepare');
    verify(!delivered.length,'preparation never marks an older assistant row as sent');
    await page.__stDispatchHostPhase(JSON.stringify({phase:'post_reply',chatJSON:lastTurn,turnID:'y',sentUserMessage:true}),'append');
    await page.__stDispatchHostPhase(JSON.stringify({phase:'pre_generation',generationType:'regenerate'}),'prepare-again');
    await page.__stDispatchHostPhase(JSON.stringify({phase:'post_reply',chatJSON:lastTurn,turnID:'y',sentUserMessage:false}),'reroll');
    verify(lifecycle.join(',')==='ready,chat,normal,end,regenerate,end','startup, chat, normal turn, then regeneration without reinstalling');
    verify(delivered.join(',')==='message_sent1,user_message_rendered1,message_received2,message_received2','committed user event before assistant and never duplicated on reroll');
    await page.__stDispatchHostPhase(JSON.stringify({phase:'post_reply',chatJSON:lastTurn,turnID:'hidden'}),'hidden');
    verify(delivered.length===4,'a hidden reply never marks the preceding visible answer as received');
    const pending={turn_id:'staged',sequence:7,is_user:true,mes:'heard input',is_hearing_projection:true};
    await page.__stDispatchHostPhase(JSON.stringify({phase:'pre_generation',chatJSON:lastTurn,
      pendingUserJSON:JSON.stringify([pending]),sendsUserEvent:false}),'heard-pre');
    const incoming=page.getContext().chat.at(-1);
    incoming.mes='changed';
    page.setChatMessage({message:'other',data:{proposal:true}},-1);
    page.replaceVariables({proposal:true},varsAt(-1));
    await drain();
    verify(incoming.mes==='heard input'&&!Object.keys(page.getVariables(varsAt(-1))).length&&
      !messages.some(m=>m.turn_id==='staged'||m.updates?.some(r=>r.turn_id==='staged')),
      'a reported pending input stays immutable during regeneration');
    await page.__stDispatchHostPhase(JSON.stringify({phase:'pre_generation',chatJSON:lastTurn,
      pendingUserJSON:'[]',sendsUserEvent:true}),'hidden-pre');
    verify(delivered.length===4&&page.getContext().chat.length===3,'an absent pending user adds no placeholder or user event');
    const worldStart=messages.length;
    page.eventOn('world_info_activated',()=>page.localStorage.setItem('world-storage','hit'));
    await page.__yjActivateWorldInfo('[{"uid":4}]','world-storage');
    const worldReceipts=messages.slice(worldStart).filter(m=>['syncWebStorage','hookDone'].includes(m.type));
    verify(worldReceipts.map(m=>m.type).join()==='syncWebStorage,hookDone'&&worldReceipts[0].items['world-storage']==='hit',
      'world info writes are staged before the phase stops accepting changes');
    let stream;
    page.eventOn(page.tavern_events.STREAM_TOKEN_RECEIVED,text=>stream=text);
    await page.__yjReceiveHostEvent('stream_token_received',['partial']);
    verify(stream==='partial'&&!messages.some(m=>m.event==='stream_token_received'),'stream callback never becomes an inline event or per-token receipt');
    page.eventOn(page.tavern_events.GENERATE_BEFORE_COMBINE_PROMPTS,d=>d.chat[0].content+=' combined');
    await page.__stExecuteTurnFetch('turn-test',JSON.stringify({messages:[{role:'user',content:'safe'}]}));
    const wire=messages.find(m=>m.type==='virtualBackendFetch');
    verify(messages.some(m=>m.type==='virtualTurnChunk'&&m.streamEvent===true),'stream listener requests parsed content from the native transport');
    verify(JSON.parse(wire.body).messages[0].content==='safe combined','combine hook modifies actual wire draft');
    verify(wire && JSON.parse(wire.body).tools[0].function.name==='describe','request reaches native bridge once with tool');
    verify(messages.filter(m=>m.type==='virtualBackendFetch').length===1 && messages.some(m=>m.type==='virtualTurnDone'&&m.fullText==='{"reply":"synthetic"}'),'fake transport reply');
    await page.__yjProcessReply({id:'turn-test',text:'',calls:[callsIn[0]],native:[]});
    verify(messages.some(m=>m.type==='processedReply'&&m.text==='moon!'&&m.handled[0]==='one'),'processed result crosses page bridge');
    verify(stream==='partial'&&!messages.some(m=>m.type==='processedPartial'),'plain listener does not receive a second copy through output processing');
    const hostModule=page.__stScriptModule;
    verify(hostModule.online_status!=='no_connection' && !hostModule.streamingProcessor,
      'only successful backend headers report a connected non-streaming transfer');
    const streamArgs=[];
    page.eventOn(page.tavern_events.GENERATION_STARTED,(_type,args)=>streamArgs.push(args));
    page.eventOn(page.tavern_events.GENERATION_AFTER_COMMANDS,(_type,args)=>streamArgs.push(args));
    const fireStream=async id=>{
      await page.__stDispatchHostPhase(JSON.stringify({phase:'pre_generation',generationID:id}),'phase-'+id);
      await page.__stExecuteTurnFetch(id,JSON.stringify({stream:true,messages:[{role:'user',content:'stream'}]}));
      return hostModule.streamingProcessor;
    };
    const oldStream=await fireStream('resident-stream');
    verify(oldStream && !oldStream.isFinished && !oldStream.isStopped && page.getContext().streamingProcessor===oldStream,
      'stream object is visible in both module and live context');
    verify(streamArgs.at(-2).signal===streamArgs.at(-1).signal && !streamArgs.at(-1).signal.aborted,
      'generation events receive one live abort signal');
    const deliveredPreview=[];
    const disengage=page.eventOn('stream_token_received',value=>deliveredPreview.push(value));
    await page.__yjProcessPreview('resident-stream','parsed once');
    await page.__yjProcessPreview('resident-stream','parsed once');
    await page.__yjProcessPreview('unknown','wrong session');
    verify(deliveredPreview.join()==='parsed once','projected SSE is bound to active request and suppresses duplicates');
    await page.__yjProcessReply({id:'resident-stream',text:'final',calls:[],native:[]});
    page.__yjRuntime.completeHostGeneration('resident-stream');
    verify(oldStream.isFinished && !oldStream.isStopped && !oldStream.abortController.signal.aborted,
      'successful output completes the right stream after processing');
    const activeStream=await fireStream('to-stop');
    verify(activeStream!==oldStream && !oldStream.onStopStreaming() && !activeStream.isStopped,
      'old stop handles cannot cancel a newer transfer');
    await page.__yjProcessPreview('resident-stream','late');
    const gate=streamArgs.at(-1).signal;
    verify(!gate.aborted && activeStream.onStopStreaming() && gate.aborted && activeStream.isStopped &&
      !activeStream.isFinished && activeStream.abortController.signal.aborted && !activeStream.onStopStreaming(),
      'stop while waiting on output processing retires the current request once');
    await page.__yjProcessPreview('to-stop','after stop');
    await page.__yjProcessReply({id:'to-stop',text:'cancelled',calls:[],native:[]});
    verify(messages.filter(m=>m.type==='virtualTurnError' && m.aborted && m.turnReqId==='to-stop').length===1 &&
      !messages.some(m=>m.type==='processedReply' && m.turnReqId==='to-stop') && deliveredPreview.join()==='parsed once',
      'cancelled transfer never commits a delayed response or a second stop');
    disengage?.();
    const mainFetch=page.fetch;
    let secondDenied=false;
    page.fetch=async(url,options)=>{
      const firstAttempt=mainFetch(url,options);
      try { await mainFetch(url,options); } catch { secondDenied=true; }
      return await firstAttempt;
    };
    await page.__stExecuteTurnFetch('parallel',JSON.stringify({messages:[{role:'user',content:'normal'}]}));
    const parallel=messages.filter(m=>m.turnReqId==='parallel'&&m.type==='virtualBackendFetch');
    verify(parallel.length===2&&parallel[0].reqId!==parallel[1].reqId&&secondDenied,
      'two same-turn fetches have separate identities and the second is denied by the transport double');
    verify(messages.filter(m=>m.turnReqId==='parallel'&&m.type==='virtualTurnDone').length===1,
      'a rejected extra fetch does not discard the authorized response or trigger a replay');
    // Only the production wrapper and a local, controllable transport participate.
    // No real request is used for pre-header, mid-stream, retry or cancellation tests.
    for(const mode of ['pre','early','signal','reader','body','whole-turn','failure','end']) {
      const id='cancel-fixture-'+mode, controller=new AbortController(), signal=controller.signal;
      let request, observed, listeners=0, failure;
      const add=signal.addEventListener.bind(signal), remove=signal.removeEventListener.bind(signal);
      signal.addEventListener=(name,...args)=>{if(name==='abort')listeners++;return add(name,...args);};
      signal.removeEventListener=(name,...args)=>{if(name==='abort')listeners--;return remove(name,...args);};
      backendFixture=m=>{request=m;};
      page.fetch=async(url,options)=>{
        try {
          if(mode==='pre')controller.abort();
          const pending=mainFetch(url,{...options,signal});
          if(mode==='pre'||mode==='early') {controller.abort();return await pending;}
          page.__stVirtualStreamHeaders(request.reqId,200,'text/event-stream');
          const response=await pending;
          if(mode==='body')await response.body.cancel();
          else {
            const reader=response.body.getReader();
            const next=reader.read();
            if(mode==='reader')await reader.cancel();
            if(mode==='signal')controller.abort();
            if(mode==='whole-turn')page.__stAbortAllVirtualFetches(id);
            if(mode==='failure')page.__stVirtualStreamError(request.reqId,'synthetic');
            if(mode==='end')page.__stVirtualStreamEnd(request.reqId);
            const step=await next;
            observed=step.done?'closed':'unexpected chunk';
          }
          return new Response('{"local":true}',{headers:{'content-type':'application/json'}});
        }catch(error){failure=error.name;throw error;}
      };
      await page.__stExecuteTurnFetch(id,JSON.stringify({messages:[{role:'user',content:'synthetic'}]}));
      if(request){
        page.__stVirtualStreamHeaders(request.reqId,200,'text/event-stream');
        page.__stVirtualStreamChunk(request.reqId,Buffer.from('late').toString('base64'));
        page.__stVirtualStreamEnd(request.reqId);
        page.__stVirtualStreamError(request.reqId,'late error');
      }
      controller.abort();
      const own=messages.filter(m=>m.turnReqId===id);
      const stops=own.filter(m=>m.type==='virtualBackendAbort');
      verify(stops.length===Number(!['pre','failure','end'].includes(mode))&&stops.every(m=>m.reqId===request.reqId),
        'a cancellation retires only its backend task once: '+mode);
      verify(listeners===0&&!own.some(m=>String(m.textChunk).includes('late')),'listener cleanup and late callbacks: '+mode);
      if(['pre','early','signal','whole-turn'].includes(mode)){
        verify(failure==='AbortError'&&own.some(m=>m.type==='virtualTurnError'&&m.aborted===true)&&
          !own.some(m=>m.type==='virtualTurnDone'),'abort is distinct from a network failure: '+mode);
      }else if(mode==='failure'){
        verify(failure==='Error'&&own.some(m=>m.type==='virtualTurnError'&&!m.aborted),'ordinary stream failures remain errors');
      }else{
        verify((mode==='body'||observed==='closed')&&own.some(m=>m.type==='virtualTurnDone'&&m.fullText==='{"local":true}'),
          'reader cancellation or completion leaves the wrapper free to return a local result: '+mode);
      }
    }
    const pendingSiblings=[];
    backendFixture=m=>pendingSiblings.push(m.reqId);
    page.fetch=async(url,options)=>{
      const cancelled=mainFetch(url,options), surviving=mainFetch(url,options);
      page.__stVirtualStreamHeaders(pendingSiblings[0],200,'text/event-stream');
      await (await cancelled).body.cancel();
      page.__stVirtualStreamChunk(pendingSiblings[0],Buffer.from('late').toString('base64'));
      page.__stVirtualStreamHeaders(pendingSiblings[1],200,'application/json');
      page.__stVirtualStreamChunk(pendingSiblings[1],Buffer.from('{"survived":true}').toString('base64'));
      page.__stVirtualStreamEnd(pendingSiblings[1]);
      return surviving;
    };
    await page.__stExecuteTurnFetch('cancel-one',JSON.stringify({messages:[{role:'user',content:'synthetic'}]}));
    const peers=messages.filter(m=>m.turnReqId==='cancel-one');
    verify(peers.filter(m=>m.type==='virtualBackendAbort').length===1&&
      peers.some(m=>m.type==='virtualBackendAbort'&&m.reqId===pendingSiblings[0])&&
      peers.some(m=>m.type==='virtualTurnDone'&&m.fullText==='{"survived":true}'),
      'cancelling a single body leaves another request in the same turn intact');
    for(const [status,reason,retry] of [[429,'Too Many Requests','7'],[503,'Service Unavailable','Wed, 21 Oct 2015 07:28:00 GMT'],
                                       [422,'Unprocessable Entity',''],[204,'No Content','']]) {
      const id='http-fixture-'+status;
      let observed;
      backendFixture=m=>queueMicrotask(()=>{
        page.__stVirtualStreamHeaders(m.reqId,status,'application/json',retry);
        if(status!==204)page.__stVirtualStreamChunk(m.reqId,Buffer.from('{"error":{"message":"synthetic"}}').toString('base64'));
        page.__stVirtualStreamEnd(m.reqId);
      });
      page.fetch=async(url,options)=>{
        const response=await mainFetch(url,options);
        observed={status:response.status,reason:response.statusText,retry:response.headers.get('retry-after'),
                  keys:[...response.headers.keys()],error:status===204?null:(await response.clone().json()).error.message};
        return response;
      };
      await page.__stExecuteTurnFetch(id,JSON.stringify({messages:[{role:'user',content:'synthetic'}]}));
      verify((hostModule.online_status==='no_connection')===(status>=400),'connected status reflects observed HTTP success: '+status);
      verify(observed?.status===status&&observed.reason===reason&&observed.retry===(retry||null)&&
        observed.keys.every(k=>['content-type','retry-after'].includes(k))&&observed.error===(status===204?null:'synthetic'),
        'safe response headers, status and readable error JSON: '+status);
      verify(messages.filter(m=>m.turnReqId===id&&m.type==='virtualBackendFetch').length===1,
        'retry metadata never starts a new backend request: '+status);
    }
    backendFixture=undefined;
    page.fetch=mainFetch;
    const agentRoute='/api/backends/chat-completions/generate';
    const agentOptions={method:'POST',headers:activeContext.getRequestHeaders(),body:JSON.stringify({
      ...independent,stream:false,n:1,tool_choice:'auto',tools:[
        {type:'function',function:{name:'list_books',parameters:{type:'object',properties:{}}}}
      ]})};
    const agentCalls=()=>messages.filter(m=>m.type==='agentToolRequest');
    for(const [url,opts] of [[agentRoute+'?other=1',agentOptions],['https://external.invalid'+agentRoute,agentOptions],
      [agentRoute,{...agentOptions,headers:{Authorization:'blocked'}}],
      [agentRoute,{...agentOptions,headers:{'X-YueJing-Virtual-Turn':'turn-test'}}],
      [agentRoute,{...agentOptions,body:'{"stream":false,"n":1}'}],
      [agentRoute,{...agentOptions,method:'GET'}]])await assert.rejects(page.fetch(url,opts));
    verify(!agentCalls().length,'only the exact, unowned agent POST can request a separate confirmation');
    const agentResult=page.fetch(agentRoute,agentOptions);
    const agentID=agentCalls().at(-1)?.callId;
    verify(agentCalls().length===1 && agentID && agentCalls()[0].body===agentOptions.body &&
      !('headers' in agentCalls()[0]),'independent payload goes to a separate native call without browser headers');
    await assert.rejects(page.fetch(agentRoute,agentOptions));
    page.__stResolveHostCall(agentID,{status:429,retryAfter:'8',body:{error:{message:'HTTP 429'}}},null);
    const limited=await agentResult;
    verify(limited.status===429 && limited.statusText==='Too Many Requests' && limited.headers.get('retry-after')==='8' &&
      (await limited.json()).error.message==='HTTP 429' && agentCalls().length===1,'no retry or extra request after HTTP error');
    const controlled=new AbortController();
    const cancelled=page.fetch(agentRoute,{...agentOptions,signal:controlled.signal});
    const abortID=agentCalls().at(-1).callId;
    controlled.abort();
    await assert.rejects(cancelled,{name:'AbortError'});
    page.__stResolveHostCall(abortID,{status:200,body:{late:true}},null);
    verify(messages.some(item=>item.type==='abortServiceFetch' && item.callId===abortID),
      'independent cancellation reaches only its own native task');
    const pendingAgent=page.fetch(agentRoute,agentOptions);
    const takeoverID=agentCalls().at(-1).callId;
    const interrupted=assert.rejects(pendingAgent,{name:'AbortError'});
    await page.__stExecuteTurnFetch('main-takes-over',JSON.stringify({messages:[{role:'user',content:'normal'}]}));
    await interrupted;
    verify(messages.some(item=>item.type==='abortServiceFetch' && item.callId===takeoverID) &&
      messages.some(item=>item.type==='virtualTurnDone' && item.turnReqId==='main-takes-over'),
      'main turn aborts standalone agent before entering the normal virtual bridge');
    const ordinaryReply=page.fetch(agentRoute,agentOptions);
    page.__stResolveHostCall(agentCalls().at(-1).callId,{status:200,body:{choices:[{message:{
      role:'assistant',content:'',tool_calls:[{id:'own',type:'function',function:{name:'list_books',arguments:'{}'}}]}}]}},null);
    verify((await (await ordinaryReply).json()).choices[0].message.tool_calls[0].id==='own',
      'tool response stays on caller-owned fetch');
    const after=agentCalls().length;
    const streaming={...JSON.parse(agentOptions.body),stream:true,tool_choice:'required'};
    const streamAgent=page.fetch(agentRoute,{...agentOptions,body:JSON.stringify(streaming)});
    const askAgent=agentCalls().at(-1);
    verify(agentCalls().length===after+1 && JSON.parse(askAgent.body).stream,
      'a separate tool stream still needs its own approval before its only request');
    page.__stResolveHostCall(askAgent.callId,{status:200,body:{choices:[{finish_reason:'tool_calls',message:{
      role:'assistant',content:'',tool_calls:[{id:'ink',type:'function',function:{name:'list_books',arguments:'{}'}}]}}]}},null);
    const agentStream=await streamAgent;
    const agentPackets=(await agentStream.text()).trim().split('\n\n');
    const choice=JSON.parse(agentPackets[0].slice(6)).choices[0];
    verify(agentStream.headers.get('content-type')==='text/event-stream' && agentPackets.length===2 &&
      agentPackets[1]==='data: [DONE]' && choice.finish_reason==='tool_calls' &&
      choice.delta.tool_calls[0].index===0 && choice.delta.tool_calls[0].id==='ink',
      'one validated event, matching call index, terminator and no extra request');
    for(const edit of [{n:2},{stream:'true'},{functions:[]},{tools:{}}]) {
      await assert.rejects(page.fetch(agentRoute,{...agentOptions,body:JSON.stringify({...streaming,...edit})}));
    }
    verify(agentCalls().length===after+1,'invalid independent requests never enter a review or steal the main turn');
    const simple=page.fetch(agentRoute,{...agentOptions,body:JSON.stringify({messages:ask,model:'fixture'})});
    page.__stResolveHostCall(agentCalls().at(-1).callId,{status:200,body:{choices:[{finish_reason:'stop',message:{
      role:'assistant',content:'clean'}}]}},null);
    verify((await (await simple).json()).choices[0].message.content==='clean' && agentCalls().length===after+2,
      'an explicitly targeted tool-free chat uses the same single reviewed path');
    const sdk=activeContext.ChatCompletionService;
    const initial=agentCalls().length;
    const sdkBody=JSON.parse(agentOptions.body);
    await assert.rejects(sdk.sendRequest(sdkBody,false),/active plugin panel/);
    page.__yjRuntime.setPanelPresented(true);
    await assert.rejects(sdk.sendRequest(sdkBody),/extract=false/);
    await assert.rejects(sdk.sendRequest({...sdkBody,headers:{Authorization:'blocked'}},false));
    const stale=await sdk.sendRequest(streaming,false);
    page.__yjRuntime.setPanelPresented(false);
    page.__yjRuntime.setPanelPresented(true);
    await assert.rejects(stale().next(),{name:'AbortError'});
    verify(agentCalls().length===initial,'hidden panel, extraction, secrets and stale readers never enter review');
    const pendingTool=sdk.processRequest(sdkBody,{},false);
    const ready=agentCalls().at(-1);
    const payload=JSON.parse(ready.body);
    verify(agentCalls().length===initial+1 && payload.tools[0].function.name==='list_books' &&
      payload.model===sdkBody.model && !('use_sysprompt' in payload),'tool SDK shares the exact POST review and model');
    await assert.rejects(page.fetch(agentRoute,agentOptions),/already active/);
    const assistant={role:'assistant',content:'',tool_calls:[{id:'sdk',type:'function',function:{name:'list_books',arguments:'{}'}}]};
    const full={status:200,body:{choices:[{message:assistant,finish_reason:'tool_calls'}]}};
    page.__stResolveHostCall(ready.callId,full,null);
    const message=(await pendingTool).choices[0].message;
    verify(message.tool_calls[0].id==='sdk' && agentCalls().length===initial+1,
      'one valid tool response is handed to the caller with no automatic continuation');
    const reader=await openai.sendOpenAIRequest('quiet',[...ask,message,{role:'tool',tool_call_id:'sdk',content:'result'}],
      undefined,{stream:true,tools:sdkBody.tools,tool_choice:'required'});
    verify(agentCalls().length===initial+1,'creating the tool reader does not start a request');
    const generator=reader(), packet=generator.next();
    const second=agentCalls().at(-1);
    const posted=JSON.parse(second.body);
    verify(agentCalls().length===initial+2 && posted.messages.at(-1).tool_call_id==='sdk' &&
      posted.stream && posted.tool_choice==='required','a continuation retains the tool linkage and needs its own review');
    page.__stResolveHostCall(second.callId,{status:200,body:{choices:[{message:{...assistant,tool_calls:[
      {...assistant.tool_calls[0],id:'new'}]},finish_reason:'tool_calls'}]}},null);
    verify((await packet).value.toolCalls[0].id==='new' && (await generator.next()).done &&
      agentCalls().length===initial+2,'validated tool stream is delivered once without exposing partial arguments');
    await assert.rejects(reader().next(),/already read/);
    const legacy=sdk.sendRequest({...independent,functions:[sdkBody.tools[0].function],function_call:'auto'},false);
    const old=agentCalls().at(-1);
    page.__stResolveHostCall(old.callId,{status:200,body:{choices:[{message:{role:'assistant',content:'',
      function_call:assistant.tool_calls[0].function},finish_reason:'function_call'}]}},null);
    verify((await legacy).choices[0].message.function_call.name==='list_books' &&
      JSON.parse(old.body).functions.length===1 && agentCalls().length===initial+3,'legacy calls keep their wire format');
    page.__yjRuntime.setPanelPresented(false);
    await assert.rejects(page.fetch('https://example.invalid/blocked'));
    verify(!messages.some(m=>m.type==='virtualExternalFetch'),'network switch blocks outbound requests');
  }
  modelApproval=true;
  const service=activeContext.ChatCompletionService;
  const standalone={messages:ask,model:'fixture',reverse_proxy:'https://fixture.invalid/v1',proxy_password:'',stream:false};
  const rawAnswer=await service.sendRequest(standalone,false);
  const sent=messages.filter(message=>message.type==='generateRaw').at(-1);
  verify(rawAnswer.choices.length===1 && rawAnswer.choices[0].message.role==='assistant' &&
    rawAnswer.choices[0].message.content==='confirmed' && !('usage' in rawAnswer) &&
    sent.customAPI.apiurl===standalone.reverse_proxy && !('proxy_password' in sent),
    'non-extracted chat text is projected into one choice; target is an assertion only');
  const progress=await service.sendRequest({...standalone,stream:true},false);
  const streamed=[];
  for await(const row of progress())streamed.push(row.text);
  verify(streamed.join()==='confirmed','extract=false keeps stream factory behavior');
  const priorRequests=messages.filter(message=>message.type==='generateRaw').length;
  await openai.sendOpenAIRequest('quiet',ask);
  await service.processRequest({messages:ask,top_a:0.19},{presetName:'Test'});
  const inherited=messages.filter(message=>message.type==='generateRaw').slice(priorRequests);
  verify(inherited.length===2 && inherited.every(({parameters:s},i)=>s.min_p===0.06 && s.top_a===(i?0.19:0) &&
    s.repetition_penalty===1.03 && s.seed===-1 && s.temperature===0 && s.max_tokens===512),
    'both host pages post inherited samplers once per explicit call, including zeros, aliases and overrides');
  {
    const state=openai.oai_settings, previous=structuredClone(state);
    const initial=messages.filter(row=>row.type==='generateRaw').length;
    Object.assign(state,{yj_model_binding:{kind:'gemini',model:'fixture'},min_p:0,top_k_openai:0,reasoning_effort:'medium',
      repetition_penalty_openai:1,top_p_openai:1});
    await openai.sendOpenAIRequest('quiet',ask);
    await service.processRequest({messages:ask,seed:0,top_k:9},{presetName:'Test'});
    Object.assign(state,{seed:0,top_k_openai:12,min_p:0.13});
    await openai.sendOpenAIRequest('quiet',ask);
    const samples=messages.filter(row=>row.type==='generateRaw').slice(initial).map(row=>row.parameters);
    verify(samples.every(row=>!('reasoning_effort' in row)),
      'Gemini does not inherit the preset OpenAI effort or guess an equivalent budget');
    verify(samples.length===3 && samples.every(row=>row.temperature===0 && row.top_p===1 &&
      row.max_tokens===512 && !('repetition_penalty' in row) && !('top_a' in row)),
      'GenerateContent retains valid zero temperature, top_p and length without guessing from the model name');
    verify(Object.keys(inactiveGeminiSamplers).every(k=>!(k in samples[0])) &&
      samples[1].seed===0 && samples[1].top_k===9 && !('min_p' in samples[1]) &&
      samples[2].seed===0 && samples[2].top_k===12 && samples[2].min_p===0.13,
      'only inherited off values are omitted; preserve overrides and active fields for native validation');
    Object.assign(state,{yj_model_binding:{kind:'chat',model:'fixture'},seed:-1,top_k_openai:0,temp_openai:0.9});
    await openai.sendOpenAIRequest('quiet',ask);
    await service.processRequest({messages:ask,seed:-1,top_k:0,reasoning_effort:'low'},{presetName:'Test'});
    await service.processRequest({messages:ask,seed:0,top_k:7},{presetName:'Test'});
    await openai.sendOpenAIRequest('quiet',ask);
    const chat=messages.filter(row=>row.type==='generateRaw').slice(initial+samples.length).map(row=>row.parameters);
    verify(chat.map(row=>row.reasoning_effort).join()==='medium,low,medium,medium' && state.reasoning_effort==='medium',
      'one-off effort overrides the preset for one call and cannot change the next request');
    verify(chat.length===4 && chat.every(row=>row.temperature===0.9 && row.top_p===1 && row.top_a===0 &&
      row.min_p===0.13 && row.repetition_penalty===1),
      'a chat-compatible proxy receives the original active sampling and supported neutral controls');
    verify([chat[0],chat[3]].every(row=>!('top_k' in row) && !('seed' in row)) &&
      chat[1].seed===-1 && chat[1].top_k===0 && chat[2].seed===0 && chat[2].top_k===7 &&
      state.seed===-1 && state.top_k_openai===0,
      'the chat preset leaves disabled controls unset, explicit plugin values apply only to their own request');
    for(const k of Object.keys(state))if(!Object.hasOwn(previous,k))delete state[k];
    Object.assign(state,previous);
  }
  const attempts=messages.filter(message=>message.type==='generateRaw').length;
  for(const args of [{proxy_password:'blocked'},{headers:{}},{custom_include_headers:'{}'},{custom_api:{secret:'x'}},
    {custom_url:'https://different.invalid'},{response_format:{type:'json_schema'}},{tools:[{}]},{reverse_proxy:'https://a@fixture.invalid'}])
    await assert.rejects(service.sendRequest({...standalone,...args},false));
  verify(messages.filter(message=>message.type==='generateRaw').length===attempts,
    'secret-bearing or structured output requests cannot become text calls');
  if(!manual) {
    const stable=openai.oai_settings, names=openai.openai_setting_names, data=openai.openai_settings;
    page.__stApplyActivePresetPayload('Next',{model:'updated'});
    verify(stable===openai.oai_settings && stable.model==='updated' && names.Test===undefined &&
      data[names.Next].model==='updated' && !('openai_max_tokens' in stable),
      'static imports see the new preset without retaining the previous sampler');
    await openai.sendOpenAIRequest('quiet',ask);
    const after=messages.filter(message=>message.type==='generateRaw');
    verify(after.length===attempts+1 && after.at(-1).parameters.model==='updated' &&
      ['min_p','top_a','repetition_penalty','seed','temperature','max_tokens'].every(k=>!(k in after.at(-1).parameters)),
      'next preset never falls back to any previous sampler on the actual generation bridge');
  }
}
async function verifyPresetRegexConsent(manual) {
  // Same display name in all documents, distinct native versions. A stale
  // preference, a JS write or a different version must never be a grant.
  for(const owner of [undefined,'other-version','mine']) {
    const messages=[];
    const page={URL,TextDecoder,TextEncoder,atob,btoa,Event,Response,ReadableStream,Request,Headers,
      URLSearchParams,AbortController,DOMException,setTimeout,clearTimeout,MutationObserver:class{observe(){}},
      document:{getElementById:()=>null,querySelectorAll:()=>[],body:null},
      webkit:{messageHandlers:{xbTaskBridge:{postMessage(message){
        messages.push(structuredClone(message));
        if(message.type==='syncExtensionSettings')queueMicrotask(()=>page.__stResolveHostCall(message.callId,{saved:true},null));
      }}}}};
    page.window=page;
    vm.createContext(page);
    const row={scope:'preset',id:'r',script_name:'suffix',enabled:true,find_regex:'/dawn/g',replace_string:'dawn!',
      stages:['display'],placement:[2]};
    const harness={runtimeConfig:{session:'s',preset:'mine'},presetNameJSON:'Twin',
      catalogPayload:{names:[],presetRegexOwner:owner,presetRegexes:[row,{...row,id:'other',enabled:false}]},
      oaiSettingsPayload:{extensions:{},prompts:[{identifier:'p',enabled:true}],prompt_order:[{order:[{identifier:'p',enabled:true}]}]},
      persistedExtSettingsPayload:{preset_allowed_regex:{openai:['Twin','Hidden']}},
      scriptBase64:Buffer.from('void 0;').toString('base64')};
    for(const program of pageProgram(manual?'StoryGameplayEnhancementSheets':'StoryPersistentWebHost',manual,harness))
      await new vm.Script(program,{filename:'permission-page.js'}).runInContext(page);
    const ctx=page.SillyTavern.getContext(),pm=ctx.getPresetManager('openai'),engine=page.__stRegexModule;
    const allowed=owner==='mine', settings=ctx.extensionSettings;
    const names=()=>settings.preset_allowed_regex[pm.apiId];
    verify(pm.apiId==='openai' && names().includes(pm.getSelectedPresetName())===allowed &&
      !names().includes('Hidden') && engine.isPresetScriptsAllowed('openai','Twin')===allowed &&
      !engine.isPresetScriptsAllowed('other','Twin') && !engine.isPresetScriptsAllowed('openai','Hidden'),
      'only the current native version can grant access by name within this page');
    const rows=pm.readPresetExtensionField({path:'regex_scripts'});
    verify(allowed?(rows?.length===2 && !rows[0].disabled && rows[1].disabled):rows===null,
      'manager returns approved scripts with their own switches, never an unauthorized copy');
    settings.preset_allowed_regex={openai:['Twin','Hidden']};
    settings.preset_allowed_regex.openai.push('Hidden');
    await ctx.saveSettingsDebounced();
    verify(!names().includes('Hidden') && !('preset_allowed_regex' in page.__yjExtensionPreferences()) &&
      !messages.some(m=>m.type==='syncExtensionSettings' && 'preset_allowed_regex' in m.data),
      'script writes cannot publish or persist a forged grant');
    verify(page.getTavernRegexes({scope:'preset'}).length===(allowed?2:0) &&
      engine.getScriptsByType(engine.SCRIPT_TYPES.PRESET,{allowedOnly:true}).length===(allowed?2:0) &&
      page.getRegexedString('dawn',2,{isMarkdown:true})===(allowed?'dawn!':'dawn'),
      'only once, only enabled, and only when the matching version grants permission');
    if(!manual && allowed) {
      page.__stApplyActivePresetPayload('Other',{extensions:{},prompts:[]});
      verify(!names().length && !pm.readPresetExtensionField({path:'regex_scripts'}) &&
        page.getRegexedString('dawn',2,{isMarkdown:true})==='dawn',
        'changing the active preset drops the previous grant and projected rules');
    }
  }
}
// A helper reads a prompt pack, switches the text and the checkboxes, writes
// both aliases, then asks ST to flush preferences. Use both production shells.
async function verifyPromptController(manual) {
  const initial={prompts:[{identifier:'lead',content:'dawn',enabled:true},{identifier:'tail',content:'rain',enabled:false},
      {identifier:'chatHistory',enabled:true,marker:true,content:''}],
    prompt_order:[{character_id:100001,order:[{identifier:'lead',enabled:true},{identifier:'tail',enabled:false},
      {identifier:'chatHistory',enabled:true}]}],
    extensions:{weather:{mode:'day',packs:{day:{lead:'dawn',tail:'rain'},night:{lead:'dark',tail:'stars'}},custom:{}}}};
  const opened=async (settings,holdPreset=false)=>{
    const messages=[];
    let accept=true;
    const page={URL,TextDecoder,TextEncoder,atob,btoa,Event,Response,ReadableStream,Request,Headers,
      URLSearchParams,AbortController,DOMException,setTimeout,clearTimeout,MutationObserver:class{observe(){}},
      document:{getElementById:()=>null,querySelectorAll:()=>[],body:null},
      webkit:{messageHandlers:{xbTaskBridge:{postMessage(message){
        messages.push(structuredClone(message));
        if(message.type==='syncExtensionSettings')queueMicrotask(()=>page.__stResolveHostCall(message.callId,{saved:true},null));
        if(message.type==='savePreset' && !holdPreset)queueMicrotask(()=>page.__stResolveHostCall(message.callId,
          {saved:accept,pending:false},accept?null:'Preset changed'));
      }}}}};
    page.window=page;
    vm.createContext(page);
    const harness={oaiSettingsPayload:settings,scriptBase64:Buffer.from('void 0;').toString('base64')};
    for(const program of pageProgram(manual?'StoryGameplayEnhancementSheets':'StoryPersistentWebHost',manual,harness))
      await new vm.Script(program,{filename:'preset-page.js'}).runInContext(page);
    const ctx=page.SillyTavern.getContext();
    return {page,ctx,helper:page.TavernHelper,pm:ctx.getPresetManager('openai'),messages,
      reject(){accept=false;},allow(){accept=true;}};
  };
  const {page,ctx,helper,pm,messages,reject}=await opened(initial);
  const next=helper.getPreset('in_use');
  const weather=next.extensions.weather;
  verify(pm.readPresetExtensionField({path:'weather.packs.night.tail'})==='stars' &&
    pm.readPresetExtensionField({name:'Other',path:'weather'})===null &&
    pm.getCompletionPresetByName('Test').extensions.weather.mode==='day' &&
    pm.getPresetList().settings.extensions.weather.packs.day.lead==='dawn',
    'the active helper, settings and manager share the same projected prompt controller');
  weather.mode='night';
  for(const p of next.prompts)if(Object.hasOwn(weather.packs.night,p.identifier)) {
    p.content=weather.packs.night[p.identifier];p.enabled=p.identifier==='tail';
  }
  verify(ctx.chatCompletionSettings.extensions.weather.mode==='day','editing the helper draft does not change the active preset');
  const first=helper.replacePreset('in_use',structuredClone(next),{render:'debounced'});
  await ctx.saveSettingsDebounced();
  await first;
  await helper.replacePreset('Test',structuredClone(next));
  await ctx.saveSettingsDebounced();
  const writes=messages.filter(m=>m.type==='savePreset');
  const sync=messages.filter(m=>m.type==='syncPresetEntries');
  verify(writes.length===2 && writes[0].extensionChanges.weather.mode==='night' &&
    !('extensionChanges' in writes[1]) && !JSON.stringify(writes).includes('"packs"') &&
    [...sync,...writes].every(m=>!m.order[0].enabled && m.order[1].enabled &&
      !m.prompts[0].enabled && m.prompts[1].enabled && m.prompts[1].content==='stars') &&
    sync.length>0 && !sync.some(m=>m.extensionChanges),
    'both names and a simultaneous settings flush keep new switches and send only changed controller fields');
  verify(helper.getPreset('Test').extensions.weather.mode==='night' &&
    page.__stOpenAIModule.openai_settings[0].extensions.weather.mode==='night',
    'helper and indexed module reads reflect the acknowledged saved state');
  // Recreate a page from the accepted wire fields, not the helper draft.
  const reload=structuredClone(initial);
  reload.prompts=writes[1].prompts;
  reload.prompt_order[0].order=writes[1].order;
  Object.assign(reload.extensions.weather,writes[0].extensionChanges.weather);
  const again=await opened(reload);
  const back=again.helper.getPreset('in_use');
  verify(back.prompts[1].enabled && back.extensions.weather.mode==='night' && back.prompts[1].content==='stars',
    'a fresh page reads the same selected pack, bodies and switches');
  back.extensions.weather.mode='day';
  back.prompts[0].content=back.extensions.weather.packs.day.lead;
  back.prompt_order[0].order.reverse();
  back.prompt_order[0].order[2].enabled=true;
  back.prompt_order[0].order[1].enabled=false;
  await again.pm.savePreset('Test',back,{skipUpdate:true});
  const written=again.messages.find(m=>m.type==='savePreset');
  verify(written.order.map(r=>r.identifier).join()==='chatHistory,tail,lead' && written.prompts[0].enabled &&
    !written.prompts[1].enabled && written.prompts[0].content==='dawn' && written.extensionChanges.weather.mode==='day',
    'an ST manager edit on the order rows is equally authoritative when changing back');
  await again.pm.savePreset('Test',{extensions:{weather:{custom:{label:'dry'}}}});
  verify(again.helper.getPreset('in_use').extensions.weather.custom.label==='dry' &&
    again.helper.getPreset('in_use').extensions.weather.packs.night.tail==='stars',
    'a settings-only save does not erase the factory packs');
  again.reject();
  again.ctx.chatCompletionSettings.extensions.weather.mode='manual';
  await again.ctx.saveSettingsDebounced();
  await again.page.__yjRuntime.drainWrites();
  const attempts=()=>again.messages.filter(m=>m.type==='savePreset' && m.extensionChanges?.weather.mode==='manual');
  verify(attempts().length===1 && again.page.__stOpenAIModule.openai_settings[0].extensions.weather.mode==='day',
    'direct settings changes need a receipt and must not promote a rejected draft');
  again.allow();
  await again.ctx.saveSettingsDebounced();
  await again.page.__yjRuntime.drainWrites();
  verify(attempts().length===2 && again.page.__stOpenAIModule.openai_settings[0].extensions.weather.mode==='manual',
    'the next explicit settings save still includes the unacknowledged preference');
  // A second tap can return to the original pack before the first receipt.
  // Record the native deltas as well as the live page after its settings flush.
  const quick=await opened(initial);
  const restore=quick.helper.getPreset('in_use');
  const night=quick.helper.replacePreset('in_use',structuredClone(next));
  const day=quick.helper.replacePreset('in_use',restore);
  restore.extensions.weather.mode='laterDraft';
  await quick.ctx.saveSettingsDebounced();
  await Promise.all([night,day,quick.page.__yjRuntime.drainWrites()]);
  const taps=quick.messages.filter(m=>m.type==='savePreset');
  const flush=quick.messages.filter(m=>m.type==='syncPresetEntries').at(-1);
  verify(taps.length===2 && taps[0].extensionChanges.weather.mode==='night' &&
    taps[1].extensionChanges?.weather.mode==='day' && taps[1].order[0].enabled && !taps[1].order[1].enabled &&
    taps[1].prompts[0].content==='dawn' && flush?.prompts[0].content==='dawn' &&
    quick.helper.getPreset('in_use').extensions.weather.mode==='day',
    'two fast switches restore the previous pack on the page and in storage even when a settings flush overlaps');
  // The toolbar can dismiss a page while the second switch is still queued
  // in JS. Hold only native preset replies, leaving the real save path intact.
  for(const kind of ['direct','sync','overlap','veto','later']) {
    const panel=await opened(initial,true);
    const original=panel.helper.getPreset('in_use');
    const first=panel.helper.replacePreset('in_use',structuredClone(next));
    const sync=()=>{
      panel.ctx.chatCompletionSettings.extensions.weather.mode='cloudy';
      return panel.ctx.saveSettings();
    };
    let second=kind==='direct'?panel.helper.replacePreset('in_use',original):kind==='later'?null:sync();
    let closed=false;
    const close=panel.page.__yjFinishPreferences().then(()=>{closed=true;});
    const tick=()=>new Promise(resolve=>setImmediate(resolve));
    const posts=()=>panel.messages.filter(m=>m.type==='savePreset');
    const reply=(i,ok)=>panel.page.__stResolveHostCall(posts()[i].callId,{saved:ok,pending:false},ok?null:'Preset changed');
    await tick();
    verify(!closed && posts().length===1 && posts()[0].extensionChanges.weather.mode==='night',
      'dismissal keeps the bridge open while the first controller save is outstanding');
    if(kind==='later')second=sync();
    if(kind==='overlap')second=Promise.all([second,sync()]);
    reply(0,true);
    await tick();
    verify(posts().length===2 && posts()[1].extensionChanges.weather.mode===(kind==='direct'?'day':'cloudy') &&
      closed===(kind==='later'),'wait for an already requested sync, never a future settings callback');
    reply(1,kind!=='veto');
    await tick();
    verify(closed && posts().length===2,'successful and rejected replies both release dismissal without replay');
    await Promise.all([first,second,close]);
  }
  const editing=await opened(initial);
  const switching=editing.helper.replacePreset('in_use',structuredClone(next));
  editing.ctx.chatCompletionSettings.extensions.weather.custom={note:'newer'};
  editing.ctx.chatCompletionSettings.prompts[2].name='History label';
  editing.ctx.chatCompletionSettings.prompt_order[0].order.reverse();
  await editing.ctx.saveSettingsDebounced();
  await switching;
  await editing.page.__yjRuntime.drainWrites();
  const final=editing.messages.filter(m=>m.type==='savePreset').at(-1);
  const current=editing.helper.getPreset('Test');
  verify(current.extensions.weather.mode==='night' && current.extensions.weather.custom.note==='newer' &&
    final?.prompts[1].content==='stars' && final.order.map(r=>r.identifier).join()==='chatHistory,tail,lead' &&
    final.order[1].enabled && !final.order[2].enabled && final.prompts[2].name==='History label' &&
    final.extensionChanges?.weather.custom.note==='newer' && !Object.hasOwn(final.extensionChanges.weather,'mode'),
    'an independent edit made during the save remains dirty without restoring the previous bodies or switches');
  const failed=helper.getPreset('in_use');
  failed.extensions.weather.mode='failed';
  failed.prompts[1].content='not accepted';
  reject();
  await assert.rejects(helper.replacePreset('in_use',failed),/Preset changed/);
  verify(helper.getPreset('in_use').extensions.weather.mode==='night' && helper.getPreset('in_use').prompts[1].content==='stars',
    'rejection does not mix the new setting with old prompts or replace the last saved state');
  if(!manual) {
    const loading=await opened(initial);
    const active=loading.helper.replacePreset('in_use',structuredClone(next));
    const queued=loading.helper.replacePreset('in_use',loading.helper.getPreset('in_use'));
    // The resident host flushes this synchronously on exit. Queue it
    // before the new preset arrives, not on the next page's microtask.
    loading.page.syncPresetEntriesToHost();
    loading.page.__stApplyActivePresetPayload('Other',{...structuredClone(initial),extensions:{}});
    await Promise.all([active,assert.rejects(queued,/Preset changed/),loading.page.__yjRuntime.drainWrites()]);
    verify(loading.messages.filter(m=>m.type==='savePreset').length===1 &&
      !loading.messages.some(m=>m.type==='syncPresetEntries') &&
      !loading.helper.getPreset('Other').extensions.weather && loading.helper.getPreset('Other').prompts[0].content==='dawn',
      'a late receipt and a queued edit cannot land on the newly loaded preset');
    await loading.ctx.saveSettingsDebounced();
    const refreshed=loading.messages.filter(m=>m.type==='syncPresetEntries');
    verify(refreshed.length===1 && !refreshed[0].extensionChanges && refreshed[0].prompts[0].content==='dawn',
      'a subsequent settings save uses only the freshly loaded state');
    page.__stApplyActivePresetPayload('Other',{...initial,extensions:{}});
    verify(!helper.getPreset('Other').extensions.weather && !pm.readPresetExtensionField({path:'weather'}),
      'a refreshed preset cannot inherit the prior controller');
  }
}
// Use the two actual page bootstraps. A panel can build its first controls
// only after its settings become available, including from a ready callback.
async function verifyPluginStartup(manual) {
  const program=[
    'const ctx=getContext(),t=ctx.event_types,b=ctx.eventSource;',
    'window.trace.push("entry");',
    'b.on(t.EXTENSION_SETTINGS_LOADED,async()=>{await Promise.resolve();',
    'window.trace.push(ctx.extensionSettings.orchard.tone);});',
    '$(function(){eventOn(t.SETTINGS_LOADED,()=>window.trace.push("settings"));});',
    'b.on(t.APP_INITIALIZED,()=>window.trace.push("init"));',
    'b.on(t.APP_READY,()=>window.trace.push("ready"));',
    'eventOn("fixture",()=>window.trace.push("peer"));'
  ].join('\n');
  const bad=[
    'getContext().eventSource.on("fixture",()=>window.trace.push("failed"));',
    'eventOn("fixture",()=>window.trace.push("leaked"));',
    '__yjWatchHostValue("name1",()=>window.trace.push("stale"));',
    'window.oldBus=(await __yjImportHost("/scripts/events.js")).eventSource;',
    'throw new Error("synthetic failure");'
  ].join('\n');
  const open=async (seed,entry)=>{
    const posts=[],trace=[];
    const page={URL,TextDecoder,TextEncoder,atob,btoa,Event,Response,ReadableStream,Request,Headers,
      URLSearchParams,AbortController,DOMException,setTimeout,clearTimeout,trace,MutationObserver:class{observe(){}},
      document:{getElementById:()=>null,querySelectorAll:()=>[],body:null},
      webkit:{messageHandlers:{xbTaskBridge:{postMessage(m){
        posts.push(structuredClone(m));
        if(m.type==='syncExtensionSettings' && m.callId)
          queueMicrotask(()=>page.__stResolveHostCall(m.callId,{saved:true,pending:false},null));
      }}}}};
    page.window=page;
    vm.createContext(page);
    const harness={runtimeConfig:{session:'s',preset:'mine',manual,automatic:false},persistedExtSettingsPayload:seed,
      tasksPayload:[{id:'track',name:'Wind',commands:'<<taskjs>>',scope:'preset'}],
      savedProfilesPayload:[{id:'host',model:'sample'}],
      scriptsArrayJSON:[{id:'tree',source:entry},{id:'disabled',disabled:true,source:'window.trace.push("disabled")'},
        {id:'twig',source:bad}],scriptBase64:Buffer.from(entry).toString('base64')};
    for(const block of pageProgram(manual?'StoryGameplayEnhancementSheets':'StoryPersistentWebHost',manual,harness))
      await new vm.Script(block,{filename:'plugin-boot.js'}).runInContext(page);
    if(!manual)await Promise.all([page.__stBootPluginsOnce('first'),page.__stBootPluginsOnce('again')]);
    return {page,posts,trace,ctx:page.SillyTavern.getContext()};
  };
  const seed={orchard:{tone:'day'},LittleWhiteBox:{tone:'paper',profiles:['peer']},
    xiaobai_ext:{night:true},connectionManager:{enabled:false,presetTasks:['page number']}};
  const {page,posts,trace,ctx}=await open(seed,program);
  verify(trace.join()==='entry,day,settings,init,ready' &&
    !posts.some(m=>['syncExtensionSettings','saveAllTasks','generateRaw'].includes(m.type)),
    'settings available before app initialization, no implicit save or request');
  const prefs=ctx.extensionSettings;
  verify(prefs===page.extension_settings && prefs.LittleWhiteBox.presetTasks.Test===prefs.xiaobai_ext.scheduledTasks &&
    prefs.xiaobai_ext.presetTasks.Test[0].id==='track' && prefs.LittleWhiteBox.tone==='paper' &&
    prefs.xiaobai_ext.night && !prefs.connectionManager.enabled && prefs.connectionManager.profiles[0].id==='host',
    'both pages overlay live task and profile fields without replacing sibling settings');
  const fresh=manual?await open(seed,bad):{page,ctx,posts,trace};
  fresh.page.oldBus.on('fixture',()=>fresh.trace.push('late'));
  fresh.page.__yjRuntime.refreshHostBindings('name1');
  await fresh.ctx.eventSource.emit('fixture');
  verify(fresh.posts.some(m=>manual?m.type==='toast'&&m.level==='error':m.type==='runtimeIssue' && m.pluginID==='twig') &&
    fresh.trace.join()===(manual?'':'entry,day,settings,init,ready,peer'),'failed startup leaves no handlers, including imported and late ones');
  const failures=fresh.posts.filter(m=>m.type===(manual?'toast':'runtimeIssue')&&m.kind===(manual?'task':'load'));
  verify(failures.length===1&&failures[0].scope===(manual?'manual':'plugin')&&failures[0].cause==='exception'&&
    !JSON.stringify(failures).includes('synthetic failure'),'startup failure emits one scoped receipt with no raw exception');
  const late=[];
  for(const name of ['extension_settings_loaded','settings_loaded','app_initialized','app_ready'])
    page.eventOnce(name,()=>late.push(name));
  page.__yjRuntime.setPanelPresented(true);
  page.__yjRuntime.setPanelPresented(false);
  page.__yjRuntime.setPanelPresented(true);
  verify(late.join()==='app_initialized,app_ready','reopening replays only the two original sticky events');
  prefs.orchard.tone='dusk';
  prefs.LittleWhiteBox.tone='cloth';
  await ctx.saveSettingsDebounced();
  const saved=posts.filter(m=>m.type==='syncExtensionSettings');
  const data=saved[0]?.data;
  verify(saved.length===1 && data.LittleWhiteBox.tone==='cloth' && data.LittleWhiteBox.profiles[0]==='peer' &&
    data.xiaobai_ext.night && data.connectionManager.presetTasks[0]==='page number' &&
    !('profiles' in data.connectionManager) && !('tasksEnabled' in data.LittleWhiteBox) &&
    !('presetTasks' in data.LittleWhiteBox) && !('scheduledTasks' in data.xiaobai_ext),
    'only user preferences go to the shared settings store');
  const reopened=await open(data,program);
  verify(reopened.trace.join()==='entry,dusk,settings,init,ready' &&
    reopened.ctx.extensionSettings.LittleWhiteBox.tone==='cloth','a new page sees the saved values on first load');
}

async function verifyHostSaveScopes(manual) {
  const posts=[],writes=[];
  let outcome='saved';
  const page={URL,TextDecoder,TextEncoder,atob,btoa,Event,Response,ReadableStream,Request,Headers,
    URLSearchParams,AbortController,DOMException,setTimeout,clearTimeout,MutationObserver:class{observe(){}},
    document:{getElementById:()=>null,querySelectorAll:()=>[],body:null},
    webkit:{messageHandlers:{xbTaskBridge:{postMessage(message){
      posts.push(structuredClone(message));
      if(message.type==='syncExtensionSettings')writes.push(message.callId);
      if(message.type==='savePreset')queueMicrotask(()=>page.__stResolveHostCall(message.callId,
        {saved:outcome==='saved',pending:outcome==='pending'},outcome==='declined'?'Preset changed':null));
    }}}}};
  page.window=page;
  vm.createContext(page);
  const settings={prompts:[{identifier:'single',name:'slot',content:'draft'}],
    prompt_order:[{order:[{identifier:'single',enabled:true}]}],openai_model:'fixture'};
  const harness={oaiSettingsPayload:settings,scriptBase64:Buffer.from('void 0;').toString('base64')};
  for(const program of pageProgram(manual?'StoryGameplayEnhancementSheets':'StoryPersistentWebHost',manual,harness))
    await new vm.Script(program,{filename:'split-host.js'}).runInContext(page);
  const current=page.SillyTavern.getContext(),helper=page.TavernHelper;
  const first=posts.length;
  verify(await current.saveChat()&&!posts.slice(first).some(m=>['syncPresetEntries','syncExtensionSettings','saveAllTasks','savePreset'].includes(m.type)),
    'chat and metadata save never commit the open preset, task settings or unrelated preferences');
  const command=await helper.triggerSlash('/setglobalvar key=scope fresh | /getglobalvar scope');
  helper.setGlobalVar('scope','replaced');
  helper.insertOrAssignVariables({chat:'value'});
  verify(command==='fresh'&&page.getGlobalVar('scope')==='replaced'&&page.getVariables('chat').chat==='value'&&
    !posts.some(m=>m.type==='triggerSlash'||m.type==='setGlobalVar')&&posts.some(m=>m.type==='replaceGlobalVariables'),
    'legacy helper aliases use a single scoped slash and variable path');
  const manager=current.getPresetManager();
  const saved=await manager.savePreset('Test',{...settings,prompts:[{...settings.prompts[0],content:'saved'}]});
  const row=posts.find(m=>m.type==='savePreset');
  verify(saved.saved&&!saved.pending&&row.name==='Test'&&row.prompts[0].content==='saved'&&row.order[0].enabled&&
    !JSON.stringify(row).includes('openai_model')&&page.getPreset('current').prompts[0].content==='saved',
    'explicit save requests project only the current prompt group and wait for persistence');
  await assert.rejects(helper.savePreset('Other',settings),/active/);
  await assert.rejects(page.savePreset('current',{openai_model:'no'}),/prompt/i);
  verify(posts.filter(m=>m.type==='savePreset').length===1,'unsupported data and cross-preset saves rejected before native calls');
  outcome='declined';
  await assert.rejects(page.savePreset('in_use',settings),/Preset changed/);
  verify(page.getPreset('current').prompts[0].content==='saved','failed saves cannot replace projected preset rows');
  outcome='pending';
  const staged=await helper.savePreset();
  verify(staged.pending&&!staged.saved,'deferred hook changes are distinct from a committed preset');

  // Only explicit saves may persist extension controls. The host must not
  // acknowledge a conflict, a staged hook or just a message being posted.
  const next=()=>new Promise(resolve=>setImmediate(resolve));
  const answer=status=>{
    assert.ok(writes[0],'each save must be tied to a native reply');
    page.__stResolveHostCall(writes.shift(),{saved:status==='saved',pending:status==='pending'},null);
  };
  const prefs=current.extensionSettings;
  prefs.orchard={tone:'ink',level:2};
  let updates=0;
  current.eventSource.on(current.event_types.SETTINGS_UPDATED,()=>{updates++;});
  if(!manual)page.syncPresetEntriesToHost();
  await next();
  verify(!writes.length&&!posts.some(m=>m.type==='syncExtensionSettings'),
    'a preset flush alone never commits an unapplied extension draft');
  const pending=Promise.all([current.saveSettingsDebounced(),page.__stScriptModule.saveSettingsDebounced()]);
  let settled=false;
  pending.then(()=>{settled=true;});
  await next();
  verify(!settled && !updates && writes.length===1,'two aliases coalesce and wait for the storage receipt');
  answer('declined');
  const refused=await pending;
  verify(!updates && refused.every(r=>!r.saved&&!r.pending),'a conflict is never a successful settings update');
  const proposal=current.saveSettings();
  await next();
  answer('pending');
  const queued=await proposal;
  verify(queued.pending && !queued.saved && !updates,'a staged write does not announce persistence');
  const direct=data=>page.fetch('/api/settings/save',{method:'POST',body:JSON.stringify(data)});
  const initial=posts.length;
  const unsupported=await direct({unrelated:1});
  const wrongMethod=await page.fetch('/api/settings/save');
  const aborted=new AbortController();aborted.abort();
  await assert.rejects(page.fetch('/api/settings/save',{method:'POST',signal:aborted.signal,body:'{}'}),{name:'AbortError'});
  verify(unsupported.status===400 && wrongMethod.status===405 && !writes.length && posts.length===initial,
    'an unrelated, cancelled or non-POST request never saves unrelated live preferences');
  const post=direct({extension_settings:{orchard:{tone:'lake'},variables:{global:{private:true}},preset_allowed_regex:['ignored']}});
  await next();
  const patch=posts.at(-1);
  verify(patch.patch && JSON.stringify(patch.data)==='{"orchard":{"tone":"lake"}}' && prefs.orchard.tone==='ink',
    'the settings route uses only supplied preference fields, never a host projection or live draft');
  answer('saved');
  const accepted=await post;
  verify(accepted.status===200 && (await accepted.json()).saved && prefs.orchard.tone==='lake' &&
    prefs.orchard.level===2 && !updates,'accepted partial settings reach the current object and preserve siblings');
  const rejected=direct({extension_settings:{orchard:{tone:'cold'}}});
  await next();
  answer('declined');
  verify((await rejected).status===409 && prefs.orchard.tone==='lake','failed direct save is visible and keeps the previous value');
  const late=direct({extension_settings:{orchard:{tone:'new'}}});
  await next();
  prefs.orchard.tone='later still';
  answer('pending');
  const receipt=await late;
  verify(receipt.status===202 && (await receipt.json()).pending && prefs.orchard.tone==='later still',
    'a delayed receipt cannot overwrite the next edit');
  prefs.orchard.paper={count:1,size:1,pages:['a']};
  const firstEdit=direct({extension_settings:{orchard:{paper:{count:2,pages:['b']}}}});
  await next();
  prefs.orchard.paper.size=3;
  prefs.orchard.paper.pages.push('c');
  const secondEdit=direct({extension_settings:{orchard:{paper:{count:4}}}});
  const queuedSave=current.saveSettings();
  await next();
  answer('saved');await firstEdit;await next();
  verify(prefs.orchard.paper.count===2 && prefs.orchard.paper.size===3 &&
    prefs.orchard.paper.pages.join()==='a,c','accepted field, neighbouring draft and later array edit stay independent');
  answer('saved');await secondEdit;await next();
  const payload=posts.filter(m=>m.type==='syncExtensionSettings').at(-1).data.orchard.paper;
  verify(prefs.orchard.paper.count===4 && payload.count===4 && payload.size===3 && payload.pages.join()==='a,c',
    'a full save queued behind two partial saves carries the confirmed fields into the next request');
  answer('declined');await queuedSave;
  const beforeCancel=posts.filter(m=>m.type==='syncExtensionSettings').length;
  const sent=new AbortController(),waiting=new AbortController();
  const cancelable=(signal,value)=>page.fetch('/api/settings/save',{method:'POST',signal,
    body:JSON.stringify({extension_settings:{orchard:{chapter:value}}})});
  const submitted=cancelable(sent.signal,1),withdrawn=cancelable(waiting.signal,2);
  const stopped=Promise.all([submitted,withdrawn].map(work=>assert.rejects(work,{name:'AbortError'})));
  await next();
  verify(writes.length===1,'only the first settings request reached the native bridge');
  waiting.abort();sent.abort();await stopped;
  answer('saved');
  await page.__yjRuntime.drainWrites();
  verify(!writes.length && posts.filter(m=>m.type==='syncExtensionSettings').length===beforeCancel+1 &&
    prefs.orchard.chapter===1 && !updates,'a queued cancellation prevents the write and an earlier committed save survives client cancellation');
  current.eventSource.once(current.event_types.SETTINGS_UPDATED,()=>current.saveSettingsDebounced());
  const save=current.saveSettings();
  let drained=false;
  const drain=(manual?page.__yjCloseTaskPanel():page.__yjRuntime.drainWrites()).then(()=>{drained=true;});
  await next();
  verify(!drained && writes.length===1 && !posts.some(m=>m.type==='closePanel'),
    'pending writes are still owned by the closing panel');
  answer('saved');await next();
  verify(!drained && updates===1 && writes.length===1,'an update listener may request one follow-up save');
  answer('saved');
  const success=await save;
  await drain;
  verify(success.saved && !success.pending && !writes.length && updates===1 &&
    posts.filter(m=>m.type==='closePanel').length===Number(manual),'settled saves finish once with no notification loop');
  let release,finished=false;
  const held=new Promise(resolve=>{release=resolve;});
  current.eventSource.once(current.event_types.SETTINGS_UPDATED,()=>held);
  const toolbarSave=current.saveSettingsDebounced();
  const close=page.__yjFinishPreferences().then(()=>{finished=true;});
  await next();
  verify(!finished && writes.length===1,'native dismissal waits for the just-debounced save');
  answer('saved');await next();
  verify(finished && updates===2,'a third-party update callback cannot indefinitely trap native dismissal');
  release();
  await Promise.all([toolbarSave,close]);
}

// The task master switch suppresses task code and processors while separately
// installed plugins still load and process the actual virtual request.
{
  const messages=[],seen=[];
  const page={TextDecoder,TextEncoder,atob,btoa,Event,Response,ReadableStream,Request,Headers,URL,
    URLSearchParams,AbortController,DOMException,setTimeout,clearTimeout,seen,
    document:{getElementById:()=>null,querySelectorAll:()=>[],body:null},MutationObserver:class {observe(){}},
    webkit:{messageHandlers:{xbTaskBridge:{postMessage(m){
      messages.push(m);
      if(m.type==='virtualBackendFetch')queueMicrotask(()=>{
        page.__stVirtualStreamHeaders(m.reqId,200,'application/json');
        page.__stVirtualStreamChunk(m.reqId,Buffer.from('{"reply":"ok"}').toString('base64'));
        page.__stVirtualStreamEnd(m.reqId);
      });
    }}}}};
  page.window=page;
  vm.createContext(page);
  const config={runtimeConfig:{session:'s',automatic:false,manual:false,processors:{},bindings:{}},tasksEnabledLiteral:false,
    tasksPayload:[{...panel,commands:'<<taskjs>> window.seen.push("task"); <</taskjs>>'}],
    scriptsArrayJSON:[{id:'independent',source:'window.seen.push("boot");'+
      'eventOn("generation_started",t=>window.seen.push(t));'+
      'eventOn("chat_completion_prompt_ready",d=>{d.chat[0].content+=" plugin";});'}]};
  for(const script of pageProgram('StoryPersistentWebHost',false,config))
    await new vm.Script(script,{filename:'independent-plugin.js'}).runInContext(page);
  await page.__stBootPluginsOnce('boot');
  await page.__stDispatchHostPhase(JSON.stringify({phase:'pre_generation',generationType:'regenerate'}),'pre');
  verify(seen.join(',')==='boot,regenerate','master switch suppresses scheduled startup while a separately enabled plugin receives pre-generation');
  await assert.rejects(page.__yjRuntime.runTask('panel','preset'));
  await page.__stExecuteTurnFetch('independent',JSON.stringify({messages:[{role:'user',content:'fixture'}]}));
  const wire=messages.find(m=>m.type==='virtualBackendFetch');
  verify(wire&&JSON.parse(wire.body).messages[0].content==='fixture plugin','separate plugin still sees real wire draft with tasks disabled');
}

// Feed the real resident program an independent earlier frame on each boot.
// The native transaction is represented only by this in-memory transport.
{
  const previous={variables:{story:'before'},global:{flag:'shared'},book:[{id:'b',uid:1,content:'early'}],
    script:{value:'initial'},prompts:[],chat:[{turn_id:'past',sequence:1,mes:'previous',is_user:false,data:{score:1}}]};
  const future={variables:{story:'after'},book:[{content:'future'}],script:{value:'later'}};
  const snapshot=JSON.stringify(future);
  const catalog={names:['Earlier'],chat:['Earlier'],regexRevision:'early',nativeRegexes:[
    {scope:'session',id:'prefix',native:true,enabled:true,find_regex:'before',replace_string:'past',stages:['display']}]};
  async function bootProjection(rewinding=true,pending=null,processors={},extra={},tasks=[]){
    const stage=structuredClone(previous),messages=[];
    stage.pending=structuredClone(pending);
    stage.metadata={revision:'0',json:JSON.stringify({catgod_oracle:{value:'earlier'},note_prompt:'entry'})};
    const page={TextDecoder,TextEncoder,atob,btoa,Event,Response,ReadableStream,Request,Headers,URL,
      URLSearchParams,AbortController,DOMException,setTimeout,clearTimeout,
      document:{getElementById:()=>null,querySelectorAll:()=>[],body:null},MutationObserver:class {observe(){}},
      webkit:{messageHandlers:{xbTaskBridge:{postMessage(m){
        messages.push(m);
        const respond=(value,error=null)=>queueMicrotask(()=>page.__stResolveHostCall(m.callId,structuredClone(value),error));
        if(m.type==='replaceVariables')stage.variables=structuredClone(m.variables);
        if(m.type==='replaceMessageVariables'){
          const saved=stage.pending?.turn_id===m.turn_id && m.is_user && JSON.stringify(stage.pending.data)===JSON.stringify(m.previous);
          if(saved)stage.pending.data=structuredClone(m.variables);
          respond({saved,data:stage.pending?.data});
        }
        if(m.type==='setChatMessages')for(const row of m.updates){
          if(stage.pending?.turn_id===row.turn_id&&row.is_user)stage.pending.message=stage.pending.mes=row.message;
        }
        if(m.type==='saveMetadata'){
          const saved=m.revision===stage.metadata.revision;
          if(saved)stage.metadata={revision:String(Number(m.revision)+1),json:m.json};
          respond({saved,metadata:stage.metadata});
        }
        if(m.type==='savePendingExtra'){
          const saved=!rewinding && stage.pending?.turn_id===m.turn_id &&
            JSON.stringify(stage.pending.extra || {})===m.previous;
          if(saved)stage.pending.extra=JSON.parse(m.json);
          respond({saved});
        }
        if(m.type==='requestEventBoundary')respond(stage.allowBoundary!==false);
        if(m.type==='scriptVariables')stage.script=structuredClone(m.variables);
        if(m.type==='injectPrompts')stage.prompts.push(...structuredClone(m.items));
        if(m.type==='uninjectPrompts')stage.prompts=stage.prompts.filter(p=>!m.ids.includes(p.id));
        if(m.type==='clearPrompts')stage.prompts=[];
        if(m.type==='getWorldbook')respond(stage.book);
        if(m.type==='worldbookCatalog')respond(catalog);
        if(m.type==='upsertWorldbookEntries'){stage.book=structuredClone(m.entries);respond(true);}
        if(m.type==='generateRaw')respond(null,'separate authorization required');
        if(m.type==='virtualBackendFetch')queueMicrotask(()=>{
          page.__stVirtualStreamHeaders(m.reqId,200,'application/json');
          page.__stVirtualStreamChunk(m.reqId,Buffer.from('{"reply":"ok"}').toString('base64'));
          page.__stVirtualStreamEnd(m.reqId);
        });
      }}}}};
    page.window=page;
    vm.createContext(page);
    const config={runtimeConfig:{session:'s',rewinding,presetVariables:{preset:'past'},processors,...extra},
      oaiSettingsPayload:{openai_max_context:4096,openai_max_tokens:128,prompts:[{identifier:'start',enabled:true}]},
      tasksPayload:[{...helper('historical',4),autoRuns:false,savedData:stage.script},...tasks],
      catalogPayload:{...catalog,personaDescription:'projected'},metadataPayload:stage.metadata,
      initialPendingPayload:rewinding && pending?[pending]:[],
      chatPayload:stage.chat,variablesPayload:stage.variables,globalVarsPayload:stage.global,
      persistedExtSettingsPayload:{fixture:{enabled:true}},persistedStoragePayload:{}};
    for(const script of pageProgram('StoryPersistentWebHost',false,config))
      await new vm.Script(script,{filename:'hook-projection.js'}).runInContext(page);
    await page.__stBootPluginsOnce('cold');
    return {page,stage,messages};
  }
  // A successful final hook can save both chat metadata and a field on the
  // proposed player line. An unrelated observer warning must not erase them or
  // veto the next hook. The native tests also check the database transaction.
  const annotate=[
    'const row=context.chat.at(-1);',
    'context.chatMetadata.ledger={step:1};context.saveMetadataDebounced();',
    'row.extra.annotation={step:1};delete request.reasoning_effort;return request;'
  ].join('\n');
  const observer=(id,body)=>({...helper(id,1),commands:'<<taskjs>> '+body+' <</taskjs>>'});
  async function preparing({script=annotate,tasks=[],old=false}={}) {
    const row={turn_id:'proposed',sequence:2,name:'visitor',is_user:true,mes:'knock',message:'knock',
      data:{},extra:{author:true}};
    const {page:p,stage:s,messages:log}=await bootProjection(old,row,
      {FinalRequestProcessing:{enabled:true,script}}, {}, tasks);
    const chatJSON=JSON.stringify(s.chat);
    await p.__stDispatchHostPhase(JSON.stringify({phase:'pre_generation',chatID:'s',generationType:old?'regenerate':'normal',
      chatJSON,pendingUserJSON:JSON.stringify([row]),sendsUserEvent:!old,generationID:'draft'}),'pre');
    await p.__yjActivateWorldInfo('[]','scan');
    const refresh=()=>p.__yjUpdateProjection(s.variables,catalog,s.global,s.metadata,[structuredClone(s.pending)]);
    const send=()=>p.__stExecuteTurnFetch('draft',JSON.stringify({reasoning_effort:'low',messages:[{role:'user',content:'knock'}]}));
    const events=name=>log.filter(m=>m.type===name);
    return {p,s,log,events,refresh,send};
  }
  for (const name of ['woodwind','renamed-observer']) {
    const {p,s,log,events,refresh,send}=await preparing({tasks:[
      observer('first-writer','eventOn("chat_completion_settings_ready",v=>{v.temperature=0.61;});'),
      observer(name,'eventOn("chat_completion_settings_ready",async()=>{await Promise.resolve();throw new TypeError("private-test-value");});')
    ]});
    refresh();
    await send();
    const receipt=events('eventReceipt').find(m=>m.failed);
    verify(receipt?.scope==='preset'&&receipt.pluginID===name&&receipt.cause==='type'&&!receipt.partial&&
      !JSON.stringify(receipt).includes('private-test-value'),'only the throwing listener is identified, with a fixed error category');
    const [wire]=events('virtualBackendFetch');
    verify(events('requestEventBoundary').length===1&&events('virtualBackendFetch').length===1&&
      JSON.parse(wire.body).temperature===0.61&&!Object.hasOwn(JSON.parse(wire.body),'reasoning_effort'),
      'a clean failure preserves a sibling edit, then the processor runs once before native protocol selection');
    verify(events('saveMetadata').length===1&&events('savePendingExtra').length===1&&
      log.indexOf(events('savePendingExtra')[0])<log.indexOf(wire)&&s.pending.extra.author&&
      s.pending.extra.annotation.step===JSON.parse(s.metadata.json).ledger.step&&
      p.getContext().chat.at(-1).extra.annotation.step===1,'proposal extra and ledger reach staging together, before transport');
    await p.__yjProcessReply({id:'draft',text:'done',calls:[],native:[]});
    verify(events('savePendingExtra').length===1&&events('processedReply').length===1,
      'draining output does not save the input annotation a second time');
  }
  {
    const {p,events,refresh,send}=await preparing();
    p.eventOn('chat_completion_settings_ready',v=>{v.messages[0].content='unfinished';throw Error('private-test-value');});
    refresh();
    await send();
    const failure=events('eventReceipt').find(m=>m.failed);
    verify(failure?.partial===true&&!failure.scope&&!failure.pluginID&&events('virtualTurnError').length===1&&
      !events('virtualBackendFetch').length&&!events('saveMetadata').length,
      'an unattributed listener leaving a partial request aborts before the next hook or dispatch');
  }
  {
    const {p,s,log,events,refresh,send}=await preparing();
    p.eventOn('chat_completion_prompt_ready',()=>{p.getContext().chatMetadata.note='unfinished';throw Error('private-test-value');});
    s.allowBoundary=false;
    refresh();
    await send();
    verify(events('saveMetadata').length===1&&log.indexOf(events('saveMetadata')[0])<log.indexOf(events('requestEventBoundary')[0])&&
      !events('virtualBackendFetch').length&&!events('savePendingExtra').length&&events('virtualTurnError').length===1,
      'an event that wrote metadata waits for its own receipt, and native refusal prevents dispatch');
  }
  {
    const {p,s,events,refresh}=await preparing();
    p.getContext().chat.at(-1).extra.delayed=true;
    const conflict=refresh();
    verify(conflict==='pendingExtra'&&events('runtimeIssue').some(m=>m.kind==='pendingExtra'&&m.cause==='changed')&&
      !s.pending.extra.delayed&&!p.getContext().chat.at(-1).extra.delayed,
      'a late in-place change cannot enter the confirmed player line');
  }
  {
    const {p,s,events,refresh}=await preparing();
    p.getContext().chatMetadata.delayed={shouldNotPersist:true};
    const conflict=refresh();
    verify(conflict==='metadata' && events('runtimeIssue').some(m=>m.kind==='metadata' && m.cause==='changed') &&
      !p.getContext().chatMetadata.delayed && !JSON.parse(s.metadata.json).delayed &&
      !events('saveMetadata').length && !events('virtualBackendFetch').length,
      'an unsaved callback after preview changes the same revision and must stop handoff');
  }
  {
    const {s,events,refresh,send}=await preparing({old:true});
    refresh();
    await send();
    verify(!events('savePendingExtra').length&&!s.pending.extra.annotation&&events('virtualBackendFetch').length===1,
      'regeneration keeps the original shared user fields intact');
  }
  for(const [script,category] of [['throw new ReferenceError("private-test-value")','reference'],['return {messages:false}','invalidResult']]){
    const {events,refresh,send}=await preparing({script});
    refresh();
    await send();
    const issues=events('runtimeIssue').filter(m=>m.kind==='request');
    verify(issues.length===1&&issues[0].scope==='processor'&&issues[0].cause===category&&
      !JSON.stringify(issues).includes('private-test-value')&&!events('virtualBackendFetch').length&&events('virtualTurnError').length===1,
      'a required final processor failure identifies its stage, redacts exceptions and never dispatches');
  }
  // Simulate an opening, the pending choice (or the same manually typed
  // draft) and immediate turn 1. The native editor is covered separately.
  async function firstTurn(path,cold=false) {
    const processors={
      FinalRequestProcessing:{enabled:true,script:'request.tools.push({type:"function",function:{name:"side_decl",parameters:{type:"object"}}});return request;'},
      OutputPreprocessing:{enabled:true,consumeToolCalls:true,
        toolCallFormatter:{enabled:true,script:'return tool_calls[0].result;'},script:'return output.trim();'}
    };
    const bindings={card:{enabled:true,valid:true,
      code:'await Promise.resolve();window.eventOn("world_info_activated",()=>context.registerFunctionTool({name:"from_world",parameters:{type:"object"},action:()=>{throw new Error("uncalled tool");}}));return {name:"whisper",parameters:{type:"object"},action:args=>{window.called=(window.called||0)+1;return args.body;}}'}};
    const opening=[{turn_id:'opening',sequence:0,is_user:false,mes:'At the gate. A. Go east B. Wait'}];
    const text='Go east';
    const pending={turn_id:'first',is_user:true,sequence:1,name:'User',role:'user',data:{},message:text,mes:text};
    const {page:p,stage:s,messages:log}=await bootProjection(false,pending,processors,{bindings});
    const chatJSON=JSON.stringify(opening);
    const sequence=[];
    p.eventOn('chat_changed',id=>sequence.push('chat:'+id));
    p.eventOn('oai_preset_changed_after',()=>sequence.push('preset'));
    p.eventOn('settings_updated',()=>sequence.push('settings'));
    p.eventOn('generation_started',()=>sequence.push('start'));
    p.eventOn('message_sent',()=>sequence.push('sent'));
    p.eventOn('world_info_activated',()=>sequence.push('world'));
    const choice=path==='choice'?opening[0].mes.split('A. ')[1].split(' B.')[0]:text;
    if (!cold) await p.__stDispatchHostPhase(JSON.stringify({phase:'chat_changed',chatID:'s',chatJSON}),'opening');
    await p.__stDispatchHostPhase(JSON.stringify({phase:'pre_generation',chatID:'s',generationType:'normal',chatJSON,
      pendingUserJSON:JSON.stringify([s.pending]),sendsUserEvent:true,generationID:path}),'prepare');
    const grant=log.find(m=>m.type==='hookDone' && m.phaseID==='prepare');
    verify(grant?.requestWork===true && grant.output && grant.tools.join()==='whisper',
      path+' ready proof includes the loaded handler and filter');
    await p.__yjActivateWorldInfo('[{"uid":1}]','scan');
    const scan=log.find(m=>m.type==='hookDone' && m.phaseID==='scan');
    verify(scan?.requestWork && !scan.failedPhase && scan.tools.includes('from_world') && scan.output,
      path+' the world event refreshes the live set before handoff');
    verify(!log.some(m=>m.type==='virtualBackendFetch') && sequence.join()==='chat:s,preset,settings,start,sent,world',
      path+' staging does not send or repeat generation or world events');
    await p.__stExecuteTurnFetch(path,JSON.stringify({messages:[{role:'user',content:choice}]}));
    const requests=log.filter(m=>m.type==='virtualBackendFetch');
    const wire=requests[0], done=log.find(m=>m.type==='virtualTurnDone');
    verify(requests.length===1 && done?.sourceRequest===wire.reqId && done.restored===false,
      path+' one original packet is tied to its actual request');
    const final=JSON.parse(wire.body);
    verify(final.tools.map(t=>t.function.name).join()==='whisper,from_world,side_decl' && wire.registered.join()==='whisper,from_world',
      path+' an unused extra declaration is not a registered callback');
    const call={id:'one',name:'whisper',arguments:JSON.stringify({body:'  the reply  '})};
    await p.__yjProcessReply({id:path,text:'',calls:[call],native:[],formatted:[]});
    const result=log.filter(m=>m.type==='processedReply');
    verify(p.called===1 && result.length===1 && result[0].handled.join()==='one' && result[0].text==='the reply',
      path+' single authorized output action passes through the formatter and processor once');
    return [final.messages,sequence,result[0].text];
  }
  assert.deepEqual(await firstTurn('choice'),await firstTurn('typed'));
  // After a failed send the retired document cannot pass its initialized state
  // to the explicit retry. Staging the same choice must restore it once.
  assert.deepEqual(await firstTurn('typed'),await firstTurn('typed',true));
  {
    const {page:p,messages:log}=await bootProjection(false);
    await p.__stDispatchHostPhase('{','bad-event');
    await p.__yjActivateWorldInfo('invalid','bad-world');
    verify(['bad-event','bad-world'].every(id=>log.filter(m=>m.phaseID===id && m.type==='hookDone' && m.failedPhase).length===1)
      && !log.some(m=>m.type==='virtualBackendFetch'),'a failed phase settles once with no implicit fetch');
  }

  {
    const {page:p,messages:log}=await bootProjection(false);
    const underlying=p.fetch;
    p.fetch=async (input,init)=>{
      const req=JSON.parse(init.body);
      req.tools=[{type:'function',function:{name:'envelope_2',parameters:{type:'object'}}}];
      req.tool_choice={type:'function',function:{name:'envelope_2'}};
      const response=await underlying(input,{...init,body:JSON.stringify(req)});
      const first=await response.json();
      return new Response(JSON.stringify({choices:[{message:{role:'assistant',content:first.reply+' restored'},finish_reason:'stop'}]}),
        {status:200,headers:{'content-type':'application/json'}});
    };
    await p.__stExecuteTurnFetch('self',JSON.stringify({messages:[{role:'user',content:'turn'}]}));
    const packet=log.find(m=>m.type==='virtualTurnDone');
    verify(log.filter(m=>m.type==='virtualBackendFetch').length===1 && packet?.restored===true &&
      !packet.sourceRequest && JSON.parse(packet.fullText).choices[0].message.content==='ok restored',
      'fetch plugin replaces the response once and exposes no call to execute again');
  }
  const {page,stage,messages}=await bootProjection();
  verify(page.SillyTavern.getContext().maxContext===4096, 'hook sees initial settings before a new phase');
  const scope={type:'script',script_id:'historical'};
  const observed=[];
  page.eventOn('generation_started',async()=>{
    observed.push(page.getVariables('chat').story,page.getVariables('global').flag,page.getVariables(scope).value,
      page.getVariables('preset').preset,page.getChatMessages('last')[0].message,(await page.getWorldbook('Earlier'))[0].content);
    page.replaceVariables({value:'edited'},scope);
    await page.STscript('/setvar key=story proposed | /inject id=one note');
    await page.updateWorldbookWith('Earlier',rows=>{rows[0].content='candidate';return rows;});
  });
  await page.__stDispatchHostPhase(JSON.stringify({phase:'pre_generation',generationType:'regenerate',
    oaiJSON:JSON.stringify({openai_max_context:65536,openai_max_tokens:1024,prompts:[{identifier:'start',enabled:true}]}),
    variables:stage.variables,globalVariables:stage.global,chatJSON:JSON.stringify(stage.chat),catalogJSON:JSON.stringify(catalog)}),'pre');
  const nextSettings=page.SillyTavern.getContext();
  verify(nextSettings.maxContext===65536 && nextSettings.oai_settings.openai_max_tokens===1024,
    'reused page sees fresh model window and response reservation');
  verify(observed.join(',')==='before,shared,initial,past,previous,early',
    'regeneration starts at its supplied frame, including message, branch, global, preset, script and world data');
  verify(stage.variables.story==='proposed'&&stage.script.value==='edited'&&stage.book[0].content==='candidate'&&stage.prompts[0].content==='note',
    'the pre-generation bridge sees variable, script, prompt and world mutations in the same proposal');
  verify(page.formatAsTavernRegexedString('before')==='past'&&page.SillyTavern.extensionSettings.fixture.enabled&&
    page.localStorage.length===0,'isolated page starts with supplied rules and switches and no live storage');
  assert.throws(()=>page.setChatMessage('forbidden',-1),/read-only/);
  assert.throws(()=>page.replaceVariables({score:9},{type:'message',message_id:-1}),/read-only/);
  assert.throws(()=>page.replacePreset('current',{prompts:[]}),/read-only/);
  assert.throws(()=>page.setPreset('current',{prompts:[]}),/read-only/);
  assert.throws(()=>{page.promptManager.getPromptCollection().get('start').enabled=false;},/read-only/);
  await assert.rejects(page.loadPreset('other'),/read-only/);
  await assert.rejects(page.XBTasks.setProps('historical',{disabled:true}),/read-only/);
  await assert.rejects(page.replaceTavernRegexes([],{scope:'session'}),/read-only/);
  await assert.rejects(page.STscript('/setpreset name=start false'),/read-only/);
  verify(!messages.some(m=>['replaceMessageVariables','setChatMessages','setProps','loadPreset','replaceTavernRegexes'].includes(m.type))&&
    page.getVariables({type:'message',message_id:-1}).score===1&&page.getPreset('current').prompts[0].enabled,
    'blocked history, preset, regex and task edits do not change the JS mirror or enqueue native writes');
  await assert.rejects(page.generateRaw({prompt:'fixture'}),/separate authorization/);
  verify(!messages.some(m=>m.type==='virtualBackendFetch'),'an auxiliary call is still independently authorized');
  page.eventOn('chat_completion_prompt_ready',async draft=>{
    draft.chat[0].content=[page.getVariables('chat').story,page.getVariables(scope).value,
      (await page.getWorldbook('Earlier'))[0].content,page.getChatWorldbookName(),page.formatAsTavernRegexedString('before')].join('/');
    await page.STscript('/setvar key=phase virtual | /flushinject id=one');
  });
  const send=id=>page.__stExecuteTurnFetch(id,JSON.stringify({messages:[{role:'user',content:'draft'}]}));
  page.__yjUpdateProjection(stage.variables,catalog);
  await send('first');
  const wires=()=>messages.filter(m=>m.type==='virtualBackendFetch').map(m=>JSON.parse(m.body).messages[0].content);
  verify(wires()[0]==='proposed/edited/candidate/Earlier/past'&&stage.variables.phase==='virtual'&&stage.prompts.length===0,
    'the virtual hooks read pending state and can update variables and retract a proposed prompt');
  page.__yjUpdateProjection({...stage.variables,story:'tool'},{...catalog,chat:['Tool'],nativeRegexes:[]});
  await send('continuation');
  verify(wires()[1]==='tool/edited/candidate/Tool/before','same request refreshes variables, catalog and rules before the next tool round');
  const next=await bootProjection();
  verify(JSON.stringify(future)===snapshot&&next.page.getVariables('chat').story==='before'&&
    next.page.getVariables(scope).value==='initial'&&(await next.page.getWorldbook('Earlier'))[0].content==='early',
    'a second document uses a clean supplied frame after a discarded proposal');
  const ordinary=await bootProjection(false);
  ordinary.page.replacePreset('current',{prompts:[{identifier:'start',enabled:false}]});
  ordinary.page.setChatMessage('edited',-1);
  verify(ordinary.messages.some(m=>m.type==='syncPresetEntries'&&!m.prompts[0].enabled)&&
    ordinary.messages.some(m=>m.type==='setChatMessages'&&m.updates[0].turn_id==='past'),
    'a normal page retains its explicit edit APIs');

  // Synthetic processor contract only. There is no reading or evaluation
  // of any imported preset, and no native network, disk or model transport.
  const processor={
    FinalRequestProcessing:{enabled:true,script:[
      'const ctx=context, row=ctx.chat.at(-1), v=row.variables[row.swipe_id];',
      'request.messages[0].content=[row.mes,v.before,v.activation,ctx.chatMetadata.catgod_oracle.value,',
      'ctx.chatMetadata.note_prompt,ctx.powerUserSettings.persona_description,ctx.extensionSettings.variables.global.flag,',
      'ctx.chatMetadata.variables.key].join("/");',
      'ctx.chatMetadata.processed=true;v.processor=true;return request;'
    ].join('\n')},
    OutputPreprocessing:{enabled:true,script:'context.chatMetadata.output=output;context.saveMetadataDebounced();return output;'}
  };
  for (const rewinding of [false,true]) {
    const incoming={turn_id:'proposal',sequence:2,is_user:true,name:'User',role:'user',mes:'input',message:'input',data:{start:1}};
    const {page:p,stage:s,messages:log}=await bootProjection(rewinding,incoming,processor);
    const context=p.getContext(), order=[], newest=()=>p.getChatMessages(-1)[0].message;
    let emptyRefused=false,partialBatchRejected=false;
    verify(newest()===(rewinding?'input':'previous')&&context.chatMetadata.catgod_oracle.value==='earlier',
      'fresh projection presents the existing user on reroll only, with frame-specific metadata');
    function edit(){
      const first=log.length;
      const original=newest();
      let refused=0;
      for(const blank of ['  ','\u0085']){
        try {
          p.setChatMessages([{message_id:-1,data:{partial:true}},{message_id:-1,message:blank}]);
        } catch (error) {
          if(/empty/.test(error.message))refused++;
        }
      }
      partialBatchRejected=refused===2&&newest()===original&&!context.chat.at(-1).data.partial&&
        !log.slice(first).some(m=>m.type==='replaceMessageVariables'||m.type==='setChatMessages');
      try {p.setChatMessage('  ',-1);}catch {emptyRefused=true;}
      p.setChatMessage({message:'staged',data:{before:'yes'}},-1);
      context.chatMetadata.note_prompt='updated';
      context.chat.at(-1).variables[0].draft=true;
    }
    p.eventOn('generation_started',()=>{order.push('start:'+newest());if(rewinding)edit();});
    p.eventOn('generation_after_commands',()=>order.push('commands:'+newest()));
    p.eventOn('message_sent',id=>{order.push('sent:'+id+':'+newest());edit();});
    p.eventOn('user_message_rendered',id=>order.push('rendered:'+id+':'+newest()));
    p.eventOn('message_received',id=>order.push('reply:'+id));
    p.eventOn('world_info_activated',async rows=>{
      order.push('world:'+rows.map(r=>r.uid).join('+'));
      await Promise.resolve();
      p.setVariable('activation','hit',{type:'message',message_id:-1});
      context.chatMetadata.catgod_oracle.value='active';
      context.chatMetadata.variables.key='ready';
      context.saveMetadataDebounced();
      p.injectPrompts([{id:'world',content:'activated'}]);
    });
    p.eventOn('chat_completion_prompt_ready',()=>order.push('request'));
    const pre={phase:'pre_generation',generationType:rewinding?'regenerate':'normal',chatJSON:JSON.stringify(s.chat),
      pendingUserJSON:JSON.stringify([s.pending]),sendsUserEvent:!rewinding,variables:s.variables,globalVariables:s.global,metadata:s.metadata};
    await p.__stDispatchHostPhase(JSON.stringify(pre),'pre');
    verify(partialBatchRejected,'refusing an empty pending action does not stage a partial variable write');
    const opening=rewinding?'start:input,commands:staged':'start:previous,commands:previous,sent:1:input,rendered:1:staged';
    verify(order.join()===opening && s.pending.mes==='staged' && s.pending.data.before==='yes' &&
      JSON.parse(s.metadata.json).note_prompt==='updated' && context.chat.length===2 &&
      context.chat[1].message_id===1 && context.chat[1].variables[0].before==='yes',
      'new user arrives between commands and message_sent, reroll reuses the visible user without firing sent twice');
    verify(emptyRefused && log.filter(m=>m.type==='setChatMessages').length===1 && log.some(m=>m.kind==='pendingText'),
      'an empty player line is rejected during pre-generation, without a blank native edit');
    verify(s.pending.data.draft && s.metadata.revision==='1' && log.filter(m=>m.type==='saveMetadata').length===1,
      'pre-generation stages direct metadata and active user swipe changes once without requiring saveChat');
    await p.__yjActivateWorldInfo('[]','empty');
    verify(order.join()===opening && !log.some(m=>m.event==='world_info_activated'),
      'no synthetic empty world hit is announced');
    await p.__yjActivateWorldInfo(JSON.stringify([{uid:2,content:'world payload'},{uid:7}]),'scan');
    verify(order.join()===opening+',world:2+7'&&s.pending.data.activation==='hit'&&s.variables.key==='ready'&&
      JSON.parse(s.metadata.json).catgod_oracle.value==='active'&&s.prompts.some(r=>r.id==='world') &&
      log.filter(m=>m.event==='world_info_activated'&&m.type==='eventReceipt').length===1&&
      !log.some(m=>m.type==='inlineEvent'&&m.event==='world_info_activated'||JSON.stringify(m).includes('world payload')),
      'only the real hit list is awaited and the payload is absent from inline events and diagnostics');
    assert.throws(()=>p.setChatMessage('late',-1),/read-only/);
    const beforeLockedBatch=log.length;
    assert.throws(()=>p.setChatMessages([
      {message_id:-1,data:{partial:true}},{message_id:-1,message:'late'}
    ]),/read-only/);
    verify(!context.chat.at(-1).data.partial&&!log.slice(beforeLockedBatch).some(m=>m.type==='replaceMessageVariables'),
      'a frozen action cannot leave the first half of a batch in the generation workspace');
    assert.throws(()=>{context.chat.at(-1).mes='late';},/read-only/);
    verify(s.pending.mes==='staged'&&newest()==='staged'&&log.filter(m=>m.type==='setChatMessages').length===1&&
      log.some(m=>m.kind==='pendingText'),'post-scan text edits fail before touching native or the live chat');
    p.__yjUpdateProjection(s.variables,catalog,{flag:'visible'},s.metadata,[structuredClone(s.pending)]);
    await p.__stExecuteTurnFetch('processor',JSON.stringify({messages:[{role:'user',content:'draft'}]}));
    const wire=log.find(m=>m.type==='virtualBackendFetch');
    verify(wire && JSON.parse(wire.body).messages[0].content==='staged/yes/hit/active/updated/projected/visible/ready' &&
      order.join()===opening+',world:2+7,request' && JSON.parse(s.metadata.json).processed===true,
      'the request processor receives pending text, swipe variables, metadata, persona and native globals in order');
    verify(s.pending.data.processor && log.findLastIndex(m=>m.type==='replaceMessageVariables')<log.indexOf(wire),
      'in-place processor changes return to the proposal before transport');
    await p.__yjProcessReply({id:'processor',text:'answer',calls:[],native:[]});
    verify(JSON.parse(s.metadata.json).output==='answer' && log.findLastIndex(m=>m.type==='saveMetadata')<
      log.findIndex(m=>m.type==='processedReply'),'output callback metadata drains before the reply leaves the browser');
    await p.__stDispatchHostPhase(JSON.stringify({phase:'post_reply',turnID:'proposal',sentUserMessage:!rewinding,
      chatJSON:JSON.stringify([...s.chat,s.pending,{turn_id:'proposal',sequence:2,is_user:false,mes:'answer'}])}),'post');
    verify(order.join()===opening+',world:2+7,request,reply:2' && JSON.stringify(future)===snapshot &&
      log.filter(m=>m.type==='replaceMessageVariables').every(m=>m.turn_id==='proposal'&&m.is_user),
      'post-reply never duplicates the announced user and pending changes do not touch source messages');
    const fresh=await bootProjection(rewinding,incoming);
    verify(fresh.page.getContext().chatMetadata.note_prompt==='entry'&&fresh.stage.pending.mes==='input'&&
      !fresh.stage.pending.data.activation,'another page starts from its own frame after a discarded proposal');
  }
}

// The Swift SSE cursor is covered in ReaderDomain tests. Here the fake bridge
// supplies its decoded deltas to the real resident page, never wire frames.
{
  const messages=[],events=[],inputs=[],invocations=[];
  let release,started;
  const hold=()=>new Promise(resolve=>{release=resolve;started?.();});
  const transform='async ({buffer,final,state={},delta,redraw,request,tool_calls})=>{'+
    'window.capture(buffer,final,state.step||0,delta,redraw,request.messages[0].content,tool_calls.length);'+
    'if(final&&request.messages[0].content==="chunks")window.localStorage.setItem("output-storage","final");'+
    'if (buffer==="throw")throw new Error("private diagnostic");'+
    'if (buffer==="invalid")return {state};'+
    'if (buffer==="wait|")await window.hold();'+
    'if (buffer==="clear|")return {output:"",hold:"",mode:"replace"};'+
    'const pieces=buffer.split("|"),hold=final?"":pieces.pop();'+
    'return {output:pieces.join("").toUpperCase().replace("PRIVATE","***"),hold,state:{step:(state.step||0)+1}};}';
  const runtimeConfig={session:'s',bindings:{test:{...binding,
      code:'return {name:"describe",parameters:{type:"object",properties:{actor:{type:"object",required:["id"]}}},action:async a=>{window.invoke("action");return a.value;}}'}},
    processors:{OutputPreprocessing:{enabled:true,script:transform,consumeToolCalls:true,
      toolCallFormatter:{enabled:true,script:'({calls})=>{window.invoke("format");return "tool-"+calls[0].result;}'}}}};
  const page={TextDecoder,TextEncoder,atob,btoa,Event,Response,ReadableStream,Request,Headers,
    URLSearchParams,AbortController,DOMException,setTimeout,clearTimeout,hold,
    capture:(...args)=>inputs.push(args),invoke:name=>{
      if(page.rejectAt===name)throw new TypeError('private-tool-data');
      invocations.push(name);
    },
    document:{getElementById:()=>null,querySelectorAll:()=>[],body:null},MutationObserver:class {observe(){}},
    webkit:{messageHandlers:{xbTaskBridge:{postMessage(m){
      messages.push(m);
      if(m.type==='virtualBackendFetch')queueMicrotask(()=>{
        page.__stVirtualStreamHeaders(m.reqId,200,'text/event-stream');
        page.__stVirtualStreamChunk(m.reqId,Buffer.from('data: [DONE]\n\n').toString('base64'));
        page.__stVirtualStreamEnd(m.reqId);
      });
    }}}}};
  page.window=page;
  vm.createContext(page);
  for(const script of pageProgram('StoryPersistentWebHost',false,{runtimeConfig})) {
    await new vm.Script(script,{filename:'streaming-host.js'}).runInContext(page);
  }
  await page.__stBootPluginsOnce('test');
  const start=id=>page.__stExecuteTurnFetch(id,JSON.stringify({messages:[{role:'user',content:id}]}));
  const delta=(id,sequence,value)=>page.__yjProcessPartial({id,sequence,delta:value});
  const final=(id,sequence,text,calls=[])=>page.__yjProcessReply({id,sequence,text,calls,native:['native']});
  const sent=(id,type)=>messages.filter(m=>m.turnReqId===id&&m.type===type);
  const visible=id=>messages.filter(m=>m.turnReqId===id&&['processedPartial','processedReply'].includes(m.type));
  const stop=page.eventOn('stream_token_received',async value=>{await Promise.resolve();events.push(value);});
  await start('chunks');
  await Promise.all([delta('chunks',1,'one|pri'),delta('chunks',1,'duplicate'),delta('chunks',2,'vate|tail'),
    final('chunks',2,'one|private|tail'),final('chunks',2,'duplicate')]);
  const outputSaves=messages.filter(m=>m.type==='syncWebStorage');
  verify(outputSaves.length===1&&outputSaves[0].items['output-storage']==='final'&&
    messages.indexOf(outputSaves[0])<messages.findIndex(m=>m.type==='processedReply'),
    'final output processor flushes exactly once before the reply, with no empty transport save');
  verify(JSON.stringify(inputs.map(r=>r.slice(0,4)))===JSON.stringify([
    ['one|pri',false,0,'one|pri'],['private|tail',false,1,'vate|tail'],['tail',true,2,'']]),
    'state and withheld tail advance once per new packet, then exactly one flush');
  verify(visible('chunks').map(m=>m.text).join(',')==='ONE,ONE***,ONE***TAIL'&&
    events.join(',')==='ONE,ONE***,ONE***TAIL','listeners and visible previews never see the withheld input');
  verify(messages.every(m=>m.type!=='inlineEvent'&&m.event!=='stream_token_received')&&
    sent('chunks','processedReply').length===1,'no inline mirror, durable token log or repeated commit');
  await start('batch');
  const batch=source('StoryPersistentWebHost').split('runScriptIgnoringResult("for (const packet of ')[1].split('")')[0];
  const packets=[{id:'batch',sequence:1,delta:'alpha|'},{id:'batch',sequence:2,delta:'beta|'}];
  vm.runInContext('for (const packet of '+batch.replace('\\(args)',JSON.stringify(packets)),page);
  await final('batch',2,'edited');
  verify(visible('batch').map(m=>m.text).join(',')==='ALPHA,ALPHABETA,EDITED',
    'one WebKit dispatch preserves each SSE event and the final parser can replace the entire prefix');
  verify(inputs.at(-1)[2]===0&&inputs.at(-1)[4]===true&&inputs.at(-1)[0]==='edited',
    'a final full rewrite resets the pending tail and state before the last callback');
  await start('tools');
  await delta('tools',1,'preface|');
  await Promise.all([final('tools',1,'preface|',callsIn),final('tools',1,'preface|',callsIn)]);
  const toolResult=sent('tools','processedReply')[0];
  verify(toolResult.text==='TOOL-MOON'&&toolResult.handled.join()==='one'&&invocations.join()==='action,format',
    'script action and formatter execute once at final, leaving native calls for the parent');
  verify(inputs.at(-1)[4]===true&&inputs.at(-1)[2]===0&&inputs.at(-1)[6]===1&&events.at(-1)==='TOOL-MOON',
    'a formatter rewriting the prefix restarts the processor with clean state');
  await start('wrongActor');
  await final('wrongActor',0,'',[
    {name:'describe',id:'a',arguments:'{"value":"earlier"}'},
    {name:'describe',id:'b',arguments:'{"actor":{}}'}]);
  verify(sent('wrongActor','virtualTurnError').length===1 && invocations.join()==='action,format',
    'the live action schema rejects an invalid later actor before either action or formatting');
  await start('nativeOnly');
  await final('nativeOnly',0,'native line',[{name:'native',id:'native1',arguments:'{}'}]);
  verify(sent('nativeOnly','processedReply')[0]?.text==='NATIVE LINE' && invocations.join()==='action,format',
    'a native tool may have its displayed assistant text changed by the output processor');
  await start('redraw');
  await delta('redraw',1,'one|');
  await delta('redraw',2,'clear|');
  await final('redraw',2,'one|clear|ok');
  verify(visible('redraw').map(m=>m.text).join(',')==='ONE,,OK'&&events.at(-2)==='',
    'explicit replacement can erase a preview before a later append');
  const prior=events.length;
  await start('held');
  await delta('held',1,'priva');
  await delta('held',2,'te');
  await final('held',2,'private');
  verify(!sent('held','processedPartial').length&&events.length===prior+1&&events.at(-1)==='***',
    'withheld packets do not trigger token listeners with raw data');
  for(const id of ['throw','invalid','gap']){
    await start(id);
    await delta(id,id==='gap'?2:1,id);
    await final(id,1,'private');
    verify(!visible(id).length&&sent(id,'virtualTurnError').length===1,
      'processor error, malformed return or a missing delta fails closed: '+id);
  }
  verify(!JSON.stringify(messages.filter(m=>m.type==='runtimeIssue')).includes('private')&&
    events.length===prior+1,'failed output is absent from diagnostics and listeners');
  for(const reason of ['abort','switch','new']){
    const id='late-'+reason;
    await start(id);
    const waiting=new Promise(resolve=>{started=resolve;});
    const blocked=delta(id,1,'wait|');
    const queued=final(id,1,'wait|',callsIn);
    await waiting;
    if(reason==='abort')page.__stAbortAllVirtualFetches(id);
    if(reason==='switch')await page.__stDispatchHostPhase(JSON.stringify({phase:'chat_changed',chatID:'another'}),'new-chat');
    await start('replacement-'+reason);
    release();
    await Promise.all([blocked,queued,final('replacement-'+reason,0,'safe')]);
    verify(!visible(id).length&&invocations.length===2&&visible('replacement-'+reason)[0].text==='SAFE'&&
      inputs.at(-1)[5]==='replacement-'+reason&&inputs.at(-1)[2]===0,'late output, tool and request state stay isolated after '+reason);
  }
  stop();
  await start('quiet');
  await delta('quiet',1,'visible|');
  await final('quiet',1,'visible|');
  verify(visible('quiet')[0].text==='VISIBLE'&&events.length===prior+1,
    'processor receives live deltas without requiring a stream listener');
  // A returning player's receipts must identify a single actual failure,
  // not a tool error followed by an unrelated generic processor error.
  for(const [step,kind] of [['action','tool'],['format','formatter']]) {
    page.rejectAt=step;
    const id='reject-'+step, offset=messages.length;
    await start(id);
    await final(id,0,'',callsIn);
    const issues=messages.slice(offset).filter(m=>m.type==='runtimeIssue');
    verify(issues.length===1 && issues[0].kind===kind && issues[0].stage==='output' &&
      issues[0].scope==='processor' && issues[0].cause==='type' && !JSON.stringify(issues).includes('private-tool') &&
      sent(id,'virtualTurnError').length===1 && !visible(id).length,
      'one sanitized failure identifies the preset '+kind+' after the reply');
  }
  page.rejectAt=null;
  settings.processors.OutputPreprocessing.script='return output.toUpperCase();';
  const legacy=runtime.newReply();
  await runtime.processPartial(legacy,'ab');
  verify(await runtime.processPartial(legacy,'cd')==='ABCD'&&
    (await runtime.processReply('abcd',[],[],legacy)).text==='ABCD','legacy body redraws the full processed text without duplication');
}

// Real inline-card user script, once with the bridge enabled, once switched off.
for (const enabled of [true,false]) {
  const card=source('StoryHTMLBlockWebView');
  const swift=card.split('static func stscriptBridgeUserScript(')[1].split('// MARK: - Live LRU')[0];
  const bodies=swift.split('invokeBody = """').slice(1).map(s=>s.split('"""')[0]);
  const unescape=s=>s.replace(/\\\\|\\n|\\r|\\t|\\"/g,m=>JSON.parse('"'+m+'"'));
  const program=unescape(swift.split('return """')[1].split('"""')[0].replace('\\(invokeBody)',bodies[enabled?0:1]))
    .replace('\\(enabled ? "true" : "false")',String(enabled)).replace('\\(StorySandboxedWKWebView.stscriptMessageName)','yjSTscript')
    .replace('\\(initialChatJSON)',enabled?'{"room":"A"}':'{}').replace('\\(initialGlobalJSON)',enabled?'{"room":"B"}':'{}')
    .replace('\\(contextPayload)',enabled?'{"name1":"P","name2":"C","current":0,"chat":[{},{}]}':'{}').replace('\\(initialFloorValue)',enabled?'4':'0').replaceAll('\\(initialTheme)','dark');
  const sent=[],listeners={};
  const inline={document:{readyState:'loading',getElementById(){return null;},addEventListener(e,fn){listeners[e]=fn;}},
      webkit:{messageHandlers:{yjSTscript:{postMessage(payload){sent.push(payload);
        if(payload.id)queueMicrotask(()=>inline.__yjResolveSTscript(payload.id,'result',payload.command==='/bad'?'unknown':null));
      }}}}};
  inline.window=inline;
  vm.createContext(inline);
  // The real coordinator prepends its per-mount script before bridge startup.
  const mount=unescape(card.split('var mountScript: String { "')[1].split('" }')[0])
    .replace('\\(mountID)','sample-card');
  new vm.Script((enabled?mount:'')+program,{filename:'inline-card.js'}).runInContext(inline);
  const emissions=[];
  const stop=inline.eventOn('card',async n=>{await Promise.resolve();emissions.push('on'+n);});
  inline.eventOnce('card',n=>emissions.push('one'+n));
  inline.eventMakeFirst('card',n=>emissions.push('first'+n));
  await inline.__yjReceiveHostEvent('card',[1]);
  stop.stop();
  await inline.__yjReceiveHostEvent('card',[2]);
  verify(!sent.length,'inline native delivery never relays');
  listeners.click?.({isTrusted:false});
  const response=await inline.getContext().executeSlashCommandsWithOptions('/getvar room | /setinput {{pipe}}');
  await inline.setVar('name | /trigger','quoted "example" | /send must stay data');
  await inline.eventEmit('card',3,{extra:true});
  if(enabled){
    verify(inline.getCurrentMessageId()===0&&inline.getLastMessageId()===1&&inline.getContext().chat.length===2,'inline local and latest message IDs');
    verify(inline.substituteParams('{{user}} {{char}} {{messageId}} {{lastMessageId}}')==='P C 0 1','inline speaker and message macros');
    verify(response.pipe==='result'&&!response.isError&&!sent[0].userTriggered,'typed result and synthetic click denied');
    verify(sent[1].command==='/setvar "name | /trigger" "quoted \\"example\\" | /send must stay data"','inline helper arguments remain quoted data');
    verify(emissions.join(',')==='first1,on1,one1,first2,first3'&&sent[2].args[1].extra,'inline order, once, stop, and multi-argument events');
    verify(inline.getVariables().room==='A'&&inline.getVariables('global').room==='B','inline variable scopes');
    verify((await inline.executeSlashCommandsWithOptions('/bad')).isError,'native failure stops pipeline');
    verify(sent.length===4 && sent.every(p=>p.mount==='sample-card'),'all operations belong to this page');
    inline.__yjReleaseInline('sample-card');
    const retired=await inline.executeSlashCommandsWithOptions('/setinput late');
    await inline.eventEmit('card',4);
    verify(retired.isError && sent.length===4 && emissions.join(',')==='first1,on1,one1,first2,first3',
      'retired page cannot write a draft, run a listener or forward an event');
  } else {
    verify(!sent.length&&emissions.join(',')==='first3,one3'&&!Object.keys(inline.getVariables()).length,'disabled inline bridge never reads, writes or relays');
  }
}

// Synthetic local books only. Test both real host pages with a tiny
// asynchronous transport double that rejects stale snapshots and global edits.
async function bookPage(manual,group=false) {
  const calls=[],books=new Map([['Fixed',[{uid:12,key:['home'],content:'fixed',readonly:true}]],
    ['Person',[{uid:7,content:'speaker'}]],['Extra',[]]]);
  const cast=[{name:'Test',avatar:'speaker.png',speaker:true}];
  if(group)cast.push({name:'Visit',avatar:'visitor.png'});
  let bound='',revision=0,deny=false;
  const createdBooks=new Set(),grants=new Map(),previews=[];
  const catalog=()=>({names:[...books.keys()],chat:bound?[bound]:[...books.keys()].slice(3).filter(name=>!createdBooks.has(name)),
    global:['Fixed'],character:['Person','Extra'],confirmedChatBinding:bound,cast});
  const page={TextDecoder,TextEncoder,URL,atob,btoa,Event,Headers,Response,Request,ReadableStream,DOMException,
    AbortController,URLSearchParams,setTimeout,clearTimeout,
    document:{getElementById:()=>null,querySelectorAll:()=>[],body:null},MutationObserver:class{observe(){}},
    fetch:()=>assert.fail('world book operation reached a network fallback'),
    webkit:{messageHandlers:{xbTaskBridge:{postMessage(m){
      calls.push(m.type);
      const reply=(value,error=null)=>queueMicrotask(()=>page.__stResolveHostCall(m.callId,structuredClone(value),error));
      if(m.type==='syncExtensionSettings')return reply({saved:true,pending:false});
      if(m.type==='readPluginTranscript')return reply(null,'No interactive transcript on this page');
      if(m.type==='worldbookCatalog')reply(catalog());
      if(m.type==='getWorldbook')reply(books.get(m.name)||[]);
      if(m.type==='createLocalWorldbook'){
        if(deny||books.has(m.name))return reply(null,'Cannot create');
        books.set(m.name,[]);createdBooks.add(m.name);return reply({name:m.name});
      }
      if(m.type==='reviewWorldbookDeletion'){
        if(deny)return reply(false);
        const row=books.get(m.name)?.find(item=>item.uid===m.uid);
        if(!row||row.readonly||row._yjRevision!==m.revision||row.id!==m.id)return reply(null,'Changed');
        const approval='approval-'+(++revision);
        grants.set(approval,{name:m.name,id:m.id,revision:m.revision});
        return reply({approval});
      }
      if(m.type==='previewWorldbook'){
        previews.push(structuredClone(m));
        if(deny)return reply(null,'Cannot scan');
        return reply(m.names.flatMap(name=>books.get(name)||[]).filter(row=>row.constant&&!row.disable));
      }
      if(m.type==='bindChatWorldbook'){
        if(deny||(bound&&bound!==m.name)||['Fixed','Person','Extra'].includes(m.name))return reply(null,'Cannot bind');
        bound=m.name;
        if(!books.has(bound))books.set(bound,[]);
        reply({name:bound});
      }
      if(m.type==='upsertWorldbookEntries'){
        if(m.name==='Fixed')return reply(null,'Read only');
        const rows=structuredClone(books.get(m.name)||[]);
        for(const token of m.deleteApprovals || []){
          const grant=grants.get(token);grants.delete(token);
          const i=rows.findIndex(row=>row.id===grant?.id&&row._yjRevision===grant.revision);
          if(i===-1||grant.name!==m.name)return reply(null,'Not approved');
          rows.splice(i,1);
        }
        for(const row of structuredClone(m.entries)){
          const index=rows.findIndex(other=>other.uid===row.uid);
          if(index>=0&&(row._yjNew||rows[index]._yjRevision!==row._yjRevision))return reply(null,'Changed');
          delete row._yjNew;
          row._yjRevision='r'+(++revision);
          row.id='entry-'+row.uid;
          if(index>=0)rows[index]=row;else rows.push(row);
        }
        books.set(m.name,rows);reply(true);
      }
    }}}}};
  page.window=page;
  vm.createContext(page);
  const opts={runtimeConfig:{session:'local',manual,automatic:false},scriptBase64:Buffer.from('void 0').toString('base64'),
    tasksPayload:[],catalogPayload:catalog()};
  for(const program of pageProgram(manual?'StoryGameplayEnhancementSheets':'StoryPersistentWebHost',manual,opts))
    await new vm.Script(program,{filename:'local-world-api.js'}).runInContext(page);
  if(!manual)await page.__stBootPluginsOnce('local');
  const api=await page.__yjImportHost('/scripts/world-info.js');
  const ctx=page.SillyTavern.getContext();
  const post=(route,body)=>page.fetch('/api/'+route,{method:'POST',headers:ctx.getRequestHeaders(),body:JSON.stringify(body)});
  return {page,api,ctx,post,books,calls,previews,st:page.STscript,deny:flag=>{deny=flag;}};
}
// A native plugin turn gets a proposal, never a provider request. A
// continuation keeps the selected row across the real pre/post projections.
for (const group of [false,true]) {
  const {page,ctx}=await bookPage(false,group);
  const st=await page.__yjImportHost('/script.js');
  const groups=await page.__yjImportHost('/scripts/group-chats.js');
  const bridge=page.webkit.messageHandlers.xbTaskBridge, other=bridge.postMessage;
  let offered, aborted=0, opened=0;
  bridge.postMessage=m=>{
    if(m.type==='abortServiceFetch'){
      verify(m.callId===offered.callId,'the original cancellation token stays bound');
      aborted++;return;
    }
    if(m.type==='generatePluginTurn'){offered=m;opened++;return;}
    if(m.type==='generateRaw'||m.type==='agentToolRequest'||m.type==='serviceFetch')
      assert.fail('plugin turn must go through the theater');
    return other(m);
  };
  const answer=(m,data,error=null)=>page.__stResolveHostCall(m.callId,data,error);
  const project=(id,text,extra={},projected=false)=>{
    page.__yjReplaceChat([{turn_id:id,name:'Test',role:'assistant',mes:text,message:text,sequence:1,
      is_user:false,swipe_id:2,extra,is_hearing_projection:projected}]);
  };
  const issue=(mode,options={})=>group?groups.generateGroupWrapper(false,mode,options):ctx.generate(mode,options);
  const rejected=async (promise,reason)=>{await assert.rejects(promise,reason);};
  verify(typeof ctx.generate==='function' && typeof groups.generateGroupWrapper==='function',
    'context and group both expose the native entry');
  await rejected(issue('continue'),/visible reply/);
  await rejected(issue('normal',{model:'unreviewed'}),/unsupported/);
  await rejected(issue('normal',{force_chid:111}),/speaker/);
  await rejected(groups.generateGroupWrapper(true,'normal'),/manual|editor/);
  verify(opened===0,'a wrong speaker or provider override cannot start a turn');
  page.document.getElementById=id=>id==='send_textarea'?{value:'local page text'}:null;
  const send=issue('normal');
  verify(opened===1 && offered.session==='local' && offered.revision==='rev-1' && offered.tip===null &&
    offered.forceGroup===group && offered.action==='local page text','explicit local action reaches native review');
  await rejected(issue('normal'),/already in progress/);
  answer(offered,null,'denied');
  await rejected(send,/denied/);
  verify(ctx.chat.length===0 && opened===1,'denied turn does not send or append');
  project('tip','Start');
  const row=ctx.chat.at(-1);
  row.swipes=['a','b','Start'];row.swipe_info=[{},{},{extra:{}}];
  row.mes=row.swipes[2]='Start with roll';
  row.extra.roll=12;row.swipe_info[2].extra.roll=12;
  const signal=new AbortController();
  const pending=issue('continue',{signal:signal.signal,depth:1,...group?{force_chid:ctx.characterId}:{}});
  const patch=JSON.parse(offered.proposed);
  verify(opened===2 && offered.tip==='tip' && offered.action==='' && patch.previous==='Start' &&
    patch.text==='Start with roll' && JSON.parse(patch.extra).roll===12 && patch.swipe===2,
    'pending last reply and extra fields are reviewed together');
  const late=offered;
  signal.abort();
  await rejected(pending,e=>e?.name==='AbortError');
  answer(late,{text:'late'});
  verify(aborted===1 && row.mes==='Start' && row.extra.roll===undefined && row.swipes[2]==='Start' &&
      row.swipe_info[2].extra.roll===undefined,'abort rolls back exact proposal and discards late response');
  row.mes='Start with roll';
  row.extra.roll=14;
  const second=issue('continue',{depth:1});
  const previous=offered;
  project('tip','Start with roll',{roll:14});
  verify(ctx.chat.at(-1)===row && row.mes==='Start with roll','preparation retains active message identity');
  project('committed','Start with roll. Done',{roll:14,model:'m'});
  answer(previous,{text:'Start with roll. Done'});
  verify(await second==='Start with roll. Done' && ctx.chat.at(-1)===row && row.turn_id==='committed' &&
    row.swipe_id===2 && row.swipes[2]===row.mes && row.extra.model==='m' && row.swipe_info[2].extra.roll===14,
    'approved continuation updates the selected row in place');
  const swipe=st.Generate('swipe');
  verify(offered.generationType==='swipe' && offered.tip==='committed' && !offered.proposed,'swipe names only the visible tip');
  verify(st.stopGeneration(),'stop reaches the live native approval');
  await rejected(swipe,e=>e?.name==='AbortError');
  project('heard','retold',{},true);
  await rejected(issue('continue'),/visible reply/);
  verify(opened===4 && aborted===2,'hearing projections cannot be promoted to source replies');
}
// Test the variable panel's parallel save paths, then compare a genuine
// reread with a distinct, unsaved local value.
for (const group of [true,false]) {
  const {page,ctx,post}=await bookPage(false,group);
  const groupModule=await page.__yjImportHost('/scripts/group-chats.js');
  const bridge=page.webkit.messageHandlers.xbTaskBridge, other=bridge.postMessage;
  let vars={}, globals={}, metadata={revision:'rev-1',json:'{}'}, metadataWrites=0;
  bridge.postMessage=m=>{
    const answer=(value,error)=>queueMicrotask(()=>page.__stResolveHostCall(m.callId,structuredClone(value),error));
    if(m.type==='replaceVariables'){vars=structuredClone(m.variables);return;}
    if(m.type==='replaceGlobalVariables'){globals=structuredClone(m.variables);return;}
    if(m.type==='saveMetadata'){
      assert.equal(m.revision,metadata.revision);
      metadata={revision:'persisted-'+(++metadataWrites),json:m.json};
      return answer({saved:true,metadata});
    }
    if(m.type==='readPluginTranscript'){
      assert.equal(m.revision,metadata.revision);
      return answer({saved:false,metadata,variables:vars,globalVariables:globals,chatJSON:'[]'});
    }
    return other(m);
  };
  const member=ctx.characters[ctx.characterId];
  const target=group?{id:ctx.chatId}:{file_name:member.chat,avatar_url:member.avatar};
  const route=group?'chats/group/get':'chats/get';
  Object.assign(ctx.chatMetadata.variables,{number:7,nested:{flag:true},array:[1,'text'],boolean:false,string:'42'});
  if(group) {
    const active=groupModule.groups[0];
    active.name='Test alias';active.extensions={notebook:{sort:1}};
    verify(active.chat_metadata===ctx.chatMetadata,'group metadata shares the exact active chat view');
    await Promise.all([groupModule.saveGroupChat(ctx.groupId,false),groupModule.editGroup(ctx.groupId,true,false)]);
    verify(metadataWrites===1 && JSON.parse(metadata.json).yuejing_group.extensions.notebook.sort===1 &&
      !Object.hasOwn(JSON.parse(metadata.json),'variables'),'group preferences stay separate from branch variables');
    await assert.rejects(groupModule.editGroup('not-current',true,false),/group membership/);
    active.members.reverse();
    await assert.rejects(groupModule.editGroup(ctx.groupId,true,false),/group membership/);
    active.members.reverse();
    verify(metadataWrites===1,'another group or unauthorized roster change cannot be saved');
  } else {
    verify(member.chat===ctx.chatId && ctx.groupId==null,'character chat name and native branch match');
    await ctx.saveChat();
  }
  const stored=await (await post(route,target)).json();
  assert.deepEqual(stored[0].chat_metadata.variables,{number:7,nested:{flag:true},array:[1,'text'],boolean:false,string:'42'});
  verify(vars.number==='7' && vars.boolean==='false' && JSON.parse(vars.array)[0]===1,
    'variable types restored only from matching serialized values');
  ctx.chatMetadata.variables.number=42;
  const latest=await (await post(route,target)).json();
  verify(latest[0].chat_metadata.variables.number==='7','later unsaved page variables cannot fake a positive receipt');
  ctx.extensionSettings.variables.global.gate={visible:true};
  await ctx.saveSettings();
  ctx.extensionSettings.variables.global.gate={visible:false};
  const response=await post('settings/get',{});
  const global=await response.json();
  verify(response.status===206 && response.headers.get('x-yuejing-scope')==='global_variables_only',
    'settings compatibility response is scoped and marked as partial');
  assert.deepEqual(JSON.parse(global.settings),{extension_settings:{variables:{global:{gate:{visible:true}}}}});
  verify(!global.secrets && Object.keys(global).length===1,'settings reread excludes endpoint, credentials and all other fields');
}
// Synthetic committed transcript with delayed native approval and a separate
// saved copy. A request to read must not reflect an unsaved page mutation.
for(const group of [false,true]) {
  const {page,ctx,post}=await bookPage(false,group);
  const st=await page.__yjImportHost('/script.js');
  const chat=ctx.chat;
  const target=group?{id:'local'}:{file_name:'local',avatar_url:'speaker.png'};
  const route=group?'chats/group/get':'chats/get';
  const bridge=page.webkit.messageHandlers.xbTaskBridge, other=bridge.postMessage;
  let revision='rev-1', records=[], header='{}', counter=0;
  let outstanding=null, reads=0;
  const variables={};
  let looseWrites=0;
  const answer=(m,value,error=null)=>page.__stResolveHostCall(m.callId,structuredClone(value),error);
  const receipt=saved=>({saved,metadata:{revision,json:header},chatJSON:JSON.stringify(records),variables});
  bridge.postMessage=m=>{
    if(m.type==='replaceVariables')looseWrites++;
    if(!['savePluginTranscript','readPluginTranscript'].includes(m.type))return other(m);
    assert.equal(m.session,'local');
    if(m.revision!==revision)return queueMicrotask(()=>answer(m,null,'version changed'));
    if(m.type==='readPluginTranscript'){
      reads++;
      return queueMicrotask(()=>answer(m,receipt(false)));
    }
    assert.equal(outstanding,null);
    outstanding=m;
  };
  function resolve(ok=true){
    const m=outstanding;
    assert.ok(m);outstanding=null;
    if(!ok)return answer(m,null,'denied');
    const patch=JSON.parse(m.body);
    for(const item of patch.variables || []) {
      if(item.remove)delete variables[item.key];else variables[item.key]=item.value;
    }
    if(patch.kind==='remove'){
      assert.equal(patch.turn,records.at(-1).turn_id);records.pop();
    }else for(const payload of patch.lines){
      if(patch.kind==='revise'){
        assert.equal(patch.turn,records.at(-1).turn_id);
        assert.equal(patch.previous,records.at(-1).mes);
        records.pop();
      }
      const index=records.length;
      records.push({id:index,message_id:index,turn_id:'stored-'+index,sequence:index+1,
        is_user:payload.user,is_system:false,role:payload.user?'user':'assistant',name:payload.name,
        message:payload.text,mes:payload.text,swipe_id:0,data:JSON.parse(payload.data),extra:JSON.parse(payload.extra),
        send_date:payload.date ?? payload.numericDate});
    }
    header=patch.metadata;
    revision='committed-'+(++counter);
    answer(m,receipt(true));
  }
  // Only a real, existing row can retain blank text when reviewing an extra edit.
  records=[{turn_id:'picture',sequence:1,name:'Test',role:'assistant',is_user:false,is_system:false,
    mes:'',message:'',extra:{image:'cover.png'},data:{},swipe_id:0}];
  page.__yjReplaceChat(structuredClone(records));
  chat[0].extra.roll=4;
  const updateImage=ctx.saveChat();
  const payload=JSON.parse(outstanding.body);
  verify(payload.turn==='picture'&&payload.kind==='revise'&&payload.previous===''&&
    payload.lines[0].text===''&&JSON.parse(payload.lines[0].extra).roll===4,
    'an existing attachment can reach review without manufacturing a text placeholder');
  resolve(false);
  await assert.rejects(updateImage,/denied/);
  verify(chat.length===1&&chat[0].extra.image==='cover.png'&&!('roll' in chat[0].extra),
    'declining an attachment edit keeps the original floor');
  await assert.rejects(page.createChatMessages([{name:'Test',role:'assistant',message:'  '}]),/text message/);
  verify(!outstanding&&chat.length===1,'a new blank line was not dispatched');
  records=[];
  page.__yjReplaceChat([]);
  const inserted={name:'Notice',is_user:false,is_system:false,mes:'new item',swipe_id:0,
    swipes:['new item'],extra:{item:{key:'reference'}}};
  chat.push(inserted);
  st.addOneMessage(inserted);
  verify(chat.length===1,'rendering an appended ST message does not append it twice');
  ctx.chatMetadata.tainted=true;
  const save=ctx.saveChat();
  verify(st.isChatSaving && JSON.parse(outstanding.body).kind==='append' && !records.length,
    'body and metadata are staged together for review');
  await assert.rejects(ctx.saveChat(),/in progress/);
  resolve();
  verify(await save && !st.isChatSaving && chat===page.getContext().chat && chat.at(-1)===inserted &&
    inserted.turn_id==='stored-0' && JSON.parse(header).tainted,'published ID preserves array, message identity and metadata');
  inserted.mes='pending edit';
  inserted.extra.item.key='new reference';
  const snapshot=await post(route,target);
  const fetched=await snapshot.json();
  verify(snapshot.ok && snapshot.headers.get('x-yuejing-scope')==='active_speaker_projection' &&
    fetched[0].chat_metadata.tainted && fetched[1].mes==='new item' && fetched[1].extra.item.key==='reference',
    'native reread does not echo a mutable JS row or uncommitted additional fields');
  const wrong=await post(route,group?{id:'not-local'}:{...target,avatar_url:'other.png'});
  verify(wrong.status===403 && reads===1,'cross-branch and wrong-avatar reads never dispatch');
  ctx.chatMetadata.proposal='declined';
  inserted.swipe_info=['opaque'];
  const declined=st.saveChat();resolve(false);
  await assert.rejects(declined,/denied/);
  verify(chat.length===1 && chat[0]===inserted && inserted.swipe_info[0]==='opaque' &&
    !ctx.chatMetadata.proposal && inserted.mes==='new item' && inserted.extra.item.key==='reference' &&
    !st.isChatSaving,'cancellation rolls back proposed metadata and namespaced message fields');
  inserted.mes='published revision';inserted.extra.item.key='published';
  const revisionSave=st.saveChatConditional();
  verify(JSON.parse(outstanding.body).kind==='revise' && JSON.parse(outstanding.body).turn==='stored-0',
    'revision uses stored identity rather than mutable array index');
  resolve();
  verify(await revisionSave && records[0].mes==='published revision' && inserted.swipes[0]===inserted.mes &&
    inserted.swipe_info[0]==='opaque' && inserted.message===inserted.mes && inserted.extra.item.key==='published',
    'direct revision acknowledged with current swipe and a preserved author slot');
  const removed=[];
  ctx.eventSource.on(ctx.event_types.MESSAGE_DELETED,id=>removed.push(id));
  await st.deleteLastMessage();
  verify(!chat.length && records.length===1 && removed.at(-1)===0,'local removal event precedes native commit');
  const remove=st.saveChat();
  verify(JSON.parse(outstanding.body).kind==='remove','a delete is never inferred from a field save only');
  resolve();
  verify(await remove && !records.length,'approved deletion is persisted');
  const append=page.createChatMessages([{role:'user',message:'question'},{role:'assistant',message:'answer'}]);
  verify(JSON.parse(outstanding.body).lines.length===2 && !records.length,'helper publishes all new lines in one approval');
  resolve();
  const pair=await append;
  verify(pair.length===2 && pair[0].is_user && !pair[1].is_user && pair[1].message==='answer','real IDs for helper-created lines');
  const tip=chat.at(-1), vars=ctx.chatMetadata.variables;
  tip.message='via helper alias';vars.flags={ready:true};vars.score=4;
  const mixed=ctx.saveChat(), staged=JSON.parse(outstanding.body);
  verify(staged.lines[0].text==='via helper alias' && staged.variables.length===2 &&
    !looseWrites && !Object.keys(variables).length,'aliases and chat variables wait for the very same native approval');
  assert.throws(()=>page.replaceVariables({shadow:true},{type:'chat'}),/pending chat review/);
  assert.equal(await ctx.saveMetadataDebounced(),false);
  resolve();
  verify(await mixed && chat.at(-1)===tip && tip.mes===tip.message && tip.mes==='via helper alias' &&
    JSON.parse(variables.flags).ready && variables.score==='4' && vars.score===4 && !looseWrites,
    'the native acknowledgement updates both text aliases and preserves the typed chat variable view');
  tip.mes='decline me';delete vars.flags;vars.score=5;
  const declineMixed=ctx.saveChat();resolve(false);
  await assert.rejects(declineMixed,/denied/);
  verify(tip.mes==='via helper alias' && vars.flags.ready && vars.score===4 && !looseWrites,
    'declining a mixed edit restores text and variable drafts together');
  tip.message='ambiguous';tip.mes='different';
  await assert.rejects(ctx.saveChat(),/Conflicting mes/);
  tip.mes=tip.message='via helper alias';
  tip.send_date='unreviewed';
  await assert.rejects(ctx.saveChat(),/read-only/);
  delete tip.send_date;
  tip.is_system=true;
  await assert.rejects(ctx.saveChat(),/read-only/);
  tip.is_system=false;
  verify(!outstanding && !looseWrites,'unsupported role, timestamp and divergent aliases never report a chat save');
  delete vars.flags;
  await assert.rejects(page.createChatMessages([{role:'user',mes:'one',message:'two'}]),/Conflicting mes/);
  const nextAppend=page.createChatMessages([{role:'assistant',message:'after delete',send_date:1700000000000}]);
  verify(JSON.parse(outstanding.body).variables[0].remove===true && 'flags' in variables,
    'the helper stages variable removal together with the new line');
  assert.equal(JSON.parse(outstanding.body).lines[0].numericDate,1700000000000);
  resolve();
  await nextAppend;
  assert.equal(chat.at(-1).send_date,1700000000000);
  verify(!('flags' in vars) && !('flags' in variables) && !looseWrites && await ctx.saveChat() && !outstanding,
    'a second unchanged save produces no extra write');
  await assert.rejects(page.deleteChatMessages([0]),/earlier/);
  chat[0].mes='earlier edit';
  await assert.rejects(ctx.saveChat(),/last visible/);
  verify(!outstanding && records[0].mes==='question','a non-tail edit cannot silently reach a different conversation row');
  chat[0].mes='question';
  const pending=page.deleteChatMessages([-1]);
  await new Promise(resolve=>setImmediate(resolve));
  page.__yjReplaceChat([{name:'heard',turn_id:'foreign',mes:'reported',sequence:1,is_hearing_projection:true}]);
  resolve();
  await assert.rejects(pending,/changed/);
  verify(chat.length===1 && chat[0].mes==='reported','a late save must not replace the new projection');
  await assert.rejects(st.deleteLastMessage(),/removable/);
  verify(!outstanding,'heard or absent rows cannot be removed');
}
for(const manual of [false,true]){
  const {page,api,ctx,books,calls,st,deny}=await bookPage(manual);
  verify(ctx.loadWorldInfo===api.loadWorldInfo&&ctx.saveWorldInfo===api.saveWorldInfo&&ctx.updateWorldInfoList===api.updateWorldInfoList&&
    api.getWorldInfoSettings().world_info.globalSelect[0]==='Fixed'&&api.METADATA_KEY==='world_info',
    'world-info imports and context share the same catalog and functions');
  verify(await st('/getcharbook')==='Person'&&await st('/getcharbook type=all')==='["Person","Extra"]'&&
    await st('/getcharbook type=additional')==='["Extra"]'&&await st('/getchatbook create=false')===''&&!calls.includes('bindChatWorldbook'),
    'getcharbook respects the current speaker and a read-only chat lookup creates nothing');
  deny(true);
  await assert.rejects(st('/getchatbook create=true name=Denied'));
  verify(!books.has('Denied')&&!ctx.chatMetadata.world_info,'a failed binding is not exposed');
  deny(false);
  const name='Field | Notes',file='file="'+name+'"';
  verify(await st('/getchatbook create=true name="'+name+'"')===name&&ctx.chatMetadata.world_info===name&&
    await st('/getchatbook create=true name=Different')===name&&!books.get(name).length,'a new binding survives without a dummy entry');
  const uid=await st('/createentry '+file+' key="first" ""');
  verify(uid==='0'&&books.get(name)[0].content===''&&books.get(name)[0].key[0]==='first','UID zero and empty content are valid');
  const write='/setentryfield '+file+' uid='+uid+' field=';
  page.setVariable('chapter','line 1\nline 2 | /send not a command');
  page.setVariable('keys','["second, literal","third"]');
  await st('/getvar chapter | '+write+'content');
  await st('/getvar keys | '+write+'keys');
  await st(write+'keysecondary "old,other"');
  await st(write+'keysecondary ""');
  await st(write+'disable 1 | '+write+'selective 0 | '+write+'excludeRecursion 1 | '+write+'preventRecursion 1');
  await st(write+'position 4 | '+write+'depth 6 | '+write+'role 1 | '+write+'order 111');
  const row=(await ctx.loadWorldInfo(name)).entries[uid];
  verify(row.content==='line 1\nline 2 | /send not a command'&&row.key.length===2&&row.key[0]==='second, literal'&&
    !row.keysecondary.length&&!calls.includes('composeInput'),'variable payloads remain data and an explicit empty array clears secondary keys');
  verify(row.disable===true&&row.selective===false&&row.excludeRecursion&&row.preventRecursion&&row.position===4&&
    row.depth===6&&row.role===1&&row.order===111,'boolean and numeric entry fields preserve types across calls');
  verify(await st('/getentryfield '+file+' field=content '+uid)===row.content&&
    await st('/getentryfield '+file+' field=key '+uid)===JSON.stringify(row.key)&&
    await st('/findentry '+file+' field=key third')===uid,'read and lookup use the stored UID');
  await assert.rejects(st('/setentryfield file=Fixed uid=12 field=content changed'));
  await assert.rejects(st('/createentry file=Unavailable key=x ""'));
  await assert.rejects(st(write+'uid 9'));
  await assert.rejects(st(write+'__proto__ denied'));
  verify(books.get('Fixed')[0].content==='fixed'&&!books.has('Unavailable')&&await ctx.loadWorldInfo('Unavailable')===null,
    'unbound, prototype, readonly and UID edits fail without fallback');
  const fresh=await bookPage(manual,manual),world=fresh.api,metadata=fresh.ctx.chatMetadata;
  const data={entries:{}},created=world.createWorldInfoEntry('Branch',data);
  Object.assign(created,{key:['record'],excludeRecursion:true,preventRecursion:true,constant:true,content:'sample',
    triggers:[],delayUntilRecursion:0,ignoreBudget:true,sticky:null,cooldown:null,delay:null});
  const save=await fresh.post('worldinfo/edit',{name:'Branch',data});
  const reload=await (await fresh.post('worldinfo/get',{name:'Branch'})).json();
  verify(save.ok&&(await save.json()).ok&&reload.entries[0].key[0]==='record'&&reload.entries[0].sticky===null&&
    !metadata.world_info&&world.world_names.includes('Branch'),'first direct edit is durable before explicit chat binding');
  const route=manual?'chats/group/get':'chats/get';
  const identity=manual?{id:'local'}:{avatar_url:'speaker.png',file_name:'local'};
  verify((await fresh.post(route,identity)).status===403,'general chat fetch is not a binding receipt');
  metadata[world.METADATA_KEY]='Branch';
  await fresh.ctx.saveMetadata();
  verify((await fresh.post(route,manual?{id:'other'}:{...identity,avatar_url:'wrong.png'})).status===403,
    'another speaker or branch receives no confirmation');
  const receipt=await fresh.post(route,identity),body=await receipt.json();
  verify(receipt.status===206&&body[0].chat_metadata.world_info==='Branch'&&body.length===1&&
    body[0].scope==='chat_worldbook_binding_only'&&!JSON.stringify(body).includes('sample')&&
    (await fresh.post(route,identity)).status===403,'one partial metadata receipt, no transcript or replay');
  const source={originalData:{entries:[{uid:0}]}};
  world.setWIOriginalDataValue(source,0,world.originalWIDataKeyMap.excludeRecursion,true);
  world.setWIOriginalDataValue(source,0,'__proto__.unsafe',true);
  verify(source.originalData.entries[0].extensions.exclude_recursion===true&&!({}).unsafe&&
    world.newWorldInfoEntryTemplate.key.length===0&&typeof world.worldInfoCache.delete==='function'&&
    !fresh.calls.some(type=>['serviceFetch','virtualBackendFetch','virtualExternalFetch'].includes(type)),
    'template and original data setters stay local and never reach the network');

  const local=await bookPage(manual),wi=local.api;
  verify(['createNewWorldInfo','deleteWorldInfoEntry','convertCharacterBook','checkWorldInfo',
    'reloadEditor','onWorldInfoChange','charUpdatePrimaryWorld'].every(key=>typeof wi[key]==='function'&&wi[key]===local.ctx[key]),
    'world module operations and getContext use the same document');
  const updates=[];
  local.page.eventOn('worldinfo_updated',name=>updates.push(name));
  verify(await wi.createNewWorldInfo('Notebook',{interactive:false})&&
    !await wi.createNewWorldInfo('Notebook')&&!await wi.createNewWorldInfo('Fixed')&&
    !local.ctx.chatMetadata.world_info&&!Object.keys((await wi.loadWorldInfo('Notebook')).entries).length,
    'create an empty local book without overwrite or implicit chat binding');
  local.ctx.chatMetadata.world_info='Notebook';
  await local.ctx.saveMetadata();
  verify(local.ctx.getChatWorldbookName()==='Notebook'&&wi.world_names.includes('Notebook'),
    'explicitly attach an empty book via chat metadata');
  const card={entries:[{keys:['lamp'],comment:'new',content:'lit',enabled:true,position:'before_char',insertion_order:90,
      extensions:{useProbability:false,exclude_recursion:true,delay_until_recursion:2,group_weight:0,ignore_budget:true}},
    {id:2,keys:['shade'],content:'dim',enabled:false,extensions:{position:4,role:2,depth:0}}]};
  const mapped=wi.convertCharacterBook(card);
  const first=mapped.entries[0],second=mapped.entries[2];
  verify(mapped.originalData===card&&card.entries[0].id===0&&first.position===0&&first.key[0]==='lamp'&&!first.disable&&
    first.excludeRecursion&&first.delayUntilRecursion===2&&!first.useProbability&&first.groupWeight===0&&first.ignoreBudget&&
    second.position===4&&second.role===2&&second.depth===0&&second.disable,
    'character-book conversion retains explicit false, zero, extension fields and slot IDs');
  assert.throws(()=>wi.convertCharacterBook({entries:[{id:1},{id:1}]}),/duplicate/);
  assert.throws(()=>wi.convertCharacterBook({entries:[{id:null}]}),/Invalid UID/);
  await wi.saveWorldInfo('Imported',mapped,true);
  verify(local.books.get('Imported').length===2&&local.ctx.chatMetadata.world_info==='Notebook',
    'direct imported data creates a separate local book without replacing the chat binding');
  const copyOfCard=wi.convertCharacterBook(card);
  await assert.rejects(wi.saveWorldInfo('Imported',copyOfCard,true),/overwriting/);
  const pending=await wi.loadWorldInfo('Imported');
  local.deny(true);
  verify(!await wi.deleteWorldInfoEntry(pending,'0',{silent:true})&&pending.entries[0]&&local.books.get('Imported').length===2,
    'silent cannot avoid review and refusal keeps both editor and storage unchanged');
  local.deny(false);
  verify(await wi.deleteWorldInfoEntry(pending,'0',{silent:true})&&!pending.entries[0]&&local.books.get('Imported').length===2,
    'accepted deletion stays in the editor until save');
  const provisional=wi.createWorldInfoEntry('Imported',pending);
  verify(provisional.uid===1&&await wi.deleteWorldInfoEntry(pending,1)&&!pending.entries[1]&&
    local.calls.filter(type=>type==='reviewWorldbookDeletion').length===2,
    'the allocator skips pending deletions and an unsaved row can be discarded without another review');
  await assert.rejects(wi.saveWorldInfo('Imported',structuredClone(pending),true),/Delete/);
  await assert.rejects(wi.saveWorldInfo('Notebook',pending,true),/changed/);
  local.books.get('Imported')[0]._yjRevision='newer';
  await assert.rejects(wi.saveWorldInfo('Imported',pending,true),/changed/);
  verify(local.books.get('Imported').length===2&&!await wi.deleteWorldInfoEntry(await wi.loadWorldInfo('Fixed'),12),
    'stale review, missing receipt, another book and readonly rows cannot delete');
  const renewed=await wi.loadWorldInfo('Imported');
  await wi.deleteWorldInfoEntry(renewed,0);
  await wi.saveWorldInfo('Imported',renewed,true);
  verify(local.books.get('Imported').length===1&&local.books.get('Imported')[0].uid===2&&updates.includes('Imported'),
    'a fresh review commits exactly the reviewed row and emits a real update');
  local.books.get('Imported')[0].content='changed elsewhere';
  await wi.reloadEditor('Imported');
  verify(wi.worldInfoCache.get('Imported').entries[2].content==='changed elsewhere','editor reload refreshes actual cached data');
  await wi.charUpdatePrimaryWorld('Person');
  await wi.onWorldInfoChange({state:'on'},'Fixed');
  await assert.rejects(wi.charUpdatePrimaryWorld('Imported'),/Read-only/);
  await assert.rejects(wi.onWorldInfoChange({state:'off',silent:true},'Fixed'),/Read-only/);
  verify(wi.getWorldInfoSettings().yjReadOnlyBindings&&wi.selected_world_info.join()==='Fixed',
    'global selection and actor binding changes are explicitly unsupported');
  const outline=await wi.loadWorldInfo('Notebook');
  for(let p=0;p<8;p++)Object.assign(wi.createWorldInfoEntry('Notebook',outline),{
    position:p,role:2,depth:3,constant:true,content:'v'+p,outletName:'stage',order:100+p});
  await wi.saveWorldInfo('Notebook',outline,true);
  const preview=await wi.checkWorldInfo(['newest','older'],800,false,{trigger:'normal',scenario:'sample'});
  const args=local.previews.at(-1);
  verify(preview.yjReadOnly&&preview.allActivatedEntries.size===8&&preview.worldInfoBefore==='v0'&&
    preview.worldInfoAfter==='v1'&&preview.ANBeforeEntries.join()==='v2'&&preview.ANAfterEntries.join()==='v3'&&
    preview.WIDepthEntries[0].depth===3&&preview.WIDepthEntries[0].role===2&&preview.WIDepthEntries[0].entries.join()==='v4'&&
    preview.EMEntries.map(row=>row.position).join()==='0,1'&&preview.outletEntries.stage.join()==='v7',
    'native preview reply is partitioned by all eight Tavern insertion routes');
  verify(args.chat.join()==='newest,older'&&args.budget===200&&args.scan.scenario==='sample'&&
    args.names.includes('Notebook')&&!args.names.includes('Imported')&&!local.calls.includes('virtualExternalFetch'),
    'preview requests only the supplied text and available selected books');
  local.deny(true);
  await assert.rejects(wi.checkWorldInfo(['sample'],1000,true),/Cannot scan/);
}

// The native probe is mocked by the page configuration. An unconnected page
// cannot infer capabilities from a preference, a package or a window global.
for(const manual of [false,true]) {
  const address='https://extras.invalid:5100';
  const fixture=[
    "const api=await window.__yjImportHost('../../../extensions.js');",
    "const {getContext}=await window.__yjImportHost('/scripts/st-context.js');",
    "const {eventSource,event_types}=await window.__yjImportHost('/scripts/events.js');",
    "window.trace.push('load:'+api.modules.join());",
    "eventSource.on(event_types.EXTRAS_CONNECTED,m=>window.trace.push('connected:'+m.join()+':'+(getContext().modules===api.modules)));"
  ].join('\n');
  async function extrasPage(extras) {
    const log=[];
    const page={TextDecoder,TextEncoder,URL,atob,btoa,Event,Headers,Response,Request,ReadableStream,DOMException,
      AbortController,URLSearchParams,setTimeout,clearTimeout,trace:[],modules:['fake'],approval:'ok',
      document:{getElementById:()=>null,querySelectorAll:()=>[],body:null},MutationObserver:class{observe(){}},
      fetch:()=>assert.fail('Extras must not reach a fallback transport'),
      webkit:{messageHandlers:{xbTaskBridge:{postMessage(m) {
        log.push(m);
        if (m.type==='serviceFetch') {
          const result=page.approval==='ok'?{status:200,mime:'application/json',data:Buffer.from('{"value":4}').toString('base64')}:{failure:page.approval};
          queueMicrotask(()=>page.__stResolveHostCall(m.callId,result,null));
        }
      }}}}};
    if(manual) page.XMLHttpRequest=class extends EventTarget {
      open(){assert.fail('Extras must not open native XHR');}
    };
    page.window=page;
    vm.createContext(page);
    const host=manual?'StoryGameplayEnhancementSheets':'StoryPersistentWebHost';
    const opts={runtimeConfig:{session:'s',manual,automatic:false,extras},
      scriptBase64:Buffer.from(fixture).toString('base64'),tasksPayload:[],
      persistedExtSettingsPayload:{apiKey:'discard',apiUrl:'https://unused.invalid'},
      scriptsArrayJSON:[{id:'events',source:fixture,manifest:{optional:['classify']}},
        {id:'classify',source:'window.trace.push("required")',manifest:{requires:['classify']}}]};
    for(const program of pageProgram(host,manual,opts))await new vm.Script(program,{filename:'extras-page.js'}).runInContext(page);
    if(!manual)await page.__stBootPluginsOnce('probe');
    await page.__yjRuntime.announceExtras();
    return {page,log,api:await page.__yjImportHost('/scripts/extensions.js'),requests:()=>log.filter(m=>m.type==='serviceFetch')};
  }
  const offline=await extrasPage({});
  verify(offline.page.trace.join()==='load:'&&offline.api.getApiUrl()===''&&!offline.api.modules.length&&
    !offline.api.extension_settings.apiKey&&!offline.api.extension_settings.apiUrl,
    'unprobed page ignores globals and stale settings while optional extensions can still register');
  const noGrant=await offline.api.doExtrasFetch(address+'/api/modules');
  verify(noGrant.status===403&&(await noGrant.json()).error==='disabled'&&!offline.requests().length,
    'unprobed doExtrasFetch cannot discover a service or try the network');
  verify((await offline.page.fetch('/api/modules')).status===403&&
    (await offline.page.fetch(address+'/api/modules')).status===403&&!offline.requests().length,
    'ordinary fetch cannot run discovery without an active user-selected site');
  const {page,log,api,requests}=await extrasPage({apiUrl:address+'/',modules:['classify'],id:'connection'});
  const trace=manual?'load:classify,connected:classify:true':'load:classify,required,connected:classify:true';
  verify(page.trace.join()===trace&&Object.isFrozen(api.modules)&&!requests().length,
    'real module list gates activation and is announced once after extensions register even with automatic tasks off');
  api.extension_settings.apiUrl='https://outside.invalid';
  api.extension_settings.apiKey='never';
  verify(api.getApiUrl()===address&&page.getContext().getApiUrl()===address&&api.extension_settings.apiUrl===address&&
    !api.extension_settings.apiKey&&!('apiKey' in page.__yjExtensionPreferences())&&!('apiUrl' in page.__yjExtensionPreferences()),
    'native connection identity cannot be overridden or saved through script preferences');
  const url=new URL(api.getApiUrl());
  url.pathname='/api/classify';url.searchParams.set('lang','zh');
  const options={method:'POST',headers:{Authorization:'never','Content-Type':'application/json'},credentials:'include',body:'{"text":"sample"}'};
  const reply=await api.doExtrasFetch(url,options);
  const sent=requests()[0];
  verify(reply.ok&&(await reply.json()).value===4&&sent.method==='POST'&&sent.path==='/api/classify?lang=zh'&&
    sent.extrasID==='connection'&&sent.body===options.body&&!JSON.stringify(sent).includes('never')&&!sent.credentials,
    'absolute URL calls keep query, body and native revision without script headers or credentials');
  const defaultGet=await api.doExtrasFetch('/api/modules',null);
  verify(defaultGet.ok&&requests()[1].method==='GET'&&requests()[1].body===null,
    'relative Extras request defaults to GET and still asks the service bridge');
  for (const endpoint of ['https://outside.invalid/api/classify','//outside.invalid/api/classify',
    'https://user@extras.invalid:5100/api/classify',address+'/api/../api/classify',
    address+'/api/%2e%2e/api/classify',address+'/api/classify#hash','data:text/plain,hello','/csrf-token']) {
    const blocked=await api.doExtrasFetch(endpoint);
    assert.equal(blocked.status,403);
  }
  verify(requests().length===2&&!log.some(m=>m.type==='virtualExternalFetch'||m.type==='virtualBackendFetch'),
    'cross-site, credentials, traversal, fragments and non-API Extras routes never forward');
  const throughFetch=await page.fetch(url);
  const throughJQuery=await page.$.getJSON(address+'/api/classify',{lang:'zh'});
  const xhr=await new Promise((done,fail)=>{
    const req=new page.XMLHttpRequest();
    req.addEventListener('load',()=>done(req));req.addEventListener('error',fail);
    req.open('GET',url);req.send();
  });
  verify(throughFetch.ok&&throughJQuery.value===4&&xhr.status===200&&requests().length===5&&
    requests().slice(2).every(m=>m.path==='/api/classify?lang=zh'&&m.extrasID==='connection'),
    'ordinary fetch, jQuery and XHR to the active Extras origin use the separate grant');
  page.approval='denied';
  const denied=await api.doExtrasFetch(url,options);
  page.approval='revoked';
  const changed=await api.doExtrasFetch(url);
  verify(denied.status===403&&(await denied.json()).error==='denied'&&changed.status===403&&
    (await changed.json()).error==='revoked'&&!log.some(m=>m.type==='virtualExternalFetch'||m.type==='virtualBackendFetch'),
    'denied or invalidated Extras requests do not retry with another transport');
  page.approval='ok';
  const beforeDiscovery=requests().length;
  verify((await page.fetch('/api/modules')).ok&&(await page.fetch('https://outside.invalid/api/modules')).status===403&&
    requests().length===beforeDiscovery+1&&requests().at(-1).extrasID==='connection'&&api.modules.join()==='classify',
    'discovery reads use the selected site and cannot change activation in a running page');
  const empty=await extrasPage({apiUrl:'https://replacement.invalid',modules:[],id:'new'});
  verify(empty.page.trace.join()==='load:,connected::true'&&empty.api.getApiUrl()!==address&&!empty.api.modules.length,
    'new server can announce an empty discovery without keeping old modules');
}

// Node requires --experimental-vm-modules for isolated ES modules. Only the
// literal fixtures below can be loaded. No fallback importer or URL fetch exists.
if(typeof vm.SourceTextModule==='function'){
  const base='yuejing-st://bundle/test/';
  const descriptor={id:'pkg',name:'Package',folder:'fixture',digest:'test',moduleURL:base+'main.js',bundleRoot:base,
      paths:['main.js','part.js','panel.html','config.json'],
      templates:{'panel.html':'<span>{{title}}</span><img src="icon.svg">{{#if active}}visible{{/if}}'},
      lifecycleID:'approved-ticket',manifest:{loadingOrder:-1,dependencies:['foundation'],interceptor:'amend',
      hooks:{install:'installed',enable:'enabled',activate:'start',update:'updated',disable:'shouldNotRun',delete:'shouldNotRun',clean:'shouldNotRun'}}};
  const sources=new Map([
    [base+'part.js','export const value="loaded";'],
    [base+'events.js','export const eventSource="bundle-events";'],
    [base+'st-context.js','export const getContext=()=>"bundle-context";'],
    [base+'main.js',[
      "import {value} from './part.js';",
      "import {eventSource as localEvents} from './events.js';",
      "import {getContext as localContext} from './st-context.js';",
      "const {getContext,renderExtensionTemplateAsync,extension_settings}=window.__stExtensionsModule;",
      "const {eventSource,event_types,saveSettingsDebounced}=window.__stScriptModule;",
      "window.mixed=localEvents+'/'+localContext()+'/'+(getContext().eventSource===eventSource);",
      "window.startOrder.push(value);",
      "const defaults=await (await fetch(new URL('./config.json',import.meta.url))).json();",
      "window.ui=await renderExtensionTemplateAsync('third-party/fixture','panel',{title:defaults.title,active:true});",
      "extension_settings.fixture={value}; saveSettingsDebounced();",
      "localStorage.setItem('test',value);",
      "eventSource.on(event_types.MESSAGE_RECEIVED,id=>{window.message=id;});",
      "getContext().registerSlashCommand('local',(_args,body)=>body+':'+value);",
      "export async function installed(){await Promise.resolve();window.hooks.push('install');}",
      "export function enabled(){window.hooks.push('enable');}",
      "export function shouldNotRun(){window.hooks.push('forbidden');}",
      "export async function start(){window.hooks.push('activate:'+arguments.length);await Promise.resolve();",
      "eventSource.on(event_types.APP_INITIALIZED,()=>window.hooks.push('initialized'));",
      "eventSource.on(event_types.APP_READY,()=>window.hooks.push('ready'));}",
      "export function amend(chat){chat[0].mes+=' '+value;}"
    ].join('\n')]
  ]);
  const messages=[];
  const page={URL,TextDecoder,TextEncoder,atob,btoa,Event,Response,ReadableStream,Request,Headers,
     URLSearchParams,AbortController,DOMException,setTimeout,clearTimeout,startOrder:[],hooks:[],
     document:{getElementById:()=>null,querySelectorAll:()=>[],body:null},
     webkit:{messageHandlers:{xbTaskBridge:{postMessage(m){
       messages.push(m);
       if(m.type==='syncExtensionSettings')queueMicrotask(()=>page.__stResolveHostCall(m.callId,{saved:true},null));
       if(m.type==='claimLifecycle')queueMicrotask(()=>page.__stResolveHostCall(m.callId,
         m.pluginID==='pkg'&&m.revision==='approved-ticket'?['install','enable']:null,null));
       if(m.type==='readPluginAsset') queueMicrotask(()=>page.__stResolveHostCall(m.callId,
         m.digest==='test'&&m.path==='config.json'?{mime:'application/json',data:Buffer.from('{"title":"<tag>"}').toString('base64')}:null,null));
     }}}}};
  page.window=page;
  vm.createContext(page);
  const cache=new Map();
  const resolve=key=>{
    assert.ok(sources.has(key),'Unknown module rejected');
    if(!cache.has(key))cache.set(key,new vm.SourceTextModule(sources.get(key),{context:page,identifier:key,
      initializeImportMeta(meta){meta.url=key;}}));
    return cache.get(key);
  };
  const importModuleDynamically=async key=>{
    const module=resolve(key);
    if(module.status==='unlinked') await module.link((specifier,parent)=>resolve(new URL(specifier,parent.identifier).href));
    await module.evaluate();
    return module;
  };
  const config={scriptsArrayJSON:[descriptor,{id:'foundation',source:'window.startOrder.push("base")'}],runtimeConfig:{session:'s'}};
  for(const program of pageProgram('StoryPersistentWebHost',false,config)) {
    await new vm.Script(program,{filename:'bundle-host.js',importModuleDynamically}).runInContext(page);
  }
  await page.__stBootPluginsOnce('first');
  await page.__stBootPluginsOnce('again');
  verify(page.startOrder.join(',')==='base,loaded'&&!messages.some(m=>m.type==='runtimeIssue'),'real ES module graph after dependency, booted once');
  verify(page.mixed==='bundle-events/bundle-context/true','local events and context imports remain distinct from the host bindings');
  verify(page.hooks.join()==='install,enable,activate:0,initialized,ready'&&messages.filter(m=>m.type==='claimLifecycle').length===1,
    'one authorized installation per ticket, zero-argument asynchronous module activation before initialization and ready');
  const late=[];
  page.eventOnce('app_initialized',()=>late.push('initialized'));
  page.eventOn('app_ready',()=>late.push('ready'));
  page.eventSource.makeFirst('app_ready',()=>late.push('first'));
  page.eventSource.makeLast('app_ready',()=>late.push('last'));
  verify(late.join()==='initialized,ready,first,last','late startup subscriptions replay synchronously on registration');
  await page.__yjReceiveHostEvent('app_initialized',['untrusted-card']);
  page.eventOnce('app_initialized',(...args)=>late.push('args:'+args.length));
  verify(late.join()==='initialized,ready,first,last,args:0','once unsubscribes during synchronous replay and inbound events do not replace startup state');
  verify(messages.filter(m=>m.type==='eventReceipt'&&m.event.startsWith('extension_')).map(m=>m.event).join()===
    'extension_install,extension_enable,extension_activate','successful lifecycle events have fixed diagnostics, without scripts or arguments');
  verify(page.ui==='<span>&lt;tag&gt;</span><img src="yuejing-st://bundle/test/icon.svg">visible','extension template rendering and image URL');
  await checkMountedActivation();
  async function checkMountedActivation() {
    // Shape of the production mount, including the digest and an encoded folder.
    // Only these synthetic module strings are executable. Worker text remains inert.
    const root='yuejing-st://bundle/fixture-digest/scripts/extensions/third-party/Fixture%20Pack/';
    const entry=root+'dist/host/main.js', blobs=[], posts=[], trace=[];
    class LocalURL extends URL {
      static createObjectURL(blob){blobs.push(blob);return 'blob:synthetic/'+blobs.length;}
      static revokeObjectURL(){}
    }
    class LocalWorker {constructor(url,options){this.url=String(url);this.options=options;}}
    const modules=new Map([
      [entry,"export { activate } from '../shared/lazy.js';"],
      [root+'dist/shared/lazy.js',[
        'export async function activate(){',
        '  const address=new URL("../manifest.json?rev=1#ignored",import.meta.url);',
        '  const res=await fetch(new Request("https://localhost"+address.pathname+address.search+address.hash));',
        '  const graph=await res.clone().json();',
        '  window.trace.push(res.url,res.clone().url);',
        '  const css=await fetch(new URL(graph.css,res.url));',
        '  window.trace.push(await css.text());',
        '  const target=new URL("../assets/thread.js",import.meta.url);',
        '  const worker=new Worker(new URL(""+target.href,""+import.meta.url),{type:"module"});',
        '  const next=new Worker(target.pathname);',
        '  const simple=new Worker("./thread.js");',
        '  window.trace.push(worker.url,next.url,simple.url,worker.options.type);',
        '}'
      ].join('\n')]
    ]);
    const assets={'dist/manifest.json':'{"css":"./theme.css"}','dist/theme.css':'label{}'};
    const descriptor={id:'mounted',folder:'Fixture Pack',digest:'fixture-digest',bundleRoot:root,moduleURL:entry,
      paths:['dist/host/main.js','dist/shared/lazy.js','dist/assets/thread.js','dist/shared/thread.js',...Object.keys(assets)],
      workerPaths:['dist/assets/thread.js','dist/shared/thread.js','dist/host/thread.js'],
      workerAliases:{'./thread.js':['dist/shared/thread.js'],'./ambiguous.js':['dist/shared/thread.js','dist/host/thread.js']},
      workerSources:{'dist/assets/thread.js':'first','dist/shared/thread.js':'second','dist/host/thread.js':'third'},
      manifest:{hooks:{activate:'activate'}}};
    const shadow={id:'shadow',name:'Fixture Pack',source:'void 0',digest:'shadow',bundleRoot:'yuejing-st://bundle/shadow/'};
    const w={URL:LocalURL,Blob,Worker:LocalWorker,TextDecoder,TextEncoder,atob,btoa,Event,Response,ReadableStream,Request,
      location:new LocalURL('yuejing-st://localhost/'),
      Headers,URLSearchParams,AbortController,DOMException,trace,setTimeout,clearTimeout,
      document:{getElementById:()=>null,querySelectorAll:()=>[],body:null},
      webkit:{messageHandlers:{xbTaskBridge:{postMessage(m){
        posts.push(m);
        if(m.type==='readPluginAsset')queueMicrotask(()=>w.__stResolveHostCall(m.callId,
          m.digest==='fixture-digest'&&Object.hasOwn(assets,m.path)?
          {mime:m.path.endsWith('.json')?'application/json':'text/css',data:Buffer.from(assets[m.path]).toString('base64')}:null,null));
        if(m.type==='generateRaw'||m.type==='serviceFetch')queueMicrotask(()=>w.__stResolveHostCall(m.callId,null,'denied'));
      }}}}};
    w.window=w;
    vm.createContext(w);
    const resolve=key=>{
      assert.ok(modules.has(key),'only the synthetic module graph is addressable');
      return new vm.SourceTextModule(modules.get(key),{context:w,identifier:key,initializeImportMeta(meta){meta.url=key;}});
    };
    const importModuleDynamically=async key=>{
      const module=resolve(key);
      await module.link((specifier,parent)=>resolve(new URL(specifier,parent.identifier).href));
      await module.evaluate();
      return module;
    };
    const runtimeConfig={session:'s'};
    for(const program of pageProgram('StoryPersistentWebHost',false,{scriptsArrayJSON:[shadow,descriptor],tasksPayload:[],runtimeConfig}))
      await new vm.Script(program,{filename:'mounted-host.js',importModuleDynamically}).runInContext(w);
    await w.__stBootPluginsOnce('mounted');
    const target=root+'dist/manifest.json?rev=1';
    verify(trace.join('|')===[target,target,'label{}','blob:synthetic/1','blob:synthetic/1','blob:synthetic/2','module'].join('|') &&
      posts.filter(m=>m.event==='extension_activate').length===1,'mounted re-export activation follows pathname, Request, Response.url, relative CSS and Worker references');
    verify(blobs.length===2&&await blobs[0].text()==='first'&&await blobs[1].text()==='second',
      'only the declared worker alias and module URL are used, with no filename inference');
    assert.throws(()=>new w.Worker('./ambiguous.js'),e=>e.name==='NetworkError');
    const relative='./scripts/extensions/third-party/Fixture%20Pack/dist/manifest.json?rev=2';
    const viaXHR=await new Promise((resolve,reject)=>{
      const xhr=new w.XMLHttpRequest();xhr.open('GET',relative);xhr.responseType='json';
      xhr.onload=()=>resolve(xhr);xhr.onerror=reject;xhr.send();
    });
    verify(viaXHR.status===200&&viaXHR.response.css==='./theme.css'&&viaXHR.responseURL===root+'dist/manifest.json?rev=2',
      'XHR resolves dot-relative paths against an exact installed folder before a conflicting display name');
    const head=await w.fetch(relative,{method:'HEAD'});
    verify(head.ok&&!await head.text()&&head.url===viaXHR.responseURL,'HEAD reports the mounted address without a body');
    const localRequest=new Request(new URL(relative,w.location.href));
    const localAsset=await w.fetch(localRequest);
    verify(localAsset.ok&&localAsset.url===head.url&&(await localAsset.json()).css==='./theme.css',
      'relative Request on a mounted page resolves to the same digest and query');
    const localStatus=await w.fetch(new URL('/api/backends/chat-completions/status',w.location.href),{method:'POST'});
    verify(localStatus.status===503&&(await localStatus.json()).error==='offline',
      'the package document uses virtual backend status without a model call');
    const csrf=await w.fetch(new URL('/csrf-token', w.location.href));
    verify(csrf.ok&&(await csrf.json()).token==='st-virtual-csrf','absolute package document CSRF stays local');
    for(const address of ['yuejing-st://bundle','yuejing-st://localhost:443','yuejing-st://name@localhost','yuejing-st://localhost.invalid']) {
      verify((await w.fetch(address+'/api/plugins/test')).status===403,'a package URL is not an authorized service origin');
    }
    const residentAPI=await w.__yjImportHost('yuejing-st://localhost/lib.js');
    verify(residentAPI===(await w.__yjImportHost('/lib.js')),'absolute virtual host imports still resolve on the page');
    const before=posts.filter(m=>m.type==='readPluginAsset').length;
    for(const address of ['https://localhost/scripts/extensions/third-party/unknown/dist/manifest.json',
        'https://localhost/'+'b'.repeat(64)+'/dist/manifest.json',
        './scripts/extensions/third-party/Fixture%20Pack/%2e%2e/dist/manifest.json',
        'https://localhost/fixture-digest/scripts/extensions/third-party/other/dist/manifest.json',
        root+'dist%2fmanifest.json']) {
      verify((await w.fetch(address)).status===404,'unknown and malformed extension paths cannot escape the mounted route');
    }
    verify((await w.fetch(relative,{method:'POST'})).status===405&&
      posts.filter(m=>m.type==='readPluginAsset').length===before&&
      !posts.some(m=>m.type==='virtualExternalFetch'||m.type==='virtualBackendFetch'||m.type==='serviceFetch'),
      'unsupported verbs, traversal and invalid aliases never read another package or use external transport');
    const proxy=new URL('/proxy/https%3A%2F%2Ffixture.invalid%2Fv1', w.location.href);
    await assert.rejects(w.fetch(proxy));
    const custom={apiurl:proxy.href,model:'fixture'};
    await assert.rejects(w.TavernHelper.generateRaw({prompt:'synthetic',custom_api:custom}));
    const attempts=posts.filter(m=>m.type==='generateRaw');
    verify(attempts.length===1 && attempts[0].customAPI.apiurl===proxy.pathname &&
      custom.apiurl===proxy.href && !posts.some(m=>m.type==='virtualExternalFetch'||m.type==='virtualBackendFetch'),
      'the local proxy keeps its existing native profile approval path with outbound access disabled');
    const serviceURL = new URL('/api/plugins/session/test',w.location.href);
    await assert.rejects(w.fetch(serviceURL));
    const denied=posts.filter(m=>m.type==='serviceFetch');
    verify(denied.length===1 && denied[0].path===serviceURL.pathname,'same-page service URLs still require native approval');
  }
  verify(await page.STscript('/local text')==='text:loaded','module-registered slash command');
  const registered=page.__yjPluginCommands().find(x=>x.name==='local');
  verify(registered?.source && (await page.__yjRunPluginCommand('local','text',registered.registrationID)).pipe==='text:loaded',
      'ES module registration receives source attribution and an invokable command ID');
  await page.__stDispatchHostPhase(JSON.stringify({phase:'post_reply',chatJSON:'[{},{}]'}),'test');
  verify(page.message===1&&messages.some(m=>m.type==='inlineEvent'&&m.event==='message_received'&&m.args[0]===1),'module receives message and inline relay gets index');
  const draft=await page.__yjRuntime.prepareRequest({messages:[{role:'user',content:'hello'}]});
  verify(draft.messages[0].content==='hello loaded','exported manifest interceptor');
  verify((await page.$.getJSON('/scripts/extensions/third-party/fixture/config.json')).title==='<tag>','jQuery reads packaged files');
  verify((await page.fetch('/scripts/extensions/third-party/other/config.json')).status===404,'uninstalled extension resource rejected');
  verify(!messages.some(m=>m.type==='virtualExternalFetch'||m.type==='virtualBackendFetch')&&messages.filter(m=>m.type==='readPluginAsset').every(m=>m.callId.startsWith('synthetic-page:')),'no external fetch or model while booting module');
  await new Promise(done=>setTimeout(done,100));
  const ls=messages.find(m=>m.type==='syncWebStorage')?.items;
  const settings=messages.find(m=>m.type==='syncExtensionSettings')?.data;
  verify(ls?.test==='loaded'&&settings?.fixture?.value==='loaded','web and settings writeback');
  const second={...page,webkit:{messageHandlers:{xbTaskBridge:{postMessage(){}}}}};
  delete second.__yjRuntime;delete second.TavernHelper;delete second.__stEventSource;
  second.window=second;
  vm.createContext(second);
  for(const program of pageProgram('StoryPersistentWebHost',false,{persistedStoragePayload:ls,persistedExtSettingsPayload:settings})){
    await new vm.Script(program,{filename:'restore-page.js'}).runInContext(second);
  }
  verify(second.localStorage.getItem('test')==='loaded'&&second.getContext().extensionSettings.fixture.value==='loaded','fresh page reads projected persistence');

  async function pageWithHooks({rewinding=false,deferSetup=false,claim=['update','enable']}={}){
    const trace=[],messages=[],waits=[];
    const w={URL,TextDecoder,TextEncoder,atob,btoa,Event,Response,ReadableStream,Request,Headers,
      URLSearchParams,AbortController,DOMException,trace,clearTimeout,
      setTimeout(fn,ms,...args){if(ms===5000){waits.push(ms);return setTimeout(fn,0);}return setTimeout(fn,ms,...args);},
      globalOnly(){trace.push('invalid-global');},document:{getElementById:()=>null,querySelectorAll:()=>[],body:null},
      webkit:{messageHandlers:{xbTaskBridge:{postMessage(m){
        messages.push(m);
        if(m.type==='claimLifecycle')queueMicrotask(()=>w.__stResolveHostCall(m.callId,claim,null));
      }}}}};
    w.window=w;
    vm.createContext(w);
    const code=[
      'export function update(){window.trace.push("update");}',
      'export function enable(){window.trace.push("enable");}',
      'export function active(){window.trace.push("active");}',
      'export function timeout(){return new Promise(()=>{});}',
      'export function failed(){throw new Error("private failure");}'
    ].join('\n');
    const fixture=(id,activate)=>({id,digest:id,bundleRoot:base+id+'/',moduleURL:base+id+'/entry.js',
      manifest:{hooks:{activate,update:'update',enable:'enable'}}});
    const items=[{...fixture('declared','active'),lifecycleID:'ticket'},
      fixture('missing','globalOnly'),fixture('throws','failed'),fixture('hangs','timeout'),fixture('last','active'),
      fixture('broken','never'),
      {...fixture('disabled','active'),disabled:true},
      {...fixture('absent','active'),manifest:{dependencies:['unavailable']}}];
    const importModuleDynamically=async specifier=>{
      const entry=items.find(item=>item.moduleURL===specifier);
      assert.ok(entry&&!entry.disabled&&entry.id!=='absent');
      // A healthy plugin's deferred work can run during a different import.
      // Its callbacks must still be available after that import fails.
      const digest=JSON.stringify(entry.digest);
      const projected=[
        'const {eventSource}=window.__yjModuleFor(window.__stScriptModule,'+digest+');',
        'const {getContext}=window.__yjModuleFor(window.__stExtensionsModule,'+digest+');',
        'const context=window.__yjModuleFor(window.__stContextModule,'+digest+').default;',
        'if(getContext().eventSource!==eventSource || context().eventSource!==eventSource) throw Error("mixed owners");'
      ].join('\n');
      const extra=entry.id==='broken'?
        'eventSource.on("audit",()=>trace.push("broken"));window.delayed();'+
        'window.__yjWatchHostValue("name1",()=>trace.push("detached"),'+digest+');'+
        'window.retired=()=>context().eventSource.on("audit",()=>trace.push("retired"));'+
        'registerSlashCommand("retained",()=>"bad"); registerSlashCommand("lost",()=>"bad");' +
        'registerMacro("kept","bad"); macros.register("lost",{aliases:["notHere"],handler:()=>"hidden"}); throw new Error("private failure");':
        entry.id==='last'?'eventSource.on("audit",()=>trace.push("good"));'+
        'window.__yjWatchHostValue("name1",()=>trace.push("live"),'+digest+');'+
        'window.delayed=()=>getContext().eventSource.on("audit",()=>trace.push("late"));'+
        'registerMacro("kept","good"); registerSlashCommand("retained",()=>"ok");':'';
      const module=new vm.SourceTextModule(projected+'\n'+code+'\n'+extra,{context:w,identifier:specifier});
      await module.link(()=>assert.fail('fixture has no dependencies'));
      await module.evaluate();
      return module;
    };
    const runtimeConfig={session:'s',rewinding,deferSetup};
    for(const program of pageProgram('StoryPersistentWebHost',false,{scriptsArrayJSON:items,tasksPayload:[],runtimeConfig}))
      await new vm.Script(program,{filename:'setup-host.js',importModuleDynamically}).runInContext(w);
    await w.__stBootPluginsOnce('cold');
    return {trace,messages,waits,page:w,phase:phase=>w.__stDispatchHostPhase(JSON.stringify({phase}),'event')};
  }
  const actual=await pageWithHooks();
  verify(actual.page.substituteParams('{{kept}} {{lost}} {{notHere}}')==='good {{lost}} {{notHere}}',
    'failed plugin restores a previous macro and removes new aliases in the same batch');
  verify(actual.messages.some(m=>m.kind==='load' && m.pluginID==='broken') && !actual.page.__yjPluginCommands().some(c=>c.name==='lost')
      && await actual.page.STscript('/retained')==='ok','failed module registration removes only its own changes and restores the provider');
  verify(actual.trace.join()==='update,enable,active,active'&&actual.waits.join()==='5000',
    'approval events precede activation and the upstream five-second timeout continues loading');
  actual.trace.length=0;
  actual.page.retired();
  await actual.page.eventSource.emit('audit');
  actual.page.__yjRuntime.refreshHostBindings('name1');
  verify(actual.trace.join()==='good,late,live',
    'a failed mount retires existing and future listeners and live imports without dropping a healthy pending callback');
  verify(actual.messages.filter(m=>m.kind==='lifecycle').map(m=>m.pluginID).join()==='missing,throws'&&
    actual.messages.some(m=>m.kind==='lifecycleTimeout'&&m.pluginID==='hangs')&&!JSON.stringify(actual.messages).includes('private failure'),
    'missing module exports cannot fall back to globals and rejected or stalled hooks do not reveal their exception');
  const deferred=await pageWithHooks({deferSetup:true});
  await deferred.phase('pre_generation');
  verify(deferred.trace.join()==='active,active'&&!deferred.messages.some(m=>m.type==='claimLifecycle'),
    'preparation and preview do not claim outstanding user actions');
  await deferred.phase('post_reply');
  await deferred.phase('chat_changed');
  verify(deferred.trace.join()==='active,active,update,enable'&&deferred.messages.filter(m=>m.type==='claimLifecycle').length===1,
    'a committed page resumes deferred setup once without replaying module activation');
  const isolated=await pageWithHooks({rewinding:true,deferSetup:true});
  await isolated.phase('post_reply');
  verify(isolated.trace.join()==='active,active'&&!isolated.messages.some(m=>m.type==='claimLifecycle'),
    'an isolated reroll never consumes installation or enable actions');
  const stale=await pageWithHooks({claim:null});
  verify(stale.trace.join()==='active'&&stale.messages.some(m=>m.kind==='lifecycleStale'),
    'a withdrawn ticket prevents setup and activation of the affected package');
}
if(typeof vm.SourceTextModule==='function') {
  // Exercise the exact WK test sequence, with one in-memory classic resource
  // and one synthetic Blob module. The VM cannot verify WebKit scheme policy.
  const file=readFileSync(new URL('../Tests/YueJingHostTests/StoryTavernBrowserTests.swift',import.meta.url),'utf8');
  // Keep the WebKit wrapper and the scenario in the same lexical scope.
  // The page projection is synthetic here. The native test imports it.
  {
    const wrap=file.split('private func exercise(_ scenario:')[1].split(/<script>\s*(?=\(async function)/)[1]
      .split('</script>')[0];
    const scene=file.split('func webKitGeminiDefaultsAndOneShotOverridesReachTheNativeAdapter')[1]
      .split('let scenario = ')[1].split('#"""')[1].split('"""#')[0];
    const inactive={seed:-1,top_k:0,min_p:0,top_a:0,repetition_penalty:1};
    let result;
    const view={URL,TextDecoder,TextEncoder,atob,btoa,Response,Headers,Event,AbortController,DOMException,
      setTimeout,clearTimeout,document:{body:null,getElementById:()=>null,querySelectorAll:()=>[]},
      webkit:{messageHandlers:{testReceipt:{postMessage(value){result=value;}}}},
      pageSettings:{...inactive,model:'brook',chat_completion_source:'openai',openai_model:'brook',reasoning_effort:'high',
        top_k_openai:0,temperature:0,top_p:1,yj_model_binding:{kind:'gemini',model:'brook'}},
      pageConfig:{session:'synthetic',manual:true,inactivePresetSamplers:{gemini:inactive}}};
    view.window=view;
    vm.createContext(view);
    install.runInContext(view);
    await new vm.Script(wrap.replace('\\(scenario)','const settings=pageSettings,config=pageConfig;\n'+scene),
      {filename:'host-test-gemini.js'}).runInContext(view);
    assert.equal(result,'ok');
    const sent=view.sentGemini.map(row=>row.parameters);
    verify(sent.length===3 && sent.every(row=>row.temperature===0 && row.top_p===1 && !('reasoning_effort' in row)) &&
      sent[1].seed===0 && sent[1].top_k===15 && [sent[0],sent[2]].every(row=>Object.keys(inactive).every(k=>!(k in row))),
      'the WebKit scenario itself produces three independent adapter inputs with one explicit override');
  }
  const scenario=file.split('private static let libraries = #"""')[1].split('"""#')[0];
  const scripts=[], requests=[], blobs=new Map(), addresses=[];
  class FixtureURL extends URL {
    static createObjectURL(blob){const id='blob:yuejing-st://localhost/'+blobs.size;blobs.set(id,blob);return id;}
    static revokeObjectURL(id){blobs.delete(id);}
  }
  const context={...ctx,extensionSettings:{},chat:[]};
  const host={URL:FixtureURL,Blob,Response,Headers,Event,location:new FixtureURL('yuejing-st://localhost/'),
    SillyTavern:{getContext:()=>context},TavernHelper:{getVariables:()=>({})},__stScriptModule:{},__stEventSource:events,
    check:verify,receipts:[],step:'init',document:{
      createElement(name){assert.equal(name,'script');const tag={remove(){this.done=true;}};scripts.push(tag);return tag;},
      querySelector(selector){return selector==='script[src]'&&scripts.find(tag=>!tag.done);},
      head:{appendChild(tag){
        assert.equal(tag.src,'yuejing-st://bundle/test/box.js');
        requests.push(tag.src);
        new vm.Script("window.TestBox={wrap:value=>'['+value+']'};").runInContext(host);
        tag.onload();
      }}
    }};
  host.window=host;
  vm.createContext(host);
  const importModuleDynamically=async id=>{
    assert.ok(blobs.has(id));
    addresses.push(id);
    const mod=new vm.SourceTextModule(await blobs.get(id).text(),{context:host,identifier:id});
    await mod.link(()=>assert.fail('fixture module has no dependencies'));
    await mod.evaluate();
    return mod;
  };
  new vm.Script(raw,{importModuleDynamically}).runInContext(host);
  host.install=(config,tasks,items)=>host.__yjInstall({session:'synthetic',...config},tasks,items,
    row=>host.receipts.push(row),()=>assert.fail('no native operations'));
  await new vm.Script('(async function(){'+scenario+'})();').runInContext(host);
  verify(requests.length===1 && addresses.length>0 && !blobs.size,'classic script reaches the mount once and the ES fixture is revoked');
}
{
  // The only scripts here are synthetic browser fixtures. Nothing is fetched.
  const local={...ctx,chat:[],extensionSettings:{}};
  const host={SillyTavern:{getContext:()=>local},TavernHelper:{},__stScriptModule:{},__stEventSource:events,
    URL,trace:[],location:{href:'https://local.invalid/'},existing:{previous:true}};
  const loaded=[],tags=[],out=[];
  const src=new Map([
    ['fixture:lodash','window.trace.push("library");window._={take:items=>items[0]};'],
    ['fixture:old','window.trace.push("unchanged");'],
    ['fixture:off','window.trace.push("unauthorized");'],
    ['fixture:dom','export default {label:"test-marker"};'],
    ['fixture:json','export const decode=value=>value+"-json";'],
    ['fixture:space','export const hi=()=>"ok";'],
    ['fixture:location','export default {href:"module value"};'],
    ['fixture:miss','export const other=true;'],
    ['fixture:empty','export {};'],
    ['fixture:broken','throw new Error("private-library-code");']
  ]);
  host.window=host;
  host.document={createElement(kind){assert.equal(kind,'script');const tag={remove(){this.removed=true;}};tags.push(tag);return tag;},
    head:{appendChild(tag){queueMicrotask(()=>{
      loaded.push(tag.src);
      if(!src.has(tag.src))return tag.onerror();
      new vm.Script(src.get(tag.src)).runInContext(host);
      tag.onload();
    });}}};
  vm.createContext(host);
  const dynamic=async specifier=>{
    loaded.push(specifier);
    const module=new vm.SourceTextModule(src.get(specifier),{context:host,identifier:specifier});
    await module.link(()=>assert.fail('single-file provider must not import a dependency'));
    await module.evaluate();
    return module;
  };
  new vm.Script(raw,{importModuleDynamically:dynamic}).runInContext(host);
  const lib=(id,name,style,symbol)=>({id,name:'shared '+name,library:{name,style,symbol},moduleURL:'fixture:'+id});
  const items=[
    {id:'client',manifest:{loadingOrder:-100},source:'const lib=await window.__yjImportHost("/lib.js");window.trace.push(lib.lodash.take(["client"]));'},
    {id:'needsMissing',manifest:{dependencies:['old']},source:'window.trace.push("stale");'},
    lib('lodash','lodash','classic','_'),lib('old','legacy','classic','existing'),
    {...lib('off','notEnabled','classic','never'),disabled:true},
    lib('notFound','missing','classic','Missing'),{id:'unavailable',library:{},source:'window.trace.push("unguarded");'},
    lib('prototype','__proto__','classic','_')
  ];
  if(typeof vm.SourceTextModule==='function')items.push(lib('dom','DOMPurify','defaultExport'),lib('json','JSON5','namedExport','decode'),
    lib('space','synthetic','namespace'),lib('location','location','defaultExport'),
    lib('miss','bad','namedExport','notExported'),lib('empty','empty','namespace'),lib('broken','broken','defaultExport'));
  const runtime=host.__yjInstall({session:'s',automatic:false},[],items,p=>out.push(p),()=>assert.fail('host call'));
  await Promise.all([runtime.boot(),runtime.boot()]);
  const api=await host.__yjImportHost('../../../../lib.js');
  verify(host.trace.join()==='library,unchanged,client','shared libraries load before low-order extensions exactly once');
  verify(api.lodash===host._ && api.default.lodash===host._ && tags.length===3 && tags.every(t=>t.async===false && t.removed),
    'classic provider exposes a live alias and removes temporary tags even on a load error');
  verify(!loaded.includes('fixture:off')&&!loaded.includes('fixture:prototype')&&
    out.filter(m=>m.pluginID==='lodash'&&m.type==='libraryLoaded').length===1,'no disabled or invalid source runs');
  verify(['old','notFound','unavailable','prototype'].every(id=>out.some(m=>m.pluginID===id && m.kind==='library'))&&
    out.some(m=>m.kind==='dependency'&&m.pluginID==='needsMissing'),'wrong symbol, stale global and missing bundles fail without loose execution');
  if(typeof vm.SourceTextModule==='function'){
    verify(api.DOMPurify===host.DOMPurify && api.DOMPurify.label==='test-marker' && api.JSON5('test')==='test-json',
      'default and named exports reach global and named module entrypoints');
    verify(api.synthetic.hi()==='ok' && host.synthetic===undefined && api.location.href==='module value' &&
      host.location.href==='https://local.invalid/','custom namespace does not replace a platform global');
    verify(['miss','empty','broken'].every(id=>out.some(m=>m.pluginID===id&&m.kind==='library')) &&
      !JSON.stringify(out).includes('private-library-code'),'missing, empty and throwing module failures remain local and sanitized');
    verify(!('bad' in api.default)&&!('empty' in api.default)&&!('broken' in api.default)&&
      out.filter(m=>m.type==='libraryLoaded').length===5,'only successfully provided exports receive a receipt');
  }
}
{
  const host={SillyTavern:{getContext:()=>({...ctx,chat:[],extensionSettings:{}})},TavernHelper:{},
    __stScriptModule:{},__stEventSource:events,URL,Event,document:{getElementById:()=>({value:'seed',dispatchEvent(){}})}};
  host.window=host;
  vm.createContext(host);
  install.runInContext(host);
  const receipts=[];
  const quick=(id,set,label,message,index,props={})=>({id,set,label,message,index,preferred:true,scopes:['global'],...props});
  const buttons=[
    quick(11,'Global','Name','/qr-arg target stone | /bridge {{arg::target}}',0,{isHidden:true}),
    quick(13,'Chat','Name','/pass local',2,{preferred:false,scopes:['chat','character']}),
    quick(14,'Chat','literal','/bridge {{arg::target}}',3,{disableSend:true,injectInput:true,placeBeforeInput:true,scopes:['chat','character']}),
    quick(15,'Chat','recurse','/run Chat.recurse',4,{scopes:['chat','character']}),
    quick(16,'Actor','A.B','/pass {{arg::who}}/{{char}}',undefined,{scopes:['character']}),
    quick(17,'Actor','shadowed','/pass later',undefined,{scopes:['character'],preferred:false}),
    quick(18,'Actor','nested','/run target={{arg::from}} Global.Name | /pass {{pipe}}!',undefined,{scopes:['character']}),
    quick(19,'Off','blocked','/pass nope',undefined,{scopes:[]})
  ];
  const runtime=host.__yjInstall({session:'qr',quickReplies:buttons,automatic:false},[],[],
    row=>receipts.push(row),()=>assert.fail('No native calls expected'));
  const calls=[];
  host.registerSlashCommand('bridge',(_args,message)=>{calls.push(message);return '['+message+']';});
  await runtime.boot();
  const api=host.quickReplyApi,run=host.executeQuickReplyByName,st=host.STscript;
  verify(!calls.length&&!receipts.length,'sharing never invokes a button at installation');
  const hidden=api.getQrByLabel('Global',11);
  verify(hidden===api.getQrByLabel('Global','Name') && hidden.isHidden && api.getSetByQr(hidden)===api.getSetByName('Global'),
    'QR set, original numeric id and hidden label preserve object identity');
  verify(await run('Name')==='[stone]' && await run('Chat.Name')==='local' &&
    await api.executeQuickReply('Global',11,{target:'rock'})==='[rock]','QR dispatch honors precedence, qualified labels and custom commands');
  verify(await st('/qr 0')==='[stone]' && await api.executeQuickReplyByIndex(2)==='local',
    'index selection includes hidden rows and retains a private gap');
  await assert.rejects(api.executeQuickReplyByIndex(1));
  await assert.rejects(st('/qr 4'));
  await assert.rejects(st('/qr 5'));
  verify(await st('/run target="a | /send unsafe" Name')==='[a | /send unsafe]' &&
    !receipts.some(m=>m.type==='composeInput'),'substituted arguments remain data through the command bridge');
  verify(await st('/exec who=river Actor.A.B')==='river/Actor' && await st('/pass wind | /:Actor.nested from={{pipe}}')==='[wind]!',
    'character scope and labels with dots work with nested pipeline arguments');
  verify(await st('/qr-set-list')==='["Global","Chat","Actor"]' && await st('/qr-set-list chat')==='["Chat"]'
    && await st('/qr-list Chat')==='["Name","literal","recurse"]','set membership and slot order are discoverable without duplication');
  const bad=await host.executeSlashCommandsWithOptions('/run recurse | /send never');
  verify(bad.isError&&!receipts.some(r=>r.type==='composeInput') && await st('/run Name')==='[stone]',
    'recursive invocation stops the pipeline and releases the running flag');
  await assert.rejects(run('shadowed'));
  verify(await run('Actor.shadowed')==='later' && !api.getSetByName('Off'),
    'withheld implicit winner does not retarget a later name, inactive sets stay unavailable');
  verify(await api.executeQuickReply('Chat','literal',{target:'owl'})==='/bridge owl seed' &&
    receipts.at(-1)?.value==='/bridge owl seed' && !calls.includes('owl'),'disableSend keeps the script as a proposal');
  const controller=new host.SlashCommandAbortController();
  controller.abort('stop');
  await assert.rejects(run('Name',{target:'cancelled'},{abortController:controller}));
  verify(!calls.includes('cancelled') && !host.__yjPluginCommands().some(c=>c.name==='qr'),'a cancelled script cannot invoke the registered callback');
}
{
  const host={SillyTavern:{getContext:()=>({...ctx,chat:[{is_user:false,is_system:false,mes:'<game>序幕</game>'},{is_user:true,is_system:false,mes:'行动'}],extensionSettings:{}})},
    TavernHelper:{},__stScriptModule:{},__stEventSource:events,URL,Event,document:{getElementById:()=>({value:'',dispatchEvent(){}})}};
  host.window=host;
  vm.createContext(host);
  install.runInContext(host);
  const receipts=[];
  const seen=[];
  const runtime=host.__yjInstall({
    session:'ext-overlay',automatic:false,
    processors:{FinalRequestProcessing:{enabled:true,script:`
      const keys = Object.keys(context.extensionPrompts || {}).sort();
      const kept = context.extensionPrompts?.yuejing_story_context_0?.value || '';
      const existing = context.extensionPrompts?.plugin_owned?.value || '';
      request._seen = { keys, kept, existing, moduleHas: Boolean(window.__stScriptModule?.extension_prompts?.yuejing_story_context_0) };
      if (request._fail) throw new Error('boom');
      return request;
    `}}
  },[],[],row=>receipts.push(row),()=>assert.fail('No native calls expected'));
  await runtime.boot();
  host.setExtensionPrompt('plugin_owned','keep-mine',1,2,false,0);
  const beforeEdits=receipts.filter(r=>r.type==='extensionPromptEdit').length;
  const extra=[
    {id:'yuejing_story_context_0',value:'原著依据：洛京演武场。',position:1,depth:4,role:0},
    {id:'plugin_owned',value:'must-not-override',position:1,depth:4,role:0}
  ];
  const ok=await runtime.prepareRequest({messages:[{role:'user',content:'行动'}]},runtime.newReply(),[],null,extra);
  verify(ok._seen.kept==='原著依据：洛京演武场。' && ok._seen.existing==='keep-mine' && ok._seen.moduleHas,
    'request-scoped extension prompts reach FinalRequestProcessing without overriding plugin-owned keys');
  verify(!('yuejing_story_context_0' in host.SillyTavern.getContext().extensionPrompts) &&
    host.SillyTavern.getContext().extensionPrompts.plugin_owned?.value==='keep-mine',
    'temporary request extension prompts are removed immediately after prepareRequest');
  verify(receipts.filter(r=>r.type==='extensionPromptEdit').length===beforeEdits,
    'temporary request extension prompts never emit persisted extensionPromptEdit receipts');
  await assert.rejects(runtime.prepareRequest({messages:[{role:'user',content:'行动'}],_fail:true},runtime.newReply(),[],null,extra));
  verify(!('yuejing_story_context_0' in host.SillyTavern.getContext().extensionPrompts) &&
    receipts.filter(r=>r.type==='extensionPromptEdit').length===beforeEdits,
    'temporary request extension prompts also clean up cleanly when FinalRequestProcessing throws');
  seen.push(ok._seen);
}
console.log('OFFLINE_PRODUCTION_JS_ONLY synthetic checks='+count+' vm_modules='+Number(typeof vm.SourceTextModule==='function')+' native=0 network=0');
