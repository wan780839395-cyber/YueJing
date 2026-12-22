// Minimal, deterministic DOM stand-in for the shared Swift-embedded program.
// It does not run imported plugins, require node_modules, or contact a service.
import {readFileSync} from 'node:fs';
import assert from 'node:assert/strict';
import vm from 'node:vm';

const source=file=>readFileSync(new URL('../App/Story/'+file+'.swift',import.meta.url),'utf8');
const gp=source('StoryGameplayEnhancementSheets');
const ph=source('StoryPersistentWebHost');
const literal=gp.split('static func jQueryShimJS() -> String {')[1].split('"""')[1];
const shim=literal.replace(/\\\\|\\n|\\r|\\t|\\"/g,m=>JSON.parse('"'+m+'"'));
const program=new vm.Script(shim,{filename:'jQueryShimJS.js'});
let count=0;
function check(value,note){assert.ok(value,note);count++;}
class LocalEvent {
  constructor(type,opts={}){Object.assign(this,{type,bubbles:false,defaultPrevented:false},opts);}
  preventDefault(){this.defaultPrevented=true;}
  stopPropagation(){this.stopped=true;}
}
class Element {
  constructor(tag){
    Object.assign(this,{tag,nodeType:1,children:[],parentNode:null,attributes:new Map(),style:{display:''},
      dataset:{},hidden:false,id:'',className:'',listeners:new Map(),text:''});
    const tokens=()=>this.className.split(' ').filter(Boolean);
    const write=list=>{this.className=Array.from(new Set(list)).join(' ');};
    this.classList={
      contains:s=>tokens().includes(s),add:s=>write(tokens().concat(s)),remove:s=>write(tokens().filter(t=>t!==s)),
      toggle:(s,v)=>v??!tokens().includes(s)?this.classList.add(s):this.classList.remove(s)
    };
  }
  addEventListener(name,fn){if(!this.listeners.has(name))this.listeners.set(name,new Set());this.listeners.get(name).add(fn);}
  removeEventListener(name,fn){this.listeners.get(name)?.delete(fn);}
  dispatchEvent(e){
    e.target??=this;e.currentTarget=this;
    for(const fn of this.listeners.get(e.type)||[])fn(e);
    if(e.bubbles&&!e.stopped)this.parentNode?.dispatchEvent(e);
  }
  contains(child){return child===this||this.children.some(node=>node.contains(child));}
  matches(expr){
    return expr.split(',').some(part=>{
      const item=part.trim();
      return item.startsWith('.')?this.classList.contains(item.slice(1)):
        item.startsWith('#')?this.id===item.slice(1):this.tag===item||item==='*';
    });
  }
  closest(expr){return this.matches(expr)?this:this.parentNode?.closest(expr);}
  querySelectorAll(expr){return this.children.flatMap(row=>[...(row.matches(expr)?[row]:[]),...row.querySelectorAll(expr)]);}
  querySelector(expr){return this.querySelectorAll(expr)[0]||null;}
  setAttribute(k,v){this.attributes.set(k,String(v));if(k==='class')this.className=v;if(k==='id')this.id=v;}
  getAttribute(k){return this.attributes.get(k)??null;}
  removeAttribute(k){this.attributes.delete(k);}
  remove(){
    if(this.parentNode)this.parentNode.children=this.parentNode.children.filter(v=>v!==this);
    this.parentNode=null;
  }
  insertBefore(item,ref){
    if(item===ref)return;
    item.remove();
    const at=ref?this.children.indexOf(ref):this.children.length;
    assert.notEqual(at,-1);
    this.children.splice(at,0,item);item.parentNode=this;
  }
  appendChild(item){this.insertBefore(item,null);return item;}
  get parentElement(){return this.parentNode;}
  get nextSibling(){return this.nextElementSibling;}
  get nextElementSibling(){
    const siblings=this.parentNode?.children||[];
    return siblings[siblings.indexOf(this)+1]??null;
  }
  get childElementCount(){return this.children.length;}
  get firstElementChild(){return this.children[0]||null;}
  get firstChild(){return this.firstElementChild;}
  set textContent(text){this.text=String(text);this.children=[];}
  get textContent(){return this.text+this.children.map(child=>child.textContent).join('');}
  set innerHTML(html){
    assert.equal(this.tag,'template','projected text must never reach innerHTML');
    const tag=html.match(/^<(\w+)>$/)[1];
    this.content={childNodes:[new Element(tag)]};
  }
  cloneNode(deep=false){
    const el=new Element(this.tag);el.textContent=this.text;el.className=this.className;
    if(deep)for(const child of this.children)el.appendChild(child.cloneNode(true));
    return el;
  }
}
function environment(real=false){
  const doc=new Element('document'),body=doc.appendChild(new Element('body'));
  doc.body=body;
  doc.head=doc.appendChild(new Element('head'));
  doc.readyState='loading';
  doc.createElement=tag=>new Element(tag);
  doc.getElementById=id=>doc.querySelector('#'+id);
  const add=(id,parent=body,tag='div')=>{const el=parent.appendChild(new Element(tag));el.id=id;return el;};
  const toolbar=add('yj-message-tools');
  for(const id of ['yj-previous-message','yj-message-label','yj-next-message'])add(id,toolbar);
  add('yj-current-settings');add('extensions_settings2');add('send_form');
  const chat=add('chat');
  let callback;
  const context={chat:[],getLoadedPresetName:()=>'Local preset',isToolCallingSupported:()=>true};
  const host={document:doc,Event:LocalEvent,queueMicrotask,
    MutationObserver:class{constructor(fn){callback=fn;} observe(){}},
    getComputedStyle:el=>el.style,
    SillyTavern:{getContext:()=>context},fetch:()=>assert.fail('no transport')};
  if(real){
    host.$=host.jQuery=fn=>{host.externalReady=true;fn();};
    host.jQuery.fn={jquery:'synthetic'};
  }
  host.window=host;
  vm.createContext(host);
  program.runInContext(host);
  return {host,doc,chat,toolbar,context,observe:target=>callback([{target}]),ready:async()=>{
    doc.readyState='interactive';
    doc.dispatchEvent(new LocalEvent('DOMContentLoaded'));
    await host.__yjHostDOMReady;
    await host.__yjFlushDocumentReady();
  }};
}

for(const text of [gp,ph]){
  check(text.includes('\\(jqShim)')&&['chat','qr--bar','extensionsMenu','extensions_settings','extensions_settings2',
    'user_avatar_block','yj-message-tools','send_form','yj-current-settings'].every(id=>text.includes('id="'+id+'"')),
    'production shell uses the shared DOM initializer and visible action mounts');
}
const {host,doc,chat,toolbar,context,observe,ready}=environment();
const $=host.$;
let events=[];
$(api=>events.push(api===$?'ready':'wrong'));
$(doc).ready(()=>events.push('second'));
const player={turn_id:'one',is_user:true,name:'Player',mes:'<b>text</b>'};
const answer={turn_id:'one',is_user:false,name:'Speaker',mes:'as heard',is_hearing_projection:true};
const privateRow={is_system:true,get mes(){throw new Error('unprojected row read');}};
context.chat=[player,answer,privateRow];
check(!chat.children.length&&!events.length,'wait until ready before querying the body');
await ready();
check(events.join()==='ready,second'&&chat.children.length===2,'ready handlers run once after the DOM is available');
check($('#chat').children('.mes').first().attr('is_user')==='true'&&$('.mes').last().attr('mesid')==='1'&&
  $('.mes').last().hasClass('last_mes')&&$('.mes').last().find('img').get(0).alt==='Speaker',
  'message identity and both visible sides are available without avatar URLs');
check($('.mes_text').first().text()==='<b>text</b>'&&$('.mes_text').last().text()==='as heard'&&
  $('.mes_text').get().every(el=>el.hidden)&&toolbar.hidden,'message text is inert, hidden and only projected content appears');
const attachment={turn_id:'cover',name:'Speaker',mes:'',extra:{image:'cover.png'}};
const pause={turn_id:'pause',name:'Player',is_user:true,mes:'  '};
host.__yjSyncChatDOM([player,answer,attachment,pause,privateRow]);
check(chat.children.length===4&&$('.mes').get()[2].getAttribute('mesid')==='2'&&
  $('.mes').last().attr('mesid')==='3'&&$('.mes').last().hasClass('last_mes')&&
  $('.mes_text').last().text()==='  '&&$('.mes_text').get().every(el=>el.hidden),
  'image-only and blank floors retain their selectors and last-message tools without rendering the attachment');
host.__yjSyncChatDOM(context.chat);
check(chat.children.length===2&&$('.mes').last().attr('mesid')==='1'&&$('.mes').last().hasClass('last_mes'),
  'replacing a projection removes the previous empty floors and moves last-message tools back');
check($('#function_calling').prop('checked')===true&&$('#function_calling').prop('disabled')===true&&
  $('#settings_preset_openai').val()==='Local preset'&&!$('#custom_prompt_post_processing').length,
  'read-only preferences omit settings the page does not have');
const panel=$('#extensions_settings2');
const action=$('<button>',{class:'open',text:'Open'}).appendTo(panel);
let delegated=0,once=0,survived=0;
panel.on('click.Tools','.open',function(e,n){
  assert.equal(e.currentTarget,this);
  assert.equal(e.delegateTarget,panel[0]);
  delegated+=n;
});
panel.one('click.Once',()=>once++);
panel.on('click.Other',()=>survived++);
action.trigger('click.Tools',[3]);
panel.off('.Tools');
action.trigger('click').trigger('click');
check(delegated===3&&once===1&&survived===2,'delegated handler context, arguments and independent namespaces');
panel.off('click.Other');
action.trigger('click');
check(survived===2,'removing one extension does not leave duplicate handlers');
const tools=$('.mes_buttons');
const a=$('<button>',{text:'A'}).appendTo(tools.eq(0)),b=$('<button>',{text:'B'}).appendTo(tools.last());
observe(tools[1]);
check(!toolbar.hidden&&$('#yj-message-label').text()==='#1 Speaker'&&$('.mes').last().attr('data-yj-selected')==='true',
  'only the latest message actions are visible by default');
$('#yj-previous-message').trigger('click');
check($('#yj-message-label').text()==='#0 Player'&&$('.mes').last().attr('data-yj-selected')===undefined,
  'message action chooser moves without duplicating history');
host.__yjSyncChatDOM([{...player,mes:'changed'},answer]);
check($('.mes_buttons').first().children().get(0)===a[0]&&$('.mes_text').first().text()==='changed',
  'later edits retain installed controls');
let siblingReads=0;
const unaffected={...answer,get mes(){siblingReads++;return answer.mes;}};
host.__yjSyncChatDOM([{...player,mes:'next'},unaffected],0);
check(siblingReads===0&&$('.mes_buttons').first().children().get(0)===a[0]&&$('.mes_text').first().text()==='next'&&
  $('#yj-message-label').text()==='#0 Player','a single text update leaves the other rows and chosen tools in place');
const previousText=$('.mes_text').last()[0];
host.__yjSyncChatDOM([player,{...answer,swipe_id:2,mes:'replacement'}],1);
check(!chat.contains(b[0])&&previousText.textContent===''&&$('.mes_text').last().text()==='replacement',
  'swipe retires the old nodes and text');
host.__yjSyncChatDOM([privateRow]);
check(!chat.children.length&&toolbar.hidden,'removing messages leaves no stale controls');
const before=$('<span>').insertBefore(action).text('Before');
const after=before.clone().text('After').insertAfter(action);
check(panel.children().map((_,e)=>e.textContent).get().join()==='Before,Open,After'&&after.closest('#extensions_settings2')[0]===panel[0],
  'sibling insertion, cloning and traversal');
action.data('some-key',{id:1}).toggleClass('selected',true).toggle(false);
check(action.data('someKey').id===1&&action.hasClass('selected')&&action.is(':hidden'),
  'data remains typed and explicit toggle state is respected');
const drawer=$('<div>',{class:'inline-drawer'}).appendTo(panel);
const header=$('<div>',{class:'inline-drawer-toggle'}).appendTo(drawer);
const content=$('<div>',{class:'inline-drawer-content'}).appendTo(drawer).hide();
header.trigger('click');await Promise.resolve();
check(content.css('display')==='block'&&header.attr('aria-expanded')==='true','default drawer toggle opens imported controls');
await assert.rejects($.ajax(' https://other.invalid/'));
check(!host.externalReady,'no library or transport was loaded by the fallback');
const real=environment(true);
const initial=real.host.$;
await real.ready();
check(initial===real.host.$&&real.host.externalReady&&real.host.jQuery.fn.jquery==='synthetic',
  'a supplied library retains its original ready queue');
// Use the complete host installer and its jQuery shim. This stub represents
// native decisions and durable rereads only. No extension is loaded.
const runtime=source('StoryTavernBrowserRuntime').split('static let javascript = #"""')[1].split('"""#')[0];
for (const mode of ['panel','manual','rewind']){
  const {host,context,doc,ready}=environment();
  const requests=[],events=[];
  const eventSource={on(){},off(){},async emit(event){events.push(event);}};
  Object.assign(context,{name1:'Player',name2:'Speaker',event_types:{},eventSource,extensionSettings:{}});
  Object.assign(host,{TavernHelper:{},__stScriptModule:{},__stEventSource:eventSource,URL,TextEncoder,TextDecoder,
    setTimeout,clearTimeout,Request,Headers,Response});
  const cast=[{name:'Other',avatar:'other.png'},{name:'Speaker',avatar:'local.png',speaker:true}];
  let primary='Former',decision='deny';
  const catalog=()=>({names:['Former','Notebook','Fixed','Chat'],speakerBookAvatar:'local.png',
    cast,character:primary==='Former'?['Former']:['Notebook','Former'],global:['Fixed'],chat:['Chat'],
    confirmedChatBinding:'Chat'});
  new vm.Script(runtime,{filename:'local-book-form.js'}).runInContext(host);
  const page=host.__yjInstall({session:'branch',manual:mode==='manual',rewinding:mode==='rewind',
    catalog:catalog()},[],[],()=>{},async message=>{
    if(message.type==='worldbookCatalog')return catalog();
    assert.equal(message.type,'bindCharacterWorldbook');
    requests.push(message);
    if(decision==='deny')throw new Error('No approval');
    if(decision==='allow')primary=message.name;
    return {name:message.name};
  });
  await ready();
  await page.boot();
  const $=host.$,form=doc.getElementById('form_create');
  const script=await host.__yjImportHost('/script.js');
  const book=await host.__yjImportHost('/scripts/world-info.js');
  check(form?.hidden&&form.getAttribute('actiontype')==='editcharacter'&&$('#character_world').val()==='Former'&&
    $('#character_world').prop('disabled')&&$('#avatar_url_pole').val()==='local.png'&&!$('#character_json_data').length,
    'the form is a local projection without a raw card or editable server fields');
  $('#set_character_world').removeData('chid');
  script.select_selected_character('1',{switchMenu:false});
  check($('#set_character_world').data('chid')==='1'&&$('.open_alternate_greetings').data('chid')==='1'&&
    $('#character_name_pole').val()==='Speaker','restore both character control IDs without switching the current speaker');
  assert.throws(()=>script.select_selected_character('0',{switchMenu:false}),/current projected/);
  assert.throws(()=>script.select_selected_character(1),/editor/);
  await assert.rejects(book.charUpdatePrimaryWorld('Fixed'),/Read-only/);
  await assert.rejects(book.charUpdatePrimaryWorld('Chat'),/Read-only/);
  check(!requests.length&&book.getWorldInfoSettings().yjReadOnlyGlobalBindings,
    'a global selection and explicit chat ownership cannot be replaced');
  if(mode!=='panel'){
    await assert.rejects(book.charUpdatePrimaryWorld('Notebook'),/Read-only/);
    check(!requests.length,'manual and rewind pages cannot request a speaker transfer');
    continue;
  }
  await assert.rejects(book.charUpdatePrimaryWorld('Notebook'),/No approval/);
  decision='stale';
  await assert.rejects(book.charUpdatePrimaryWorld('Notebook'),/changed after review/);
  check(requests.length===2&&script.characters[1].data.extensions.world==='Former'&&
    $('#character_world').val()==='Former','cancel and unverified acknowledgement leave the prior binding intact');
  decision='allow';
  await book.charUpdatePrimaryWorld('Notebook');
  const last=requests.at(-1);
  check(last.avatar==='local.png'&&last.previous==='Former'&&last.session==='branch'&&last.name==='Notebook'&&
    !('character' in last)&&!('content' in last),'the native host receives a requested name and the prior projection only');
  const projected=host.SillyTavern.getContext().getCharWorldbookNames();
  check(projected.primary==='Notebook'&&projected.additional.join()==='Former'&&book.world_names.includes('Notebook')&&
    script.characters[1].data.extensions.world==='Notebook'&&!script.characters[0].data.extensions.world&&
    $('#character_world').val()==='Notebook'&&events.includes('worldinfo_settings_updated'),
    'the verified commit updates the local form, module, context, active speaker and settings event');
  await book.charUpdatePrimaryWorld('Notebook');
  check(requests.length===3,'an already effective binding performs only a read');
}
console.log('OFFLINE_EXTENSION_DOM synthetic checks='+count+' native=0 network=0');
