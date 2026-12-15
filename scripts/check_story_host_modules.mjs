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
    Event,MessageEvent,ReadableStream,TransformStream,Response,Blob,crypto:webcrypto,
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
    presetRegexOwner:'approved',presetRegexes:[{scope:'preset',script_name:'word',find_regex:'/second/g',replace_string:'<panel>',
      stages:['display'],placement:[2],enabled:true}]};
  const state={};let serial=0;
  parent.getPresetManager=()=>({getSelectedPresetName:()=>'Named'});
  const runtime=world.__yjInstall({session:'s',preset:'approved',catalog,automatic:false},[],packages,msg=>posts.push(msg),async (payload,progress,signal)=>{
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
if(process.argv[2]==='--context') {
  const ctx=w.SillyTavern.getContext();
  const nested=['variables','swipe','symbols','constants'];
  console.log(JSON.stringify({fields:Object.keys(ctx).sort(),
    nested:Object.fromEntries(nested.map(key=>[key,Object.keys(ctx[key] ?? {}).sort()]))}));
} else if(process.argv[2]==='--surface') {
  const surface={};
  for(const key of Object.keys(w).filter(name=>/^__st\w+Module$/.test(name))) {
    const fields=Object.keys(w[key]??{});
    // The VM has no DOM. Do not report unconfigured optional globals.
    const bundled=key==='__stLibModule'?new Set([
      ...JSON.parse(read('scripts/story_tavern_context.json')).libraries,'jQuery']):null;
    surface[key]=fields.filter(name=>bundled?.has(name) || w[key][name]!==undefined).sort();
  }
  console.log(JSON.stringify(surface));
  process.exitCode=0;
} else {
  await verifyContracts();
}

async function verifyContracts(){
{
  const local = page();
  const host = local.world;
  const utils = await host.__yjImportHost('/scripts/utils.js');
  const macros = await host.__yjImportHost('/scripts/macros.js');
  const wi = await host.__yjImportHost('/scripts/world-info.js');
  const persona = await host.__yjImportHost('/scripts/personas.js');
  const group = await host.__yjImportHost('/scripts/group-chats.js');
  const note = (await host.__yjImportHost('/scripts/authors-note.js')).metadata_keys;

  check(macros.getLastMessageId() === 1 && macros.getLastMessageId({filter: m => m.is_user}) === 0,
    'last matching message uses live chat rows');
  local.parent.chat[1].swipe_id = 1;
  check(macros.getLastMessageId() === 0 && macros.getLastMessageId({exclude_swipe_in_propress: false}) === 1,
    'a pending swipe is excluded unless explicitly requested');
  check(macros.getLastMessageId({filter: m => !m.is_user}) === null, 'no matching completed reply');
  local.parent.chat = [];
  check(macros.getLastMessageId() === null && host.TavernHelper.getLastMessageId() === -1,
    'empty chat keeps the two distinct host API sentinels');

  const mobile = (await host.__yjImportHost('/scripts/RossAscends-mods.js')).isMobile;
  host.navigator = {userAgent: 'iPhone Mobile'};
  check(mobile(), 'mobile user agent');
  host.navigator = {userAgent: 'Macintosh', platform: 'MacIntel', maxTouchPoints: 5};
  check(mobile(), 'tablet in desktop mode');
  host.navigator.maxTouchPoints = 0;
  check(!mobile() && !(await host.__yjImportHost('/scripts/user.js')).isAdmin(),
    'desktop without a server administrator grant');
  check(group.getGroupNames().join('|') === 'Anne|Anne', 'group names keep duplicate visible labels');
  group.groups[0].members.length = 0;
  check(group.getGroupNames().length === 2, 'group names use the projected roster');
  const single = page(seed, [], {}, {cast: [{name: 'Anne', avatar: 'one.png', speaker: true}]});
  check(single.world.__stGroupModule.getGroupNames().length === 0, 'single speaker has no group');
  const alias = 'shared.png';
  assert.throws(() => persona.getUserAvatar(alias));
  local.runtime.receiveSharedPersonas({grant: 'panel', active: alias,
    users: [{avatar: alias, name: 'Hero', description: 'Synthetic player'}]});
  check(persona.getUserAvatar(alias) === host.__stScriptModule.default_user_avatar,
    'persona grants have only the local player icon');
  assert.throws(() => persona.getUserAvatar('../other.png'));
  local.runtime.receiveSharedPersonas(null);
  assert.throws(() => persona.getUserAvatar(alias));
  check((await persona.getUserAvatars()).length === 0, 'revocation removes persona visibility');

  check(wi.DEFAULT_DEPTH === 4 && wi.DEFAULT_WEIGHT === 100 && wi.world_info_include_names &&
    wi.world_info_logic.AND_ALL === 3 && wi.world_info_logic.NOT_ANY === 2 &&
    wi.wi_anchor_position.after === 1 && wi.world_info_position.atDepth === 4 &&
    wi.world_info_position.outlet === 7, 'world info scan defaults and insertion codes');
  check(!Reflect.set(wi, 'DEFAULT_DEPTH', 999) && !Reflect.set(wi.world_info_position, 'after', 7) &&
    Object.isFrozen(note) && ['prompt', 'interval', 'depth', 'position', 'role'].every(key => note[key] === 'note_' + key),
    'world info values and author note keys are read-only');
  check(wi.parseRegexFromString('/a\\/b/iu').test('A/b') && wi.parseRegexFromString('/^x$/m').test('a\nx'),
    'world info accepts escaped delimiters and supported flags');
  check(['text', '//', '/a/b/g', '/(/', '/x/ii', '/x/d', null].every(raw => wi.parseRegexFromString(raw) === null),
    'plain keys and invalid expressions stay literal');

  let now = 20, ticks = 0;
  host.Date = class extends Date { static now() { return now; } };
  const watch = new utils.Stopwatch(5);
  await watch.tick(() => ticks++);
  now += 5;
  await watch.tick(async () => { await Promise.resolve(); now += 2; ticks++; });
  check(ticks === 1 && watch.lastAction === 27, 'stopwatch interval begins at completed action');
  now += 5;
  await assert.rejects(watch.tick(async () => { throw Error('synthetic'); }));
  check(watch.lastAction === 27 && new utils.Stopwatch(0).interval === 1, 'failed actions do not advance the clock');
  check(utils.getStringHash('') === 3338908027751811 && utils.getStringHash('hello') === 4625896200565286 &&
    utils.getStringHash('阅境🐉', 7) === 403758402170265 && utils.getStringHash(null) === 0,
    'cyrb53 hashes include UTF-16 surrogate pairs and seed');
  check(await utils.getSanitizedFilename('A:/b?*|"<>\\c.txt... ') === 'Abc.txt' &&
    await utils.getSanitizedFilename('CON.txt') === '' &&
    await utils.getSanitizedFilename('水'.repeat(84) + '🐉') === '水'.repeat(84),
    'local filename cleanup keeps complete UTF-8 characters');
  await assert.rejects(utils.getSanitizedFilename(''));

  const png = new Blob([Uint8Array.of(0, 127, 255)], {type: 'image/png'});
  const uri = await utils.getBase64Async(png);
  check(uri === 'data:image/png;base64,AH//' && utils.isDataURL(uri) &&
    utils.isDataURL('data:text/plain;charset=utf-8,a%20b') && utils.isDataURL(host.__stScriptModule.default_user_avatar) &&
    !utils.isDataURL('https://example.invalid/a') && !utils.isDataURL('data:image/png;base64') &&
    !utils.isDataURL(null), 'binary blob data URLs and local SVG badges');
  const text = new Blob(['text'], {type: 'text/plain'});
  check(await utils.ensureImageFormatSupported(png) === png && await utils.ensureImageFormatSupported(text) === text,
    'supported images and non-images retain their exact input');

  // These recording doubles test the browser handoff without a network or an image decoder.
  let imageReads = 0, drawn = false, encodeResult = png;
  host.Image = class {
    set src(value) {
      imageReads++;
      if (!value.startsWith('data:image/')) throw Error('Unexpected source');
      if (value.endsWith(',bad')) return this.onerror();
      this.naturalWidth = 9;
      this.naturalHeight = 5;
      this.onload();
    }
  };
  await assert.rejects(utils.getImageSizeFromDataURL('https://example.invalid/p.png'));
  await assert.rejects(utils.getImageSizeFromDataURL('data:text/plain,hi'));
  check(imageReads === 0, 'remote and non-image sources never reach Image.src');
  const dimensions = await utils.getImageSizeFromDataURL(uri);
  check(dimensions.width === 9 && dimensions.height === 5, 'intrinsic image dimensions');
  await assert.rejects(utils.getImageSizeFromDataURL('data:image/png,bad'));
  host.File = class extends Blob {
    constructor(parts, name, options) { super(parts, options); this.name = name; }
  };
  host.document.createElement = tag => {
    assert.equal(tag, 'canvas');
    return {
      getContext: () => ({
        fillRect() {},
        drawImage(_image, _x, _y, width, height) { drawn = width === 9 && height === 5; }
      }),
      toBlob(done, type) { assert.equal(type, 'image/png'); done(encodeResult); }
    };
  };
  const unsupported = new host.File(['<svg/>'], 'test.svg', {type: 'image/svg+xml'});
  const converted = await utils.ensureImageFormatSupported(unsupported);
  check(drawn && converted.name === 'test.svg' && converted.type === 'image/png' &&
    await utils.getBase64Async(converted) === uri, 'unsupported browser-decodable input becomes a local PNG');
  encodeResult = null;
  await assert.rejects(utils.ensureImageFormatSupported(unsupported), /PNG encoding failed/);
  host.FileReader = class {
    readAsDataURL(blob) {
      if (blob === png) { this.result = uri; this.onload(); }
      else if (blob === text) this.onabort();
      else { this.error = Error('read failed'); this.onerror(); }
    }
  };
  check(await utils.getBase64Async(png) === uri, 'FileReader callbacks preserve the data URL');
  await assert.rejects(utils.getBase64Async(text), {name: 'AbortError'});
  await assert.rejects(utils.getBase64Async(unsupported), /read failed/);
  check(local.calls.length === 0, 'read-only module helpers never requested a native operation');
}
{
  // Current projected speaker only. Two present members can share a name.
  const timers=new Map();let serial=0;
  const host=page(seed,[],{
    setTimeout:(fn,delay)=>{timers.set(++serial,{fn,delay});return serial;},
    clearTimeout:id=>timers.delete(id)
  },{personaDescription:' {{user}} persona ',card:{
    name:'Anne',description:' {{char}} for {{user}} ',personality:'quiet',scenario:'harbor',
    mes_example:'<START>example',first_mes:'Hi {{user}}',alternate_greetings:['Hello {{user}}'],
    creator_notes:'not exported',system_prompt:'not exported',post_history_instructions:'not exported'
  }});
  const scope=host.world, mod=await scope.__yjImportHost('/script.js');
  const fields=mod.getCharacterCardFields();
  check(fields.description==='Anne for Player' && fields.personality==='quiet' && fields.scenario==='harbor' &&
    fields.persona==='Player persona' && fields.mesExamples==='<START>example' &&
    fields.firstMessage==='Hi Player' && fields.alternateGreetings[0]==='Hello Player','speaker card projection and substitutions');
  fields.alternateGreetings.push('draft');
  check(mod.getCharacterCardFields().alternateGreetings.length===1 && !JSON.stringify(fields).includes('not exported'),
    'no private instructions, author notes or mutable greeting aliases');
  mod.chat_metadata.scenario='shared setting';
  check(mod.getCharacterCardFields().scenario==='shared setting' && !mod.getCharacterCardFields({chid:0}).scenario &&
    !mod.getCharacterCardFields({chid:999}).description,'shared overrides stay with the projected actor');
  mod.setCharacterId(0);
  check(!mod.getCharacterCardFields().description && mod.getCharacterCardFields({chid:'1'}).personality==='quiet',
    'temporary actor inspection cannot borrow the projected card');
  mod.setCharacterId(1);
  const rows=await mod.getCharacters();
  rows[1].name='changed';
  check(mod.characters[1].name==='Anne' && rows.length===2 && rows[1].data.personality==='quiet' &&
    !rows[0].description && !JSON.stringify(rows).includes('not exported'),'only copies of the projected roster');
  check(mod.MAX_INJECTION_DEPTH===10000 && mod.system_message_types.NARRATOR==='narrator' &&
    mod.system_message_types.ASSISTANT_NOTE==='assistant_note' && mod.system_avatar.startsWith('data:image/svg+xml'),
    'injection and system-message constants with a local portrait');
  check([0,1,2,'system','user','assistant','unknown'].map(x=>mod.getExtensionPromptRoleByName(x)).join()==='0,1,2,0,1,2,0',
    'numeric prompt roles, role names and system fallback');
  check(mod.countOccurrences('ababa','aba')===2 && mod.countOccurrences('😀😀','😀')===2 &&
    mod.countOccurrences('abc','')===3 && mod.isOdd(-3) && !mod.isOdd(2),'overlapping substring counts and parity');
  const state=scope.__stOpenAIModule.oai_settings;
  assert.throws(()=>mod.getMaxContextSize(),/budget/);
  Object.assign(state,{openai_max_context:8192,openai_max_tokens:512});
  check(mod.getMaxContextSize()===7680 && mod.getMaxContextSize(256)===7936 &&
    mod.getMaxContextSize(-1)===7680 && mod.getMaxPromptTokens(9000)===0,'reserve response tokens from the actual budget');

  let name='Current';
  host.parent.getPresetManager=()=>({getSelectedPresetName:()=>name,
    getPresetList:()=>({presets:[{private:true}],preset_names:{Other:0}})});
  const preset=await scope.__yjImportHost('/scripts/preset-manager.js');
  const manager=preset.getPresetManager('openai');
  const list=manager.getPresetList();
  check(list.presets.length===1 && list.preset_names.Current===0 && !('Other' in list.preset_names) &&
    list.settings.openai_max_context===8192 && list.presets[0].prompts[0].identifier==='p','only the active prompt list');
  list.presets[0].prompts[0].content='mutated';
  list.settings.openai_max_context=1;
  check(state.prompts[0].content==='line' && state.openai_max_context===8192 &&
    !manager.getPresetList('novel').presets.length,'preset snapshots are not implicit writes or cross-provider access');
  name='Next';
  for(const access of [mod,scope,scope.TavernHelper,scope.SillyTavern.getContext()]) {
    const names=access.getPresetManager().getPresetList().preset_names;
    check(Object.keys(names).join()==='Next','current preset view is live through every entry');
  }
  name='';
  check(!manager.getPresetList().presets.length,'no named preset is invented');
  check(mod.messageFormatting('second','Anne',false,false,1)==='second',
    'the previously authorized list stops running when no preset is active');
  name='Named';

  const power=scope.__stPowerUserModule.power_user;
  power.user_prompt_bias='Hi {{user}}';
  const bias=mod.getBiasStrings("{{bias 'first'}} {{bias \"{{char}}\"}}",'normal');
  check(bias.messageBias===' first Anne' && bias.promptBias===bias.messageBias && !bias.isUserPromptBias,
    'literal bias arguments and live speaker macros');
  host.parent.chat[0].extra={bias:'prior'};
  check(mod.getBiasStrings('','swipe').promptBias==='prior' && !mod.getBiasStrings('','continue').promptBias &&
    mod.getBiasStrings('next','normal').isUserPromptBias,'prompt bias precedence and continuation');
  host.parent.chat[0].is_hearing_projection=true;
  check(mod.getBiasStrings('','normal').promptBias==='Hi Player','hearing projections never reveal an original bias');
  delete host.parent.chat[0].is_hearing_projection;
  delete power.user_prompt_bias;
  check(mod.cleanUpMessage('Anne: answer   \nPlayer: next',false,false,true,['STOP'])==='answer' &&
    mod.cleanUpMessage({getMessage:'Player: text EN',isImpersonate:true,stoppingStrings:['END']})==='text' &&
    mod.cleanUpMessage({getMessage:'Player: wrong'})==='' &&
    mod.cleanUpMessage({getMessage:'ok<|endoftext|>extra'})==='ok','legacy and named cleanup, partial stops and speaker labels');
  check(mod.messageFormatting('second\ntest','Anne',false,false,1)==='&lt;panel&gt;<br>test' &&
    mod.messageFormatting('second','Player',false,true,0)==='second' &&
    mod.messageFormatting('<script>','System',true,false,1,{ADD_TAGS:['script']})==='&lt;script&gt;',
    'role-aware display regex and safe fallback HTML');
  assert.throws(()=>mod.reloadMarkdownProcessor(),/Showdown/);
  scope.showdown={Converter:class {makeHtml(text){return 'formatted '+text;}}};
  scope.DOMPurify={sanitize:text=>'clean '+text};
  check(mod.reloadMarkdownProcessor().makeHtml('x')==='formatted x' &&
    mod.messageFormatting('x','Anne',false,false,1)==='clean formatted x','registered Markdown and sanitizer providers');

  const display=[],chatBox={scrollHeight:360,scrollTop:0},field={style:{}},frames=new Map();
  scope.document.getElementById=id=>id==='chat'?chatBox:id==='send_textarea'?field:null;
  scope.__yjSyncChatDOM=rows=>display.push(rows.length);
  scope.requestAnimationFrame=fn=>{frames.set(++serial,fn);return serial;};
  scope.cancelAnimationFrame=id=>frames.delete(id);
  await mod.clearChat();
  await mod.printMessages();
  await assert.rejects(mod.clearChat({clearData:true}),/native theater/);
  check(display.join()==='0,2' && host.parent.chat.length===2 && !host.touched.length,
    'redraw the visible panel without deleting stored messages');
  const custom=[{mes:'not the live prefix'},{mes:'new display'}];
  let painted;
  scope.__yjSyncChatDOM=rows=>{painted=rows;};
  await mod.redisplayChat({startIndex:1,targetChat:custom,fade:false});
  check(painted[0]===host.parent.chat[0] && painted[1]===custom[1] && host.parent.chat[1].mes==='second',
    'dynamic redraw preserves earlier rows without saving its display');
  await mod.redisplayChat({startIndex:0,fade:false});
  check(painted===host.parent.chat && !host.touched.length,'Helper full projected redraw');
  await assert.rejects(mod.redisplayChat({startIndex:-1}),/index/);
  mod.scrollChatToBottom({waitForFrame:true});
  mod.scrollChatToBottom({waitForFrame:true});
  check(frames.size===1 && chatBox.scrollTop===0,'defer and coalesce transcript scrolling');
  [...frames.values()][0]();
  mod.setGenerationProgress(50);
  check(chatBox.scrollTop===360 && field.style.background.includes('50%'),'only the extension page scroll and composer change');
  mod.setGenerationProgress(0);
  check(!field.style.background && !field.style.transition,'clear extension progress');
  let renders=0;
  host.parent.event_types.SETTINGS_UPDATED='test-update';
  host.listeners.on('test-update',()=>renders++);
  const prompt=scope.__stOpenAIModule.promptManager;
  prompt.renderDebounced();
  prompt.renderDebounced();
  const pending=[...timers.values()].filter(item=>item.delay===1000);
  check(pending.length===1 && !renders,'coalesce prompt updates');
  pending[0].fn();
  await Promise.resolve();
  check(renders===1 && !host.calls.length && !host.saved(),'one live render without writes or network requests');
}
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
{
  const root='yuejing-st://bundle/test/scripts/extensions/third-party/fixture/';
  const packages=[
    {id:'fixture',name:'Test',source:'void 0',manifest:{locales:{en:'i18n/en.json'}},
     paths:['i18n/en.json'],bundleRoot:root},
    {id:'bad-locale',name:'Skip',source:'void 0',manifest:{locales:{en:'../i18n/en.json'}},
     paths:['i18n/en.json'],bundleRoot:root},
    {id:'missing-lib',name:'Missing library',source:'_.debounce(()=>{},1)'},
    {id:'missing-popper',name:'Menu',source:'throw new ReferenceError("Can\\u0027t find variable: Popper")'},
    {id:'missing-highlight',name:'Syntax',source:'hljs.highlightElement(null)'},
    {id:'unrelated',name:'Other',source:'throw new ReferenceError("private content")'}
  ];
  const local=page(seed,packages,{navigator:{language:'en-US'}});
  const paths=[];
  local.world.__yjAssetResponse=async url=>{
    paths.push(url);
    return Response.json({'问候${0}':'Hello ${0}', title:'Workshop'});
  };
  await local.runtime.boot();
  const i18n=await local.world.__yjImportHost('../../../../../scripts/i18n.js');
  check(paths.length===1 && paths[0]===root+'i18n/en.json','only packaged locale files');
  check(i18n.getCurrentLocale()==='en-us' && i18n.translate('default','title')==='Workshop','region fallback');
  check(i18n.t`问候${'Lin'}`==='Hello Lin','translated tagged literal');
  i18n.addLocaleData('zh', {title:'Wrong'});
  check(i18n.translate('title')==='Workshop' && i18n.t`Unknown ${2}`==='Unknown 2','unknown locale and key');
  const failed=local.posts.filter(p=>p.type==='runtimeIssue');
  check(failed.length===4 && failed.every(p=>p.kind==='load'),'keep startup errors and failed execution visible');
  const issues=Object.fromEntries(failed.map(x=>[x.pluginID,x.reason ?? x.kind]));
  check(issues['missing-lib']==='missingLodash' && issues['missing-popper']==='missingPopper' &&
    issues['missing-highlight']==='missingHighlight','name a missing shared library only when proven');
  check(issues.unrelated==='load' && !JSON.stringify(local.posts).includes('private content'),'omit script error contents');
  const tokenizer=await module('/scripts/tokenizers.js');
  check(await tokenizer.getTokenCountAsync('abcd云',3)===5,'local estimate with explicit padding');
  const {extractReasoningFromData:reason}=await module('/scripts/reasoning.js');
  const response={choices:[{delta:{reasoning_content:'thought'}}]};
  check(!reason(response) && reason(response,{ignoreShowThoughts:true})==='thought','reasoning is opt-in');
  check(reason({content:[{type:'thinking',thinking:'first'},{text:'visible'},{thought:true,text:'next'}]},
    {ignoreShowThoughts:true})==='first\n\nnext','reasoning parts exclude visible text');
  const sse=await module('/scripts/sse-stream.js');
  const body=':ping\r\nid: 7\r\nevent: token\r\ndata: 一\r\ndata: 二\r\n\r\ndata: [DONE]\n\n';
  const stream=new ReadableStream({start(ctrl){
    for (const byte of new TextEncoder().encode(body))ctrl.enqueue(Uint8Array.of(byte));
    ctrl.close();
  }});
  const records=[];
  for await(const event of stream.pipeThrough(new sse.EventSourceStream()))records.push(event);
  check(records.length===2 && records[0].type==='token' && records[0].data==='一\n二','multibyte SSE and split CRLF');
  check(records[1].type==='message' && records[1].data==='[DONE]' && records[1].lastEventId==='7','SSE end message and event id');
  const templates=await module('/scripts/templates.js');
  const {MacroRegistry}=await module('/scripts/macros/engine/MacroRegistry.js');
  MacroRegistry.registerMacro('greet',{description:'<trusted?>',handler:()=>''});
  const html=await templates.renderTemplateAsync('macros');
  check(html.includes('{{greet}}') && html.includes('&lt;trusted?&gt;') && !html.includes('<trusted?>'),'escape macro help');
  await assert.rejects(()=>templates.renderTemplateAsync('not-a-template'),/not available/);
}
const ctx=w.SillyTavern.getContext();
const mods=[...source.matchAll(/'((?:scripts\/)?[\w./-]+\.js)':window\.(__st\w+Module)/g)];
check(new Set(mods.map(v=>v[1])).size===mods.length && mods.length>0,'unique host module routes');
for(const [,path,provider] of mods) {
  check(swift.includes('"'+provider+'"') && w[provider] && await module('/'+path)===w[provider],
    'computed and Swift host module '+path);
}
for(const path of ['user.js','variables.js','custom-request.js','util/AccountStorage.js',
  'RossAscends-mods.js','group-chats.js','chats.js','st-context.js','PromptManager.js','preset-manager.js',
  'constants.js','authors-note.js','tags.js','personas.js']){
  const late=await module('../../../../../'+path);
  check(late===await module('/scripts/'+path),'deep distribution import '+path);
}
{
  let network=0;
  const local=page(seed,[],{fetch:async()=>{network++;throw Error('unexpected');}});
  const {appendFileContent:append}=await local.world.__yjImportHost('../../../../../chats.js');
  const original={mes:'raw',extra:{files:[{text:'opening 🪷'},{text:'notes',url:'https://example.invalid/unused'}]}};
  const copy={...original,extra:{...original.extra}};
  const prefix='opening 🪷\n\nnotes\n\n';
  check(await append(copy,'processed')===prefix+'processed' && copy.extra.fileLength===prefix.length &&
    !('fileLength' in original.extra) && original.mes==='raw','attachment prefix is measured on the floor copy, in UTF-16');
  check(await append(copy,'processed')===prefix+'processed','a second preview does not concatenate the previous prefix');
  delete copy.extra.files;
  check(await append(copy,'plain')==='plain' && !('fileLength' in copy.extra) &&
    await append({},'plain')==='plain','removing attachments clears their old length');
  check(await append({extra:{file:{text:'legacy'}}},'floor')==='legacy\n\nfloor','legacy embedded attachment');
  for(const url of ['file:///private.txt','https://example.invalid/private?token=testing','/user/files/private.txt']){
    const floor={extra:{fileLength:4,files:[{text:'ok'},{url}]}};
    await assert.rejects(append(floor,'plain'),e=>e.message.includes('附件') && !/private|token/.test(e.message));
    check(floor.extra.fileLength===4,'partial attachment failure is atomic');
  }
  check(!network && !local.calls.length && !local.posts.length,'attachments never grant file access, post or send');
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
{
  const {local,global}=ctx.variables;
  check(local.get('track')===3 && global.get('track')===4 && local.get('absent')==='','indexed and typed getters share the same values');
  check(local.get('arr',{index:0})===7 && global.get('obj',{index:'case'})==='yes','getContext reads module writes');
  local.set('arr','off',{index:1,as:'bool'});
  check(vars.getLocalVariable('arr')==='[7,false]','module reads getContext writes');
  check(JSON.stringify(vars.addLocalVariable('arr',9))==='[7,false,9]' && local.get('arr',{index:2})===9,'array append preserves existing items');
  local.set('deep','[1,2]',{index:'child',as:'list'});
  check(vars.getLocalVariable('deep',{index:'child'})==='[1,2]','nested collection assignment');
  local.set('deep','one',{index:'n',as:'null'});
  check(local.get('deep',{index:'n'})==='null','explicit null entry');
  assert.throws(()=>local.set('deep',1,{index:'n',as:'list'}));
  assert.throws(()=>local.set('arr','hidden',{index:999999999}));
  check(vars.getLocalVariable('arr')==='[7,false,9]' && local.get('deep',{index:'n'})==='null','invalid writes preserve old values');
  check(vars.addLocalVariable('subtitle','a')==='a' && local.add('subtitle','b')==='ab','text appends avoid a numeric prefix');
  vars.setLocalVariable('rank','0');
  global.set('rank','03.00');
  check(local.add('rank','级')==='级' && vars.getLocalVariable('rank')==='级' &&
    vars.addGlobalVariable('rank','级')==='3级' && global.get('rank')==='3级',
    'module and context add use Tavern numeric reads before a text suffix');
  check(vars.incrementGlobalVariable('track')===5 && vars.decrementLocalVariable('track')===2,'operator binding and scope isolation');
  check(vars.resolveVariable('track')===2 && vars.resolveVariable('literal')==='literal','local before global before literal');
  const inner={existsVariable:name=>name==='track',getVariable:()=>11};
  check(vars.resolveVariable('track',inner)===11,'closure before chat');
  const operands=vars.parseBooleanOperands({_scope:inner,left:'track',right:'10',rule:'gt'});
  check(vars.evalBoolean(operands.rule,operands.a,operands.b) && vars.evalBoolean('not','off') &&
    vars.evalBoolean('in','ABC','bc') && !vars.evalBoolean('neq','pending','PENDING'),'variable comparisons');
  assert.throws(()=>vars.evalBoolean('invalid',3,4));
  const runTiny=src=>vars.getVariableMacros().reduce((s,m)=>s.replace(m.regex,m.replace),src);
  check(runTiny('{{setvar::a::3}}{{incvar::a}} {{setglobalvar::a::10}}{{getglobalvar::a}}')==='4 10','variable macros respect scope');
  check(vars.deleteLocalVariable('track')==='' && !vars.existsLocalVariable('track') && vars.resolveVariable('track')===5,'local delete reveals global');
  check(vars.existsGlobalVariable('track') && vars.deleteGlobalVariable('track')==='' && !global.has('track'),'global delete');
}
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
