// The only program evaluated here is the app's own browser host. All pages,
// extension calls, UI nodes and storage receipts are synthetic and offline.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {webcrypto} from 'node:crypto';
import vm from 'node:vm';

const source=readFileSync(new URL('../App/Story/StoryTavernBrowserRuntime.swift',import.meta.url),'utf8');
const program=new vm.Script(source.split('static let javascript = #"""')[1].split('"""#')[0]);
let checks=0;
function check(value,note){assert.ok(value,note);checks++;}
async function denied(action,note){await assert.rejects(action,undefined,note);checks++;}
const copy=value=>JSON.parse(JSON.stringify(value));

class Node extends EventTarget {
  constructor(tag) {
    super();
    this.tagName=tag.toUpperCase();
    this.children=[];this.dataset={};this.attributes=new Map();this.style={};
    this.className='';this.hidden=false;this.textContent='';this.value='';this.scrollTop=0;
    this.classList={
      contains:key=>this.className.split(' ').includes(key),
      toggle:(key,on)=>{
        const values=new Set(this.className.split(' '));
        if(on)values.add(key);else values.delete(key);
        this.className=[...values].join(' ');
      }
    };
  }
  setAttribute(key,val){this.attributes.set(key,String(val));}
  getAttribute(key){return this.attributes.get(key) ?? null;}
  appendChild(child){child.remove();this.children.push(child);child.parent=this;return child;}
  remove(){if(this.parent)this.parent.children=this.parent.children.filter(other=>other!==this);this.parent=null;}
  replaceChildren(...items){for(const old of [...this.children])old.remove();for(const item of items)this.appendChild(item);}
  focus(){this.focused=true;}
  click(){if(!this.disabled)this.dispatchEvent(new Event('click'));}
  showModal(){this.open=true;}
  matches(selector){
    if(selector.startsWith('#'))return this.id===selector.slice(1);
    if(selector.startsWith('.'))return this.classList.contains(selector.slice(1));
    const attr=/^\[([^=]+?)(?:="([^"]*)")?\]$/.exec(selector);
    if(attr)return this.attributes.has(attr[1]) && (attr[2]==null || attr[2]===this.getAttribute(attr[1]));
    return selector.toUpperCase()===this.tagName;
  }
  querySelectorAll(selector) {
    return this.children.flatMap(child=>[
      ...(selector.split(',').some(part=>child.matches(part))?[child]:[]),...child.querySelectorAll(selector)
    ]);
  }
  querySelector(selector){return this.querySelectorAll(selector)[0] ?? null;}
}

const seed=[
  {turn_id:'a',sequence:1,name:'Player',is_user:true,mes:'Hello'},
  {turn_id:'b',sequence:2,name:'Star',is_user:false,mes:'Look up',swipe_id:0,send_date:'noon'}
];
function page({group=false,rows=seed,settings={},config={},overrides={},reply,cardAccess=true}={}) {
  const body=new Node('body'), events=[], requests=[], reports=[], lifecycle=new EventTarget();
  const root=body.appendChild(new Node('div'));root.id='chat';
  const last=root.appendChild(new Node('div'));last.className='mes last_mes';
  last.setAttribute('mesid',rows.length-1);
  const document={body,getElementById:key=>body.querySelector('#'+key),createElement:tag=>new Node(tag)};
  const listeners=new Map(), emitter={
    on(key,fn){if(!listeners.has(key))listeners.set(key,[]);listeners.get(key).push(fn);},
    off(key,fn){listeners.set(key,(listeners.get(key) || []).filter(item=>item!==fn));},
    async emit(key,...args){events.push([key,...args]);for(const fn of listeners.get(key)||[])await fn(...args);}
  };
  const storage={chat:{},global:{}};
  let saves=0,revision=1,metadata={},committed=copy(rows);
  const parent={chat:copy(rows),name1:'Player',name2:'Star',extensionSettings:copy(settings),eventSource:emitter,
    event_types:{CHAT_CHANGED:'changed',CHAT_LOADED:'loaded',MESSAGE_DELETED:'removed',MESSAGE_RECEIVED:'received'},
    saveSettingsDebounced:()=>{saves++;}};
  const world={URL,TextDecoder,TextEncoder,setTimeout,clearTimeout,atob,btoa,AbortController,DOMException,Event,
    MessageEvent,ReadableStream,TransformStream,Response,Blob,crypto:webcrypto,document,
    addEventListener:lifecycle.addEventListener.bind(lifecycle),removeEventListener:lifecycle.removeEventListener.bind(lifecycle),
    __stOpenAIModule:{oai_settings:{}},__stScriptModule:{},__stEventSource:emitter,
    SillyTavern:{getContext:()=>parent},
    TavernHelper:{getVariables:args=>copy(storage[args?.type || args || 'chat'] || {}),
      replaceVariables(values,args){storage[args?.type || args || 'chat']=copy(values);return values;},
      setChatMessages(){return true;}}};
  world.window=world;
  vm.createContext(world);
  program.runInContext(world);
  const cast=[{name:'Star',avatar:'a.png',speaker:true}];
  if(group)cast.push({name:'Star',avatar:'b.png',speaker:false});
  const catalog={cast,card:{name:'Star',tags:['lake'],description:'A pilot',personality:'Calm',scenario:'Sky',
    alternate_greetings:['Morning'],first_mes:'Hello',mes_example:'Example'},
    speakerBookAvatar:'a.png',names:[],character:[],...overrides};
  if(cardAccess)catalog.cardSharing={avatar:'a.png',fingerprint:'first',writable:['note'],revisions:{},
    fields:{note:'today',github_repo:'example/cast'}};
  const header=()=>({revision:String(revision),json:JSON.stringify(metadata)});
  const runtime=world.__yjInstall({session:'s',catalog,metadata:header(),automatic:true,manual:false,
    acceptChatVariables:values=>{storage.chat=copy(values);},...config},[],[],msg=>reports.push(msg),async payload=>{
    const req=copy(payload);
    requests.push(req);
    if(reply) {
      const custom=await reply(req);
      if(custom!==undefined)return custom;
    }
    if(req.type==='changeProjectedCharacter')
      return {saved:true,session:req.session,operation:req.operation,name:req.name};
    if(req.type==='writeCardField')return {revision:'2',value:req.value,deleted:req.deleted};
    if(req.type==='saveMetadata') {
      metadata=JSON.parse(req.json);revision++;
      return {saved:true,metadata:header()};
    }
    if(req.type==='readPluginTranscript' || req.type==='savePluginTranscript') {
      assert.equal(req.session,'s');assert.equal(req.revision,String(revision));
      if(req.body) {
        const patch=JSON.parse(req.body);metadata=JSON.parse(patch.metadata);revision++;
        if(patch.kind==='remove')committed.pop();
        else for(const line of patch.lines) {
          const fields={name:line.name,mes:line.text,message:line.text,is_user:line.user,extra:JSON.parse(line.extra),
            data:JSON.parse(line.data),swipe_id:0};
          if(patch.kind==='append')committed.push({...fields,sequence:committed.length+1,turn_id:'n'+revision});
          else Object.assign(committed.at(-1),fields);
        }
      }
      return {saved:!!req.body,metadata:header(),chatJSON:JSON.stringify(committed),variables:{weather:'sunny'}};
    }
    throw new Error('Unexpected request '+req.type);
  });
  runtime.receiveCharacterEpoch('first-panel');
  runtime.setPanelPresented(true);
  return {world,runtime,body,root,last,parent,storage,requests,events,emitter,reports,lifecycle,
    context:world.SillyTavern.getContext,script:world.__stScriptModule,changes:()=>requests.filter(p=>p.type==='changeProjectedCharacter'),
    saves:()=>saves,stored:()=>committed};
}
function deferred(){
  let resolve;
  const promise=new Promise(done=>{resolve=done;});
  return {promise,resolve};
}

{
  const {world,context,script}=page();
  const module=await world.__yjImportHost('/script.js');
  for(const name of ['deleteCharacter','getPastCharacterChats','printCharacters','reloadCurrentChat',
      'saveCharacterDebounced','selectCharacterById','setUserName','showSwipeButtons'])
    check(typeof module[name]==='function' && module[name]===context()[name] && module[name]===script[name],name);
  const utils=await world.__yjImportHost('/scripts/utils.js');
  const time=await world.__yjImportHost('/scripts/RossAscends-mods.js');
  check(typeof utils.showFontAwesomePicker==='function' && typeof time.favsToHotswap==='function','picker and favourites');
}
{
  const p=page({group:true}), api=p.script;
  await api.printCharacters(true);
  const body=p.body;
  check(body.querySelectorAll('.character_select').length===2 && !body.querySelector('.avatar'),'group list');
  body.querySelectorAll('.fav_button')[1].click();
  await Promise.resolve();
  check(p.saves()===1 && body.querySelector('.avatar')?.getAttribute('chid')==='1','favourite by avatar');
  const reopened=page({group:true,settings:p.parent.extensionSettings});
  await reopened.world.__stTimeModule.favsToHotswap();
  check(reopened.body.querySelector('.avatar')?.getAttribute('chid')==='1','favourite retained');
  await api.selectCharacterById('0');
  check(body.querySelector('#right-nav-panel').open && !p.changes().length,'current speaker opens local list');
  await denied(()=>api.selectCharacterById(4),'foreign index');
  check((await api.getPastCharacterChats(0)).length===0 && !p.requests.length,'group is not a private chat');
  p.runtime.receiveSharedPersonas({grant:'old',active:'me',users:[{avatar:'me',name:'Player',description:'shared'}]});
  check((await p.world.__stPersonaModule.getUserAvatars()).length===1,'active sharing');
  await api.selectCharacterById(1);
  check(p.changes()[0].target==='b.png' && p.changes()[0].avatar==='a.png','same name resolved by avatar');
  check(!(await p.world.__stPersonaModule.getUserAvatars()).length,'retired grant revoked');
  await denied(()=>api.selectCharacterById(0),'old panel cannot select after reload');
  await denied(()=>api.setUserName('Other'),'old panel cannot edit a persona');
  check(p.changes().length===1,'no old-page mutations');
}
{
  const p=page({group:true});
  await denied(()=>p.script.deleteCharacter('a.png'),'never delete branch history');
  await denied(()=>p.script.deleteCharacter(['b.png','off.png'],{deleteChats:false}),'mixed foreign deletion');
  check(!p.changes().length,'no partial deletion request');
  await p.script.deleteCharacter(['b.png','b.png'],{deleteChats:false});
  check(p.changes().length===1 && p.changes()[0].operation==='remove' &&
    p.changes()[0].targets.join()==='b.png' && p.events.some(([key])=>key==='characterDeleted'),'remove and notify');
}
{
  const p=page();
  await p.script.setUserName(' Wind ',{toastPersonaNameChange:false});
  check(p.context().name1==='Wind' && p.changes()[0].operation==='user' && p.changes()[0].name==='Wind','review name');
  const refused=page({reply:async()=>{throw Error('cancelled');}});
  await denied(()=>refused.script.setUserName('Visitor'),'native review cancelled');
  check(refused.context().name1==='Player','no optimistic name');
  const late=page({reply:async req=>({saved:true,session:'other',operation:req.operation})});
  await denied(()=>late.script.setUserName('Visitor'),'foreign native receipt');
  check(late.context().name1==='Player','foreign receipt ignored');
}
{
  const p=page(), save=p.script.saveCharacterDebounced, row=p.context().characters[0];
  check(await save.flush()===false,'nothing staged');
  row.description='Changed';
  const one=save();
  row.description='Latest';
  row.data.tags.push('night');
  const two=save();
  check(one===two && !p.changes().length,'debounced to one request');
  check(await save.flush() && await two,'verified save completion');
  const edit=p.changes()[0];
  check(edit.operation==='edit' && edit.changes.description==='Latest' &&
    edit.changes.tags.join()==='lake,night' && Object.keys(edit.changes).length===2,'changed fields only');
  check(await save()===false && p.changes().length===1,'cannot save through retired page');
}
{
  const p=page({group:true}), save=p.script.saveCharacterDebounced;
  p.context().characters[0].personality='Changed';
  const delayed=save();
  p.script.setCharacterId(1);p.script.setCharacterId(0);
  await denied(()=>save.flush(),'temporary A to B to A change invalidates a pending save');
  await denied(()=>delayed,'caller sees rejection');
  check(!p.changes().length,'never submitted stale fields');
  const stale=save();
  p.runtime.receiveCharacterEpoch('reopened-panel');
  check(await stale===false && await save.flush()===false && !p.changes().length,
    'hidden then reopened resident page cancels delayed writes without pagehide');
  const cancelled=save();
  p.lifecycle.dispatchEvent(new Event('pagehide'));
  check(await cancelled===false && await save.flush()===false,'page closure cancels pending edits');
  const hidden=page({config:{manual:true}});
  hidden.context().characters[0].name='Other';
  check(await hidden.script.saveCharacterDebounced()===false && !hidden.requests.length,'no manual write');
}
{
  const ticket=deferred(), p=page({group:true,reply:()=>ticket.promise});
  p.context().characters[0].description='New';
  const save=p.script.saveCharacterDebounced;
  const delayed=save(), flush=save.flush();
  p.script.setCharacterId(1);p.script.setCharacterId(0);
  ticket.resolve({saved:true,session:'s',operation:'edit'});
  await denied(()=>flush,'old receipt after selection changed');
  await denied(()=>delayed,'old promise rejected');
  check(!p.events.some(([type])=>type==='character_edited'),'stale success event suppressed');
}
{
  const p=page(), timers=[], save=p.script.saveCharacterDebounced;
  // Keep already-queued callbacks callable even after cancellation.
  p.world.setTimeout=(fn,delay)=>{timers.push({fn,delay});return timers.length;};
  p.world.clearTimeout=()=>{};
  p.context().characters[0].scenario='First draft';
  const first=save();
  p.runtime.receiveCharacterEpoch('replacement');
  check(await first===false,'cancel the first panel timer');
  p.context().characters[0].scenario='Second draft';
  const second=save();
  p.context().characters[0].scenario='Ready';
  const final=save();
  timers[0].fn();timers[1].fn();
  check(!p.changes().length && second===final,'queued callbacks cannot flush the next panel or a later draft');
  check(timers[2].delay===1000,'character debounce follows the host interval');
  timers[2].fn();
  check(await final && p.changes().length===1 && p.changes()[0].epoch==='replacement' &&
    p.changes()[0].changes.scenario==='Ready','only current timer submits the reviewed fields');
  timers[2].fn();
  check(p.changes().length===1,'already fired timer is idempotent');
}
{
  const ticket=deferred(), p=page({group:true,reply:()=>ticket.promise});
  const ctx=p.context();
  const pending=ctx.writeExtensionFieldBulk(['a.png'],'note','changed');
  await Promise.resolve();
  check(p.requests.at(-1).type==='writeCardField','began approved extension field write');
  p.script.setCharacterId(1);p.script.setCharacterId(0);
  ticket.resolve({revision:'2',value:'changed'});
  const result=await pending;
  check(result.failed.join()==='a.png' && !result.updated.length &&
    ctx.characters[0].data.extensions.note==='today','late field response cannot update a reselected character');
}
{
  const p=page(), chat=p.context().chat;
  const mine=await p.script.getPastCharacterChats('0');
  check(mine.length===1 && mine[0].file_name==='s.jsonl' && mine[0].chat_items===2 &&
    mine[0].mes==='Look up' && mine[0].last_mes==='noon','only projected active chat header');
  check(!(await p.script.getPastCharacterChats(5)).length && p.requests.length===1,'no cross-character history');
  let reentry;
  p.emitter.on('loaded',async()=>{reentry=await p.script.reloadCurrentChat();});
  const a=p.script.reloadCurrentChat(), b=p.script.reloadCurrentChat();
  check(a===b,'coalesced reload');
  await a;
  check(reentry===false && p.context().chat===chat && p.storage.chat.weather==='sunny','reload identity and variables');
  check(p.events.some(([name,id])=>name==='changed' && id==='s'),'chat changed event');
  chat[1].mes='my edit';
  await denied(()=>p.script.reloadCurrentChat(),'preserve unsaved edit');
  check(chat[1].mes==='my edit' && p.requests.length===2,'no stale overwrite');
  const stale=page({reply:()=>({saved:false,metadata:{revision:'other',json:'{}'},chatJSON:'[]'})});
  await denied(()=>stale.script.reloadCurrentChat(),'stale metadata');
  check(stale.context().chat.length===2,'stale reload did not clear chat');
}
{
  const p=page(), picker=p.world.__stUtilsModule.showFontAwesomePicker;
  const result=picker([['fa-seed','fa-leaf'],'fa-moon','<script>']);
  const dialog=p.body.querySelector('dialog'), input=dialog.querySelector('input');
  check(dialog.open && dialog.querySelectorAll('.menu_button').length===2,'only valid icon classes');
  input.value='leaf';input.dispatchEvent(new Event('input'));
  const buttons=dialog.querySelectorAll('.menu_button');
  check(!buttons[0].hidden && buttons[1].hidden,'filter by alias');
  buttons[0].click();
  check(await result==='fa-seed' && !p.body.querySelector('dialog'),'returned primary icon');
  const clear=picker();p.body.querySelector('dialog').querySelector('button').click();
  check(await clear==='','empty icon');
  p.world.document.styleSheets=[{get cssRules(){throw Error('unreadable');}},
    {cssRules:[{selectorText:'.fa-gull::before, .fa-seabird:before'}]}];
  const local=picker(), search=p.body.querySelector('dialog').querySelector('input');
  search.value='seabird';search.dispatchEvent(new Event('input'));
  const match=p.body.querySelector('[aria-label="fa-gull"]');
  check(match && !match.hidden,'extension stylesheet supplies local names and aliases');
  match.click();
  check(await local==='fa-gull','local font icon selected without fetching a stylesheet');
  const cancel=picker();p.body.querySelector('dialog').dispatchEvent(new Event('cancel'));
  check(await cancel===null && !p.requests.length,'cancel picker offline');
  const hidden=picker();
  p.runtime.setPanelPresented(false);
  check(await hidden===null && !p.body.querySelector('dialog'),'reclaiming resident panel closes icon picker');
  check(await picker()===null && !p.body.querySelector('dialog'),'no hidden modal wait');
}
{
  const p=page(), ctx=p.context();
  ctx.characters[0].scenario='A pending change';
  const delayed=ctx.saveCharacterDebounced();
  p.runtime.setPanelPresented(false);
  check(await delayed===false && !p.requests.length,'panel dismissal cancels staged review');
  ctx.chat[1].mes='Uncommitted text';
  const header=await ctx.getPastCharacterChats();
  check(header[0].mes==='Look up' && !p.requests.length,'automatic page uses its already projected snapshot');
  check(ctx.getCharacterSource()==='https://github.com/example/cast','hidden tasks may read an explicitly shared field');
  const write=await ctx.writeExtensionFieldBulk(['a.png'],'note','night');
  check(write.updated.length===1 && p.requests[0].type==='writeCardField','existing card field grant still works in tasks');
  await denied(()=>ctx.setUserName('Guest'),'no interactive review in hidden page');
  p.runtime.setPanelPresented(true);
  await denied(()=>ctx.setUserName('Guest'),'bare presentation without fresh native epoch cannot grant review');
  p.runtime.receiveCharacterEpoch('new-panel');
  await ctx.setUserName('Guest');
  check(p.changes()[0].epoch==='new-panel','native presentation refresh renews eligibility');
}

{
  const p=page(), ctx=p.context();
  for(const name of ['renameChat','deleteMessage','updateChatMetadata','openCharacterChat','openGroupChat',
    'sendSystemMessage','saveReply','writeExtensionFieldBulk','shouldSendOnEnter','getCharacterSource',
    'unshallowGroupMembers'])check(typeof ctx[name]==='function','context '+name);
  for(const name of ['left','right','to','show','hide','refresh','isAllowed','state'])
    check(typeof ctx.swipe[name]==='function','swipe '+name);
  check(ctx.createCharacterData.avatar===null && ctx.createCharacterData.name==='' &&
    ctx.createCharacterData===p.context().createCharacterData,'separate creation draft');
  ctx.createCharacterData.name='Proposed';
  check(ctx.characters[0].name==='Star' && p.context().menuType==='character_edit','draft does not edit current cast');
  ctx.powerUserSettings.send_on_enter=-1;check(!ctx.shouldSendOnEnter(),'enter disabled');
  ctx.powerUserSettings.send_on_enter=1;check(ctx.shouldSendOnEnter(),'enter enabled');
  ctx.powerUserSettings.send_on_enter=0;p.world.__stTimeModule.isMobile=()=>true;
  check(!ctx.shouldSendOnEnter(),'mobile automatic input');
  p.world.__stTimeModule.isMobile=()=>false;
  check(ctx.shouldSendOnEnter(),'desktop automatic input');
  check(ctx.getCharacterSource()==='https://github.com/example/cast' && ctx.getCharacterSource(10)==='','shared source');
  delete ctx.characters[0].data.extensions.github_repo;
  ctx.characters[0].data.extensions.source_url='javascript:blocked';
  check(ctx.getCharacterSource()==='','unsupported URL');
}
{
  const p=page(), ctx=p.context();
  await denied(()=>ctx.renameChat('other','Lake'),'cannot rename another branch');
  await denied(()=>ctx.renameChat('s','../Lake'),'reject file path');
  check(!p.requests.length,'no authority for a foreign rename');
  check(await ctx.renameChat('s.jsonl','Lake.jsonl')==='Lake','reviewed local display name');
  const renamed=p.events.find(([key])=>key==='chat_renamed')?.[1];
  check(ctx.characters[0].chat==='Lake' && renamed?.avatarId==='a.png' && renamed.oldFileName==='s.jsonl' &&
    renamed.newFileName==='Lake.jsonl','Tavern filename and rename event');
  check(p.context().chatName==='Lake' && p.context().chatId==='s' && p.changes()[0].previous==='s','stable storage identity');
  const past=await ctx.getPastCharacterChats();
  check(past[0].file_name==='Lake.jsonl','renamed chat header');
  await ctx.renameChat('Lake','Harbor');
  check(p.changes()[1].previous==='Lake' && p.changes()[1].epoch===p.changes()[0].epoch &&
    p.context().chatName==='Harbor' && ctx.chatId==='s','same presentation supports consecutive renames');
  const updated=await ctx.writeExtensionFieldBulk(['a.png'],'note','after rename');
  check(updated.updated[0]==='a.png' && ctx.characters[0].data.extensions.note==='after rename',
    'same presentation can still save approved data after renaming');
  // Structural check of the Swift handoff. The JavaScript double cannot
  // verify the actual file hash or the WebKit callback scheduling.
  const native=readFileSync(new URL('../App/Story/StoryPersistentWebHost.swift',import.meta.url),'utf8');
  const title=native.split('if case let .title(_, name) = change.target {')[1].split('return')[0];
  check(/StoryTavernScriptState\.save\([\s\S]+loadedScriptRevision = scriptRevision\s+receipt\["name"\] = name[\s\S]+await resolveHostCallRaw/.test(title),
    'Swift advances its script revision only after saving and before resolving the live page');
  const fresh=page({config:{chatAlias:'Lake'}});
  await fresh.context().openCharacterChat('Lake');
  check(fresh.context().chatName==='Lake' && fresh.requests[0].session==='s','restored alias still scoped to original id');
  await denied(()=>fresh.context().openCharacterChat('elsewhere'),'foreign alias');
  await denied(()=>fresh.context().openGroupChat('s','Lake'),'wrong room type');
  const refused=page({reply:req=>({saved:true,session:'s',operation:req.operation,name:'Other'})});
  await denied(()=>refused.context().renameChat('s','Lake'),'mismatched alias receipt');
  check(refused.context().chatName==='s','unconfirmed name not shown');
}
{
  const p=page({group:true}), ctx=p.context();
  await ctx.openGroupChat('s','s');
  await ctx.unshallowGroupMembers('s');
  check(p.requests.length===1 && p.requests[0].type==='readPluginTranscript','only current group read');
  await denied(()=>ctx.openCharacterChat('s'),'no private chat from group');
  await denied(()=>ctx.openGroupChat('s','other'),'foreign group chat');
  await denied(()=>ctx.unshallowGroupMembers('other'),'foreign group member expansion');
  ctx.characters[1].shallow=true;
  await denied(()=>ctx.unshallowGroupMembers('s'),'no unshared full cards');
  check(p.requests.length===1,'no other cards requested');
  const result=await ctx.writeExtensionFieldBulk(['a.png','b.png','unknown.png'],'note','tomorrow');
  check(result.updated.join()==='a.png' && result.failed.join()==='b.png,unknown.png' &&
    result.skipped.length===0 && ctx.characters[0].data.extensions.note==='tomorrow','authorized bulk subset only');
  const skipped=await ctx.writeExtensionFieldBulk(['a.png'],'note','never',{filterPath:'data.extensions.none'});
  check(skipped.skipped.join()==='a.png' && p.requests.length===2,'missing filter skips write');
  const deniedField=await ctx.writeExtensionFieldBulk(['a.png'],'github_repo','other');
  check(deniedField.failed.join()==='a.png' && p.requests.length===2,'read-only shared field remains immutable');
  const removed=await ctx.writeExtensionFieldBulk(['a.png'],'note','__@@UNSET@@__');
  check(removed.updated.join()==='a.png' && !('note' in ctx.characters[0].data.extensions),'unset shared extension');
  await denied(()=>ctx.writeExtensionFieldBulk(['a.png'],'note','bad',{filterPath:'data.secret'}),'private filters');
}
{
  const p=page(), ctx=p.context(), metadata=ctx.chatMetadata;
  ctx.updateChatMetadata({a:1,world_info:'untrusted',variables:{bad:1}});
  ctx.updateChatMetadata({b:2});
  check(ctx.chatMetadata===metadata && metadata.a===1 && metadata.b===2 && !metadata.variables.bad &&
    metadata.world_info!=='untrusted','metadata merged without tampering with host owners');
  ctx.updateChatMetadata({other:true},true);
  check(!('a' in metadata) && !('b' in metadata) && metadata.other && metadata.variables,'metadata reset');
  await ctx.saveMetadataDebounced();
  check(p.requests.length===1 && JSON.parse(p.requests[0].json).other===true,'explicit metadata save');
  await ctx.sendSystemMessage('generic','<b>Only a notice</b>');
  check(p.body.querySelector('#yj-system-notices').querySelector('.mes_text').textContent==='<b>Only a notice</b>',
    'panel notice displayed as inert text');
  check(p.requests.at(-1).type==='saveMetadata' && ctx.chat.length===2,'notices are not model prompts or role messages');
  await ctx.reloadCurrentChat();
  check(p.body.querySelector('#yj-system-notices').children.length===1,'notice restored on reload');
  const deniedPage=page({reply:()=>({saved:false,metadata:{revision:'1',json:'{}'}})});
  await denied(()=>deniedPage.context().sendSystemMessage('generic','no'),'rejected panel notice');
  check(!deniedPage.body.querySelector('#yj-system-notices'),'no false receipt');
}
{
  const p=page(), ctx=p.context();
  const answer=await ctx.saveReply({type:'normal',getMessage:'The stars shine'});
  check(answer.getMessage==='The stars shine' && p.stored().length===3 && p.stored()[2].name==='Star' &&
    p.stored()[2].mes===answer.getMessage,'append approved assistant text');
  check(p.events.some(([name,index])=>name==='received' && index===2),'announce committed reply');
  await ctx.saveReply('continue',' tonight');
  check(p.stored().length===3 && p.stored()[2].mes==='The stars shine tonight','continue saved reply');
  await denied(()=>ctx.saveReply({type:'swipe',getMessage:'not a new line'}),'no pretend candidate creation');
  await denied(()=>ctx.saveReply({type:'normal',getMessage:'x',imageUrls:['https://invalid']}),'media requires native path');
  await denied(()=>ctx.deleteMessage(1),'no earlier removal');
  await denied(()=>ctx.deleteMessage(2,1),'no candidate deletion');
  check(p.requests.length===2,'invalid actions stopped before native');
  await ctx.deleteMessage(2);
  check(p.stored().length===2 && ctx.chat.length===2 && p.events.some(([name])=>name==='removed'),
    'remove only reviewed final message');
  const cancelled=page({reply:()=>{throw Error('not approved');}});
  await denied(()=>cancelled.context().deleteMessage(1),'declined removal');
  check(cancelled.context().chat.length===2 && !cancelled.events.some(([name])=>name==='removed'),
    'cancelled removal retains transcript and does not notify');
  await denied(()=>cancelled.context().saveReply('continue',' later'),'declined edit');
  check(cancelled.context().chat.at(-1).mes==='Look up','declined edit rolled back');
}
{
  const p=page(), ctx=p.context(), swipe=ctx.swipe;
  check(swipe.isAllowed() && swipe.state()==='none','available idle tip');
  swipe.show();
  check(p.last.querySelector('.swipe_left')?.disabled && !p.last.querySelector('.swipe_right')?.disabled,
    'current reply controls require no unshared candidate text');
  swipe.hide();swipe.refresh();
  check(!swipe.isAllowed() && p.last.querySelector('.swipe_right')?.hidden &&
    !p.last.querySelector('.swipes-counter')?.hidden,'hide buttons but retain counter');
  swipe.hide({hideCounters:true});
  check(p.last.querySelector('.swipes-counter').hidden,'hide counters');
  swipe.show();
  await denied(()=>swipe.to(null,'left',{forceMesId:0}),'earlier candidate selection');
  await denied(()=>swipe.to(null,'right',{forceSwipeId:-1}),'bad candidate index');
  await denied(()=>swipe.right(null,{message:ctx.chat[0]}),'foreign message');
  check(!p.requests.length,'no native call for invalid movement');
  const moved=swipe.right();
  check(swipe.state()==='swiping' && !swipe.isAllowed(),'single in-flight selection');
  await denied(()=>swipe.left(),'second selection blocked');
  await moved;
  check(p.changes().length===1 && p.changes()[0].operation==='swipe' && p.changes()[0].direction==='right' &&
    p.changes()[0].tip==='b' && p.changes()[0].revision==='1' && p.changes()[0].epoch==='first-panel',
    'review current native tip and active panel');
  check(swipe.state()==='none' && !swipe.isAllowed(),'page retired after switch');
  const shifted=page({rows:[seed[0],{...seed[1],swipe_id:1,swipes:['Old','Look up']}]});
  const controls=shifted.context().swipe;
  controls.show();
  shifted.last.querySelector('.swipe_left').click();
  check(shifted.last.querySelector('.yj-swipe-preview').textContent.includes('Old') && !shifted.requests.length &&
    shifted.context().chat.at(-1).swipe_id===1,'local preview does not change history');
  await controls.to(null,'left',{forceSwipeId:0});
  check(shifted.changes()[0].ordinal===0,'requested explicit candidate');
  const rejected=page({reply:()=>{throw Error('cancelled');}});
  await denied(()=>rejected.context().swipe.left(),'native cancellation');
  check(rejected.context().swipe.isAllowed() && rejected.context().chat[1].mes==='Look up','cancelled switch stays put');
  for(const options of [{config:{rewinding:true}},{config:{manual:true}},
    {rows:[{...seed[1],is_hearing_projection:true}]},{rows:[seed[0]]}]) {
    const locked=page(options);
    check(!locked.context().swipe.isAllowed(),'readonly, pending or player row cannot be swiped');
    await denied(()=>locked.context().swipe.right(),'blocked movement');
    check(!locked.requests.length,'no read or generation');
  }
}
console.log('OFFLINE_CHARACTER_SURFACE checks='+checks+' native=0 network=0');
