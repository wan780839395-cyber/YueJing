// Exercise only the two app-owned page templates and synthetic callbacks.
// No extension distributions, network, model, user data or storage are loaded.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';
import {webcrypto} from 'node:crypto';

const source=name=>readFileSync(new URL('../App/Story/'+name+'.swift',import.meta.url),'utf8');
const resident=source('StoryPersistentWebHost');
const manualSheet=source('StoryGameplayEnhancementSheets');
const runtime=source('StoryTavernBrowserRuntime').split('static let javascript = #"""')[1].split('"""#')[0];
const unescapeSwift=s=>s.replace(/\\\\|\\n|\\r|\\t|\\"/g,escaped=>JSON.parse('"'+escaped+'"'));
const shim=unescapeSwift(manualSheet.split('static func jQueryShimJS() -> String {')[1].split('"""')[1]);
let checks=0;
function verify(ok,what) {assert.ok(ok,what);checks++;}
function equal(actual,expected,what) {assert.deepEqual(structuredClone(actual),expected,what);checks++;}

function programs(manual,id,documentOnly=false) {
  const file=manual?manualSheet:resident;
  const start=file.indexOf(manual?'func makeHTML(turns:':'func makePersistentHostHTML(');
  assert.notEqual(start,-1);
  const html=file.slice(file.indexOf('<!doctype html>',start)).split('</html>')[0];
  const buttons=[{name:'visible',visible:true},{name:'hidden',visible:false}];
  const values={
    runtimeConfig:{manual,session:id,automatic:false},metadataPayload:{revision:'v1',json:'{}'},
    variablesPayload:{room:id},globalVarsPayload:{weather:'sun'},catalogPayload:{},
    allowExtLiteral:false,tasksEnabledLiteral:true,tasksPayload:[],chatPayload:[],savedProfilesPayload:[],
    persistedStoragePayload:{},persistedExtSettingsPayload:{},oaiSettingsPayload:{},
    name1JSON:'Player',name2JSON:'Actor',presetNameJSON:'Active',allPresetsPayloadJSON:[{name:'Active'}],
    initialButtonsPayload:buttons,initialPendingPayload:[],manualItemsPayload:[],extraScriptsJSON:[],
    scriptsArrayJSON:[{id:'synthetic-ready',source:'window.jQuery(window.publishReplacement);'}]
  };
  if(documentOnly) {
    const speech={avatar:'one.png',name:'Actor',speaker:true};
    values.catalogPayload={cast:[speech],card:{name:'Actor'},
      cardSharing:{avatar:speech.avatar,fingerprint:'fixture',fields:{},writable:['test'],revisions:{}}};
    values.oaiSettingsPayload={openai_model:'gpt-4o',chat_completion_source:'openai',stream_openai:true};
    values.chatPayload=[{mes:'test',is_user:true,name:'Player',turn_id:'fixture'},
      {mes:'response',is_user:false,name:'Actor',turn_id:'fixture'}];
  }
  function literal(key) {
    if(key==='StoryTavernBrowserRuntime.javascript')return runtime;
    if(key.startsWith('StoryTavernBrowserRuntime.configuration('))return JSON.stringify(values.runtimeConfig);
    if(key==='jqShim')return shim;
    if(key==='pageID')return 'page-'+id;
    if(key==='initialButtonsBase64')return Buffer.from(JSON.stringify(buttons)).toString('base64');
    if(key==='Self.jsonLiteral(parent.task.id)')return '"manual"';
    if(documentOnly && key==='scriptsArrayJSON')return '[window.__fixtureEntry]';
    if(key==='scriptBase64')return Buffer.from('window.jQuery(window.publishReplacement);').toString('base64');
    assert.ok(Object.hasOwn(values,key),'unhandled placeholder '+key);
    return JSON.stringify(values[key]);
  }
  if (documentOnly) {
    const policy=source('StoryTavernBrowserRuntime').split('if allowExternal { return "" }')[1]
      .split('return #"',2)[1].split('"#',1)[0];
    const controls=manualSheet.split('static func hiddenModelControlsHTML(modelName:')[1].split('"""')[1]
      .replaceAll('\\(source)','openai').replaceAll('\\(model)','gpt-4o');
    return unescapeSwift(html+'</html>').replace(/\\\(StoryTavernBrowserRuntime\.networkPolicy[^\n]*/,policy)
      .replace('\\(bundleCSSTags)','').replace('\\(hiddenModelControls)',controls)
      .replace(/\\\((\w+(?:\.\w+)?(?:\([^)]*\))?)\)/g,(_,key)=>literal(key));
  }
  return [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(match=>
    new vm.Script(unescapeSwift(match[1]).replace(/\\\((\w+(?:\.\w+)?(?:\([^)]*\))?)\)/g,(_,key)=>literal(key)),
      {filename:id+'-host.js'}));
}

async function openPage(manual,id) {
  const activity=[],messages=[],accesses=[];
  const buttons={
    children:[],appendChild(child){this.children.push(child);},
    set innerHTML(value){assert.equal(value,'');this.children.length=0;}
  };
  const document={
    readyState:'complete',body:null,
    getElementById:key=>key==='xb-script-buttons-bar'?buttons:null,querySelectorAll:()=>[],
    createElement:()=>({addEventListener(type,fn){this[type]=fn;}})
  };
  const jq=callback=>{
    // Actual jQuery schedules ready callbacks in a later turn. Microtasks
    // alone can hide the race with APP_INITIALIZED and late event replay.
    if(typeof callback==='function')setImmediate(()=>callback(jq));
    return jq;
  };
  jq.fn={jquery:'synthetic'};
  const page={TextDecoder,TextEncoder,atob,btoa,Event,Response,ReadableStream,Request,Headers,URL,
    URLSearchParams,crypto:webcrypto,AbortController,DOMException,setTimeout,clearTimeout,queueMicrotask,
    MutationObserver:class{observe(){}},document,jQuery:jq,$:jq,
    webkit:{messageHandlers:{xbTaskBridge:{postMessage(payload){
      messages.push(structuredClone(payload));
      if(payload.type==='generateRaw'||payload.type==='loadPreset'){
        queueMicrotask(()=>page.__stResolveHostCall(payload.callId,null,'review declined'));
      }
    }}}}};
  page.window=page;
  vm.createContext(page);
  const scripts=programs(manual,id);
  assert.equal(scripts.length,manual?2:1);
  await scripts[0].runInContext(page);
  const bridge=page.TavernHelper;
  const ctx=page.SillyTavern.getContext();
  ctx.eventSource.on(ctx.event_types.APP_INITIALIZED,()=>{activity.push('initialized');});
  ctx.eventSource.on(ctx.event_types.APP_READY,()=>{activity.push('ready');});
  bridge.eventOnButton('visible',()=>{activity.push('visible');});
  bridge.eventOnButton('added',()=>{activity.push('added');});
  const replacement=new Proxy({_bind:{}},{
    get(target,key){accesses.push(String(key));return target[key];}
  });
  page.publishReplacement=()=>{
    activity.push('published');
    page.TavernHelper=replacement;
  };
  if(manual)await scripts[1].runInContext(page);
  else await page.__stBootPluginsOnce('boot-'+id);

  verify(page.TavernHelper===replacement && !('hostHelper' in page),'the extension keeps its public global');
  equal(activity,['published','initialized','ready'],'replacement cannot suppress or repeat lifecycle events');
  verify(!messages.some(m=>m.type==='runtimeIssue'||m.type==='scriptError'||m.level==='error'),
    'boot must finish without a swallowed error');
  if(!manual){
    equal(messages.filter(m=>m.type==='syncScriptButtons').at(-1)?.buttons,['visible'],
      'the resident host refreshes only visible buttons on ready');
    equal(messages.filter(m=>m.type==='hookDone').map(m=>m.phaseID),['boot-'+id],
      'one completion receipt for this page');
  }
  equal(buttons.children.map(node=>node.textContent),['visible'],'the initial action is interactive');
  buttons.children[0].click();
  const added=page.appendInexistentScriptButtons(['added','visible']);
  equal(added.map(row=>row.name),['visible','hidden','added'],'append retains hidden and deduplicates visible entries');
  equal(page.replaceScriptButtons(['added']),[{name:'added',visible:true}],'replace reads the correct host buttons');
  buttons.children[0].click();
  equal(activity.slice(3),['visible','added'],'both native button callbacks reach the original event bus');

  equal(bridge.getVariables({type:'chat'}),{room:id},'chat variables stay on the correct page');
  if(!manual){
    bridge.setVar('nested',{key:'changed'},{type:'chat'});
    verify(bridge.getVar('nested.key',{type:'chat'})==='changed','stable getters observe stable variable writes');
    verify(bridge.getVar('weather',{type:'global'})==='sun','global and chat scopes remain distinct');
  }else bridge.replaceVariables({room:id,nested:{key:'changed'}},{type:'chat'});
  const write=messages.filter(m=>m.type==='replaceVariables').at(-1);
  verify(write?.variables?.room===id && JSON.parse(write.variables.nested).key==='changed',
    'the native bridge receives only this chat update');
  const current=page.SillyTavern.getContext();
  verify(current.getPresetManager().getCurrentPresetName()==='Active','context and loaded preset survive replacement');
  await assert.rejects(current.generateQuietPrompt('request '+id),/review declined/);
  const requests=messages.filter(m=>m.type==='generateRaw');
  verify(requests.length===1 && requests[0].prompt==='request '+id,
    'quiet prompt still takes the native review path exactly once');
  await assert.rejects(page.loadPreset('another'),/review declined/);
  equal(messages.filter(m=>m.type==='loadPreset').map(m=>m.name),['another'],'preset choice still requires native review');
  equal(accesses,[],'no host-owned closure dispatches to the replacement helper');
  return {page,bridge,messages,activity,buttons,accesses,replacement};
}

if(process.argv[2]==='--document'){
  const mode=process.argv[3];
  assert.ok(['resident','manual'].includes(mode));
  process.stdout.write(programs(mode==='manual',mode,true));
} else {
const first=await openPage(false,'resident');
const second=await openPage(true,'manual');
const before=second.messages.length;
first.buttons.children[0].click();
verify(first.activity.filter(key=>key==='added').length===2 &&
  second.activity.filter(key=>key==='added').length===1 && second.messages.length===before,
  'a later click cannot reach another document');
verify(first.bridge.getVariables('chat').room==='resident' && second.bridge.getVariables('chat').room==='manual' &&
  first.page.TavernHelper===first.replacement && second.page.TavernHelper===second.replacement &&
  !first.accesses.length && !second.accesses.length,'both public and host objects stay per page');
console.log('OFFLINE_HELPER_REPLACEMENT checks='+checks+' native=0 network=0');
}
