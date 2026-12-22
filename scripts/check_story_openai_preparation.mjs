// Exercise the embedded browser implementation with synthetic text only.
// No extension, credentials, user files, native bridge or network involved.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';
import {webcrypto} from 'node:crypto';

const swift=readFileSync(new URL('../App/Story/StoryTavernBrowserRuntime.swift',import.meta.url),'utf8');
const program=new vm.Script(swift.split('static let javascript = #"""')[1].split('"""#')[0]);
let checks=0;
function check(value,note){assert.ok(value,note);checks++;}
const post=[], events=[];
const prompt=(identifier,content='',extra={})=>({identifier,content,enabled:true,role:'system',...extra});
const slot=identifier=>prompt(identifier,'',{marker:true});
const prompts=[slot('worldInfoBefore'),prompt('main','Voice of {{char}} for {{user}}'),slot('charDescription'),
  slot('personaDescription'),slot('scenario'),slot('worldInfoAfter'),prompt('hidden','disabled'),
  slot('dialogueExamples'),prompt('deep','first',{injection_position:1,injection_order:90,injection_depth:1}),
  prompt('special','regenerate',{injection_trigger:['regenerate']}),slot('chatHistory'),
  prompt('jailbreak','fixed',{forbid_overrides:true}),prompt('unlisted','ignore')];
const order=prompts.filter(p=>p.identifier!=='unlisted').map(({identifier})=>({identifier,enabled:identifier!=='hidden'}));
const settings={model:'mock',prompts,prompt_order:[{character_id:'other',order:[{identifier:'hidden'}]},
  {character_id:100001,order}],openai_max_context:4096,openai_max_tokens:200,wi_format:'World {0}',
  new_example_chat_prompt:'Demo',scenario_format:'Scene {{scenario}}',new_group_chat_prompt:'Start',group_nudge_prompt:'Turn {{char}}'};
const bus={on(){},off(){},async emit(type,payload){
  if(type==='ready'){events.push(payload.dryRun);payload.chat.push({role:'system',content:'event'});}
}};
const context={chat:[{mes:'do not import hidden data'}],extensionSettings:{},name1:'Lee',name2:'Anne',
  chatCompletionSettings:settings,eventSource:bus,event_types:{CHAT_COMPLETION_PROMPT_READY:'ready'}};
const world={URL,TextEncoder,TextDecoder,atob,btoa,crypto:webcrypto,setTimeout,clearTimeout,Event,AbortController,DOMException,
  document:{getElementById:()=>null,body:{dataset:{}}},SillyTavern:{getContext:()=>context},
  __stOpenAIModule:{oai_settings:settings},__stScriptModule:{},__stEventSource:bus,
  TavernHelper:{getVariables:()=>({}),replaceVariables:()=>{},setExtensionPrompt:()=>assert.fail('duplicate write')}};
world.window=world;
vm.createContext(world);program.runInContext(world);
world.__yjInstall({session:'test',catalog:{cast:[{name:'Other',avatar:'2.png'},{name:'Anne',avatar:'1.png',speaker:true}],
  personaDescription:'traveller'}},[],[],entry=>post.push(entry),()=>assert.fail('model or native request'));
const module=await world.__yjImportHost('/scripts/openai.js');
const {promptManager:manager,parseExampleIntoIndividual:parse,prepareOpenAIMessages:prepare}=module;
const script=await world.__yjImportHost('/script.js');
check(manager.serviceSettings===settings && manager.activeCharacter.name==='Anne','live model projection');
check(manager.getPromptOrderForCharacter(manager.activeCharacter)===order,'fallback to active global order');
check(manager.getPromptOrderForCharacter({id:'other'})[0].identifier==='hidden','exact character order');
const sample='{Example Dialogue:}\r\nLee: hello\r\nsecond line\r\nAnne: reply\r\nOther: second reply';
const examples=parse(sample);
check(examples.length===3 && examples[0].name==='example_user' && examples[0].content==='Lee: hello\nsecond line',
  'example speaker, multiline preservation and group prefix');
check(examples[2].name==='example_assistant' && examples[2].content==='Other: second reply' &&
  examples.every(x=>x.role==='system'),'distinct group speakers');
check(parse(sample,false)[1].content==='reply' && parse('no known name').length===0,'suppress names or skip unlabeled text');
const ext=script.extension_prompts;
const writes=()=>post.filter(row=>row.type==='extensionPromptEdit');
script.setExtensionPrompt('memory','prior',1,1,false,0);
const saved={...ext.memory};
script.setExtensionPrompt('memory','recall',1,1,false,0);
script.setExtensionPrompt('tail','near',1,0,false,2);
script.setExtensionPrompt('lead','before',2,0,false,0);
script.setExtensionPrompt('follow','after',0,0,false,1);
check(writes().length===5 && writes().every(row=>row.action==='set'),'one native edit per assignment');
const history=[{role:'user',content:'now boundary'},{role:'assistant',content:'last'},{role:'user',content:'first turn'}];
const input={messages:history,messageExamples:[examples],extensionPrompts:ext,charDescription:'guide',
  worldInfoBefore:'one',worldInfoAfter:'two',scenario:'bridge',systemPromptOverride:'Override {{original}}',
  jailbreakPromptOverride:'forbidden',quietPrompt:'quiet',type:'normal'};
const [chat,counts]=await prepare(input,true);
const sequence=Array.from(chat,x=>x.content);
assert.deepEqual(sequence,['World one','before','Override Voice of Anne for Lee','after','guide','traveller',
  'Scene bridge','World two','Demo','Lee: hello\nsecond line','Anne: reply','Other: second reply','Start',
  'first turn','last','first','recall','now boundary','near','Turn Anne','fixed','quiet','event']); checks++;
check(chat.find(x=>x.content==='now boundary')?.role==='user' && chat.find(x=>x.content==='near')?.role==='assistant',
  'retain user boundary and role at depth zero');
check(chat.find(x=>x.content==='Anne: reply')?.name==='example_assistant' && history[0].content==='now boundary',
  'examples retain names and input is unchanged');
check(counts.estimated && counts.total>0 && counts.droppedHistoryAndInjections===0 && events.join()==='true',
  'explicit estimate and single dry-run ready event');
check(!sequence.some(value=>/disabled|regenerate|forbidden|ignore|hidden data/.test(value)),
  'active prompts only, no hidden default history');
for(const key of Object.keys(ext))delete ext[key];
ext.memory={...saved};
ext.untracked={value:'do not persist',position:1,depth:0};delete ext.untracked;
check(writes().length===10 && writes().slice(5,9).every(row=>row.action==='delete') &&
  writes().at(-1).action==='restore' && writes().at(-1).content==='prior',
  'delete and restore only explicitly assigned keys');
check(!script.setExtensionPrompt('bad','no',1,-1,false,0) && !ext.bad,'invalid depth has no write');
const old=manager.activeCharacter;
manager.activeCharacter=null;
const missing=await prepare(input,true);
check(missing[0]===null && missing[1]===false,'no fabricated active character');
manager.activeCharacter=old;
settings.openai_max_context=300;
settings.prompt_order=[{character_id:old.id,order:[{identifier:'chatHistory',enabled:true}]}];
const [short,estimated]=await prepare({messages:[history[0],{role:'assistant',content:'a'.repeat(1000)}],extensionPrompts:{}},false);
check(short.some(x=>x.content==='now boundary') && !short.some(x=>x.content.startsWith('aaa')) &&
  estimated.droppedHistoryAndInjections===1 && events.join()==='true,false','newest-first budget and actual ready flag');
settings.openai_max_context=100;
await assert.rejects(prepare({messages:history},true),/context window/);checks++;
settings.openai_max_context=4096;
await assert.rejects(prepare({messages:[{role:'tool',content:'not text-only'}]},true),/Unsupported/);checks++;
await assert.rejects(prepare({messages:history,quietImage:'not available'},true),/Only text/);checks++;
settings.prompt_order[0].order[0].enabled=false;
await assert.rejects(prepare({messages:history},true),/history is disabled/);checks++;
// A dry-run consumer installs a temporary prompt order, decorates a named
// history message and listens for the prepared text. No extension source.
settings.prompt_order=[{character_id:100001,order}];
context.chat.splice(0,context.chat.length,
  {name:'Lee',is_user:true,mes:'old question'},
  {name:'Lee',is_user:true,is_system:true,mes:'do not include'},
  {name:'Anne',is_user:false,mes:'selected answer'});
const {PromptCollection}=await world.__yjImportHost('/scripts/PromptManager.js');
const {Generate}=script;
const timeline=[], captures=[];
Object.assign(context.event_types,{GENERATION_STARTED:'begin',GENERATION_AFTER_COMMANDS:'commands',
  GENERATION_ENDED:'end',CHAT_COMPLETION_SETTINGS_READY:'settings',GENERATE_AFTER_DATA:'after-data'});
const controller=new AbortController();
let cancelOnReady=false;
bus.emit=async function(type,...args) {
  timeline.push([type,...args]);
  if(type==='ready'){
    captures.push(args[0]);
    if(cancelOnReady) controller.abort();
  }
};
const initialManager={getPromptCollection:manager.getPromptCollection,preparePrompt:manager.preparePrompt,
  isPromptDisabledForActiveCharacter:manager.isPromptDisabledForActiveCharacter,setChatCompletion:manager.setChatCompletion};
const before=JSON.stringify(manager.messages);
const seenHistory=[];
try {
  manager.getPromptCollection=function(type) {
    check(type==='quiet','uses caller-specified prompt type');
    return new PromptCollection(this.preparePrompt(prompt('main','temporary {{char}}')),
      this.preparePrompt(slot('chatHistory')));
  };
  manager.isPromptDisabledForActiveCharacter=()=>false;
  manager.preparePrompt=function(input,...args) {
    const output=initialManager.preparePrompt.call(this,input,...args);
    if(input.identifier.startsWith('chatHistory-')) {
      seenHistory.push([input.identifier,input.name,input.role]);
      if(input.name==='Anne')output.content='chosen '+output.content;
    }
    return output;
  };
  manager.setChatCompletion=()=>{};
  check(await Generate('quiet',{signal:controller.signal},true)===undefined,'preview has no model reply');
} finally {Object.assign(manager,initialManager);}
assert.deepEqual(seenHistory,[['chatHistory-2','Anne','assistant'],['chatHistory-1','Lee','user']]);checks++;
assert.deepEqual(timeline.map(([type])=>type),['begin','commands','ready','after-data']);checks++;
check(timeline[0][2].signal===controller.signal && timeline[1][2].signal===controller.signal &&
  timeline[1][3] && timeline[0][3] && timeline[3][2],'preserve signal and dryRun flags');
const preview=captures[0], contents=preview.chat.map(m=>m.content);
check(preview.dryRun && contents.includes('chosen selected answer') && contents.includes('temporary Anne') &&
  !contents.includes('do not include') && contents.indexOf('old question')<contents.indexOf('chosen selected answer'),
  'only projected, formatted history in chronological order');
check(timeline.at(-1)[1].prompt===preview.chat && before===JSON.stringify(manager.messages),
  'event sees the same prepared prompt and can suppress inspection changes');
check(context.chat.at(-1).mes==='selected answer' && !order.some(p=>p.content),'no transcript or template write');
cancelOnReady=true;
await assert.rejects(Generate('quiet',{signal:controller.signal},true),e=>e?.name==='AbortError');checks++;
check(timeline.at(-1)[0]==='ready','abort stops final data and releases preparation');
const afterCancel=timeline.length;
await assert.rejects(Generate('quiet',{signal:controller.signal},true),e=>e?.name==='AbortError');checks++;
check(timeline.length===afterCancel,'pre-cancelled request emits nothing');
cancelOnReady=false;
await manager.tryGenerate();
check(manager.messages.some(m=>m.content==='Voice of Anne for Lee') &&
  !manager.messages.some(m=>m.content==='temporary Anne') && manager.estimatedTokens>0,
  'next preview uses the restored manager');
await assert.rejects(Generate('quiet',{force_chid:'another'},true),/speaker/);checks++;
await assert.rejects(Generate('normal'),/theater/);checks++;
check(!timeline.some(([type])=>type==='settings' || type==='end'),'dry-run skips delivery and model settings');
// A preset can use the long or short names in the same template. Values have
// already been prepared by the caller and must not execute as a second template.
const [aliases]=await prepare({...input,charPersonality:'calm',scenario:'{{char}} arrives',
  systemPromptOverride:'{{original}} / {{charDescription}}|{{charPersonality}}|{{charScenario}} / {{description}}|{{personality}}|{{scenario}}'},true);
check(aliases.filter(row=>row.content==='Voice of Anne for Lee / guide|calm|{{char}} arrives / guide|calm|{{char}} arrives').length===1,
  'a single speaker supplies both names without reparsing the replacement');
check(!post.some(row=>['generateRaw','virtualBackendFetch','serviceFetch','agentToolRequest'].includes(row.type)),
  'assembly never starts transport');
console.log('OFFLINE_CHAT_PREPARATION checks='+checks+' native=0 network=0');
