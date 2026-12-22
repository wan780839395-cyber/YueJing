// This is loaded only in a new disposable browser profile with network denied.
// No original plugin, card, preset, browser history or model is involved.
(async function () {
  const result=window.__probe;
  function check(value,note) {
    if(!value)throw Error(note);
    result.checks++;
    result.last=note;
  }
  const tick=(ms=0)=>new Promise(resolve=>setTimeout(resolve,ms));
  try {
    const dependency=window.__yjTavernLibraries;
    check(!!dependency,'script order');
    const lib=dependency.namespace();
    const earlyLodash=window._;
    check(typeof earlyLodash.debounce==='function' && earlyLodash.VERSION===window.__lockLodash,'first read Lodash');
    check(earlyLodash===lib.lodash && window.lodash===earlyLodash,'stable global and named alias');
    check(earlyLodash.get({a:[{b:'yes'}]},'a[0].b')==='yes','property paths');
    const recursive={};recursive.me=recursive;
    const cloned=_.cloneDeep(recursive);
    check(cloned.me===cloned && cloned!==recursive,'cycle and clone');
    check(_.chain([1,2,2,3]).uniq().map(v=>2*v).sum().value()===12,'full Lodash chaining');
    const calls=[],late=_.debounce(x=>calls.push(x),1);
    late(1);late(2);late.flush();late(3);late.cancel();
    await tick(5);
    check(calls.join(',')==='2','debounce flush/cancel');
    if(window.__inline) {
      check(!window.__yjTokenizers,'inline pages skip tokenizer resources');
      check(!document.querySelector('style[data-yj-tavern]'),'no style work on simple inline pages');
      check(typeof window.structuredClone==='function','native structured clone');
      const custom={get:()=>42};
      window._=custom;
      check(dependency.namespace().lodash===custom && window.lodash===custom && dependency.get('lodash')===earlyLodash,'explicit local override');
      check(!document.querySelector('style[data-yj-tavern]'),'no eager widget init from Lodash');
      check(SillyTavern.libs.lodash===custom && typeof getContext==='function','inline ST bridge shares library registry');
      window._=earlyLodash;
      const {local,global}=getContext().variables;
      check(local.get('room')==='A' && global.get('room')==='G','inline scopes');
      local.set('score','4');
      check(local.inc('score')===5 && !global.has('score'),'change stays in its own scope');
      global.set('bag','007',{index:0,as:'int'});
      check(global.get('bag',{index:0})===7 && global.get('bag')==='[7]','indexed variable');
      check(global.del('bag') && !global.has('bag'),'delete named variable only');
      await tick();
      check(local.get('score')===5 && !global.has('bag') && __inlineMessages.length===4,'native variable receipts');
      check(__inlineMessages.map(m=>m.command.split(' ')[0]).join(' ')==='/setvar /setvar /setglobalvar /flushglobalvar','writes routed');
      const choice='去城南 | /trigger\n下一句';
      const previous=__inlineMessages.length;
      const field=$('#send_textarea'),submit=$('#send_but');
      check(field.length===1 && submit.length===1,'virtual input and button via jQuery');
      field.val(choice).trigger('input').trigger('change');
      submit.trigger('click');
      check(await getContext().generate()===choice,'draft receipt');
      await tick();
      const write=__inlineMessages.at(-1);
      check(__inlineMessages.length===previous+1 && write.command==='/setinput' &&
        write.form.value===choice && write.form.mount==='card-1','one draft command per interaction, pipes kept literal');
      check(!__inlineMessages.some(m=>/^\/(?:send|trigger|gen)/.test(m.command)),'no generation or send');
    } else {
      check(Object.keys(lib).sort().join(',')===window.__libNames.sort().join(','),'exact library inventory');
      const vueURL='https://testingcf.jsdelivr.net/npm/vue/dist/vue.runtime.global.prod.min.js';
      const localVue='yuejing-st://builtin/v1/vue.js';
      const mounted=mountTestTavern({config:{builtinScripts:{[vueURL]:localVue}}}),c=mounted.context;
      mounted.runtime.setPanelPresented(true);
      await mounted.runtime.boot();
      for (const [provider,fields] of Object.entries(window.__helperModules)) {
        check(typeof window[provider]==='object' && window[provider]!==null,'Helper module '+provider);
        for (const [key,expected] of Object.entries(fields)) {
          const item=window[provider][key];
          check((item===null?'null':Array.isArray(item)?'array':typeof item)===expected,provider+'.'+key);
        }
      }
      const classic=document.createElement('script');
      classic.type='text/javascript';
      classic.src=vueURL;
      check(classic.src.startsWith('blob:') && classic.src===window.__yjLocalClassicURL(localVue),
        'dynamic classic dependency selected');
      const repeated=document.createElement('script');
      repeated.src=vueURL;
      check(repeated.src===classic.src,'document reuses the same dynamic dependency URL');
      for(const other of ['unknown.js','jquery-ui.css','vue.js?rev=1']) {
        const address='yuejing-st://builtin/v1/'+other;
        check(window.__yjLocalClassicURL(address)===address,'exact approved scripts only');
      }
      for (const [type,integrity,url] of [['module','',vueURL],['text/javascript','sha384-anything',vueURL],
        ['','','https://cdn.example.invalid/other.js'],['','',vueURL+'?hash']]) {
        const other=document.createElement('script');
        other.type=type;
        if(integrity)other.integrity=integrity;
        other.src=url;
        check(other.src===url,'keep versioned, signed, arbitrary or module script untouched');
      }
      const loaded=new Promise((resolve,reject)=>{classic.onload=resolve;classic.onerror=reject;});
      document.head.appendChild(classic);
      await loaded;
      check(window.Vue?.version==='3.5.47','panel dynamically loaded runtime');
      // The host owns this address until the document goes away.
      const bank=window.SillyTavern.libs;
      const mod=window.__stLibModule;
      mod.initLibraryShims();
      for(const key of window.__libNames) {
        check(lib[key]!=null && lib[key]===bank[key] && bank[key]===mod[key] && bank[key]===mod.default[key],
          'named and default exports '+key);
      }
      check(bank.lodash===_ && window.YAML===bank.yaml && bank.DiffMatchPatch===window.diff_match_patch,'legacy aliases');
      check(new lib.Fuse(['Anne','Mark']).search('Anne')[0].item==='Anne','fuzzy search');
      check(!lib.DOMPurify.sanitize('<a onclick="bad()">hi</a>').includes('onclick'),'purifier');
      check(lib.hljs.listLanguages().length>=190 && lib.hljs.highlight('let a = 1',{language:'swift'}).value.includes('<span'),
        'syntax highlighter');
      await lib.localforage.setItem('demo',{version:1});
      check((await lib.localforage.getItem('demo')).version===1 && lib.localforage.driver()===lib.localforage.LOCALSTORAGE,
        'storage uses the projected localStorage driver');
      const secondary=lib.localforage.createInstance({name:'secondary'});
      const nested=secondary.createInstance({name:'nested'});
      await secondary.setItem('demo',{n:1});
      await nested.setItem('demo',{n:2});
      check(secondary.driver()===lib.localforage.LOCALSTORAGE && nested.driver()===lib.localforage.LOCALSTORAGE,
        'nested storage instances use the projected driver');
      check((await lib.localforage.getItem('demo')).version===1 && (await secondary.getItem('demo')).n===1 &&
        (await nested.getItem('demo')).n===2,'independent store names');
      await nested.clear(); await secondary.clear();
      await lib.localforage.removeItem('demo');
      c.registerHelper('storyLabel',s=>'story '+s);
      check(lib.Handlebars.compile('{{storyLabel value}}')({value:'A'})==='story A','template helper registered');
      check(lib.css.stringify(lib.css.parse('.a { color: blue }')).includes('blue'),'css parser');
      check(!!lib.Bowser.getParser(navigator.userAgent).getBrowserName(),'browser detection');
      check(new lib.DiffMatchPatch().diff_main('a','b').length===2,'diff');
      const article=new DOMParser().parseFromString('<title>Local page</title><article><p>'+
        'A short passage. A story unfolds at dawn. '.repeat(18)+'</p></article>','text/html');
      check(typeof lib.isProbablyReaderable(article)==='boolean' &&
        new lib.Readability(article).parse().textContent.includes('dawn'),'readability');
      check(typeof lib.SVGInject.setOptions==='function','svg injector configuration');
      check(new lib.showdown.Converter().makeHtml('**A**').includes('<strong>A</strong>'),'markdown');
      check(c.timestampToMoment('2021-1-2@3h4m5s6ms').toISOString()==='2021-01-02T03:04:05.006Z','Tavern timestamps');
      check(c.timestampToMoment('2021-1-2 @3h 4m 5s 6ms').toISOString()==='2021-01-02T03:04:05.006Z','older timestamp');
      check(c.timestampToMoment('2021-10-07T11:30:00+08:00').utc().hour()===3,'ISO with offset');
      check(c.timestampToMoment('May 2, 2022 6:53pm').hour()===18,'12-hour dates');
      check(c.timestampToMoment('12345').valueOf()===12345 && !c.timestampToMoment('no date').isValid(),'numeric and invalid');
      check(lib.seedrandom('fixed')()===lib.seedrandom('fixed')(),'deterministic rng');
      const pop=document.createElement('div');document.body.append(pop);
      const tooltip=lib.Popper.createPopper(document.body,pop);await tooltip.update();tooltip.destroy();
      check(!pop.hasAttribute('data-popper-placement'),'placement disposal');
      check(lib.droll.roll('1d1+2').total===3,'dice');
      lib.morphdom(pop,'<div>morphed</div>');
      check(pop.textContent==='morphed','real DOM update');
      check(typeof lib.slideToggle==='function' && lib.chalk.bold('hello').includes('hello'),'slide and chalk');
      check(lib.yaml.parse('answer: 7').answer===7,'yaml parser');
      const Word=lib.chevrotain.createToken({name:'Word',pattern:/[a-z]+/,line_breaks:false});
      check(new lib.chevrotain.Lexer([Word],{positionTracking:'onlyOffset'}).tokenize('hello').tokens[0].image==='hello',
        'token vocabulary');
      const bytes=new TextEncoder().encode('offline');
      check(lib.gzipSync(bytes)[0]===31,'gzip sync');
      const packed=await new Promise((resolve,reject)=>lib.gzip(bytes,(error,data)=>error?reject(error):resolve(data)));
      check(packed[0]===31 && packed[1]===139,'gzip worker');
      check(lib.sha256('abc')==='ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad','sha256');
      {
        // A child gets its own globals in exactly the dependency order
        // used by embedded extensions. Only our local bytes are loaded here.
        const urls=new Map();
        const tags=['fontawesome.css','jquery.js','jquery-ui.js','jquery-ui.css','touch.js','vue.js','vue-router.js','frame-console.js'].map(file=>{
          const script=file.endsWith('.js');
          const link=URL.createObjectURL(new Blob([window.__fixtureAssets[file]],{type:script?'application/javascript':'text/css'}));
          urls.set(file,link);
          return script?'<script src="'+link+'"></script>':'<link rel="stylesheet" href="'+link+'">';
        });
        try {
          const init='<script>window.frameEvents=[];window.getIframeName=()=>"demo";window._th_impl={'+
            '_init:key=>frameEvents.push("open "+key),_log:(key,level,value)=>frameEvents.push([key,level,value].join(" ")),'+
            '_clearLog:key=>frameEvents.push("close "+key)};</script>';
          const doc='<!doctype html><meta charset="utf-8">'+init+tags.join('')+'<div id="frame"></div>';
          for(const kind of ['srcdoc','blob']) {
            const frame=document.createElement('iframe');
            const loaded=new Promise(resolve=>{frame.onload=resolve;});
            if(kind==='blob') {
              const url=URL.createObjectURL(new Blob([doc],{type:'text/html'}));
              urls.set('contents',url);frame.src=url;
            } else frame.srcdoc=doc;
            document.body.append(frame);
            await loaded;
            const child=frame.contentWindow;
            check(!!child.jQuery?.ui && child.jQuery!==window.jQuery && child.jQuery('#frame').length===1,
              kind+' document-local selectors');
            check(child.Vue?.version==='3.5.47' && typeof child.VueRouter?.createRouter==='function',kind+' framework');
            const app=child.Vue.createApp({render:()=>child.Vue.h('button',{onClick:()=>child.clicked=true},'Choice')});
            app.mount('#frame');
            child.document.querySelector('button').click();
            check(child.clicked===true && !window.clicked,kind+' click handled in child');
            const routes=child.VueRouter.createRouter({history:child.VueRouter.createMemoryHistory(),
              routes:[{path:'/act',component:{render:()=>null}}]});
            await routes.push('/act');
            check(routes.currentRoute.value.path==='/act',kind+' navigation');
            check(child.Vue!==window.Vue,kind+' Vue scope');
            child.console.info('fixture');
            check(child.frameEvents.join('|')==='open demo|demo info fixture' && !window.frameEvents,
              kind+' log delivery stays inside the page');
            child.dispatchEvent(new child.PageTransitionEvent('pagehide',{persisted:true}));
            check(child.frameEvents.at(-1)!=='close demo',kind+' preserve suspended console');
            child.dispatchEvent(new child.PageTransitionEvent('pagehide'));
            child.console.info('retired');
            check(child.frameEvents.at(-1)==='close demo',kind+' release console once on final dismissal');
            app.unmount();frame.remove();
          }
        } finally {for(const url of urls.values())URL.revokeObjectURL(url);}
      }
      const format=c.messageFormatter;
      format.addHook(value=>value+'<b id="tail">after</b><img onerror="bad()">');
      const html=format.format('**second**','Anne',false,false,1);
      check(html.includes('<strong>replacement</strong>') && html.includes('id="tail"') && !html.includes('onerror'),
        'hooks run with real markdown and sanitizer');
      const t=window.__stTokenizersModule;
      check(Object.getOwnPropertyDescriptor(window.__yjTokenizers,'r50k_base').get,'vocabulary initially lazy');
      for(const [model,expected] of [['gpt2','31373,995'],['gpt-4','15339,1917'],['gpt-4o','24912,2375']]) {
        const tokens=c.getTextTokens(c.tokenizers.OPENAI,'hello world',model);
        check(tokens.join(',')===expected && tokens.chunks.join('')==='hello world','word boundaries '+model);
        const sample='你好，阅境🌒 <|endoftext|>';
        const ids=c.getTextTokens(c.tokenizers.OPENAI,sample,model);
        check(t.decodeTextTokens(c.tokenizers.OPENAI,ids,model).text===sample,'utf8 and literal special tokens '+model);
      }
      check(c.getTokenCount('hello world',3)===5 && (await c.getTokenCountAsync('hello world'))===2,'actual local count');
      check(c.getTextTokens(c.tokenizers.OPENAI,'test','gemini').length===0,'no mismatched BPE for unknown encodings');
      const countFor=async model=>(await fetch('/api/tokenizers/openai/count?model='+model,
        {method:'POST',body:JSON.stringify({text:'hello world'})})).json();
      const actual=await countFor('gpt-4o'),estimated=await countFor('gemini');
      check(actual.token_count===2 && actual.estimated===false && actual.encoding==='o200k_base','local count HTTP shim');
      check(estimated.estimated===true,'unsupported models retain estimate marker');
      check($.fn.jquery==='3.7.1' && !!$.ui && typeof $.fn.draggable==='function','jQuery UI');
      const $fixture=$('<div>').appendTo(document.body);
      const $select=$('<select><option value="1">clear</option></select>').appendTo($fixture);
      $select.select2({searchInputPlaceholder:'Search',searchInputCssClass:'query-input'});
      $select.select2('open');
      check($('.select2-container--open .select2-search__field').attr('placeholder')==='Search','select2 works');
      check($('.select2-container--open .select2-search__field').hasClass('query-input'),'select2 search style');
      $select.select2('close');$select.select2('destroy');
      let currentPage;
      const $pager=$('<div>').appendTo($fixture);
      $pager.pagination({dataSource:[1,2,3,4],pageSize:2,callback:data=>{currentPage=data;}});
      $pager.pagination('go',2);
      check(currentPage.join(',')==='3,4','pagination updates');
      $.cookie('yj-test','value');
      check($.cookie('yj-test')==='value' && !document.cookie.includes('yj-test'),'page-local legacy cookie');
      $.removeCookie('yj-test');
      check(!$.cookie('yj-test'),'delete cookie');
      check(typeof $.fn.cropper==='function' && typeof $.fn.transition==='function' && typeof $.fn.izoomify==='function',
        'photo and movement widgets');
      const $photo=$('<div style="width:100px;height:100px"><img data-izoomify-magnify="2.5"></div>').appendTo($fixture);
      const $picture=$photo.find('img');
      const normal='data:image/svg+xml,<svg xmlns="http://www.w3.org/2000/svg"/>';
      const large=normal+'#2';
      $picture.attr('src',normal);
      let mount;
      $photo.izoomify({duration:0,url:large,callback(){mount=this[0];}});
      const hover=()=>$.Event('mousemove',{clientX:20,clientY:40});
      $photo.trigger(hover());
      function scaled(factor) {
        const matrix=new DOMMatrixReadOnly(getComputedStyle($picture[0]).transform);
        return matrix.a===factor && matrix.d===factor && matrix.b===0 && matrix.c===0;
      }
      check(mount===$photo[0] && scaled(2.5) && $picture.attr('src')===large,
        'zoom attribute, callback, and high resolution source');
      $photo.trigger('mouseleave');
      check($picture.attr('src')===normal && scaled(1),'leave restores original resolution');
      $photo.trigger('izoomify.destroy').trigger(hover());
      check(!$picture.attr('style') && !$photo[0].style.overflow && !$photo.hasClass('izoomify-in'),'zoom teardown');
      check(!!customElements.get('toolcool-color-picker'),'colour control');
      const icon=$('<i class="fa-solid fa-star"></i>').appendTo($fixture)[0];
      const fonts=await document.fonts.load('900 16px "Font Awesome 6 Free"','\uf005');
      check(fonts.some(f=>f.status==='loaded') && getComputedStyle(icon,'::before').content.includes('\uf005'),'offline icons');
      window.toastr.options={showDuration:0,hideDuration:0};
      const toast=window.toastr.info('Saved','Test',{timeOut:0,showDuration:0,hideDuration:0});
      check(toast?.hasClass('toast') && toast.text().includes('Saved'),'interactive toast');
      // Toastr's remove(element) only removes already hidden elements.
      // clear(element) is the close action for a visible notification.
      window.toastr.clear(toast);
      await tick(30);
      check(!document.body.contains(toast[0]),'toast removal');
      const trace=[];
      const modal=new c.Popup('<b>First</b><img onerror="no()">',c.POPUP_TYPE.INPUT,'input',{
        customInputs:[{id:'choice',type:'checkbox',label:'Use'},{id:'alias',type:'text',defaultValue:'old'}],
        customButtons:[{text:'Other',result:c.POPUP_RESULT.CUSTOM1}],
        onOpen:()=>trace.push('open'),onClosing:async dlg=>{trace.push('check');return dlg.value==='changed';},
        onClose:()=>trace.push('close')});
      let dialog=modal.show();
      check(c.Popup.util.isPopupOpen() && !modal.content.innerHTML.includes('onerror'),'modal present and purifies');
      modal.okButton.click();await tick(5);
      check(modal.dlg.open && modal.result===undefined,'closing veto');
      modal.dlg.querySelector('#choice').click();
      modal.mainInput.value='changed';
      modal.dlg.querySelector('#alias').value='new';
      modal.dlg.querySelector('.popup-button-custom').click();
      check(await dialog==='changed' && modal.result===1001,'input with custom response');
      check(modal.inputResults.get('choice')===true && modal.inputResults.get('alias')==='new','custom inputs');
      check(!c.Popup.util.isPopupOpen() && trace.join(',')==='open,check,check,close','ordered callbacks');
      const parent=c.Popup.show.confirm('Approve','Proceed?');
      const child=c.Popup.show.text('Inner','Message');
      c.Popup.util.getTopmostModalLayer().querySelector('.popup-button-ok').click();
      check(await child===1 && c.Popup.util.popups.length===1,'nested popup');
      c.Popup.util.getTopmostModalLayer().querySelector('.popup-button-cancel').click();
      check(await parent===0 && !c.Popup.util.isPopupOpen(),'close restored parent');
      let stopped=false;
      const handle=c.loader.show({onStop:()=>{stopped=true;}});
      check(c.loader.isBlocking() && !!document.querySelector('.yj-modal[open] .yj-loading button'),'visible loader');
      document.querySelector('.yj-modal[open] .yj-loading button').click();await tick();
      check(stopped && !handle.isActive,'stop resolves and closes loader');
      const suspended=c.Popup.show.input('Dismiss','Test','pending');
      mounted.runtime.setPanelPresented(false);
      check(await suspended===null && !c.Popup.util.isPopupOpen(),'retire open modal with panel');
      window.toastr.warning('Background');
      check(mounted.notifications.at(-1)?.[1]==='Background','background toasts return through native channel');
      const preferred={custom:true};
      window._=preferred;
      check(mod.lodash===preferred && bank.lodash===preferred,'local library takes priority');
      check(mounted.calls.length===0,'no native requests');
    }
    await tick(100);
    result.done=true;
  } catch(error) {
    result.error=String(error);
    result.stack=String(error?.stack || '').split('\n').slice(0,4);
  }
})();
