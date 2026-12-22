// Exercise only the project's own JS bridge and import template in a fresh VM.
// Requests below have local test receipts, with no plugins, account or network.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {webcrypto} from 'node:crypto';
import vm from 'node:vm';

const read=path=>readFileSync(new URL('../'+path,import.meta.url),'utf8');
const browser=read('App/Story/StoryTavernBrowserRuntime.swift');
const rewrite=read('Sources/ReaderDomain/StoryTavernLiveImport.swift');
const program=new vm.Script(browser.split('static let javascript = #"""')[1].split('"""#')[0]);
const binding=rewrite.match(/bindings\.append\("([^"\r\n]+)"\)/)[1];
function declaration(key,alias,module) {
  return binding.replaceAll('\\(key)',key).replaceAll('\\(alias)',alias)
    .replaceAll('\\(value)',module+'.'+key).replaceAll('\\(prefix)','').replaceAll('\\(owner)',''); // Inline script.
}
let count=0;
const check=(ok,note)=>{assert.ok(ok,note);count++;};

const first={avatar:'first.png',name:'A',description:'One'};
const next={avatar:'second.png',name:'B',description:'Two'};
const projection={grant:'ticket',active:first.avatar,users:[first,next]};
async function panel(rewinding=false,manual=false) {
  const calls=[],events=[];
  const live={chat:[],name1:first.name,name2:'Actor',extensionSettings:{},event_types:{},
    powerUserSettings:{personas:{outside:'hidden'},persona_descriptions:{outside:{description:'hidden'}}},
    eventSource:{on(){},off(){},async emit(type,avatar) {
      events.push({type,avatar,name:world.getContext().name1,live:world.inspect().current});
    }}};
  const world={URL,TextDecoder,TextEncoder,setTimeout,clearTimeout,atob,btoa,AbortController,DOMException,Event,
    crypto:webcrypto,__stOpenAIModule:{oai_settings:{}},__stScriptModule:{},__stEventSource:live.eventSource,
    document:{body:{dataset:{}},getElementById(){return null;}},SillyTavern:{getContext:()=>live},
    TavernHelper:{getVariables(){return {};},replaceVariables(){},setChatMessages(){}}};
  world.window=world;
  vm.createContext(world);program.runInContext(world);
  const runtime=world.__yjInstall({session:'local',catalog:{personaDescription:first.description},rewinding,manual},[],[],
    ()=>{},message=>new Promise((resolve,reject)=>calls.push({message,resolve,reject})));
  const module=await world.__yjImportHost('/scripts/personas.js');
  const power=(await world.__yjImportHost('/scripts/power-user.js')).power_user;
  const script=await world.__yjImportHost('/script.js');
  new vm.Script([declaration('user_avatar','current','__stPersonaModule'),
    declaration('user_avatar','mirror','__stScriptModule'),declaration('name1','name','__stScriptModule'),
    'window.inspect=()=>({current,mirror,name});'].join('\n')).runInContext(world);
  return {world,module,script,power,runtime,calls,events};
}

{
  const {world,module:m,script,power,runtime:r,calls,events}=await panel();
  const visible=async()=>Array.from(await m.getUserAvatars(false),key=>({
    key,name:power.personas[key],description:power.persona_descriptions[key].description,
    current:key===world.inspect().current
  }));
  check(!(await visible()).length && !world.inspect().current && !world.inspect().mirror,'private before sharing');
  check(!power.personas.outside && !power.persona_descriptions.outside,'no inherited persona library');
  await assert.rejects(m.setUserAvatar(next.avatar),/Share/);
  check(r.receiveSharedPersonas(projection)===projection.grant,'projection installation receipt');
  assert.deepEqual(await visible(),[
    {key:first.avatar,name:'A',description:'One',current:true},
    {key:next.avatar,name:'B',description:'Two',current:false}
  ]);
  check(script.getThumbnailUrl('persona',next.avatar)===script.default_user_avatar,'no avatar file access');
  check(script.user_avatar===m.user_avatar && script.user_avatar===world.inspect().mirror,'consistent aliases');
  await m.setUserAvatar(first.avatar);
  for (const value of ['B','outside.png','/other.png',null,{},undefined])await assert.rejects(m.setUserAvatar(value));
  check(!calls.length && !events.length,'no request for unchanged or unknown identity');
  const declined=m.setUserAvatar(next.avatar);
  check(world.inspect().current===first.avatar && calls.length===1,'no optimistic identity change');
  const request=calls.at(-1);
  assert.deepEqual({...request.message},{type:'switchSharedPersona',grant:'ticket',avatar:'second.png'});
  await assert.rejects(m.setUserAvatar(next.avatar),/reviewed/);
  request.reject(new Error('declined'));
  await assert.rejects(declined,/declined/);
  check(!events.length && world.inspect().name==='A' && calls.length===1,'decline and concurrent call isolation');
  const mismatch=m.setUserAvatar(next.avatar);
  calls.at(-1).resolve({grant:'wrong',avatar:next.avatar});
  await assert.rejects(mismatch,/changed/);
  check(!events.length && world.inspect().current===first.avatar,'wrong receipt is not success');
  const changed=m.setUserAvatar(next.avatar,{toastPersonaNameChange:false,navigateToCurrent:false});
  calls.at(-1).resolve({grant:'ticket',avatar:next.avatar});
  await changed;
  check(world.inspect().current===next.avatar && world.inspect().mirror===next.avatar && world.inspect().name==='B',
    'approved identity updates captured imports');
  check(world.getContext().name1==='B' && world.getContext().userAvatar===next.avatar &&
    power.persona_description==='Two' && (await visible())[1].current,'updated panel fields');
  assert.deepEqual(events,[{type:'persona_changed',avatar:next.avatar,name:'B',live:next.avatar}]);
}
{
  const {world,module:m,power,runtime:r,calls,events}=await panel();
  r.receiveSharedPersonas(projection);
  const old=m.setUserAvatar(next.avatar);
  r.receiveSharedPersonas(null);
  check(!m.user_avatar && !(await m.getUserAvatars(false)).length && !Object.keys(power.personas).length &&
    !Object.keys(power.persona_descriptions).length,'revocation clears aliases and lists');
  r.receiveSharedPersonas({...projection,grant:'replacement',users:[first]});
  calls[0].resolve({grant:'ticket',avatar:next.avatar});
  await assert.rejects(old,/changed/);
  await assert.rejects(m.setUserAvatar(next.avatar),/Share/);
  check(!events.length && world.inspect().current===first.avatar && calls.length===1,'late reply cannot change replacement');
}
{
  const {module:m,runtime:r,calls}=await panel(true);
  r.receiveSharedPersonas(projection);
  await assert.rejects(m.setUserAvatar(next.avatar));
  check(!calls.length && !(await m.getUserAvatars(false)).length,'no sharing in a rewind projection');
}
{
  const {module:m,runtime:r,calls}=await panel(false,true);
  check(r.receiveSharedPersonas(projection)===null,'manual task has no persona authorization');
  await assert.rejects(m.setUserAvatar(next.avatar));
  check(!calls.length && !m.user_avatar,'no identity list in a task');
}
console.log('OFFLINE_PERSONA_SHARE checks='+count+' native=0 network=0');
