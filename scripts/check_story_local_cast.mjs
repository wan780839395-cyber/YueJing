// Only this project's JavaScript and synthetic data run in the VM.
// Swift tests cover the import parser. Here we use its actual JS template.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {webcrypto} from 'node:crypto';
import vm from 'node:vm';

const read=path=>readFileSync(new URL('../'+path,import.meta.url),'utf8');
const browser=read('App/Story/StoryTavernBrowserRuntime.swift');
const host=read('App/Story/StoryPersistentWebHost.swift');
const rewrite=read('Sources/ReaderDomain/StoryTavernLiveImport.swift');
const runtimeJS=new vm.Script(browser.split('static let javascript = #"""')[1].split('"""#')[0]);
const receipt=host.indexOf('const phaseResult=');
const boot=host.indexOf('let bootPromise;',receipt);
const start=host.indexOf('let announcedUser=null,',boot);
const dispatch=host.indexOf('window.__stDispatchHostPhase = async function',start);
const end=host.indexOf('let outputTurn=null;',start);
assert.ok(receipt>0 && boot>receipt && start>boot && dispatch>start && end>dispatch);
const dispatchJS=new vm.Script(host.slice(receipt,boot)+host.slice(start,end));
const binding=rewrite.match(/bindings\.append\("([^"\r\n]+)"\)/)[1];
function declaration(key,alias=key,source='__stScriptModule') {
  return binding.replaceAll('\\(key)',key).replaceAll('\\(alias)',alias)
    .replaceAll('\\(value)',source+'.'+key).replaceAll('\\(prefix)','').replaceAll('\\(owner)',''); // Inline script.
}
let checks=0;
function check(value,note){assert.ok(value,note);checks++;}

async function page(solo=false) {
  const calls=[],posts=[],events=[];
  const initialChat=[{turn_id:'last',name:'Anne',mes:'heard only',is_user:false}];
  const types={GENERATION_STARTED:'start',GENERATION_AFTER_COMMANDS:'commands',GENERATION_ENDED:'end',
    MESSAGE_RECEIVED:'message',CHARACTER_MESSAGE_RENDERED:'render',CHAT_CHANGED:'change'};
  const bus={on(){},off(){},async emit(type){
    events.push([type,world.captured().busy,world.captured().id]);
  }};
  const ctx={chat:initialChat,name1:'Player',name2:'Anne',eventSource:bus,event_types:types,extensionSettings:{}};
  const world={URL,TextEncoder,TextDecoder,setTimeout,clearTimeout,AbortController,DOMException,crypto:webcrypto,
    atob,btoa,Event,ReadableStream,Response,Blob,document:{body:{dataset:{}},getElementById(){return null;}},
    SillyTavern:{getContext:()=>ctx},__stScriptModule:{},__stOpenAIModule:{oai_settings:{}},__stEventSource:bus,
    TavernHelper:{getVariables:()=>({}),replaceVariables(){},setChatMessages(){},substituteParams:()=>ctx.name2},
    initialChat,stEventSource:bus,stEventTypes:types,postBridge:entry=>posts.push(entry),bootPromise:Promise.resolve(),
    syncPresetEntriesToHost(){},flushPendingStorage(){},outputTurn:null,presetName:'P'};
  world.window=world;
  vm.createContext(world);
  runtimeJS.runInContext(world);
  const speaker={name:'Anne',avatar:'b.png',speaker:true};
  const cast=solo?[speaker]:[{name:'Cam',avatar:'a.png'},speaker,{name:'Anne',avatar:'c.png'}];
  const catalog={cast,card:{name:'Anne',description:'owner bio'},character:['owner book'],names:['owner book'],
    cardSharing:{avatar:'b.png',writable:['field'],fingerprint:'owner',revisions:{},fields:{field:'owner field'}},
    cardRegexAccess:{avatar:'b.png',revision:'r1',ids:['from-card'],hasRunOnEdit:[false]},
    cardRegexes:[{scope:'character',id:'one',script_name:'local',find_regex:'x',replace_string:'y',
      enabled:true,stages:['display'],placement:[2],trimStrings:[],tavern:true}]};
  world.runtime=world.__yjInstall({session:'room',catalog},[],[],message=>posts.push(message),async message=>{
    calls.push(message);
    throw new Error('unapproved native call');
  });
  const script=await world.__yjImportHost('/script.js');
  const group=await world.__yjImportHost('/scripts/group-chats.js');
  const engine=world.__stRegexModule;
  // Use separate synthetic status getters to test the setter-free import
  // refresh contract, independently of native model/stream availability.
  world.status={online_status:null,streamingProcessor:undefined};
  new vm.Script([
    declaration('this_chid','id'),declaration('name2','who'),declaration('is_group_generating','busy','__stGroupModule'),
    declaration('is_send_press','pressed'),declaration('isChatSaving','saving'),
    declaration('online_status','state','status'),declaration('streamingProcessor','stream','status'),
    declaration('online_status','connection'),declaration('streamingProcessor','processor'),
    'window.captured=()=>({id,who,busy,pressed,saving,state,stream,connection,processor});'
  ].join('\n')).runInContext(world);
  dispatchJS.runInContext(world);
  const phase=(name,fields={},id='phase')=>world.__stDispatchHostPhase(JSON.stringify({phase:name,...fields}),id);
  return {world,script,group,engine,phase,calls,posts,events};
}

{
  const {world:w,script:s,group,engine,phase,calls,posts,events}=await page();
  const {getContext:context,characters:actors,setCharacterId:select,setCharacterName:name}=s;
  const before=context();
  const owner=actors[1], peer=actors[0], twin=actors[2];
  check(w.captured().id===1 && w.captured().who==='Anne' && !w.captured().busy,'initial imports');
  check(w.captured().state===null && w.captured().stream===undefined,'preserve null vs undefined on import');
  w.status.online_status=false;w.status.streamingProcessor={partial:true};
  w.runtime.refreshHostBindings('online_status','streamingProcessor');
  check(w.captured().state===false && w.captured().stream===w.status.streamingProcessor,'live status reread');
  check(w.captured().processor===null && w.captured().connection==='no_connection','no invented initial connection');
  const controller=new AbortController();
  w.runtime.beginHostTransfer('transfer',controller,true);
  const processor=w.captured().processor;
  check(processor===s.streamingProcessor && processor.abortController===controller,'active stream named import');
  w.runtime.recordHostStatus('old',200);
  check(w.captured().connection==='no_connection','no status from a retired transfer');
  w.runtime.recordHostStatus('transfer',200);
  check(w.captured().connection===s.online_status && s.online_status!=='no_connection','matching transfer status reread');
  w.runtime.endHostTransfer('transfer',true);
  check(processor.isFinished && !processor.isStopped && !controller.signal.aborted,'successful stream is not aborted');
  check(group.selected_group==='room' && group.groups[0].members.join(',')==='a.png,b.png,c.png','projected roster');
  const task={scope:'session',id:'turn',commands:'synthetic'};
  await w.runtime.execute(task,declaration('this_chid','local')+'window.first=()=>local;');
  await w.runtime.execute(task,declaration('this_chid','local')+'window.second=()=>local;');
  select('0');name('Cam');
  check(w.first()===1 && w.second()==='0','repeated tasks refresh only their latest compiled binding');
  check(s.this_chid==='0' && s.name2==='Cam' && context().characterId==='0' && context().name2==='Cam','id and name');
  check(w.captured().id==='0' && w.captured().who==='Cam','captured aliases change synchronously');
  check(w.getCharacter('current')===peer && w.getCharaFilename()==='a' && w.getCurrentCharacterName()==='Cam','current helpers');
  check(s.substituteParams('{{char}}')==='Cam' && s.baseChatReplace('{{char}}')==='Cam','current macro value');
  check(context().promptManager.preparePrompt({content:'{{char}}'}).content==='Cam','preview macro sees current name');
  await assert.rejects(s.Generate('normal',{},true),/projected speaker/);
  check(context().chat===before.chat && context().chat.length===1 && context().chat[0].mes==='heard only' &&
    context().groupId===before.groupId && context().chatId===before.chatId,'no transcript or group switch');
  check(!peer.description && !peer.data.extensions.field && !peer.data.extensions.world &&
    !peer.data.extensions.regex_scripts && owner.description==='owner bio','no field transfer');
  check(w.getCharWorldbookNames().primary===null && !engine.isScopedScriptsAllowed(owner) &&
    !engine.getScriptsByType(1).length && !w.getTavernRegexes('character').length,'no owner defaults while inspecting a peer');
  await assert.rejects(s.writeExtensionField(1,'field','changed'),/permission/);
  await assert.rejects(engine.saveScriptsByType([],1),/editable/);
  check(!calls.length,'cross-character writes stopped before native bridge');
  select(twin);name('Anne');
  check(s.this_chid==='2' && s.findChar({name:'Anne'})===twin && w.getCharaFilename()==='c','duplicate name by reference');
  select(undefined);name('');
  check(w.captured().id===undefined && !w.getCharacter('current') && !context().name2,'clear temporary selection');
  select(before.characterId);name(before.name2);
  check(w.captured().id===before.characterId && context().characterId===before.characterId && w.getCharacter()===owner &&
    w.getCharLorebooks().primary==='owner book' && engine.getScriptsByType(1).length===1,'restore original ID type and scope');
  for (const value of [false,null,-1,3,1.5,'01','1e0','0x0','Anne','a.png',{...peer}]) {
    assert.throws(()=>select(value),/on-stage/);
  }
  actors.push({name:'outside',avatar:'extra.png'});
  group.groups[0].members.push('extra.png');
  assert.throws(()=>select(3),/on-stage/);
  actors[0]=actors[3];
  assert.throws(()=>select(0),/on-stage/);
  actors[0]=peer;
  select(0n);
  assert.throws(()=>name('unknown'),/does not match/);
  check(w.captured().id===1 && w.captured().who==='Anne','reject invalid roster and restore on name mismatch');
  s.setSendButtonState(true);
  check(w.captured().pressed && !group.is_group_generating,'send-button changes do not impersonate generation');
  s.setSendButtonState(false);
  const queued=s.saveChatDebounced();
  check(w.captured().saving && s.isChatSaving,'queued write visible to captured named import');
  s.cancelDebouncedChatSave();
  check(!(await queued) && !w.captured().saving && !s.isChatSaving,'queued write cancellation is visible');
  select(peer);
  await phase('pre_generation',{chatID:'room',generationType:'normal',pendingUserJSON:'[]',groupGenerationID:'old',generationID:'old'});
  check(events.some(([key,busy,id])=>key==='commands' && busy && id===1),'real host command hook sees active speaker');
  check(w.captured().busy && group.is_group_generating,'group busy throughout request');
  w.runtime.beginGroupGeneration('next');w.runtime.endGroupGeneration('old');
  check(group.is_group_generating,'late completion cannot clear a newer projection');
  w.runtime.endGroupGeneration('next');
  check(!w.captured().busy,'matching completion clears busy');
  await phase('post_reply',{groupReply:true,turnID:'last'});
  check(events.some(([key,busy])=>key==='end' && busy) && !w.captured().busy,'reply handlers run before group clears');
  await phase('pre_generation',{chatID:'room',generationType:'quiet',pendingUserJSON:'[]'});
  check(!w.captured().busy,'quiet hooked requests are not group generation');
  check(events.filter(([type])=>type==='change').length===1 &&
    events.findIndex(([type])=>type==='change')<events.findIndex(([type])=>type==='commands'),
    'one initial chat change before commands, none for the same initialized room');
  w.runtime.beginGroupGeneration('leaving');select(peer);
  await phase('chat_changed',{chatID:'room'});
  check(!w.captured().busy && w.captured().id===1,'chat change resets both local selections and activity');
  check(events.filter(([type])=>type==='change').length===2,'an explicit change still reaches listeners');
  const done=posts.filter(row=>row.type==='hookDone');
  check(done.length===4 && done.every(row=>row.phaseID==='phase' && row.failedPhase===false &&
    typeof row.requestWork==='boolean' && typeof row.output==='boolean' && Array.isArray(row.tools)),
    'every real phase returns exactly one complete success receipt');
  check(!posts.some(row=>row.type==='scriptError') && !calls.length,'no script errors, network, key, save or model calls');
}
{
  const {world,group}=await page(true);
  world.runtime.beginGroupGeneration('single');
  check(!world.captured().busy && group.selected_group===null,'no synthetic group on solo page');
}
console.log('OFFLINE_LOCAL_CAST checks='+checks+' native=0 network=0');
