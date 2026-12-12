// Synthetic contract checks. Only our embedded page is evaluated here.
// No downloaded extension, preset, browser storage or account is involved.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';
import {webcrypto} from 'node:crypto';

const read=path=>readFileSync(new URL('../'+path,import.meta.url),'utf8');
const app=read('App/Story/StoryTavernBrowserRuntime.swift');
const swift=read('Sources/ReaderDomain/StoryTavernRemoteInstaller.swift');
const source=app.split('static let javascript = #"""')[1].split('"""#')[0];
const program=new vm.Script(source);
let total=0;
function check(value,note) {assert.ok(value,note);total++;}
const chat=[{name:'Player',mes:'first',is_user:true,turn_id:'a',sequence:1},
  {name:'Anne',mes:'second',is_user:false,turn_id:'a',sequence:1,swipe_id:0,
   swipes:['old'],swipe_info:[{}],extra:{speaker:1}}];
const seed={avatar:'one.png',fingerprint:'first',fields:{planner:{mode:'old'},readOnly:44},
  writable:['planner','new-field'],revisions:{}};
function page(sharing=seed,packages=[],platform={},extras={}) {
  const bus=new Map(), calls=[], posts=[], slots={chat:{},global:{}}, listeners={
    on(key,fn){if(!bus.has(key))bus.set(key,[]);bus.get(key).push(fn);return ()=>this.off(key,fn);},
    off(key,fn){bus.set(key,(bus.get(key)||[]).filter(f=>f!==fn));},
    async emit(key,...args){for(const fn of bus.get(key)||[])await fn(...args);}
  };
  let saves=0, touched=[], alive=true, streamCancelled=false;
  const send={disabled:false}, parent={chat:structuredClone(chat),name1:'Player',name2:'Anne',
    extensionSettings:{},eventSource:listeners,event_types:{CHAT_COMPLETION_SETTINGS_READY:'ready'},
    saveSettingsDebounced:()=>{saves++;}};
  const world={URL,TextDecoder,TextEncoder,setTimeout,clearTimeout,atob,btoa,AbortController,DOMException,
    Event,ReadableStream,Response,Blob,crypto:webcrypto,
    __stOpenAIModule:{oai_settings:{stream_openai:true,prompts:[{identifier:'p',content:'line'}]}},
    __stScriptModule:{},__stEventSource:listeners,
    document:{body:{dataset:{}},getElementById:id=>id==='send_but'?send:null},
    SillyTavern:{getContext:()=>parent},
    TavernHelper:{getVariables:opts=>({...slots[opts?.type||opts||'chat']}),
      replaceVariables(vars,opts){slots[opts?.type||opts||'chat']=structuredClone(vars);return vars;},
      setChatMessages(rows){touched.push(...rows);return true;},generateRaw:o=>'old:'+o.prompt}};
  Object.assign(world,platform);
  world.window=world;
  vm.createContext(world);
  program.runInContext(world);
  const cast=[{avatar:'none.png',name:'Anne',speaker:false},{avatar:'one.png',name:'Anne',speaker:true}];
  const catalog={cast,card:{name:'Anne',tags:['test']},cardSharing:sharing,...extras,
    presetRegexes:[{scope:'preset',script_name:'word',find_regex:'/second/g',replace_string:'<panel>',
      stages:['display'],placement:[2],enabled:true}]};
  const state={};let serial=0;
  const runtime=world.__yjInstall({session:'s',catalog,automatic:false},[],packages,msg=>posts.push(msg),async (payload,progress,signal)=>{
    calls.push(structuredClone(payload));
    if(payload.type==='writeCardField'){
      if(!alive || payload.fingerprint!=='first' || payload.revision!==(state[payload.field]?.revision??''))
        throw Error('stale');
      await Promise.resolve();
      const record={revision:String(++serial),...payload.deleted?{deleted:true}:{value:structuredClone(payload.value)}};
      state[payload.field]=record;
      return record;
    }
    if(payload.type==='generateRaw'){
      if(!alive)throw new Error('rejected');
      if(payload.messages[0].content==='holding'){
        return new Promise((_resolve,reject)=>{
          signal.addEventListener('abort',()=>{streamCancelled=true;reject(new DOMException('Aborted','AbortError'));},{once:true});
          progress('one',true);
        });
      }
      progress?.('',true);progress?.('one',true);progress?.('one two',true);
      return 'one two';
    }
    throw new Error('Unexpected request');
  });
  return {world,calls,posts,runtime,parent,state,send,touched,listeners,saved:()=>saves,
    deactivate:()=>{alive=false;},cancelled:()=>streamCancelled};
}
const review=page();
const {world:w,parent,calls,state,send}=review;
// This switch describes the production installer in an isolated synthetic page.
// It takes no third-party input and never imports a downloaded script.
if(process.argv[2]==='--surface') {
  const surface={};
  for(const key of Object.keys(w).filter(name=>/^__st\w+Module$/.test(name))) {
    const fields=Object.keys(w[key]??{});
    if(key==='__stScriptModule') {
      const native=read('App/Story/StoryPersistentWebHost.swift').split('window.__stScriptModule = {')[1].split('};')[0];
      for(const pair of native.matchAll(/^\s+(\w+):/gm))fields.push(pair[1]);
    }
    surface[key]=[...new Set(fields)].sort();
  }
  console.log(JSON.stringify(surface));
  process.exitCode=0;
} else {
  await verifyContracts();
}

async function verifyContracts(){
{
  // All worker bodies are inert strings. Verify what WebKit would receive,
  // without instantiating a real Worker or executing an extension.
  const blobs=new Map(),revoked=[],handlers={};
  class LocalURL extends URL {
    static createObjectURL(value) {const key='blob:https://localhost/'+(blobs.size+1);blobs.set(key,value);return key;}
    static revokeObjectURL(key) {revoked.push(key);}
  }
  class LocalWorker {
    constructor(url,options) {this.url=url;this.options=options;}
    addEventListener(name,fn){this[name]=fn;}
  }
  const scripts=[
    {id:'foo',name:'Cards',source:'void 0',digest:'p',folder:'景 1',
      bundleRoot:'yuejing-st://bundle/p/scripts/extensions/third-party/%E6%99%AF%201/'},
    {id:'disabled',disabled:true,name:'Disabled',source:'void 0',digest:'q',bundleRoot:'yuejing-st://bundle/q/'},
    {id:'fail',name:'Failed',source:'throw 2',digest:'r',bundleRoot:'yuejing-st://bundle/r/'}
  ];
  const path='dist/entry.js', importText='// 🍁\nimport {x} from "./module";const f=import("./next.mjs");';
  const ref=(s,target)=>({start:importText.indexOf(s),length:s.length,path:target});
  for(const item of scripts) Object.assign(item,{
    workerPaths:[path,'dist/cycle.js','dist/missing.js'],
    workerSources:{[path]:importText,'dist/module.js':'export const x=1','dist/next.mjs':'export default 2',
      'dist/cycle.js':'import "./cycle.js"'},
    workerImports:{[path]:[ref('./module','dist/module.js'),ref('./next.mjs','dist/next.mjs')],
      'dist/cycle.js':[{start:8,length:10,path:'dist/cycle.js'}]}
  });
  const host=page(seed,scripts,{URL:LocalURL,Worker:LocalWorker,SharedWorker:LocalWorker,
    addEventListener:(name,listener)=>(handlers[name]??=[]).push(listener)});
  await host.runtime.boot();
  const Worker=host.world.Worker, SharedWorker=host.world.SharedWorker;
  const config={type:'module',name:'local'};
  const url=new LocalURL(path+'?rev=1',scripts[0].bundleRoot);
  const instance=new Worker(url,config);
  check(instance instanceof Worker && instance instanceof LocalWorker && instance.options===config,
    'original options and worker prototype retained');
  check(blobs.size===3 && blobs.get(instance.url).type==='text/javascript','only reached worker modules have blobs');
  const text=await blobs.get(instance.url).text();
  const links=Array.from(text.matchAll(/"(blob:[^"]+)"/g),m=>m[1]);
  check(links.length===2 && text===importText.replace('./module',links[0]).replace('./next.mjs',links[1]) &&
    await blobs.get(links[0]).text()==='export const x=1' && await blobs.get(links[1]).text()==='export default 2',
    'UTF-16 import ranges, extensionless and dynamic literal targets');
  const shared=new SharedWorker('https://localhost/scripts/extensions/third-party/%E6%99%AF%201/'+path,'one');
  check(instance.url===shared.url && shared.options==='one' && blobs.size===3,'package aliases reuse module URL');
  check(new Worker('blob:https://localhost/already').url==='blob:https://localhost/already','caller Blob stays native');
  for(const candidate of ['dist/cycle.js','dist/missing.js','dist/module.js']) {
    assert.throws(()=>new Worker(scripts[0].bundleRoot+candidate),e=>e.name==='NetworkError');
    total++;
  }
  for(const inactive of scripts.slice(1)) {
    assert.throws(()=>new Worker(inactive.bundleRoot+path),e=>e.name==='NetworkError');
    total++;
  }
  instance.error({message:'no private text in reports'});
  check(host.posts.filter(m=>m.kind==='worker').length===6 && !JSON.stringify(host.posts).includes('private text'),
    'failed bootstrap, inactive, invalid and late worker errors reported without source');
  for(const listener of handlers.pagehide)listener({persisted:true});
  check(!revoked.length,'a suspended page can still resolve dynamic imports');
  for(const listener of handlers.pagehide)listener({persisted:false});
  check(revoked.length===3 && new Set(revoked).size===3,'one release per object URL when leaving');
}

const module=path=>w.__yjImportHost(path);
const ctx=w.SillyTavern.getContext();
const mods=[...source.matchAll(/'((?:scripts\/)?[\w./-]+\.js)':window\.(__st\w+Module)/g)];
check(new Set(mods.map(v=>v[1])).size===mods.length && mods.length>0,'unique host module routes');
for(const [,path,provider] of mods) {
  check(swift.includes('"'+provider+'"') && w[provider] && await module('/'+path)===w[provider],
    'computed and Swift host module '+path);
}
for(const path of ['user.js','variables.js','custom-request.js','util/AccountStorage.js',
  'RossAscends-mods.js','group-chats.js','st-context.js','PromptManager.js','preset-manager.js',
  'constants.js','authors-note.js','tags.js','personas.js']){
  const late=await module('../../../../../'+path);
  check(late===await module('/scripts/'+path),'deep distribution import '+path);
}
{
  const portrait={avatar:'one.png',data:'data:image/png;base64,AA=='};
  const given=page(seed,[],{},{portrait}).world.__stScriptModule;
  const none=page().world.__stScriptModule;
  const wrong=page(seed,[],{},{portrait:{...portrait,avatar:'none.png'}}).world.__stScriptModule;
  check(none.getThumbnailUrl('avatar','one.png')===none.default_avatar,'default portrait is local');
  check(given.getThumbnailUrl('avatar','one.png')===portrait.data,'explicit member thumbnail');
  check(given.getThumbnailUrl('avatar','none.png')===given.default_avatar &&
    given.getThumbnailUrl('avatar','Anne')===given.default_avatar &&
    given.getThumbnailUrl('persona','one.png')===given.default_user_avatar,'a name or player persona cannot access the image');
  check(wrong.getThumbnailUrl('avatar','none.png')!==portrait.data,'only the projected speaker can have a shared icon');
  check(given.getThumbnailUrl('avatar','../one.png')===given.default_avatar,'no resource path fallback');
  check(given.baseChatReplace('{{user}} / {{char}}\r\n{{USER}}','A','B')==='A / B\nA','macro speaker overrides');
  check(given.baseChatReplace('{{USER}} {{Char}}')==='Player Anne','active cast placeholders');
  check(!await given.processCommands('normal text') && await given.processCommands('  /setvar key=phase active'),
    'only command syntax consumes Tavern input');
  check(given.getLocalVariable('phase')==='active','processCommands runs the shared slash interpreter');
  const draft=given.saveChatDebounced();
  check(given.saveChatDebounced()===draft && given.cancelDebouncedChatSave() && !await draft,
    'same-tick saves coalesce and may be synchronously cancelled');
  check(!given.cancelDebouncedChatSave() && await given.saveChatDebounced(),'cancel does not discard a later save');
}
const direct=await module('/scripts/st-context.js');
check(direct.default===direct.getContext && direct.default().chat===ctx.chat,'static and default context');
check((await module('../../../../regex/engine.js')).SCRIPT_TYPES.PRESET===2,'regex module original placement types');
check((await module('/scripts/events.js')).eventSource===ctx.eventSource,'event bus identity');
const vars=await module('/scripts/variables.js');
vars.setLocalVariable('track','3');
vars.setGlobalVariable('track','4');
check(vars.getLocalVariable('track')===3 && vars.getGlobalVariable('track')===4,'independent typed variable round trip');
vars.setLocalVariable('arr','7',{index:'0',as:'number'});
vars.setLocalVariable('arr','y',{index:'1'});
check(vars.getLocalVariable('arr',{index:0})===7 && ctx.getVariables({type:'chat'}).arr==='[7,"y"]','list variable indices');
vars.setGlobalVariable('obj','yes',{index:'case'});
check(vars.getGlobalVariable('x',{key:'obj',index:'case'})==='yes','dictionary variable');
assert.throws(()=>vars.setLocalVariable('__proto__','forbidden'));
check(vars.getLocalVariable('missing')==='' && !({}).forbidden,'unset, no prototype state');
const storage=(await module('/scripts/util/AccountStorage.js')).accountStorage;
storage.setItem('k',0);
await Promise.resolve();
const privateCopy=storage.getState();delete privateCopy.k;
check(storage.getItem('k')==='0' && review.saved()>0,'settings-backed account state');
storage.removeItem('k');
check(storage.getItem('k')===null,'account storage removal');
const scripts=await module('/script.js');
check(scripts.name2==='Anne' && scripts.chat===ctx.chat && scripts.main_api==='openai','initial host fields');
check(scripts.syncMesToSwipe(1) && parent.chat[1].swipes[0]==='second' && parent.chat[1].swipe_info[0].extra.speaker===1,'sync current swipe');
check(scripts.syncMesToSwipe(20)===false,'inactive swipe');
scripts.deactivateSendButtons();
check(send.disabled && scripts.is_send_press && w.document.body.dataset.generating==='true','send state');
scripts.activateSendButtons();
check(!send.disabled && !scripts.is_send_press && !w.document.body.dataset.generating,'release send state');
check(scripts.parseMesExamples('a<START>b').join('')==='<START>\na\n<START>\nb\n','split message examples');
const controller=new AbortController();ctx.setExternalAbortController(controller);
check(scripts.stopGeneration() && controller.signal.aborted,'external generation controller');
const utils=await module('/scripts/utils.js');
check(utils.findChar({name:'anne'})===ctx.characters[1] && utils.findChar({name:'Anne',preferCurrentChar:false})===ctx.characters[0],'same name active character');
check(utils.getCharaFilename()==='one' && utils.getCharaFilename(null,{manualAvatarKey:'a.b.png'})==='a.b','avatar and manual filename');
check((await module('/scripts/tags.js')).getTagKeyForEntity(ctx.characters[1])==='one.png','current character tags');
check((await module('/scripts/RossAscends-mods.js')).getMessageTimeStamp(0)==='1970-01-01T00:00:00.000Z','timestamps');
const entries=(await module('/scripts/openai.js')).promptManager.getPromptCollection();
check(entries.index('p')===0 && entries.get('p').content==='line','prompt collection present before activation');
entries.override({identifier:'q'},0);
check(entries.has('q') && entries.overriddenPrompts[0]==='q','local prompt override');
check(w.__stRegexModule.getScriptsByType(2)[0].scriptName==='word' && !w.__stRegexModule.getScriptsByType(1).length,'scoped regex reads');
check(w.__stRegexModule.runRegexScript({findRegex:'/a/g',replaceString:'q'},'aa')==='qq','single rule application');
check(ctx.formatAsDisplayedMessage('second\nline',{message_id:1})==='&lt;panel&gt;<br>line','escaped display text after assistant regex');
check(w.TavernHelper.formatAsDisplayedMessage('second',{message_id:0})==='second','preserve player text outside regex role');
check(ctx.characters[1].data.extensions.planner.mode==='old' && !ctx.characters[0].data.extensions.planner,'card fields visible only for active speaker');
const writer=ctx.writeExtensionField;
const unset=(await module('/scripts/extensions.js')).UNSET_VALUE;
await assert.rejects(writer(0,'planner',{}));
await assert.rejects(writer(1,'readOnly',{}));
check(!calls.length,'different card and read-only fields never reach host');
const target=ctx.characters[1].data.extensions;
const change={n:1},save=writer('1','planner',change);
change.n=5;
await Promise.all([save,writer(1,'planner',{n:2})]);
check(calls[0].value.n===1 && calls[1].revision==='1' && state.planner.revision==='2' && target.planner.n===2,'immutable writes compare previous revision');
await writer(1,'new-field',null);
check(target['new-field']===null && !state['new-field'].deleted,'null is a JSON value');
await writer(1,'new-field',unset);
check(!Object.hasOwn(target,'new-field') && state['new-field'].deleted,'unset removes only selected field');
const none=page(null).world.getContext();
check(!none.writeExtensionField && !none.characters[1].data.extensions.planner,'new branch without fields');
const wrong=page({...seed,avatar:'absent.png'}).world.getContext();
check(!wrong.writeExtensionField && !wrong.characters[1].data.extensions.planner,'stale projection rejected');
const messages=[{role:'system',content:'seed'},{role:'user',content:'prompt'}];
review.listeners.on('ready',data=>{if(data.messages[0]===messages[0])data.top_p=0.7;});
check(await ctx.generateRaw({prompt:'simple'})==='old:simple','legacy single prompt');
const before=calls.length;
const reply=await ctx.generateRaw({prompt:messages,responseLength:42,temperature:0.6});
check(reply==='one two' && calls.length===before+1,'structured message prompt is sent once');
check(calls.at(-1).messages.map(m=>m.role).join()==='system,user' && calls.at(-1).parameters.top_p===0.7 &&
  calls.at(-1).parameters.max_tokens===42,'settings hook sees original message references before snapshotting');
const service=(await module('/scripts/custom-request.js')).ChatCompletionService;
const answer=await service.processRequest({messages,custom_url:'https://fixture.invalid',model:'A',max_tokens:17,extra_body:'absent'});
check(answer.content==='one two' && calls.at(-1).customAPI.model==='A' &&
  !Object.hasOwn(calls.at(-1).parameters,'extra_body'),'only supported fields on reviewed target');
const generate=await ctx.ChatCompletionService.sendRequest({messages,stream:true});
const output=[];for await(const chunk of generate())output.push(chunk.text);
check(output.join(',')==='one,one two','cumulative progress without duplicate terminal value');
await assert.rejects(generate().next());
const readReply=await service.processRequest({messages:[{role:'user',content:'holding'}],stream:true});
for await (const item of readReply()) {check(item.text==='one','first chunk');break;}
check(review.cancelled(),'breaking the external stream cancels that request');
const start=calls.length;
const signal=new AbortController();signal.abort();
await assert.rejects(service.sendRequest({messages},true,signal.signal),{name:'AbortError'});
await assert.rejects(service.sendRequest({messages,reverse_proxy:'x'}));
await assert.rejects(service.sendRequest({messages,tools:[{}]}));
await assert.rejects(service.sendRequest({messages,n:2}));
await assert.rejects(service.sendRequest({messages,model:'A',custom_api:{model:'B'}}));
await assert.rejects(service.sendRequest({messages:[{role:'other',content:'x'}]}));
check(calls.length===start,'cancelled, unsupported and mismatched inputs do not reach native');
review.deactivate();
await assert.rejects(writer(1,'planner',{n:9}));
check(target.planner.n===2 && review.posts.some(p=>p.kind==='cardFields'),'stale card write leaves current data');
await assert.rejects(service.sendRequest({messages}));
check(calls.filter(c=>c.type==='generateRaw').length===5,'no hidden retries after refusal');
console.log('OFFLINE_HOST_MODULES checks='+total+' native=0 network=0');
}
