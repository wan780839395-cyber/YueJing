// Production host bridge with a synthetic one-pixel PNG. The verification
// never loads a plugin, WebKit, application data or a network transport.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';
import {webcrypto} from 'node:crypto';

const read=file=>readFileSync(new URL('../'+file,import.meta.url),'utf8');
const swift=read('App/Story/StoryTavernBrowserRuntime.swift');
const runtime=new vm.Script(swift.split('static let javascript = #"""')[1].split('"""#')[0]);
const png='iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNg6PgPAAITAYhlp1sPAAAAAElFTkSuQmCC';
const image='data:image/png;base64,'+png;
let count=0;
function check(ok,label) {assert.ok(ok,label);count++;}
function page({rewinding=false,session='local',native}={}) {
  const calls=[],notices=[],network=[];
  const parent={chat:[],name1:'Player',name2:'Actor',event_types:{},extensionSettings:{},
    eventSource:{on(){},off(){},async emit(){}}};
  const world={URL,TextDecoder,TextEncoder,setTimeout,clearTimeout,atob,btoa,AbortController,DOMException,
    Event,ReadableStream,Response,Blob,crypto:webcrypto,__stOpenAIModule:{oai_settings:{}},__stScriptModule:{},
    __stEventSource:parent.eventSource,document:{body:{dataset:{}},getElementById(){return null;}},
    fetch(){network.push(true);throw new Error('no transport');},
    SillyTavern:{getContext:()=>parent},toastr:{success(message){notices.push(message);}},
    TavernHelper:{getVariables(){return {};},replaceVariables(){},setChatMessages(){}}};
  world.window=world;
  vm.createContext(world);
  runtime.runInContext(world);
  world.__yjInstall({session,catalog:{},rewinding},[],[],()=>{},async msg=>{
    calls.push(structuredClone(msg));
    if (msg.type!=='saveBase64AsFile' || !native) throw new Error('not approved');
    return native(msg);
  });
  return {save:world.__stUtilsModule.saveBase64AsFile,world,calls,notices,network};
}
{
  let approve;
  const {save,world,calls,notices,network}=page({native:()=>new Promise(resolve=>{approve=resolve;})});
  let settled=false;
  const result=save(png,'../private','image-name','PNG').then(value=>{settled=true;return value;});
  await Promise.resolve();
  check(!settled && calls.length===1,'no result before a native receipt');
  check(JSON.stringify(Object.keys(calls[0]).sort())==='["base64","format","session","type"]',
    'no page-chosen path, file name or slot reaches the gallery');
  check(calls[0].base64===png && calls[0].format==='png' && calls[0].session==='local',
    'the current branch and original payload go to review');
  approve({saved:true,mime:'image/png',path:'ignored',private:'never-returned'});
  const url=await result;
  check(url===image && !url.includes('ignored'),'only the submitted image data returns');
  const tag={src:url};
  check(Buffer.from(tag.src.split(',')[1],'base64').toString('base64')===png,'display and reopen use the data URL');
  world.toastr.success('Image '+url);
  world.toastr.success('ordinary notice');
  check(!notices[0].includes(png) && !notices[0].includes('data:') && notices[1]==='ordinary notice',
    'the native toast cannot echo the whole inline image');
  check(network.length===0 && calls.length===1,'no fetch or upload route was used');
}
{
  const {save,calls}=page({native:()=>({saved:true,mime:'image/png'})});
  const wrapped=await save(image.slice(0,36)+'\n'+image.slice(36),'folder','label','png');
  check(wrapped===image && calls.length===1,'matching inline MIME and line breaks normalize');
  const again=await save(png,'folder','label','png');
  check(again===image && calls.length===2,'a repeated save needs another review');
  for (const [payload,extension] of [[image,'jpg'],[png,'svg'],[image,'../../png'],['..!!','png'],
    ['data:text/plain;base64,'+png,'png'],['','png'],[null,'png'],[png,null]]) {
    await assert.rejects(save(payload,'folder','label',extension));
  }
  check(calls.length===2,'bad headers, invalid base64 and non-images are rejected without requesting a save');
}
for(const receipt of [undefined,{}, {saved:false,mime:'image/png'}, {saved:true,mime:'image/webp'}, {path:'server'}]) {
  const {save,calls}=page({native:()=>receipt});
  await assert.rejects(save(png,'','', 'png'),/receipt/);
  check(calls.length===1,'an absent, negative or mismatched receipt never signals success');
}
{
  const {save}=page();
  await assert.rejects(save(png,'','', 'png'),/not approved/);
  count++;
}
for (const options of [{rewinding:true},{session:null}]) {
  const {save,calls}=page(options);
  await assert.rejects(save(png,'','', 'png'));
  check(!calls.length,'inactive chat cannot propose images');
}
const host=read('App/Story/StoryPluginGalleryImageHost.swift');
check(/prepare[\s\S]*checkScope[\s\S]*await approve[\s\S]*checkScope[\s\S]*guard active\(\)[\s\S]*shared\.append[\s\S]*"saved": true/.test(host),
  'session and live page checks precede native write and receipt');
check(host.includes('imagePreview: preview') && host.includes('cancelRequest(requestID)') &&
  !host.includes('fileName') && !host.includes('subFolder'),'native approval has preview, cancellation and no supplied path');
for(const name of ['StoryPersistentWebHost','StoryGameplayEnhancementSheets']) {
  const bridge=read('App/Story/'+name+'.swift').split('case "saveBase64AsFile":')[1].split('resolveHostCallRaw')[0];
  check(bridge.includes('!Task.isCancelled') && bridge.includes('projectedSpeaker == target') &&
    bridge.includes('StoryPluginGalleryImageHost.save'),'both interactive hosts guard the original page '+name);
}
const model=read('Sources/ReaderDomain/StoryPluginGalleryImage.swift');
check(model.includes('source: nil, slot: "plugin-copy-" + UUID().uuidString') &&
  model.includes('originalPrompt: ""') && model.includes('validatePNGStructure') &&
  model.includes('CGImageSourceCreateThumbnailAtIndex'),'independent image slot and ImageIO preview wiring');
console.log('OFFLINE_PLUGIN_GALLERY checks='+count+' native=0 network=0');
