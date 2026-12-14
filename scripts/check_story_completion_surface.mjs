// Exercise only the embedded host. No extension source, credentials,
// persistent state, network, real model or third-party package is loaded.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';
import {webcrypto} from 'node:crypto';

const swift=readFileSync(new URL('../App/Story/StoryTavernBrowserRuntime.swift',import.meta.url),'utf8');
const runtime=new vm.Script(swift.split('static let javascript = #"""')[1].split('"""#')[0]);
let checks=0;
function check(value,note) {assert.ok(value,note);checks++;}
function equal(value,expected,note) {
  assert.deepEqual(structuredClone(value),expected,note);
  checks++;
}
async function reject(promise,pattern) {await assert.rejects(promise,pattern);checks++;}
let syntheticRequests=0;
async function page({binding,profiles=[],manual=false,review,mainApi='openai',presetName=''}={}) {
  const events=[],calls=[],notices=[],hooks=new Map();
  const eventSource={
    on(key,fn){hooks.set(key,fn);},
    off(key){hooks.delete(key);},
    async emit(key,...args){events.push([key,...args]);await hooks.get(key)?.(...args);}
  };
  const prompts=[
    {identifier:'main',role:'system',content:'Hello {{char}}'},
    {identifier:'extra',role:'system',content:'Act two'},
    {identifier:'dialogueExamples',marker:true},{identifier:'chatHistory',marker:true}
  ];
  const state={model:'mock',chat_completion_source:'custom',stream_openai:false,show_thoughts:false,
    names_behavior:1,prompts,prompt_order:[{character_id:100001,order:prompts.map(({identifier})=>({identifier,enabled:true}))}],
    openai_max_context:4096,openai_max_tokens:110,temp_openai:0.4,squash_system_messages:true,
    new_group_chat_prompt:'Begin',new_example_chat_prompt:'Examples',group_nudge_prompt:'Go'};
  if(binding)state.yj_model_binding=structuredClone(binding);
  const power={custom_stopping_strings:'["{{user}}",""]',custom_stopping_strings_macro:true};
  const context={name1:'Lee',name2:'Anne',mainApi,extensionSettings:{},chat:[{mes:'unrequested'}],powerUserSettings:power,
    eventSource,event_types:{CHAT_COMPLETION_PROMPT_READY:'prompt',CHAT_COMPLETION_SETTINGS_READY:'settings',
      GENERATION_STOPPED:'stop',GENERATE_AFTER_COMBINE_PROMPTS:'combined'},
    chatCompletionSettings:state};
  if(manual)context.savedModelProfiles=structuredClone(profiles);
  else context.extensionSettings.connectionManager={enabled:true,profiles:structuredClone(profiles)};
  const sandbox={URL,TextDecoder,TextEncoder,atob,btoa,setTimeout,clearTimeout,Event,AbortController,DOMException,crypto:webcrypto,
    document:{body:{dataset:{}},getElementById:()=>null,createElement:()=>({
      duration:2,set src(url){assert.match(url,/^data:(audio|video)\//);this.onloadedmetadata();}
    })},
    Image:class {set src(url){assert.match(url,/^data:image\//);this.width=1024;this.height=512;this.onload();}},
    toastr:{error:message=>notices.push(message)},
    __stScriptModule:{},__stOpenAIModule:{oai_settings:state},__stEventSource:eventSource,
    SillyTavern:{getContext:()=>context},TavernHelper:{getLoadedPresetName:()=>presetName,getVariables:()=>({}),replaceVariables:()=>assert.fail('storage write')}};
  sandbox.window=sandbox;
  vm.createContext(sandbox);
  runtime.runInContext(sandbox);
  const cast=[{name:'Other',avatar:'a'},{name:'Anne',avatar:'b',speaker:true}];
  const host=sandbox.__yjInstall({session:'isolated',catalog:{cast},manual},[],[],()=>assert.fail('unexpected post'),async(payload,progress,signal)=>{
    if(review && payload.type==='generatePluginTurn')return review(structuredClone(payload));
    assert.equal(payload.type,'generateRaw');
    calls.push({payload:structuredClone(payload),signal});
    syntheticRequests++;
    if(payload.messages?.[0]?.content==='wait' || payload.prompt==='wait') {
      return new Promise((resolve,reject)=>{
        signal.addEventListener('abort',()=>reject(new DOMException('Aborted','AbortError')),{once:true});
        progress?.('started',true);
      });
    }
    progress?.('first',true);
    progress?.('first last',true);
    return 'first last';
  });
  const module=name=>sandbox.__yjImportHost('/scripts/'+name+'.js');
  return {state,power,context,events,calls,notices,sandbox,host,api:sandbox.SillyTavern.getContext(),openai:await module('openai'),
    prompts:await module('PromptManager'),stops:await module('power-user')};
}

const {state,power,context,events,calls,notices,sandbox,openai,prompts,stops}=await page();
const {ChatCompletion,Message,MessageCollection,promptManager:manager}=openai;
const {Prompt,PromptCollection}=prompts;
check(state.send_if_empty.trim()==='' && !JSON.stringify(state).includes('send_if_empty'),
  'old page can read the optional empty input without adding a saved setting');
Object.assign(state,{send_if_empty:'continue'});
openai.refreshActivePreset();
check(state.send_if_empty==='continue' && Object.keys(state).includes('send_if_empty'),'real setting replaces read default');
delete state.send_if_empty;
openai.refreshActivePreset();
check(state.send_if_empty==='' && !Object.keys(state).includes('send_if_empty'),'refresh drops the previous preset fallback');
check(sandbox.__stOpenAIModule===openai && sandbox.__stPromptModule===prompts &&
  sandbox.__stPowerUserModule===stops,'static and dynamic exports share identity');
check(openai.setupChatCompletionPromptManager(state)===manager &&
  openai.setupChatCompletionPromptManager({})===manager && manager.serviceSettings===state,
  'reuse the active manager, ignore foreign replacement settings');
check(manager.isValidName('a_A9') && !manager.isValidName('a-b') && !manager.isValidName('x'.repeat(65)) &&
  manager.sanitizeName('li 李')==='li__' && manager.sanitizeName('1'.repeat(80)).length===64,'name mode and its protocol limit');
const main=manager.getPromptCollection('normal').get('main');
check(main instanceof Prompt && main.content==='Hello Anne' && state.prompts[0].content==='Hello {{char}}',
  'prompt construction expands names without modifying the preset');
const row=new Prompt({identifier:'role',role:'system',content:'Voice'});
row.injection_trigger.push('normal');
check(row.extension===false && row.injection_order===100 && new Prompt().injection_trigger.length===0,'per-prompt defaults');
const ordered=new PromptCollection(row);
ordered.override(main,0);
check(ordered.get('main')===main && ordered.overriddenPrompts.join()==='main','replacement inspection');

const raw=[
  {name:'Lee',is_user:true,mes:'first\r\nline'},
  {name:'Other',mes:'ignore',extra:{[Symbol.for('ignore')]:true}},
  {name:'Anne',mes:'hidden',hidden:true},
  {name:'Other',mes:'other',extra:{model:'mock',api:'custom',reasoning:'not speaker'}},
  {name:'Anne',mes:'report',is_hearing_projection:true,
    extra:{reasoning:'unshared',model:'mock',api:'custom',media:[{url:'unshared'}]}},
  {name:'Aside',mes:'story',extra:{type:'narrator'}},
  {name:'Anne',mes:'latest',extra:{model:'mock',api:'custom',reasoning:'same',reasoning_signature:'s',
    tool_invocations:[{id:'x',name:'clock',parameters:'{}',reasoning:'context',signature:'u'}],
    media:[{url:'one'},{url:'two'}],media_display:'gallery',media_index:1}}
];
const history=openai.setOpenAIMessages(raw);
equal(history.map(item=>[item.role,item.content]),[
  ['assistant','latest'],['system','story'],['assistant','report'],['assistant','other'],['user','first\nline']
],'newest first, no excluded rows, narrator role');
check(history[0].mediaIndex===1 && history[0].mediaDisplay==='gallery' && history[0].reasoning==='same' &&
  history[0].signature==='s' && history[0].invocations[0].signature==='u','same origin metadata');
check(!JSON.stringify(history).match(/not speaker|unshared|unrequested/),'never rehydrate a hearing projection');
state.model='different';
const changed=openai.setOpenAIMessages(raw)[0];
check(!changed.invocations[0].signature && !changed.invocations[0].reasoning && !changed.reasoning && !changed.signature,
  'do not carry signatures between models');
changed.media[0].url='edit';
check(raw.at(-1).extra.media[0].url==='one' && raw.at(-1).extra.tool_invocations[0].signature==='u' &&
  raw[0].mes.includes('\r'),'source messages remain intact');
state.model='mock';
state.names_behavior=2;
equal(openai.setOpenAIMessages(raw).map(item=>item.content),
  ['Anne: latest','story','Anne: report','Other: other','Lee: first\nline'],'content name mode');
state.names_behavior=0;
check(openai.setOpenAIMessages(raw)[0].content==='Anne: latest' &&
  openai.setOpenAIMessages(raw).at(-1).content==='first\nline','group default name mode');
state.names_behavior=1;
const examples=openai.setOpenAIMessageExamples(['<START>\r\nLee: hi\r\nthere\r\nAnne: hello','<start>\nOther: welcome']);
equal(examples[0],[{role:'system',name:'example_user',content:'Lee: hi\nthere'},
  {role:'system',name:'example_assistant',content:'Anne: hello'}],'multiline example role and speaker');
check(examples[1][0].content==='Other: welcome','new example boundary');

const intro=await Message.fromPromptAsync(row);
const question=await Message.createAsync('user','question','user_input');
const answer=await Message.createAsync('assistant','answer','reply');
const count=question.getTokens();
check(count>0 && intro.role==='system' && intro.identifier==='role' && new Message().role==='system','local token estimate');
await question.setName('Lee');
check(question.getTokens()>count,'naming recomputes the estimate');
const completion=new ChatCompletion();
completion.setTokenBudget(600,100);
completion.reserveBudget(3);
completion.reserveBudget(answer);
completion.freeBudget(answer);
check(completion.tokenBudget===497 && completion.canAffordAll([intro,question,answer]),'budget reservation and release');
completion.add(new MessageCollection('history',question),3).add(new MessageCollection('main',intro),0);
completion.insertAtEnd(answer,'history');
completion.insertAtStart(new Message('system','hint','hint'),'history');
completion.insert(new Message('user','middle','edit'),'history',2);
check(completion.has('history') && completion.findMessageIndex('history')===3 &&
  completion.getMessages().getItemByIdentifier('main').hasItemWithIdentifier('role'),'sparse prompt positions');
equal(completion.getMessages().flatten().map(m=>m.content),['Voice','hint','question','middle','answer'],'ordered inserts');
check(completion.getTotalTokenCount()+completion.tokenBudget===497,'account for inserted messages exactly once');
const remaining=completion.tokenBudget;
completion.removeLastFrom('history');
check(completion.tokenBudget===remaining+answer.getTokens(),'refund removal');
completion.setOverriddenPrompts(['main']);
equal(completion.getOverriddenPrompts(),['main'],'track overrides');
const small=new ChatCompletion();
small.setTokenBudget(question.getTokens(),1);
assert.throws(()=>small.add(new MessageCollection('history',question)),{name:'TokenBudgetExceeded'}); checks++;
check(!small.has('history') && !small.canAfford(question),'failed insert is atomic');
assert.throws(()=>completion.insert(question,'absent'),{name:'IdentifierNotFoundError'}); checks++;
assert.throws(()=>small.add(question),/MessageCollection/); checks++;
assert.throws(()=>new MessageCollection('bad',{}),/Expected a Message/); checks++;
const joiner=new ChatCompletion();
const joined=new MessageCollection('long');
const textPieces=Array.from({length:300},(_,index)=>'part-'+index);
for(const value of textPieces)joined.add(new Message('system',value,value));
const first=joined.getItemByIdentifier('part-0');
joiner.add(joined);
await joiner.squashSystemMessages();
check(joiner.getChat().length===1 && joiner.getChat()[0].content===textPieces.join('\n') &&
  joiner.getTotalTokenCount()>0 && first.content==='part-0','long merged blocks preserve the inspection snapshot');

const call=await Message.createAsync('assistant','','fn');
await call.setToolCalls(history[0].invocations,true,true);
const toolGroup=new MessageCollection('calls',call,new Message('tool','result','x'));
const nested=new MessageCollection('parent',toolGroup);
equal(nested.getChat(),[{role:'assistant',content:'',tool_calls:[{id:'x',type:'function',
  function:{name:'clock',arguments:'{}'},signature:'u'}],reasoning:'context'},
  {role:'tool',content:'result',tool_call_id:'x'}],'tool fields kept in the local graph');
await call.setToolCalls(history[0].invocations,false);
check(!call.reasoning && !call.tool_calls[0].signature && call.tokens>0,'optional tool metadata');

const localImage='data:image/png;base64,AA==';
const attachment=await Message.createAsync('user','caption','image');
const cost=attachment.tokens;
await reject(attachment.addImage('https://example.invalid/remote'),/local image/);
check(attachment.content==='caption' && attachment.tokens===cost,'no implicit remote attachment request');
await attachment.addImage(localImage);
check(attachment.content[0].text==='caption' && attachment.content[1].image_url.url===localImage &&
  attachment.tokens===cost+85+170*3*2,'1536 by 768 covers three by two image tiles');
await attachment.addAudio('data:audio/mp4;base64,AA==');
await attachment.addVideo('data:video/mp4;base64,AA==');
check(attachment.content[2].type==='audio_url' && attachment.content[3].type==='video_url','local media parts');
state.media_inlining=true;
check(!openai.isImageInliningSupported(),'independent transport does not advertise unsupported image delivery');
equal(openai.proxies,[{name:'None',url:'',password:''}],'no host credentials exported');
assert.throws(()=>{openai.proxies[0].url='https://example.invalid/';},/read only|readonly|assign/i); checks++;

// Extensions inspect both hooks to identify where a merged paragraph came
// from. Exercise normal and preview assembly, including a group separator.
const proto=ChatCompletion.prototype;
const oldSquash=proto.squashSystemMessages,oldGet=proto.getChat;
const seen=[];
proto.squashSystemMessages=async function(){
  seen.push(['squash',...this.messages.flatten().map(m=>m.identifier)]);
  return oldSquash.call(this);
};
proto.getChat=function(){
  seen.push(['get',...this.messages.flatten().map(m=>m.identifier)]);
  return oldGet.call(this);
};
try {
  const input={messages:[{role:'user',name:'Lee A',content:'hello'}],messageExamples:examples,systemPromptOverride:'Alt'};
  const [preview]=await openai.prepareOpenAIMessages(input,true);
  check(preview[0].content==='Alt' && preview[1].content==='Act two' && seen.length===1 && seen[0][0]==='get',
    'preview keeps named blocks separate');
  check(manager.messages.getItemByIdentifier('chatHistory').getTokens()>0 && manager.overriddenPrompts[0]==='main',
    'manager sees grouped content and overrides');
  const [merged]=await openai.prepareOpenAIMessages(input,false);
  check(merged[0].content==='Alt\nAct two' && merged[1].content==='Examples' && merged[2].name==='example_user',
    'join unnamed adjacent system prompts, keep example boundary');
  equal(merged.slice(-3),[{role:'system',content:'Begin'},{role:'user',content:'hello',name:'Lee_A'},
    {role:'system',content:'Go'}],'history, group boundary, sanitized name');
  check(seen.length===3 && seen[1][0]==='squash' && seen[1].includes('extra') && seen[2][0]==='get' &&
    !seen[2].includes('extra') && seen[2].includes('chatHistory-1'),'inspection hooks on the actual preparation path');
  check(!JSON.stringify(merged).includes('identifier') && input.messages[0].name==='Lee A' &&
    events.length===2 && events[1][1].chat===merged,'one ready event per graph and no source mutation');
} finally {
  proto.squashSystemMessages=oldSquash;
  proto.getChat=oldGet;
}

const streamState={reasoning:'',images:[],signature:'',toolSignatures:{}};
const read=(source,data,show=true)=>openai.getStreamingReply(data,streamState,
  {chatCompletionSource:source,overrideShowThoughts:show});
const chunk=delta=>({choices:[{delta}]});
check(read('openai',chunk({content:'a'}))==='a' && read('openai',{choices:[{text:'b'}]})==='b' &&
  read('custom',{choices:[{message:{content:'c'}}]})==='c','choices stream, message and text fallbacks');
check(read('claude',{delta:{text:'hello',thinking:'hide'}},false)==='hello' && !streamState.reasoning,
  'honor visibility override');
check(read('claude',{delta:{text:'end',thinking:'A'}})==='end' &&
  read('cohere',{delta:{message:{tool_plan:'plan'}}})==='plan','provider-specific deltas');
for(const source of ['deepseek','xai','custom'])check(read(source,chunk({content:'a',reasoning_content:'B'}))==='a',
  'separate reasoning delta for '+source);
check(streamState.reasoning==='ABBB','reasoning stays separate and cumulative');
const parts=[{thought:true,text:'C'},{text:'hello',thoughtSignature:'gem'},
  {inlineData:{mimeType:'image/png',data:'AA=='}},{text:' again'}];
check(read('makersuite',{candidates:[{content:{parts}}]})==='hello again' &&
  streamState.reasoning==='ABBBC' && streamState.signature==='gem' && streamState.images[0]===localImage,
  'parts, image data, signature and thoughts');
check(read('vertexai',{candidates:[{content:{parts:[{text:'answer'}]}}]})==='answer','Vertex parts');
check(read('mistralai',chunk({content:[{thinking:[{text:'D'}]},{text:'ab'},{text:'cd'}]}))==='abcd' &&
  streamState.reasoning.endsWith('D'),'Mistral structured text');
const details=['call_1','regular','__proto__'].map(id=>({type:'reasoning.encrypted',data:'sig-'+id,id}));
const router=chunk({content:'reply',reasoning:'E',reasoning_details:details,images:[
  {type:'image_url',image_url:{url:'https://example.invalid/a'}},{type:'image_url',image_url:{url:localImage}}]});
check(read('openrouter',router)==='reply' && streamState.signature==='sig-regular' &&
  streamState.toolSignatures.call_1==='sig-call_1' &&
  !Object.hasOwn(streamState.toolSignatures,'__proto__') && streamState.images.length===2 &&
  streamState.reasoning.endsWith('E'),'local image and tool-signature separation');
const before=streamState.reasoning;
check(openai.getStreamingReply(chunk({reasoning_content:'hidden'}),streamState)==='' && streamState.reasoning===before,
  'default visibility comes from the active settings');
const status={ok:false,status:429};
for(const text of ['[DONE]','not-json','{}','{"choices":[]}'])openai.tryParseStreamingError(status,text);
openai.tryParseStreamingError(status,'{"error":"silent"}',{quiet:true});
check(notices.length===0,'silent, malformed, end-of-stream and valid chunks stay silent');
for(const item of [{quota_error:true},{message:'private'},{detail:{error:'private'}},
  {error:{message:'requires moderation',metadata:{flagged_input:'private'}}}])
  openai.tryParseStreamingError(status,JSON.stringify(item));
check(notices.length===4 && notices.every(text=>text.includes('429') && !text.includes('private')),
  'show status without echoing server data');

const plain=[{role:'user',content:'ask'}];
stops.addEphemeralStoppingString('END');
stops.addEphemeralStoppingString('END');
equal(stops.getCustomStoppingStrings(),['Lee','END'],'expanded permanent plus unique ephemeral');
equal(stops.getCustomStoppingStrings(1),['Lee'],'caller-specified stop limit');
const params=openai.createGenerationParameters(state,state.model,'normal',plain);
const sampled=openai.createGenerationParameters({...state,min_p:0.13,top_a_openai:0.42},state.model,'normal',plain);
equal([sampled.generate_data.min_p,sampled.generate_data.top_a],[0.13,0.42],'preserve preset sampling aliases');
equal(params.generate_data.stop,['Lee','END'],'stops used in prepared request');
check(!params.stream && !params.canMultiSwipe && !params.generate_data.headers,'no unreviewed transport metadata');
const second=await page();
equal(second.stops.getCustomStoppingStrings(),['Lee'],'transient strings do not cross pages');
stops.flushEphemeralStoppingStrings();
equal(stops.getCustomStoppingStrings(),['Lee'],'flush only the transient strings');
check(power.custom_stopping_strings==='["{{user}}",""]' && params.generate_data.stop.length===2,
  'do not change persistent settings or a previous request');
check(!calls.length,'all preparation and stream decoding was local');

const send=openai.sendOpenAIRequest;
const stopped=new AbortController();
stopped.abort();
await reject(send('normal',plain,stopped.signal),{name:'AbortError'});
await reject(send('normal',[plain[0],...nested.getChat()]),/plain text/);
await reject(send('normal',[plain[0],{role:'user',content:attachment.content}]),/plain text/);
await reject(send('normal',[{...plain[0],name:'Lee'}]),/plain text/);
await reject(send('normal',plain,null,{jsonSchema:{type:'object'}}),/schema/);
state.n=2;
await reject(send('normal',plain),/multi-candidate/);
delete state.n;
context.eventSource.on('settings',data=>{data.headers={'X-Mock':'forbidden'};});
await reject(send('normal',plain),/keys, headers/);
const during=new AbortController();
context.eventSource.on('settings',()=>during.abort());
await reject(send('normal',plain,during.signal),{name:'AbortError'});
check(!calls.length,'partial, unsafe and aborted submissions do not reach even the fake transport');
const controller=new AbortController();
context.eventSource.on('settings',data=>{data.messages[0].content+='!';data.temperature=0.7;});
const result=await send('normal',plain,controller.signal);
check(result.choices[0].message.content==='first last' && calls.length===1 &&
  calls[0].signal===controller.signal && calls[0].payload.messages[0].content==='ask!' &&
  calls[0].payload.parameters.temperature===0.7 && plain[0].content==='ask','request hook, one dispatch, original signal and input');
context.eventSource.off('settings');
state.stream_openai=true;
check(!openai.createGenerationParameters(state,state.model,'quiet',plain).stream,'quiet requests do not stream');
const start=await send('normal',plain);
const updates=[];
for await(const part of start()) {
  check(part.state.reasoning==='' && part.state.images.length===0 && part.toolCalls.length===0 &&
    part.swipes.length===0 && part.logprobs===null,'text stream exposes the empty optional channels');
  updates.push(part.text);
}
equal(updates,['first','first last'],'cumulative streaming via the reviewed transport');
const abort=new AbortController();
const reader=(await send('normal',[{role:'user',content:'wait'}],abort.signal))();
check((await reader.next()).value.text==='started','first chunk before cancellation');
abort.abort();
await reject(reader.next(),{name:'AbortError'});
check(calls.at(-1).signal.aborted && calls.length===3,'propagate cancellation without retry');

// Context settings and parsing remain useful before a profile is bound.
const unbound=second.api;
for(const key of ['maxContext','chatCompletionSettings','textCompletionSettings','CONNECT_API_MAP','getTextGenServer',
  'sendStreamingRequest','sendGenerationRequest','generateRawData','extractMessageFromData','TextCompletionService',
  'ConnectionManagerRequestService','updateReasoningUI','parseReasoningFromString','getReasoningTemplateByName'])
  check(unbound[key]!=null,'getContext().'+key);
check(unbound.maxContext===4096 && unbound.chatCompletionSettings===second.state,'same live settings as named module');
second.state.openai_max_context=2345;
check(second.sandbox.SillyTavern.getContext().maxContext===2345,'budget updates on the same page');
const map=unbound.CONNECT_API_MAP;
check(map.google.source==='makersuite' && map.oai===map.openai && map.kcpp===map.koboldcpp &&
  map.openrouter.selected==='openai' && map['openrouter-text'].type==='openrouter' && map.custom.source==='custom' &&
  map.generic.selected==='textgenerationwebui','provider aliases describe compatible input, without connecting');
const servers=unbound.textCompletionSettings.server_urls;
check(unbound.getTextGenServer()==='','no implicit server address');
servers.generic='https://local.invalid/api';
servers.ollama='https://opaque@example.invalid/?auth=hidden';
check(unbound.getTextGenServer()==='https://local.invalid/api' && unbound.getTextGenServer('ollama')==='' &&
  sandbox.SillyTavern.getContext().getTextGenServer()==='','local server metadata stays in this page');
const extract=unbound.extractMessageFromData;
for(const [api,data,expected] of [
  ['openai','value','value'],['openai',{choices:[{message:{content:[{text:'A'},{text:'B'}]}}]},'AB'],
  ['openai',{content:[{type:'thinking',thinking:'hidden'},{type:'text',text:'A'},{type:'text',text:'B'}]},'A\n\nB'],
  ['openai',{message:{tool_plan:'plan'}},'plan'],['textgenerationwebui',{choices:[{text:'x'}]},'x'],
  ['textgenerationwebui',{response:'y'},'y'],['kobold',{results:[{text:'z'}]},'z'],
  ['koboldhorde',{text:'h'},'h'],['novel',{output:'n'},'n'],['unsupported',{text:'ignore'},'']
])check(extract(data,api)===expected,'extract dependent on response API '+api);
const {parseReasoningFromString:parse,getReasoningTemplateByName:template}=unbound;
const think=template('Think XML');
check(think.prefix==='<think>' && think.suffix==='</think>','built-in reasoning delimiters');
think.prefix='changed';
check(template('Think XML').prefix==='<think>','return independent template data');
assert.throws(()=>template('missing'),/Unknown reasoning template/);checks++;
equal(parse(' \n<think> a\nb </think> tail '),{reasoning:' a\nb ',content:' tail '},'strict prefix and whitespace');
const nonleading='before <think>hidden</think> after';
equal(parse(nonleading),{reasoning:'',content:nonleading},'strict ignores nonleading markup');
equal(parse(nonleading,{strict:false}),{reasoning:'hidden',content:'before  after'},'nonleading markup');
equal(parse('a<think>open',{strict:false}),{reasoning:'',content:'a<think>open'},'unterminated markers');
second.power.trim_spaces=true;
second.power.reasoning={name:'Literal',prefix:'[.*',suffix:'$]',auto_expand:true};
equal(parse('[.* inside $] outside '),{reasoning:'inside',content:'outside'},'literal, non-regex delimiters with trimming');
check(template('Literal').prefix==='[.*' && parse('test',{}, {prefix:'',suffix:'$]'})===null,'selected and disabled formats');
function element() {
  const children=[];
  return {dataset:{},classList:{toggle(){}},children,
    appendChild(node){children.push(node);node.parentNode=this;},
    querySelector(selector){
      for(const child of children) {
        const found='.'+child.className===selector?child:child.querySelector(selector);
        if(found)return found;
      }
      return null;
    }};
}
const projected=element(),block=element();
block.className='mes_block';
projected.appendChild(block);
projected.getAttribute=name=>name==='mesid'?'0':null;
second.sandbox.document.getElementById=id=>id==='chat'?{querySelector:s=>s==='.mes[mesid="0"]'?projected:null}:null;
second.sandbox.document.createElement=element;
const reasoningRow=second.context.chat[0];
reasoningRow.extra={reasoning:'private',reasoning_display_text:'<aside>plain</aside>',reasoning_duration:1250};
unbound.updateReasoningUI(0);
const detail=block.querySelector('.mes_reasoning_details'), textNode=block.querySelector('.mes_reasoning');
check(detail.open && detail.dataset.state==='done' && detail.dataset.hasContent==='true' &&
  detail.dataset.duration==='1.25' && textNode.textContent==='<aside>plain</aside>' && !textNode.innerHTML,
  'projected display text is plain text, separate from the stored value');
unbound.updateReasoningUI([projected],{reset:true});
check(detail.hidden && !detail.open && textNode.textContent==='' && reasoningRow.extra.reasoning==='private',
  'reset only changes the display');
unbound.updateReasoningUI({getAttribute:()=>0});
check(detail.hidden,'retired message node cannot be reused');
reasoningRow.is_hearing_projection=true;
unbound.updateReasoningUI(projected);
check(detail.hidden && !textNode.textContent,'hearing projections do not expose thoughts');
delete reasoningRow.is_hearing_projection;
reasoningRow.extra={reasoning_duration:3000};
unbound.updateReasoningUI(0);
check(detail.dataset.state==='hidden' && detail.hidden && !textNode.textContent,'duration only honors hidden preference');
second.power.reasoning.show_hidden=true;
unbound.updateReasoningUI(0);
check(!detail.open && !detail.hidden && !textNode.textContent,'duration can be shown without inventing content');
equal(unbound.ConnectionManagerRequestService.getSupportedProfiles(),[],'no profiles before binding');
await reject(unbound.generateRawData({prompt:'ask'}),/binding/);
await reject(unbound.TextCompletionService.sendRequest({prompt:'ask'}),/binding/);
check(!second.calls.length,'settings, reasoning and unsupported requests remain local');

const binding={kind:'chat',model:'mock',id:'first',revision:'r1'};
const textBinding={kind:'text',model:'mock',id:'second',revision:'r2'};
const profiles=[
  {id:'first',model:'mock',name:'A',role:'chat',endpoint:'https://not-projected.invalid'},
  {id:'second',model:'mock',name:'B',role:'summary'},{id:'other',model:'mock',name:'C',role:'chat'}
];
// This is a source check on the Swift projection, plus a live exercise of the embedded JS.
// Only the matching WebKit test imports, serializes and builds the final native request.
{
  const read=path=>readFileSync(new URL('../'+path,import.meta.url),'utf8');
  const projection=read('App/Story/StoryGameplayEnhancementSheets.swift')
    .split('let samplers:')[1].split('for (name, alias, fallback)')[0];
  const names=[...projection.matchAll(/\("(\w+)",\s*(?:"(\w+)"|nil),/g)].map(([,key,alias])=>[key,alias]);
  const parser=read('Sources/ReaderDomain/StoryPresetParser.swift').split('enum StoryPresetSampling {')[1].split('static func supports')[0];
  const recognized=[...parser.matchAll(/"(\w+)":/g)].map(([,key])=>key).filter(key=>key!=='max_tokens');
  equal(names.map(([key])=>key).sort(),recognized.sort(),'all non-budget samplers must reach the page');
  const input=JSON.parse(read('Tests/YueJingHostTests/StoryTavernBrowserTests.swift').split('let samplerPreset = #"""')[1].split('"""#')[0]);
  for(const selected of [binding,textBinding]) {
    const text=selected.kind==='text';
    const p=await page({binding:selected,profiles,manual:text,presetName:input.name});
    const c=p.api, service=c.ConnectionManagerRequestService;
    for(const [key,alias] of names) {
      if(input.custom_exclude_body===key || input[key]==null)continue;
      p.state[key]=input[key];
      if(alias)p.state[alias]=input[key];
    }
    p.state.openai_max_tokens=input.openai_max_tokens;
    const before=structuredClone(p.state);
    await service.sendRequest(selected.id,plain);
    const opts={presetName:input.name};
    if(text)await c.TextCompletionService.processRequest({prompt:plain,min_p:0.21,max_new_tokens:31,stopping_strings:['end']},opts);
    else await c.ChatCompletionService.processRequest({messages:plain,min_p:0.21,max_completion_tokens:31},opts);
    await c.generateRawData({prompt:'ask',api:text?'textgenerationwebui':'openai'});
    await service.sendRequest(selected.id,plain,undefined,{includePreset:false});
    equal(p.calls.length,4,'one request per explicit call');
    const parameters=p.calls.map(item=>item.payload.parameters);
    for(const [index,values] of parameters.slice(0,3).entries()) {
      equal([values.min_p,values.top_a,values.repetition_penalty,values.seed,values.top_k,values.temperature],
        [index===1?0.21:0.13,0,1.06,0,17,0.4],'inherited, overridden and zero values '+selected.kind+' '+index);
      check(!('presence_penalty' in values) && !JSON.stringify(values).includes('NOT_PROJECTED'),'excluded and private fields');
    }
    equal(parameters[3],{model:'mock'},'opting out omits all inherited values');
    check(parameters[0].max_tokens===96 && parameters[2].max_tokens===96,'original output limit');
    if(text)equal([parameters[1].max_tokens,parameters[1].stop],[31,['end']],'explicit text aliases replace inherited controls');
    else check(parameters[1].max_completion_tokens===31 && !('max_tokens' in parameters[1]),'explicit chat length');
    equal(p.state,before,'an override never edits the current preset');
    await reject(c.ChatCompletionService.processRequest({messages:plain},{presetName:'different'}),/Preset/);
    check(p.calls.length===4,'unavailable preset not sent');
  }
}

const chat=await page({binding,profiles});
const chatAPI=chat.api, managerService=chatAPI.ConnectionManagerRequestService;
const [selected]=managerService.getSupportedProfiles();
equal(selected,{id:'first',model:'mock',name:'A',role:'chat',api:'custom'},'only the active profile and public metadata');
check(managerService.getSupportedProfiles().length===1 && managerService.validateProfile(selected).source==='custom' &&
  managerService.isProfileSupported(profiles[0]) && !managerService.isProfileSupported(profiles[1]) &&
  !managerService.isProfileSupported({...selected,api:'claude'}),'model name never grants access to another configuration');
assert.throws(()=>managerService.getProfile('second'),/not bound/);checks++;
check(managerService.constructPrompt(plain,'first')===plain,'chat prompts stay structured');
chat.context.extensionSettings.disabledExtensions=['connection-manager'];
await reject(managerService.sendRequest('first',plain,25),/unavailable/);
chat.context.extensionSettings.disabledExtensions=[];
await reject(managerService.sendRequest('other',plain,25),/not bound/);
await reject(managerService.sendRequest('first',plain,25,{}, {model:'alternate'}),/override/);
await reject(managerService.sendRequest('first',plain,25,{}, {secret_id:'alternate'}),/Unsupported/);
await reject(managerService.sendRequest('first',plain,25,{}, {custom_url:'https://other.invalid'}),/Unsupported/);
await reject(managerService.sendRequest('first',[{...plain[0],name:'name'}],25),/role and text/);
await reject(managerService.sendRequest('first',plain,25,{signal:stopped.signal}),{name:'AbortError'});
await reject(chatAPI.TextCompletionService.sendRequest({prompt:'ask'}),/text profile/);
await reject(chatAPI.sendGenerationRequest('quiet',{prompt:plain,api:'kobold'}),/unavailable/);
await reject(chatAPI.sendGenerationRequest('quiet',{prompt:plain,api_key:'alternate'}),/Unsupported/);
await reject(chatAPI.sendGenerationRequest('quiet',{prompt:plain,model:'alternate'}),/conflicts/);
await reject(chatAPI.sendStreamingRequest('normal',{prompt:plain},{signal:stopped.signal}),{name:'AbortError'});
await reject(chatAPI.generateRawData({prompt:'ask',api:'textgenerationwebui'}),/text profile/);
await reject(chatAPI.generateRawData({prompt:'ask',jsonSchema:{type:'object'}}),/schema/);
await reject(chatAPI.generateRawData({prompt:[{role:'user',content:[]}]}),/plain text/);
await reject(chatAPI.generateRawData({prompt:'ask',api:'novel'}),/unavailable/);
check(!chat.calls.length,'unsupported channels, alternate accounts and cancelled requests never dispatch');
const managed=await managerService.sendRequest('first','ask',25,{includePreset:false},{temperature:0.22});
equal(managed,{content:'first last',reasoning:''},'extracted result from bound profile');
equal(chat.calls[0].payload,{type:'generateRaw',messages:plain,taskID:'',scope:'preset',modelBinding:binding,
  parameters:{model:'mock',max_tokens:25,temperature:0.22}},'only the requested fields with preset disabled');
const withPreset=await managerService.sendRequest('first',plain,47,{extractData:false});
check(extract(withPreset)==='first last' && chat.calls[1].payload.parameters.temperature===0.4 &&
  chat.calls[1].payload.parameters.max_tokens===47,'use active values and keep explicit output length');
chat.state.stream_openai=true;
const direct=await chatAPI.sendGenerationRequest('normal',{prompt:plain,max_tokens:72},{signal:controller.signal});
check(extract(direct)==='first last' && chat.calls[2].signal===controller.signal &&
  chat.calls[2].payload.parameters.max_tokens===72,'nonstreaming contract and explicit caller signal');
chat.state.stream_openai=false;
const generated=await chatAPI.sendStreamingRequest('quiet',{prompt:plain});
const progressText=[];
for await(const update of generated())progressText.push(update.text);
equal(progressText,['first','first last'],'streaming entry requests a stream independently of page settings');
const nativeEvents=chat.context.eventSource;
chat.events.length=0;
nativeEvents.on('prompt',event=>{event.chat[1].content+='!';});
const rawInput={prompt:[{role:'user',content:'Hi {{char}}'}],systemPrompt:' {{user}} ',prefill:'{{char}} replies',responseLength:71};
const rawData=await chatAPI.generateRawData(rawInput);
equal(chat.calls[4].payload.messages,[{role:'system',content:'Lee'},{role:'user',content:'Hi Anne!'},
  {role:'assistant',content:'Anne replies'}],'raw prompt order, macro substitution, hook and prefill');
equal(chat.events.map(row=>row[0]),['prompt','settings'],'prompt before settings hook, once each');
check(extract(rawData)==='first last' && rawInput.prompt[0].content==='Hi {{char}}' && rawInput.prompt.length===1 &&
  chat.calls[4].payload.parameters.max_tokens===71 && chat.state.openai_max_tokens===110,'raw response length is local');
nativeEvents.on('prompt',()=>nativeEvents.emit('stop'));
await reject(chatAPI.generateRawData({prompt:'interrupted'}),{name:'AbortError'});
nativeEvents.off('prompt');
check(chat.calls.length===5,'stop during asynchronous preparation');
const pending=chatAPI.generateRawData({prompt:'wait'});
await new Promise(resolve=>setImmediate(resolve));
check(chat.calls.length===6 && chat.sandbox.__stScriptModule.stopGeneration(),'stop reaches the pending raw request');
await reject(pending,{name:'AbortError'});
check(chat.calls.at(-1).signal.aborted,'transport cancellation after dispatch');
nativeEvents.on('prompt',()=>{chat.state.yj_model_binding={...binding,id:'other',revision:'new'};});
await chatAPI.generateRawData({prompt:' keep binding '});
equal(chat.calls.at(-1).payload.modelBinding,binding,'capture profile before an asynchronous prompt hook');
nativeEvents.off('prompt');
check(chat.calls.at(-1).payload.messages[0].content==='keep binding','raw string trim');
chat.state.yj_model_binding={kind:'chat',model:'mock'};
equal(managerService.getSupportedProfiles(),[],'unnamed page configuration cannot select a profile by matching model');
await reject(managerService.sendRequest('first','ask',24),/not bound/);

const textPage=await page({binding:textBinding,profiles,manual:true});
const textAPI=textPage.api, textService=textAPI.TextCompletionService, textManager=textAPI.ConnectionManagerRequestService;
check(textService.TYPE==='textgenerationwebui' && textPage.sandbox.__stRequestModule.TextCompletionService===textService &&
  textManager.getProfile('second').api==='generic','manual page resolves the explicitly bound text protocol');
const exactText='  System:\n{{content}}\nassistant: ';
const request=textService.createRequestData({prompt:exactText,max_tokens:59,api_type:'generic'});
equal(request,{prompt:exactText,max_tokens:59,max_new_tokens:59,api_type:'generic',stream:false,api_server:''},
  'request construction retains caller text and maps both output fields');
await reject(textService.sendRequest({...request,max_new_tokens:58}),/Conflicting output/);
await reject(textService.sendRequest({...request,stop:['x'],stopping_strings:['y']}),/Conflicting stop/);
await reject(textService.sendRequest({...request,api_server:'https://other.invalid'}),/server override/);
await reject(textService.sendRequest({...request,api_type:'ollama'}),/text profile/);
await reject(textService.sendRequest({...request,unsupported_sampling_field:0.5}),/Unsupported/);
await reject(textService.sendRequest({...request,model:'other'}),/conflicts/);
await reject(textService.sendRequest({...request,prompt:''}),/exact text/);
await reject(textService.processRequest({prompt:plain},{instructName:'unknown'}),/Instruct preset/);
await reject(textService.processRequest({prompt:plain},{presetName:'unknown'}),/Preset/);
await reject(textService.processRequest({prompt:[{...plain[0],image:'x'}]}),/text messages/);
await reject(textManager.sendRequest('first','ask',25),/not bound/);
check(!textPage.calls.length,'no fallback to unrelated text services or other configured profiles');
equal(await textService.sendRequest({...request,min_p:0.5,top_a:0}),{content:'first last',reasoning:''},'raw text reply extraction');
equal(textPage.calls[0].payload,{type:'generateRaw',parameters:{model:'mock',max_tokens:59,min_p:0.5,top_a:0},scope:'preset',taskID:'',
  prompt:exactText,textCompletion:true,modelBinding:textBinding},'literal preformatted prompt with no chat wrapper');
const multi=[{role:'system',content:'system'},...plain];
const response=await textService.processRequest({prompt:multi,stopping_strings:['end']},{},false);
equal(response,{choices:[{text:'first last'}]},'unextracted text response');
check(textPage.calls[1].payload.prompt==='system\n\nask' && textPage.calls[1].payload.parameters.stop[0]==='end',
  'text formatting and stops');
const instruct={input_sequence:'<user>',input_suffix:'</user>',output_sequence:'<assistant>',system_sequence:'<system>',
  system_suffix:'</system>',last_system_sequence:'<quiet>'};
check(textService.constructPrompt([...multi,{role:'assistant',content:'prefill'}],instruct)==='<system>system</system><user>ask</user><quiet>prefill' &&
  textManager.constructPrompt(multi,'second',instruct)==='<system>system</system><user>ask</user><quiet>','instruction rows and prefills');
const viaProfile=await textManager.sendRequest('second',multi,39,{instructSettings:instruct});
check(viaProfile.content==='first last' && textPage.calls[2].payload.prompt==='<system>system</system><user>ask</user><quiet>' &&
  textPage.calls[2].payload.parameters.max_tokens===39,'managed text completion keeps the same bound route');
textPage.context.eventSource.on('combined',event=>{event.prompt+='!';});
await textAPI.generateRawData({api:'textgenerationwebui',systemPrompt:'{{user}}',prompt:'ask',prefill:'go',responseLength:15});
check(textPage.calls[3].payload.prompt==='Lee\nLee: ask\ngo!' && textPage.calls[3].payload.parameters.max_tokens===15,
  'raw text uses the current user, system prompt, prefill and post-combine hook');
textPage.context.eventSource.off('combined');
textPage.power.instruct={...instruct,enabled:true,preset:'Here',last_output_sequence:'<loud>'};
await textAPI.generateRawData({api:'textgenerationwebui',prompt:'ask',prefill:'now',quietToLoud:true});
check(textPage.calls[4].payload.prompt==='<user>ask</user><loud>now','use active template for explicitly selected text API');
await textAPI.generateRawData({api:'textgenerationwebui',prompt:'ask',instructOverride:true});
check(textPage.calls[5].payload.prompt==='Lee: ask\n','honor instructOverride');
const streamText=await textAPI.sendStreamingRequest('normal',{api:'textgenerationwebui',prompt:exactText,max_new_tokens:23});
const seenText=[];
for await(const update of streamText())seenText.push(update.text);
equal(seenText,['first','first last'],'text completion stream');
check(textPage.calls.at(-1).payload.prompt===exactText && textPage.calls.at(-1).payload.parameters.max_tokens===23,
  'streamed prompt and text output length are preserved');

// These tiny scripts and frames are authored here, with no imported code.
const framePage=await page({binding,profiles});
const frames=[];
framePage.sandbox.document.body.appendChild=element=>frames.push(element);
framePage.sandbox.document.createElement=tag=>{
  assert.equal(tag,'iframe');
  const el={dataset:{},style:{},setAttribute(){},remove(){this.isConnected=false;}};
  const child={document:{body:{style:{}}},frameElement:el,parent:framePage.sandbox};
  child.window=child;
  vm.createContext(child);
  child.Function=vm.runInContext('Function',child);
  el.contentWindow=child;
  return el;
};
const task={id:'test',scope:'character',helper:{id:'test'},commands:'<<taskjs>> <</taskjs>>',
  automaticModelCallsAllowed:true,modelBinding:textBinding};
const inspectFrame='void window.frameElement;return {context:getContext(),parentContext:parent.getContext(),'+
  'request:await window.__yjImportHost("/scripts/custom-request.js"),script:await parent.__yjImportHost("/script.js"),'+
  'viaParent:parent.__stRequestModule,fromContext:(await window.__yjImportHost("/scripts/st-context.js")).default()};';
const frame=await framePage.host.execute(task,inspectFrame);
check(frame.context.ConnectionManagerRequestService.getProfile('second').id==='second' &&
  frame.context.ConnectionManagerRequestService===frame.parentContext.ConnectionManagerRequestService &&
  frame.context.TextCompletionService===frame.request.TextCompletionService &&
  frame.context.TextCompletionService===frame.viaParent.TextCompletionService &&
  frame.context.TextCompletionService===frame.fromContext.TextCompletionService &&
  frame.context.generateRawData===frame.script.generateRawData && frame.context.generateRawData!==framePage.api.generateRawData,
  'named imports, parent aliases and context share a frame-scoped model service');
await reject(frame.context.ConnectionManagerRequestService.sendRequest('first','ask',9),/not bound/);
await frame.script.sendGenerationRequest('quiet',{prompt:plain});
await frame.request.TextCompletionService.sendRequest({prompt:'child'});
check(framePage.calls.length===2 && framePage.calls.every(({payload})=>payload.taskID===task.id &&
  payload.scope===task.scope && payload.modelBinding.id==='second'),'task binding survives both script and text module imports');
const waiting=frame.viaParent.TextCompletionService.sendRequest({prompt:'wait'});
const cancelled=reject(waiting,{name:'AbortError'});
const oldSignal=framePage.calls.at(-1).signal;
const replacement=await framePage.host.execute({...task,automaticModelCallsAllowed:false},inspectFrame);
await cancelled;
check(!frames[0].isConnected && oldSignal.aborted,'replacing an iframe aborts a suspended call');
await reject(frame.script.sendGenerationRequest('quiet',{prompt:plain}),{name:'AbortError'});
await reject(frame.parentContext.ConnectionManagerRequestService.sendRequest('second','old',9),{name:'AbortError'});
await reject(frame.request.TextCompletionService.sendRequest({prompt:'old'}),{name:'AbortError'});
await reject(replacement.context.generateRawData({prompt:'unapproved'}),/binding/);
await reject(replacement.request.TextCompletionService.sendRequest({prompt:'unapproved'}),/binding/);
equal(replacement.context.ConnectionManagerRequestService.getSupportedProfiles(),[],'disabled task has no usable profile');
check(framePage.calls.length===3,'closed and unapproved scripts cannot fall through to the page-wide provider');
const ordinary=await framePage.host.execute({...task,helper:undefined},
  'return [window.__stRequestModule.TextCompletionService,(await window.__yjImportHost("/script.js")).getContext()];');
check(ordinary[0]===ordinary[1].TextCompletionService && ordinary[0]!==framePage.api.TextCompletionService,
  'same task scoping outside an iframe');
await ordinary[0].sendRequest({prompt:'nonframe'});
check(framePage.calls.at(-1).payload.taskID===task.id && framePage.calls.at(-1).payload.modelBinding.id==='second',
  'nonframe module remains bound to its own profile');

const menus=await page({binding,profiles});
const widget=menus.api.ConnectionManagerRequestService;
menus.sandbox.document.createElement=element;
const icon=widget.getProfileIcon('first');
check(icon.title==='custom - mock' && icon.src.startsWith('data:image/svg+xml,') && !widget.getProfileIcon('second'),
  'local icon only for a bound profile');
const select=element(), actions=[], callbacks=new Map();
select.replaceChildren=function(...items){this.children.splice(0,this.children.length,...items);};
select.addEventListener=(name,fn)=>callbacks.set(name,fn);
select.removeEventListener=(name,fn)=>{if(callbacks.get(name)===fn)callbacks.delete(name);};
const detach=widget.handleDropdown(select,'first',value=>actions.push(value?.name ?? 'none'),
  value=>actions.push('new '+value.name),(_,value)=>actions.push('renamed '+value.name),value=>actions.push('deleted '+value.name));
check(select.value==='first' && select.children.length===2 && select.children[1].children[0].textContent==='A',
  'profile menu only lists the approved account');
await callbacks.get('change')();
await menus.context.eventSource.emit(menus.api.eventTypes.CONNECTION_PROFILE_CREATED,profiles[1]);
check(actions.length===1 && select.value==='first','foreign notifications never change menu authority');
await menus.context.eventSource.emit(menus.api.eventTypes.CONNECTION_PROFILE_UPDATED,profiles[0],{...profiles[0],name:'AA'});
check(select.children[1].children[0].textContent==='AA' && select.value==='first','selected label follows updates');
await menus.context.eventSource.emit(menus.api.eventTypes.CONNECTION_PROFILE_DELETED,profiles[0]);
check(select.value==='' && select.children.length===1,'removing current option clears selection');
await menus.context.eventSource.emit(menus.api.eventTypes.CONNECTION_PROFILE_CREATED,profiles[0]);
equal(actions,['A','AA','renamed AA','none','deleted A','new A'],'dropdown lifecycle without changing native settings');
detach();
check(!callbacks.size && !menus.calls.length,'detach menu listener without starting a transfer');

check(unbound.getTextGenServer('openrouter')==='https://openrouter.ai/api' &&
  unbound.getTextGenServer('featherless')==='https://api.featherless.ai/v1','public service metadata without requesting remote data');
const guarded=await page({binding,profiles});
await reject(guarded.api.ConnectionManagerRequestService.sendRequest('first',plain,12,{api_server:'other'}),/Unsupported/);
guarded.context.eventSource.on('settings',data=>{data.chat_completion_source='altered';});
await reject(guarded.api.generateRawData({prompt:'ask'}),/provider change/);
guarded.context.eventSource.on('settings',data=>{data.secret_id='other';});
await reject(guarded.api.sendGenerationRequest('normal',{prompt:plain}),/Unsupported/);
guarded.context.eventSource.off('settings');
check(!guarded.calls.length,'routing changes by options or hooks do not reach the transport');
await guarded.api.generateRawData({prompt:'ask',max_completion_tokens:36});
check(guarded.calls[0].payload.parameters.max_completion_tokens===36 && !('max_tokens' in guarded.calls[0].payload.parameters),
  'explicit completion budget replaces the preset output field without conflicting aliases');

// The chat-completion replacement is a literal prompt row. It must not
// become an edit, a remembered player message or an assistant prefill.
{
  const sample=await page();
  const {state,power,openai,api}=sample;
  const manager=openai.promptManager, prepare=openai.prepareOpenAIMessages;
  const last={role:'assistant',content:'Actual reply'}, player={role:'user',content:'Asked'};
  const history=Object.freeze([Object.freeze(last),Object.freeze(player)]);
  const prior=structuredClone(api.chat);
  const text='  {{char}} goes next  ';
  state.send_if_empty=text;
  state.assistant_prefill='PREFIX';
  const input={messages:history};
  const parts=()=>manager.messages.getItemByIdentifier('chatHistory');
  const replacement=()=>manager.messages.flatten().find(m=>m.identifier==='emptyUserMessageReplacement');
  for(const dry of [true,false]) {
    const [wire,stats]=await prepare(input,dry);
    equal(wire.slice(-3),[last,{role:'user',content:text},{role:'system',content:'Go'}],
      'literal prompt-only replacement comes before group nudge');
    check((!dry || parts().collection.includes(replacement())) &&
      replacement()?.role==='user' && replacement().content===text && replacement().getTokens()>0 &&
      stats.droppedHistoryAndInjections===0 && !JSON.stringify(wire).includes('emptyUserMessageReplacement'),
      'real completion graph keeps provenance and costs off the wire');
  }
  equal(api.chat,prior,'preparing a replacement does not write the chat');
  equal(history,[last,player],'history stays newest first');
  const [without]=await prepare({messages:[],bias:'assistant instruction'},true);
  check(!replacement() && !without.some(m=>m.content===text),'empty history and assistant bias are not a reply');
  const [typed]=await prepare({messages:[player,last],bias:'style'},true);
  check(!replacement() && typed.some(m=>m.content===player.content),'a typed message survives assistant controls');
  for(const value of ['',null,undefined]) {
    state.send_if_empty=value;
    await prepare(input,true);
    check(!replacement(),'empty or absent setting is silent');
  }
  state.send_if_empty='  ';
  await prepare(input,true);
  check(replacement()?.content==='  ','low-level history insertion keeps nonempty whitespace literal');
  state.send_if_empty=text;
  const depth={note:{position:'in_chat',role:'system',depth:0,value:'late note'}};
  await prepare({messages:history,extensionPrompts:depth},true);
  check(!replacement(),'newest in-chat system injection supersedes the reply at depth zero');
  depth.note.depth=1;
  await prepare({messages:history,extensionPrompts:depth},true);
  check(replacement()?.content===text,'a deeper injection preserves the assistant boundary');

  state.continue_nudge_prompt='Continue {{lastChatMessage}}';
  for(const prefill of [false,true]) {
    state.continue_prefill=prefill;
    const options={type:'continue',cyclePrompt:'  Actual reply  '};
    const [continued]=await prepare({...options,messages:history},true);
    check(!replacement() && continued.filter(m=>m.content===last.content).length===1 &&
      continued.at(-1).content===(prefill?last.content:'Continue Actual reply'),
      'the reserved continuation row never triggers replacement for itself');
    const [twice]=await prepare({...options,messages:[last,{role:'assistant',content:'Earlier'}]},true);
    check(replacement()?.content===text && twice.findIndex(m=>m.content===text)<twice.findIndex(m=>m.content===last.content),
      'a distinct earlier assistant reply can trigger a replacement before the continuation');
  }
  state.chat_completion_source='claude';
  const [prefilled]=await prepare({type:'continue',messages:history,cyclePrompt:last.content},true);
  check(!replacement() && prefilled.at(-1).content==='PREFIX\n\nActual reply','a provider prefix is not history');
  state.chat_completion_source='custom';

  await prepare({messages:[]},true);
  const fixed=manager.messages.getTokens()+state.openai_max_tokens;
  const literal=await openai.Message.createAsync('user',text,'budget');
  const proto=openai.ChatCompletion.prototype,canAfford=proto.canAfford;
  const decisions=[];
  proto.canAfford=function(item){
    const accepted=canAfford.call(this,item);
    if(item.identifier==='emptyUserMessageReplacement')decisions.push({owner:this,accepted});
    return accepted;
  };
  try {
    state.openai_max_context=fixed+literal.getTokens();
    const [,exact]=await prepare(input,true);
    check(replacement()?.content===text && exact.droppedHistoryAndInjections===history.length &&
      manager.messages.getTokens()+state.openai_max_tokens===state.openai_max_context &&
      decisions.length===1 && decisions[0].accepted && decisions[0].owner.tokenBudget===0,
      'an exact fit is charged once by the actual completion before ordinary history');
    state.openai_max_context--;
    await prepare(input,true);
    check(!replacement() && manager.messages.getTokens()+state.openai_max_tokens<=state.openai_max_context &&
      decisions.length===2 && !decisions[1].accepted && decisions[1].owner.tokenBudget>=0,
      'insufficient remaining budget omits the optional row');
  } finally {
    proto.canAfford=canAfford;
  }
  state.openai_max_context=4096;
  const examples=[[{role:'system',name:'example_user',content:'An example that consumes the remaining budget'}]];
  const withExamples={...input,messageExamples:examples};
  await prepare(withExamples,true);
  const exampleTokens=manager.messages.getItemByIdentifier('dialogueExamples').getTokens();
  state.openai_max_context=fixed+exampleTokens;
  power.pin_examples=true;
  await prepare(withExamples,true);
  check(!replacement() && manager.messages.getItemByIdentifier('dialogueExamples').getTokens()===exampleTokens,
    'pinned examples are reserved first');
  power.pin_examples=false;
  await prepare(withExamples,true);
  check(replacement()?.content===text && !manager.messages.getItemByIdentifier('dialogueExamples').getTokens(),
    'unpinned examples use the remainder');
  const other=await page();
  const [fresh]=await other.openai.prepareOpenAIMessages(input,false);
  check(!fresh.some(m=>m.content===text) && sample.calls.length===0 && other.calls.length===0,
    'a second host has its own preset and no generation request');
}

// A normal blank editor is separate. Only the proposed action goes to
// the theater for approval. Rejection must leave both editor and chat alone.
{
  const reviews=[];
  const sample=await page({review:payload=>{reviews.push(payload);throw new Error('review declined');}});
  const {sandbox,api,state}=sample;
  sandbox.__yjReceiveMetadata({revision:'branch-a',json:'{}'});
  sandbox.__yjReplaceChat([]);
  const field={value:''};
  sandbox.document.getElementById=id=>id==='send_textarea'?field:null;
  state.send_if_empty='  Wait for {{char}}  ';
  await api.generate('normal',{},true);
  check(reviews.length===0 && !sample.calls.length && !api.chat.length && field.value==='',
    'dry-run assembly never makes a submit proposal');
  for(const [value,depth,expected] of [['',0,'Wait for {{char}}'],['',1,''],['   ',0,'   '],[' User input ',0,' User input ']]) {
    field.value=value;
    await reject(api.generate('normal',{depth}),/review declined/);
    check(reviews.at(-1).action===expected && reviews.at(-1).revision==='branch-a' && field.value===value &&
      api.chat.length===0,'only a manual, truly empty, nonrecursive submit proposes the trimmed preset text');
  }
  field.value='';
  state.send_if_empty='  ';
  await reject(api.generate('normal'),/review declined/);
  check(reviews.at(-1).action==='' && reviews.length===5 && !sample.calls.length,
    'blank preset text is silent and declining review never calls a model');
  await reject(api.generate('normal',{automatic_trigger:true}),/unsupported/);
  check(reviews.length===5,'automatic requests stay blocked');
  const other=await page({mainApi:'textgenerationwebui',review:payload=>{reviews.push(payload);throw new Error('declined');}});
  other.sandbox.__yjReceiveMetadata({revision:'branch-b',json:'{}'});
  other.sandbox.__yjReplaceChat([]);
  other.state.send_if_empty='chat setting';
  await reject(other.api.generate('normal'),/declined/);
  check(reviews.at(-1).revision==='branch-b' && reviews.at(-1).action==='',
    'a text-completion editor cannot submit a chat-completion fallback');
}

console.log('OFFLINE_COMPLETION_SURFACE checks='+checks+' synthetic_requests='+syntheticRequests+' native=0 network=0');
