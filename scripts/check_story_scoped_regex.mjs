// The production bridge and our own synthetic inputs only. No plugin, card
// file, device store or socket is touched by these checks.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';
import {webcrypto} from 'node:crypto';

const read=path=>readFileSync(new URL('../'+path,import.meta.url),'utf8');
const swift=read('App/Story/StoryTavernBrowserRuntime.swift');
const program=new vm.Script(swift.split('static let javascript = #"""')[1].split('"""#')[0]);
let count=0;
const check=(pass,label)=>{assert.ok(pass,label);count++;};
const row=(scope,id,pattern,output)=>({scope,id,script_name:id,find_regex:pattern,
  replace_string:output,enabled:true,stages:['display'],placement:[2],trimStrings:[],tavern:true});
const card=row('character','character:0','x','y');
const binding=row('character','character:1','/held/g','bound');
const cast=[{avatar:'first.png',name:'Twin',speaker:false},{avatar:'second.png',name:'Twin',speaker:true}];
const access={avatar:'second.png',revision:'r1',ids:['original'],hasRunOnEdit:[false]};
function page({rewinding=false, metadata=access, save}={}) {
  const calls=[],emitted=[];
  const parent={chat:[],name1:'Player',name2:'Twin',event_types:{SETTINGS_UPDATED:'saved'},extensionSettings:{},
    eventSource:{on(){},off(){},async emit(name){emitted.push(name);}}};
  const world={URL,TextDecoder,TextEncoder,setTimeout,clearTimeout,atob,btoa,AbortController,DOMException,
    Event,ReadableStream,Response,Blob,crypto:webcrypto,__stOpenAIModule:{oai_settings:{}},__stScriptModule:{},
    __stEventSource:parent.eventSource,
    document:{body:{dataset:{}},getElementById(){return null;}},SillyTavern:{getContext:()=>parent},
    TavernHelper:{getVariables(){return {};},replaceVariables(){},setChatMessages(){}}};
  world.window=world;
  vm.createContext(world);
  program.runInContext(world);
  const catalog={cast,card:{name:'Twin'},cardRegexAccess:metadata,
    nativeRegexes:[row('session','chat','/chat/g','local'),row('global','global','/all/g','shared')],
    presetRegexOwner:'approved',presetRegexes:[row('preset','preset','/preset/g','overlay')],cardRegexes:[card,binding]};
  world.TavernHelper.getLoadedPresetName=()=>'Selected';
  world.__yjInstall({session:'branch',preset:'approved',catalog:structuredClone(catalog),rewinding},[],[],()=>{},async msg=>{
    calls.push(structuredClone(msg));
    if (msg.type!=='replaceTavernRegexes' || !save) throw Error('not approved');
    return save(msg);
  });
  const {characters,this_chid}=world.__stScriptModule;
  return {world,engine:world.__stRegexModule,current:characters[this_chid],other:characters[0],calls,emitted};
}
{
  const {world,engine:e,current,other,calls}=page();
  check(Object.values(e.SCRIPT_TYPES).join(',')==='0,2,1' && e.SCRIPT_TYPE_UNKNOWN===-1,'ST script types');
  check(e.getRegexScripts().map(s=>s.id).join(',')==='global,preset,original','ST order omits chat and bound rules');
  check(world.getTavernRegexes().length===5,'YueJing and Helper lists keep the chat and bound rules');
  check(e.getScriptsByType(-1).length===0 && e.getScriptsByType(7).length===0,'no unknown script scope');
  check(e.isScopedScriptsAllowed(current) && !e.isScopedScriptsAllowed(other) &&
    !e.isScopedScriptsAllowed(undefined),'avatar selection distinguishes same-named actors');
  e.allowScopedScripts();
  e.allowScopedScripts(current);
  assert.throws(()=>e.allowScopedScripts(other),/current character/);
  check(!calls.length,'allow cannot write permissions');
  const list=e.getScriptsByType(1,{allowedOnly:true});
  const original=list[0];
  check(list.length===1 && original.id==='original' && original.markdownOnly && !original.promptOnly &&
    !('runOnEdit' in original) && original.maxDepth===null,'preserve absent edit flag and ID');
  check(!other.data.extensions.regex_scripts && current.data.extensions.regex_scripts.length===1,'only the speaker has a copy');
  original.replaceString='bad';
  current.data.extensions.regex_scripts[0].replaceString='bad';
  check(world.formatAsTavernRegexedString('xx held')==='yx bound' &&
    e.getScriptsByType(1)[0].replaceString==='y','in-memory mutations do not grant permission');
  for (const kind of [0,2,-1,undefined]) await assert.rejects(e.saveScriptsByType(list,kind),/read-only/);
  check(!calls.length,'global and preset cannot be redirected to chat');
  await assert.rejects(e.saveScriptsByType(list,1),/not approved/);
  check(calls.length===1 && calls[0].scope==='character' && calls[0].avatar==='second.png' &&
    calls[0].session==='branch' && calls[0].revision==='r1','target is bound to the page');
  check(current.data.extensions.regex_scripts[0].replaceString==='y' &&
    world.formatAsTavernRegexedString('xx')==='yx','denial discards tentative copies');
  current.avatar=other.avatar;
  await assert.rejects(e.saveScriptsByType(list,1),/editable/);
  check(calls.length===1 && !e.isScopedScriptsAllowed(current),'avatar mutation never reroutes a write');
}
{
  let approve;
  const {world,engine:e,current,calls,emitted}=page({save:()=>new Promise(resolve=>{approve=resolve;})});
  const list=e.getScriptsByType(1);
  list[0].findRegex='/x/g';
  list[0].replaceString='z';
  list[0].runOnEdit=true;
  const pending=e.saveScriptsByType(list,1);
  await assert.rejects(e.saveScriptsByType([],1),/pending/);
  check(calls.length===1 && world.formatAsTavernRegexedString('xx')==='yx','pending review is not applied');
  const reply={...access,revision:'r2',hasRunOnEdit:[true],
    rows:[{...card,find_regex:'/x/g',replace_string:'z',run_on_edit:true},binding]};
  approve(reply);
  await pending;
  check(current.data.extensions.regex_scripts[0].runOnEdit && e.getScriptsByType(1)[0].replaceString==='z' &&
    world.formatAsTavernRegexedString('xx held')==='zz bound','approved data replaces only the local actor list');
  const repeated=e.saveScriptsByType(e.getScriptsByType(1),1);
  approve(reply);
  await repeated;
  check(calls.at(-1).revision==='r2' && emitted.filter(name=>name==='saved').length===1,
    'no-op reuses current revision and does not loop settings events');
  const bad=e.saveScriptsByType([],1);
  approve({...reply,avatar:'first.png'});
  await assert.rejects(bad,/refreshed/);
  check(e.getScriptsByType(1).length===1,'foreign receipts cannot erase the active list');
  const remove=e.saveScriptsByType([],1);
  approve({...access,revision:'r3',ids:[],hasRunOnEdit:[],rows:[binding]});
  await remove;
  check(!e.getScriptsByType(1).length && world.formatAsTavernRegexedString('xx held chat')==='xx bound local',
    'confirmed clear retains bindings and session rules');
}
for (const options of [{rewinding:true},{metadata:null},{metadata:{...access,avatar:'first.png'}}]) {
  const {engine,calls}=page(options);
  await assert.rejects(engine.saveScriptsByType([],1));
  check(!calls.length,'no writes on replay or missing verified speaker metadata');
}
const host=read('App/Story/StoryTavernRegexHost.swift');
const section=host.slice(host.indexOf('if scope == "character"'),host.indexOf('guard scope == "session"'));
check(/checkCurrent[\s\S]*await ask[\s\S]*interactive: interactive\)[\s\S]*authorized\(\)[\s\S]*edit\.save/.test(section),
  'approval is rechecked before saving');
for (const file of ['StoryPersistentWebHost','StoryGameplayEnhancementSheets']) {
  const bridge=read('App/Story/'+file+'.swift').split('case "replaceTavernRegexes":')[1].split('resolveHostCallRaw')[0];
  check(bridge.includes('!Task.isCancelled') && bridge.includes('projectedSpeaker == target') &&
    bridge.includes('didSaveCard:'),'cancellation, identity and callback '+file);
}
console.log('OFFLINE_SCOPED_REGEX checks='+count+' native=0 network=0');
