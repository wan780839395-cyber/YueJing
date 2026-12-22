// Real app-owned document templates, synthetic storage, actor and replies.
// No third-party extensions or account data are input to this probe.
(function() {
  const report=window.__probe;
  const log=[], events=[];
  let helper, first, contract, ready, announced;
  const settled=new Promise(resolve=>{ready=resolve;});
  const check=(value,step)=>{
    if (!value) throw new Error(step);
    report.last=step;
    report.checks++;
  };
  window.webkit={messageHandlers:{xbTaskBridge:{postMessage(message) {
    log.push(structuredClone(message));
    if (message.callId) queueMicrotask(()=>window.__stResolveHostCall(message.callId,null,'not approved'));
  }}}};
  // Build an app-owned module graph, using only field names and expected
  // kinds from the pinned reference. No downloaded expression enters a blob.
  if (!window.__manual) {
    const refs=[],bindings=[];
    for (const [provider,names] of Object.entries(window.__contract.helper.modules)) {
      if (!/^__st\w+Module$/.test(provider)) throw Error('invalid provider');
      const namespaced=[];
      for(const key of Object.keys(names)) {
        if(!/^[A-Za-z_$][\w$]*$/.test(key))throw Error('invalid field name');
        const alias='binding'+refs.length;
        namespaced.push(key+':'+alias);
        refs.push(alias);
      }
      bindings.push('const {'+namespaced.join(',')+'}=window.'+provider+';');
    }
    const moduleURL=code=>URL.createObjectURL(new Blob([code],{type:'text/javascript'}));
    const local=moduleURL("export const label='local dependency';");
    const entry=moduleURL([
      'import { label } from '+JSON.stringify(local)+';',
      ...bindings,
      'const used=['+refs.join(',')+'];',
      'window.__fixtureBindings=used;',
      'const ready=_.debounce(()=>$("#extensions_settings").append($("<div>").attr("id","ready-test").text(label)),0);',
      '$(function(){ ready(); ready.flush(); window.publishReplacement(); });',
      'export async function activateTauriTavernChatSurface(){',
      ' const { getContext } = await window.__yjImportHost("/scripts/st-context.js");',
      ' if(getContext().chat.length!==2)throw Error("wrong mount");',
      ' window.__activated=(window.__activated||0)+1;',
      '}'
    ].join('\n'));
    window.__fixtureEntry={id:'synthetic-module',moduleURL:entry,manifest:{hooks:{activate:'activateTauriTavernChatSurface'}}};
    window.addEventListener('pagehide',()=>[entry,local].forEach(url=>URL.revokeObjectURL(url)),{once:true});
  }
  window.publishReplacement=()=>{
    first=window._?.VERSION;
    helper=window.TavernHelper;
    contract=window.SillyTavern.getContext();
    announced=contract.eventSource.autoFireLastArgs.has(contract.event_types.APP_INITIALIZED);
    contract.eventSource.on(contract.event_types.APP_INITIALIZED,()=>events.push('init'));
    contract.eventSource.on(contract.event_types.APP_READY,()=>{events.push('ready');ready();});
    helper.eventOnButton('visible',()=>events.push('clicked'));
    window.TavernHelper={_bind:{},fixture:true};
  };
  window.addEventListener('load',async()=>{
    try {
      if(!window.__manual)await window.__stBootPluginsOnce('fixture-boot');
      await Promise.race([settled,new Promise((_,reject)=>setTimeout(()=>reject(Error('missing ready: '+events.join())),5000))]);
      check(window.TavernHelper.fixture && events.join()==='init,ready','ready after public helper replacement');
      check(announced===false,'ready handler registered before the initialization event, not by late replay');
      if (!window.__manual) {
        check(window.__fixtureBindings?.length===149 && !window.__fixtureBindings.includes(undefined),'module scope imports');
        check(window.__activated===1,'module lifecycle hook');
        check(document.querySelector('#extensions_settings #ready-test')?.textContent==='local dependency','child import and ready handler mount');
        check(log.filter(m=>m.type==='eventReceipt' && m.event==='extension_activate' && m.failed===0).length===1,'activation receipt');
        await window.__stBootPluginsOnce('again');
        check(window.__activated===1 && document.querySelectorAll('#ready-test').length===1,'boot reuse');
      }
      check(first===window.__lockLodash && _.VERSION===first,'Lodash ready inside plugin entry');
      check(window.__yjRuntime && window.__stScriptModule,'installed runtime');
      check(contract.eventSource===window.SillyTavern.getContext().eventSource,'stable event source');
      check(document.getElementById('chat_completion_source')?.value==='openai','hidden dropdown selection');
      const data=await (await fetch('/version')).json();
      check(data.agent==='YueJing' && data.pkgVersion===window.__contract.version && data.compatibility,'local version endpoint');
      for(const [provider,fields] of Object.entries(window.__contract.helper.modules)) {
        for(const [key,expected] of Object.entries(fields)) {
          const entry=window[provider]?.[key];
          const kind=entry===null?'null':Array.isArray(entry)?'array':typeof entry;
          check(kind===expected,provider+'.'+key+' expected '+expected+' got '+kind);
        }
      }
      for(const row of [window.__contract.helper,window.__contract.ruby]) {
        for(const [provider,fields] of Object.entries(row.dynamic)) {
          for(const [key,expected] of Object.entries(fields)) {
            const entry=window[provider]?.[key];
            const kind=entry===null?'null':Array.isArray(entry)?'array':typeof entry;
            check(kind===expected,'dynamic '+provider+'.'+key+' expected '+expected+' got '+kind);
          }
        }
      }
      for(const key of window.__contract.libraries) {
        const value=window.SillyTavern.libs[key];
        check(value!=null && value===window.__stLibModule[key],'library '+key);
      }
      const slot=window.SillyTavern.libs.localforage.createInstance({name:'testStorage'});
      await slot.setItem('draft','story');
      check(slot.driver()===slot.LOCALSTORAGE && await slot.getItem('draft')==='story','storage round trip');
      check(localStorage.getItem('testStorage/draft')==='"story"','native-backed key');
      await slot.removeItem('draft');
      check(localStorage.getItem('testStorage/draft')===null,'remove projected key');
      check(typeof jQuery.fn.select2==='function' && typeof $.fn.draggable==='function','widgets at boot');
      const btn=document.querySelector('#xb-script-buttons-bar button');
      check(!!btn && btn.textContent==='visible','visible action rendered');
      btn.click();
      await Promise.resolve();
      check(events.filter(e=>e==='clicked').length===1,'actual button invokes original bus once');
      check(helper.getVariables({type:'chat'}).room===window.__mode,'variables scoped to document');
      check(contract.getTokenCount('hello world')===2,'projected vocabulary');
      let reason;
      try {await contract.generateQuietPrompt('synthetic');}catch(e){reason=String(e);}
      check(reason?.includes('not approved') && log.filter(x=>x.type==='generateRaw').length===1,'no request without review');
      check(!log.some(x=>x.type==='scriptError' || x.type==='runtimeIssue' || x.level==='error'),
        'no host startup error: '+log.filter(x=>x.type==='scriptError'||x.type==='runtimeIssue'||x.level==='error').map(x=>x.kind||x.type).join());
      report.done=true;
    } catch(e){
      report.error=String(e);
      report.stack=String(e.stack||'').split('\n').slice(0,3);
    }
  },{once:true});
})();
