// Exercise the production host with synthetic bridge data only. No extensions,
// network, author text, databases or model endpoints are loaded.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';
import {webcrypto} from 'node:crypto';

const app=readFileSync(new URL('../App/Story/StoryTavernBrowserRuntime.swift',import.meta.url),'utf8');
const program=new vm.Script(app.split('static let javascript = #"""')[1].split('"""#')[0]);
let checks=0;
function check(value,label){assert.ok(value,label);checks++;}
function equal(value,expected,label){assert.deepEqual(structuredClone(value),expected,label);checks++;}
function page(flags={}) {
  const buttons=new Map(), calls=[], events=[], posts=[];
  for(const id of ['world_button','set_character_world'])buttons.set(id,{
    classList:{toggle(key,value){buttons.get(id)[key]=value;}}
  });
  const bus=new Map();
  const eventSource={
    on(type,fn){if(!bus.has(type))bus.set(type,[]);bus.get(type).push(fn);},
    async emit(type,...args){
      events.push(structuredClone([type,...args]));
      for(const fn of bus.get(type)||[])await fn(...args);
    }
  };
  const event_types={WORLD_INFO_ACTIVATED:'world_info_activated',WORLDINFO_ENTRIES_LOADED:'worldinfo_entries_loaded'};
  const parent={chat:[{name:'Reader',mes:'hello',is_user:true},{name:'Anne',mes:'world',is_user:false}],
    name1:'Reader',name2:'Anne',extensionSettings:{},eventSource,event_types,maxContext:8192};
  const slots=['main','worldInfoBefore','worldInfoAfter','dialogueExamples','chatHistory'];
  const oai_settings={openai_max_context:8192,openai_max_tokens:512,
    prompts:slots.map(identifier=>({identifier,enabled:true,role:'system',marker:identifier!=='main',
      content:identifier==='main'?'opening':''})),
    prompt_order:[{character_id:0,order:slots.map(identifier=>({identifier,enabled:true}))}]};
  const world={URL,TextDecoder,TextEncoder,setTimeout,clearTimeout,atob,btoa,AbortController,DOMException,
    Event,MessageEvent,ReadableStream,TransformStream,Response,Blob,crypto:webcrypto,
    __stOpenAIModule:{oai_settings},__stScriptModule:{},__stEventSource:eventSource,
    __stAllowExternalNet:flags.allowMedia===true,
    document:{body:{dataset:{}},getElementById:id=>buttons.get(id) || null},
    SillyTavern:{getContext:()=>parent},
    TavernHelper:{getVariables:()=>({}),replaceVariables:()=>{},setChatMessages:()=>true}};
  world.window=world;
  vm.createContext(world);
  program.runInContext(world);
  const books=new Set(['Shared','Character','Player','Chat','Notebook']);
  const catalog=()=>({names:[...books],global:['Shared'],character:['Character'],persona:['Player'],
    chat:books.has('Chat')?['Chat']:[],confirmedChatBinding:books.has('Chat')?'Chat':null,
    cast:[{name:'Anne',avatar:'a.png',speaker:true}],card:{name:'Anne',tags:['book'],mes_example:'Reader: original'}});
  const state={entries:['front','back','above','below','inserted','{{user}}: first','{{char}}: last','named']
    .map((content,position)=>({world:'Chat',uid:position,order:100,position,content,
      depth:2,role:1,outletName:'scene'})),review:()=>false};
  let metadata={revision:'r1',json:JSON.stringify({note_prompt:'remember',note_interval:2,note_depth:1,note_role:2})};
  world.__yjInstall({session:'branch-a',catalog:catalog(),automatic:false,metadata,...flags},[],[],
    msg=>posts.push(msg),async request=>{
      calls.push(structuredClone(request));
      if(request.type==='saveMetadata'){
        const saved=!state.denyMetadata && request.revision===metadata.revision;
        if(saved)metadata={revision:'saved'+calls.length,json:request.json};
        return {saved,metadata};
      }
      if(request.type==='previewWorldbook')return structuredClone(state.entries);
      if(request.type==='getWorldbook')return [{uid:1,id:'one',content:'stored'}];
      if(request.type==='worldbookCatalog'){
        if(state.offline)throw Error('catalog unavailable');
        return catalog();
      }
      if(request.type==='deleteWorldInfo'){
        const receipt=await state.review(request);
        if(receipt?.deleted===request.name)books.delete(request.name);
        return receipt;
      }
      if(request.type==='importFromExternalUrl'){
        const receipt=await state.review(request);
        if(receipt?.session===request.session && receipt.imported==='lorebook')books.add('Imported');
        return receipt;
      }
      if(request.type==='saveDataBankText')return state.review(request);
      throw Error('Unexpected synthetic request '+request.type);
    });
  return {world,wi:world.__stWorldInfoModule,notes:world.__stAuthorsNoteModule,
    ctx:world.SillyTavern.getContext(),parent,calls,events,posts,books,buttons,state};
}

{
  const {world,wi,notes,ctx,parent,calls,events,posts,state,buttons}=page();
  const key=notes.NOTE_MODULE_NAME;
  check(typeof wi.deleteWorldInfo==='function' && typeof wi.setWorldInfoButtonClass==='function' &&
    typeof wi.getWorldInfoPrompt==='function' && ctx.getWorldInfoPrompt===wi.getWorldInfoPrompt,'module and context');
  check(notes.shouldWIAddPrompt===false && ctx.extensionSettings.note.allowWIScan===false &&
    ctx.chatMetadata[notes.metadata_keys.interval]===2 && ctx.chatMetadata[notes.metadata_keys.prompt]==='remember',
    'one of two user turns and native metadata keys');
  let live;
  world.__yjWatchHostValue('shouldWIAddPrompt',()=>{live=notes.shouldWIAddPrompt;});
  wi.setWorldInfoButtonClass(0);
  check([...buttons.values()].every(e=>e.world_set===true),'assigned character toggles both buttons');
  wi.setWorldInfoButtonClass(undefined,false);
  check([...buttons.values()].every(e=>e.world_set===false),'explicit false overrides current book');
  wi.setWorldInfoButtonClass(undefined,true);
  wi.setWorldInfoButtonClass(undefined);
  check([...buttons.values()].every(e=>e.world_set===true),'undefined character without override leaves state alone');
  wi.setWorldInfoButtonClass('unknown');
  check([...buttons.values()].every(e=>!e.world_set) && ctx.characters[0].data.extensions.world==='Character',
    'visual indicator never rebinds the book');
  const scan={scenario:'room',creatorNotes:'explicit',ignore:'private'};
  const dry=await wi.getWorldInfoPrompt(['new','old'],800,true,scan);
  equal(calls[0],{type:'previewWorldbook',names:['Shared','Player','Character','Chat'],chat:['new','old'],
    scan:{trigger:'normal',scenario:'room',creatorNotes:'explicit'},budget:200},'approved scan fields only');
  equal(dry,{worldInfoString:'frontback',worldInfoBefore:'front',worldInfoAfter:'back',
    worldInfoExamples:[{position:1,content:'{{char}}: last'},{position:0,content:'{{user}}: first'}],
    worldInfoDepth:[{depth:2,role:1,entries:['inserted']}],anBefore:['above'],anAfter:['below'],
    outletEntries:{scene:['named']}},'all insertion positions and original field names');
  check(!events.length && !ctx.extensionPrompts[key],'dry scan leaves prompts and events untouched');
  parent.chat.push({name:'Reader',mes:'second',is_user:true});
  let delivered=false;
  parent.eventSource.on('world_info_activated',async rows=>{await Promise.resolve();delivered=rows.length===8;});
  await wi.getWorldInfoPrompt(['new'],800,false);
  check(delivered && live && notes.shouldWIAddPrompt && events.length===1,'one awaited activation with live note binding');
  check(ctx.extensionPrompts[key].value==='above\nremember\nbelow' && ctx.extensionPrompts[key].role===2 &&
    ctx.extensionPrompts[key].depth===1,'author note text, role and depth');
  await wi.getWorldInfoPrompt(['new'],800,false);
  check(ctx.extensionPrompts[key].value==='above\nremember\nbelow' && ctx.chatMetadata.note_prompt==='remember',
    'repeat scans preserve the source note');
  const activeCount=events.length;
  await world.__stScriptModule.Generate('normal',{},true);
  const prepared=events.find(e=>e[0]==='generate_after_data')?.[1]?.prompt || [];
  const text=prepared.map(row=>row.content);
  check(text.includes('front') && text.includes('back') && text.includes('above\nremember\nbelow'),
    'dry generation includes both world markers and note');
  check(text.indexOf('first')>=0 && text.indexOf('first')<text.indexOf('original') &&
    text.indexOf('original')<text.indexOf('last'),'example anchors and speaker macros');
  check(prepared.some(row=>row.role==='user' && row.content==='inserted'),'depth injection preserves role');
  check(events.filter(e=>e[0]==='world_info_activated').length===activeCount &&
    !calls.some(c=>c.type==='generateRaw') && !posts.some(p=>p.type==='extensionPromptEdit'),
    'no model, permanent injection, or duplicate activation from preview');
  state.entries=[];
  await wi.getWorldInfoPrompt([],800);
  check(events.filter(e=>e[0]==='world_info_activated').length===activeCount && ctx.extensionPrompts[key].value==='remember',
    'empty scan clears previous contributions without emitting');
  world.__yjReceiveMetadata({revision:'r2',json:'{"note_interval":0}'});
  check(!live && !notes.shouldWIAddPrompt,'native metadata refresh updates live imports');
  await wi.getWorldInfoPrompt([],800);
  check(!ctx.extensionPrompts[key],'disabled interval suppresses notes');
  ctx.chatMetadata.note_interval=1;
  parent.chat.length=0;
  check(notes.shouldWIAddPrompt,'interval one works on opening');
  ctx.chatMetadata.note_prompt='memo';
  ctx.extensionSettings.note.chara=[{name:'a',useChara:true,position:1,prompt:'private to speaker'}];
  ctx.chatMetadata.note_depth=2;
  const postsBefore=posts.length;
  notes.setFloatingPrompt();
  check(ctx.extensionPrompts[key].value==='private to speaker\nmemo' && ctx.extensionPrompts[key].depth===2,
    'the floating note uses the current speaker, order and chat depth');
  ctx.chatMetadata.note_prompt='revised';
  ctx.extensionSettings.note.chara[0].position=2;
  notes.setFloatingPrompt();
  check(ctx.extensionPrompts[key].value==='revised\nprivate to speaker','refresh replaces a previous projection');
  ctx.chatMetadata.note_interval=0;
  notes.setFloatingPrompt();
  check(!ctx.extensionPrompts[key] && posts.length===postsBefore && ctx.chatMetadata.note_prompt==='revised',
    'a temporary note never edits persistent prompts or chat metadata');
  await assert.rejects(wi.getWorldInfoPrompt([{}],800),/newest-first/);checks++;
}
{
  const {world,wi,ctx,calls,books,state,events,posts}=page();
  for(const name of ['Shared','Player','Character','unknown','',null])
    check(await wi.deleteWorldInfo(name)===false,'unavailable or protected book');
  check(!calls.length,'no review request for protected books');
  await wi.loadWorldInfo('Chat');
  check(await wi.deleteWorldInfo('Chat',{silent:true})===false && books.has('Chat') && wi.worldInfoCache.has('Chat'),
    'cancellation keeps book and cache');
  equal(calls.at(-1),{type:'deleteWorldInfo',session:'branch-a',name:'Chat'},'no flags or caller-provided row IDs');
  state.review=()=>({deleted:'wrong'});
  check(!await wi.deleteWorldInfo('Chat') && ctx.chatMetadata.world_info==='Chat','reject a receipt for another book');
  let finish;
  state.review=()=>new Promise(resolve=>{finish=resolve;});
  const first=wi.deleteWorldInfo('Chat');
  check(!await wi.deleteWorldInfo('Chat') && !events.length,'one pending confirmation');
  finish({deleted:'Chat'});
  check(await first && !books.has('Chat') && !wi.worldInfoCache.has('Chat') && !wi.world_names.includes('Chat') &&
    !ctx.chatMetadata.world_info && !ctx.getChatWorldbookName(),'committed deletion unbinds and refreshes');
  equal(events,[['worldinfo_settings_updated']],'one catalog change event');
  const endpoint='/api/worldinfo/delete';
  check((await world.fetch(endpoint)).status===405,'no deletion on GET');
  const post={method:'POST',body:JSON.stringify({name:'Notebook'})};
  state.review=()=>false;
  check((await world.fetch(endpoint,post)).status===403 && books.has('Notebook'),'POST shares confirmation');
  state.review=({name})=>({deleted:name});
  state.offline=true;
  check((await world.fetch(endpoint,post)).ok && !books.has('Notebook') && !wi.world_names.includes('Notebook') &&
    posts.some(p=>p.kind==='worldbookRefresh'),'committed removal survives catalog refresh error');
  for(const mode of [{manual:true},{rewinding:true}]){
    const restricted=page(mode);
    check(!await restricted.world.TavernHelper.deleteWorldbook('Chat') && !restricted.calls.length,
      'no destructive calls from manual or rewind pages');
  }
}
{
  const {ctx,wi,calls,books,world}=page();
  const names=ctx.getWorldInfoNames();
  names.pop();
  equal(ctx.getWorldInfoNames(),[...books],'world book names are a detached copy');
  check(ctx.reloadWorldInfoEditor===wi.reloadEditor,'world book editor refresh uses the module');
  await ctx.reloadWorldInfoEditor('Chat');
  check(wi.worldInfoCache.has('Chat') && calls.at(-1).type==='getWorldbook','editor refresh loads contents');
  check(await ctx.reloadWorldInfoEditor('Unknown')===false && calls.length===1,'unknown editor target denied');
  books.delete('Notebook');
  await wi.updateWorldInfoList();
  equal(world.SillyTavern.getContext().getWorldInfoNames(),[...books],'current catalog after native refresh');
}
{
  const {ctx,world,calls,state}=page();
  const module=world.__stTagsModule;
  const settings=module.tag_import_setting;
  const card=ctx.characters[0], incoming={...card,tags:[' book ','ROOT','TAVERN','River','river','<sea>']};
  check(module.tags===ctx.tags && module.tag_map===ctx.tagMap && ctx.importTags===module.importTags &&
    ctx.tags[0].name==='book' && ctx.tagMap['a.png'][0]===ctx.tags[0].id,'character tags projected through the same objects');
  for(const importSetting of [settings.NONE,settings.ONLY_EXISTING])
    check(!await ctx.importTags(incoming,{importSetting}) && !calls.length,'skipped or no existing candidate');
  let popup;
  world.TavernHelper.callGenericPopup=async (...args)=>{popup=args;return 0;};
  check(!await ctx.importTags(incoming) && popup[0]==='River、&lt;sea&gt;' && popup[1]===2 &&
    !calls.length,'pending tags escaped, deduplicated and cancelled');
  state.denyMetadata=true;
  await assert.rejects(ctx.importTags(incoming,{importSetting:settings.ALL}),/not saved/);checks++;
  equal(ctx.tagMap['a.png'],['book'],'denied metadata write restores tags');
  state.denyMetadata=false;
  world.TavernHelper.callGenericPopup=async ()=>1;
  check(await ctx.importTags(incoming) && calls.at(-1).type==='saveMetadata','accepted prompt saves branch metadata');
  equal(ctx.tagMap['a.png'],['book','River','<sea>'],'imported tags index');
  check(ctx.findChar({filteredByTags:['River']})===card && ctx.tags.length===3 &&
    card.tags.length===1 && !ctx.extensionSettings.accountStorage,'tag search with no shared settings or card changes');
  const stored=JSON.parse(calls.at(-1).json);
  check(stored.note_prompt==='remember' && stored.yuejing_character_tags['a.png'].length===2,
    'only added tags persisted alongside other metadata');
  check(!await ctx.importTags(incoming,{importSetting:settings.ALL}) && calls.length===2,'repeat import has no writes');
  world.__yjReceiveMetadata({revision:'new',json:'{}'});
  equal(ctx.tagMap['a.png'],['book'],'live refresh drops removed tags');
  world.TavernHelper.callGenericPopup=async ()=>{world.__yjReceiveMetadata({revision:'newer',json:'{}'});return 1;};
  await assert.rejects(ctx.importTags(incoming),/selection changed/);checks++;
  await assert.rejects(ctx.importTags({...incoming,avatar:'someone-else.png'},{importSetting:settings.ALL}),/current speaker/);checks++;
  check(calls.length===2,'stale approval or foreign avatar cannot write metadata');
  for(const flags of [{rewinding:true},{manual:true}]){
    const restricted=page(flags);
    await assert.rejects(restricted.ctx.importTags(incoming,{importSetting:settings.ALL}),/current speaker/);checks++;
    check(!restricted.calls.length,'no tag import from inspection pages');
  }
}
// Minimal browser objects for the production callbacks. No browser network,
// file-system handles or script execution in the rendered elements.
function panel({world,buttons}) {
  const document=world.document, exports=[];
  class Element extends EventTarget {
    constructor(type,css=''){
      super();
      this.ownerDocument=document;
      this.style={display:''};this.dataset={};this.attributes={};
      this.tagName=type.toUpperCase();this.className=css;this.children=[];
      this.classList={
        add:name=>this.classList.toggle(name,true),
        contains:name=>this.className.split(' ').includes(name),
        toggle:(name,on)=>{
          const names=new Set(this.className.split(' ').filter(Boolean));
          if(on)names.add(name);else names.delete(name);
          this.className=[...names].join(' ');
        }
      };
    }
    get isConnected(){return this===document.body || !!this.parentElement?.isConnected;}
    appendChild(node){this.children.push(node);node.parentElement=this;return node;}
    replaceChildren(){for(const child of this.children)child.parentElement=null;this.children=[];}
    contains(child){return this===child || this.children.some(e=>e.contains(child));}
    remove(){if(this.parentElement)this.parentElement.children=this.parentElement.children.filter(e=>e!==this);}
    setAttribute(key,value){this.attributes[key]=value;}
    removeAttribute(key){delete this.attributes[key];}
    querySelectorAll(selector){
      const choices=selector.split(',').map(rule=>rule.trim().split(' ').at(-1));
      return this.children.flatMap(child=>{
        const found=choices.some(choice=>choice.startsWith('.')?child.classList.contains(choice.slice(1)):
          choice.toUpperCase()===child.tagName);
        return [...(found?[child]:[]),...child.querySelectorAll(selector)];
      });
    }
    querySelector(selector){return this.querySelectorAll(selector)[0];}
    click(){if(this.tagName==='A')exports.push([this.href,this.download]);return this.onclick?.({isTrusted:true});}
  }
  document.body=new Element('body');
  document.createElement=type=>new Element(type);
  const tools=document.body.appendChild(new Element('div'));
  const chat=document.body.appendChild(new Element('div'));
  chat.scrollTop=10;chat.scrollHeight=100;
  buttons.set('chat',chat);buttons.set('extensions_settings',tools);
  const row=chat.appendChild(new Element('div','mes'));
  const block=row.appendChild(new Element('div','mes_block'));
  const text=block.appendChild(new Element('div','mes_text'));
  return {chat,tools,row,text,exports};
}
{
  const fixture=page(), {ctx,world,calls,posts}=fixture;
  const {chat,row,text}=panel(fixture);
  const media=world.__stConstantsModule.MEDIA_TYPE;
  const image='data:image/png;base64,AA==', second='data:image/png;base64,AQ==';
  const video='data:video/mp4;base64,AA==', audio='data:audio/mp3;base64,AA==';
  check(ctx.appendMediaToMessage===world.__stScriptModule.appendMediaToMessage &&
    ctx.getMediaDisplay===world.__stScriptModule.getMediaDisplay &&
    media.getFromMime('video/mp4')==='video' && media.getFromMime('text/plain')===null,'script and context share media helpers');
  const file={name:'<report>.md',size:20};
  const msg={mes:'example',extra:{image_swipes:[image,second],image:second,video,file,inline_image:false}};
  ctx.ensureMessageMediaIsArray(msg);
  ctx.ensureMessageMediaIsArray(msg);
  equal(msg.extra.media,[{type:'image',url:image},{type:'image',url:second},{type:'video',url:video}],
    'migrate and deduplicate old gallery once');
  check(msg.extra.image===image && msg.extra.video===video && msg.extra.file===file &&
    !['image','video','file','image_swipes'].some(key=>Object.keys(msg.extra).includes(key)),
    'legacy reads do not duplicate serialized data');
  check(ctx.getMediaIndex(msg)===1 && ctx.getMediaDisplay(msg)==='gallery','selected image migrated');
  check(ctx.getMediaDisplay({extra:{media_display:'invalid'}})==='list' &&
    ctx.getMediaIndex({extra:{media:[{}],media_index:2}})===0,'invalid values fall back to list and first item');
  ctx.powerUserSettings.media_display='gallery';
  check(ctx.getMediaDisplay({})==='gallery','default display comes from host preferences');
  ctx.appendMediaToMessage(msg,{0:row});
  check(row.attributes['data-media-display']==='gallery' && row.querySelector('img').src===second &&
    row.querySelector('.mes_img_swipe_counter').textContent==='2/3' && text.style.display==='none',
    'jQuery-style wrapper, selected item and hidden text');
  check(row.querySelector('.mes_file_name').textContent===file.name &&
    row.querySelector('.mes_file_size').textContent===' 20 B','file display treats names as plain text');
  const firstImage=row.querySelector('img');
  row.querySelector('.mes_img_swipe_right').click();
  check(row.querySelector('video')?.controls && msg.extra.media_index===2 && !row.querySelector('img'),
    'gallery controls switch to playable video without stale nodes');
  chat.scrollHeight=140;
  firstImage.dispatchEvent(new Event('load'));
  check(chat.scrollTop===10,'late result from removed image does not move chat');
  const clip=row.querySelector('video');
  clip.dispatchEvent(new Event('loadedmetadata'));
  check(chat.scrollTop===10,'gallery navigation preserves scroll position');
  clip.currentTime=3;
  ctx.appendMediaToMessage(msg,row);
  check(row.querySelector('video')===clip && clip.currentTime===3,'unchanged redraw preserves the active player');
  msg.extra.media_display='list';msg.extra.media.push({type:'audio',url:audio});msg.extra.inline_image=true;
  ctx.appendMediaToMessage(msg,row,'adjust');
  check(row.querySelectorAll('img').length===2 && row.querySelector('audio')?.controls &&
    row.querySelectorAll('.mes_file_name').length===1 && !text.style.display,'list rendering and clean redraw');
  chat.scrollHeight=190;
  const [a,b,c,d]=row.querySelectorAll('img,video,audio');
  a.dispatchEvent(new Event('load'));a.dispatchEvent(new Event('error'));
  b.dispatchEvent(new Event('error'));c.dispatchEvent(new Event('loadedmetadata'));
  check(chat.scrollTop===10 && b.classList.contains('error'),'wait for every media item, count each once');
  d.dispatchEvent(new Event('loadedmetadata'));
  check(chat.scrollTop===60,'apply height change once after load');
  a.complete=b.complete=true;c.readyState=2;
  ctx.scrollOnMediaLoad();
  check(chat.scrollTop===60,'explicit scroll waits for remaining media');
  d.dispatchEvent(new Event('error'));
  check(chat.scrollTop===190,'explicit scroll respects failed media');
  ctx.powerUserSettings.auto_scroll_chat_to_bottom=false;
  d.readyState=2;chat.scrollTop=5;ctx.scrollOnMediaLoad();
  check(chat.scrollTop===5,'auto scroll preference preserved');
  ctx.appendMediaToMessage({extra:{}},row);
  check(!row.querySelector('.mes_file_container') && !row.querySelector('img') && !row.attributes['data-media-display'],
    'removing attachments clears all file and media containers');
  world.__stAllowExternalNet=true;
  for(const url of ['https://media.invalid/demo.png','javascript:alert(1)','file:///demo','data:text/html,invalid']){
    assert.throws(()=>ctx.appendMediaToMessage({extra:{image:url}},row),/unavailable/);checks++;
  }
  check(!calls.length && !posts.length,'viewing files does not write the transcript or contact a service');
}
{
  const fixture=page({allowMedia:true}), {row,chat}=panel(fixture);
  const input={extra:{image:'https://media.invalid/image.png'}};
  fixture.ctx.appendMediaToMessage(input,row);
  check(row.querySelector('img').src===input.extra.image,'allowed HTTPS media uses the granted page');
  chat.scrollHeight=300;chat.scrollTop=33;
  row.querySelector('img').dispatchEvent(new Event('load'));
  check(chat.scrollTop===33,'loading must not override a user scroll');
  fixture.world.__stAllowExternalNet=false;
  assert.throws(()=>fixture.ctx.appendMediaToMessage(input,row),/unavailable/);checks++;
}
{
  const fixture=page(), {world,ctx,calls,posts}=fixture;
  const {tools,exports}=panel(fixture);
  let debug=0, init=0, available=0, scraped=0, online=false;
  const file=Object.assign(new Blob(['<b>Plain text</b>'],{type:'text/plain'}),{name:'report.txt'});
  const scraper={
    id:'test',name:'Synthetic source',description:'Files',
    async init(){init++;this.initialized=true;},
    async isAvailable(){available++;return this.initialized && online;},
    async scrape(){scraped++;return [file];}
  };
  ctx.registerDebugFunction('test','Synthetic debug','Debug',async()=>{debug++;});
  world.__stPowerUserModule.registerDebugFunction('test','Duplicate','',()=>assert.fail('duplicate action'));
  const debugButton=tools.children[0].querySelector('button');
  await debugButton.onclick({isTrusted:false});
  check(!debug && tools.children.length===1,'registration and synthetic activation do not invoke debug code');
  await debugButton.click();
  check(debug===1 && tools.children[0].querySelector('span').textContent.includes('完成'),'interactive debug action');
  await Promise.all([ctx.registerDataBankScraper(scraper),ctx.registerDataBankScraper(scraper)]);
  check(init===1 && !available && !scraped && tools.children.length===2,'scraper initialized once, no automatic execution');
  const group=tools.children[1], button=group.querySelector('button');
  await button.click();
  check(available===1 && !scraped && group.querySelector('span').textContent.includes('无法使用'),
    'unavailable scraper is rejected before scrape');
  online=true;
  await button.click();
  check(available===2 && scraped===1 && group.querySelector('p').textContent==='Files' &&
    group.querySelector('details').querySelector('summary').textContent.includes('report.txt') && !exports.length,
    'files shown in panel without automatic downloads');
  const [download,preview]=group.querySelector('details').querySelectorAll('button');
  await preview.click();
  check(group.querySelector('pre').textContent==='<b>Plain text</b>','text preview is inert');
  await download.onclick({isTrusted:false});
  check(!exports.length,'synthetic clicks cannot start export');
  await download.click();
  check(exports.length===1 && exports[0][0].startsWith('blob:') && exports[0][1]==='report.txt',
    'manual download delegates a named Blob to the existing export flow');
  await assert.rejects(ctx.registerDataBankScraper({id:'bad'}),/Expected a scraper/);checks++;
  await assert.rejects(ctx.registerDataBankScraper({...scraper,id:'retry',init(){throw Error('Broke');}}),/Broke/);checks++;
  await ctx.registerDataBankScraper({...scraper,id:'retry'});
  check(init===2 && tools.children.length===3 && !calls.length && !posts.length,
    'failed initialization can retry and never writes server or transcript state');
}
{
  const restricted=page({rewinding:true}), {tools}=panel(restricted);
  let invoked=false;
  await restricted.ctx.registerDataBankScraper({id:'restricted',isAvailable:async()=>true,
    scrape(){invoked=true;return [];}});
  await tools.querySelector('button').click();
  check(!invoked && tools.querySelector('span').textContent.includes('当前角色'),'no scraper execution on read-only history');
}
{
  const fixture=page(), {tools}=panel(fixture), {ctx,calls,state}=fixture;
  const value='本局文档 🌧\n{{literal}}';
  const bytes=Buffer.from('\uFEFF'+value,'utf16le');
  let reads=0;
  const file=Object.assign(new Blob([bytes]),{name:'Book.txt'});
  const read=file.arrayBuffer.bind(file);
  file.arrayBuffer=()=>{reads++;return read();};
  const bad=Object.assign(new Blob([new Uint8Array([0xc3,0x28])]),{name:'Broken.txt'});
  const image=Object.assign(new Blob(['demo'],{type:'image/png'}),{name:'image.png'});
  await ctx.registerDataBankScraper({id:'local',isAvailable:()=>true,scrape:async()=>[file,bad,image]});
  await tools.querySelector('button').click();
  const [group,item,broken,photo]=tools.querySelectorAll('details');
  const [,preview,save]=item.querySelectorAll('button');
  await save.onclick({isTrusted:false});
  check(!calls.length && !reads && photo.querySelectorAll('button').length===1,
    'files remain lazy, images offer export only, no automatic import');
  await preview.click();
  check(item.querySelector('pre').textContent===value && !calls.length,'byte-order marked UTF-16 preview');
  const brokenSave=broken.querySelectorAll('button')[2];
  await brokenSave.click();
  check(!calls.length && broken.querySelector('span').textContent.includes('UTF-8'),'invalid text does not enter review');
  state.review=()=>{throw Error('cancelled');};
  await save.click();
  equal(calls[0],{type:'saveDataBankText',session:'branch-a',name:'Book.txt',text:value},
    'literal title and displayed text, no path, owner, mode, replacement or network');
  check(!save.disabled && item.querySelector('span').textContent.includes('cancelled'),'cancel allows explicit retry');
  state.review=()=>({session:'other',imported:'dataBank'});
  await save.click();
  check(!save.disabled && item.querySelector('span').textContent.includes('凭据'),'foreign data bank receipt rejected');
  let finish;
  state.review=()=>new Promise(resolve=>{finish=resolve;});
  const pending=save.click();
  await save.click();
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(typeof finish,'function');
  check(save.disabled && calls.length===3,'a pending action cannot be duplicated');
  finish({session:'branch-a',imported:'dataBank'});
  await pending;
  await save.click();
  check(save.disabled && calls.length===3 && reads===1 && group.querySelector('pre').textContent===value &&
    item.querySelector('span').textContent.includes('资料库与引用'),'saved once with exact preview bytes and current receipt');
}
{
  const link='https://files.invalid/download.json?edition=2';
  const {ctx,world,state,calls}=page({allowMedia:true});
  check(ctx.importFromExternalUrl===world.__stUtilsModule.importFromExternalUrl,'context and utils use one import path');
  for(const invalid of ['http://files.invalid/x.json','file:///x.json','abc123','data:text/plain,no',
    'https://user:pass@files.invalid/card.json','https://files.invalid/','https://files.invalid/x#fake']){
    await assert.rejects(ctx.importFromExternalUrl(invalid));checks++;
  }
  await assert.rejects(ctx.importFromExternalUrl(link,{preserveFileName:'../file.json'}),/文件名/);checks++;
  check(!calls.length,'non-files, credentials and paths never reach native review');
  let complete;
  state.review=()=>new Promise(resolve=>{complete=resolve;});
  const pending=ctx.importFromExternalUrl(link,{preserveFileName:'Local.json',force:true,authorization:'ignored'});
  await assert.rejects(ctx.importFromExternalUrl(link),/空闲/);checks++;
  equal(calls,[{type:'importFromExternalUrl',session:'branch-a',url:link,preserveFileName:'Local.json'}],
    'exact file URL, branch, and optional leaf only, no forced approval, bytes or headers');
  complete(null);
  await assert.rejects(pending,/凭据/);checks++;
  state.review=()=>({session:'other',imported:'lorebook'});
  await assert.rejects(ctx.importFromExternalUrl(link),/凭据/);checks++;
  check(!ctx.getWorldInfoNames().includes('Imported'),'wrong branch receipt cannot refresh catalog');
  state.review=()=>({session:'branch-a',imported:'character'});
  check(await ctx.importFromExternalUrl(link)===undefined && ctx.characters[0].name==='Anne' &&
    calls.at(-1).type==='importFromExternalUrl','card saved to archive without replacing active speaker');
  state.review=()=>({session:'branch-a',imported:'lorebook'});
  check(await ctx.importFromExternalUrl(link)===undefined && calls.at(-1).type==='worldbookCatalog' &&
    ctx.getWorldInfoNames().includes('Imported'),'book receipt refreshes catalog with persisted state');
  world.__stAllowExternalNet=false;
  await assert.rejects(ctx.importFromExternalUrl(link),/联网/);checks++;
  for(const mode of [{},{manual:true,allowMedia:true},{rewinding:true,allowMedia:true}]){
    const blocked=page(mode);
    blocked.world.__stAllowExternalNet=true;
    await assert.rejects(blocked.ctx.importFromExternalUrl(link));checks++;
    check(!blocked.calls.length,'no network or file review from ungranted pages');
  }
}
{
  const {wi,ctx,world,state,books,events,calls}=page();
  const url='/api/worldinfo/list';
  const request={method:'POST',body:'{}'};
  check((await world.fetch(url)).status===405 && !calls.length,'world list rejects GET');
  books.add('New World (1)');
  const response=await world.fetch(url,request);
  const rows=await response.json();
  check(response.ok && rows.length===books.size && rows.every(x=>x.name===x.file_id && books.has(x.name) &&
    Object.keys(x.extensions).length===0),'metadata-only names come from a fresh native list');
  check(!ctx.getWorldInfoNames().includes('New World (1)') && !events.length,
    'listing cannot change bindings or trigger a selection');
  await wi.updateWorldInfoList();
  check(wi.getFreeWorldName()==='New World (2)' && wi.getFreeWorldName('New World (7)')==='New World (2)' &&
    wi.getFreeWorldName('New World (7)',{stripIndex:false})==='New World (7) (1)','free world names');
  state.offline=true;
  check(!(await world.fetch(url,request)).ok,'failed native lookup does not report an empty or cached list');
  check(wi.world_info_insertion_strategy.character_first===wi.world_info_character_strategy &&
    wi.scan_state.RECURSION===2 && wi.MAX_SCAN_DEPTH===1000 && wi.SORT_ORDER_KEY==='world_info_sort_order',
    'world scan enums');
  const settings=wi.getWorldInfoSettings();
  for(const key of Object.keys(settings).filter(k=>k.startsWith('world_info_'))) {
    equal(wi[key],settings[key],'consistent projected worldbook defaults '+key);
  }
  equal(wi.splitKeywordsAndRegexes(String.raw`alpha, /a,b\/c/gi, beta, , /d,e/`),
    ['alpha','/a,b\\/c/gi','beta','/d,e/'],'keyword commas inside escaped regex');
}
{
  const {wi,calls}=page();
  const source={entries:[{id:0,enabled:true,keys:['first']},{id:8,enabled:true,keys:['other']}]};
  const book=wi.convertCharacterBook(source);
  wi.setWIOriginalDataValue(book,0,'extensions.case_sensitive',true);
  check(source.entries[0].extensions.case_sensitive,'character-book id maps back to the source projection');
  wi.deleteWIOriginalDataValue(book,'8');
  wi.deleteWIOriginalDataValue(book,99);
  wi.deleteWIOriginalDataValue({},0);
  check(source.entries.length===1 && source.entries[0].id===0 && book.entries[8].uid===8 && !calls.length,
    'portable source removal accepts a string UID, never commits a native edit');
  const original={uid:9,id:'owned',readonly:true,_yjRevision:'original',key:['shared'],content:'sample'};
  const data={entries:{9:original}};
  const clone=wi.duplicateWorldInfoEntry(data,'9');
  clone.key.push('next');
  check(original.key.length===1 && clone.uid===0 && clone._yjNew && !clone.id && !clone.readonly && !clone._yjRevision &&
    wi.duplicateWorldInfoEntry(data,'missing')===undefined,'duplicate has independent fields and fresh identity');
  const rows=[{uid:1,order:20,comment:'longer',disable:true},{uid:0,order:20,comment:'short'},
    {uid:2,order:10,comment:'a',constant:true}];
  const order=customSort=>wi.sortWorldInfoEntries(rows,{customSort}).map(row=>row.uid);
  equal(order(),[0,1,2],'world sort order breaks equal scores by uid');
  equal(order({sortRule:'priority'}),[2,0,1],'enabled constants go first');
  equal(order({sortField:'comment',sortOrder:'desc',sortRule:'length'}),[1,0,2],'custom string sort');
}
{
  const {wi,parent,calls}=page();
  let notice=0;
  parent.eventSource.on('worldinfo_entries_loaded',sets=>{
    notice++;
    sets.chatLore[0].content='@@activate\nadded';
  });
  const data=await wi.getSortedEntries();
  equal(data.map(e=>e.world),['Chat','Player','Character','Shared'],'sorted chat, persona, character and global lore');
  check(notice===1 && data[0].content==='added' && data[0].decorators.join()==='@@activate' &&
    data.every(e=>e.hash!==undefined) && calls.every(c=>c.type==='getWorldbook'),
    'entry processing and decorator hashes do not save book data');
  check(wi.worldInfoCache.get('Chat').entries['1'].content==='stored','entry events cannot mutate the source cache');
}
console.log('OFFLINE_WORLDINFO checks='+checks+' native=0 network=0');
