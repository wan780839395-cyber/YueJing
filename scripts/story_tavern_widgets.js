// Legacy jQuery plugins expect classic-script globals while evaluating.
// Defer their setup until the host has a document, before any plugin entry.
(function(root) {
  let ready = false;
  function iconStyles() {
    if (!document.head || document.querySelector('style[data-yj-tavern="icons"]')) return;
    const fonts = /*__fonts__*/{};
    const style = document.createElement('style');
    style.dataset.yjTavern = 'icons';
    const css = /*__icons__*/'';
    style.textContent = css.replace(/url\(\.\.\/webfonts\/([^)]+)\)/g, (_,name) =>
      'url(data:font/woff2;base64,' + fonts[name] + ')');
    document.head.prepend(style);
  }
  root.__yjActivateTavernUI = function() {
    if (ready) return;
    ready = true;
    for (const key of staged) {
      if (Object.getOwnPropertyDescriptor(root,key)?.get === stagedGetters[key]) delete root[key];
    }
    const originalToast = root.toastr;
    const cookies = new Map();
    const jar = {
      get cookie() {
        const pairs = [];
        for (const [name, item] of cookies) {
          if (item.expiry <= Date.now()) cookies.delete(name);
          else pairs.push(name + '=' + item.value);
        }
        return pairs.join('; ');
      },
      set cookie(text) {
        const [pair, ...params] = String(text).split(';');
        const split = pair.indexOf('=');
        const expires = params.find(v => /^\s*expires=/i.test(v));
        if (split > 0) cookies.set(pair.slice(0,split), {
          value:pair.slice(split+1), expiry:expires ? Date.parse(expires.slice(expires.indexOf('=')+1)) : Infinity
        });
      }
    };
    const addStyle = () => {
      if (!document.head) return;
      const style = document.createElement('style');
      style.dataset.yjTavern = 'widgets';
      iconStyles();
      style.textContent = /*__css__*/'';
      document.head.prepend(style);
    };
    if (document.head) addStyle();
    else document.addEventListener('DOMContentLoaded',addStyle,{once:true});
    /*__classic__*/
    root.__yjToastUI = root.toastr;
    if (originalToast) root.toastr = originalToast;
    const $ = root.jQuery;
    if ($.fn.select2?.amd) {
      $(document).on('select2:open.yj',function(event) {
        const state = $(event.target).data('select2');
        const placeholder = state?.options?.get('searchInputPlaceholder');
        const cssClass = state?.options?.get('searchInputCssClass');
        if (placeholder != null) state.dropdown?.$search?.attr('placeholder',placeholder);
        if (cssClass) state.dropdown?.$search?.addClass(cssClass);
      });
    }
    // Portrait zoom compatibility. Keep separate state for each source,
    // and restore the image, clipping and styles on destroy or rebind.
    if (!$.fn.izoomify) {
      const cleanups = new WeakMap();
      $.fn.izoomify = function(options = {}) {
        const prefs = {...$.fn.izoomify.defaults,...options};
        return this.each(function() {
          cleanups.get(this)?.();
          const trigger=$(this);
          const box=$(prefs.target || this).first();
          const picture=box.is('img') ? box : box.find('img').first();
          if (!picture.length) return;
          const source=picture.attr('src');
          const zoomSource=picture.attr('data-izoomify-url') || prefs.url;
          const magnify=Number(picture.attr('data-izoomify-magnify') ?? options.zoom ?? prefs.magnify);
          const duration=Number(picture.attr('data-izoomify-duration') ?? prefs.duration);
          const saved=[...new Set([box[0],picture[0]])].map(node=>[node,node.getAttribute('style')]);
          box.css({position:'relative',overflow:'hidden'});
          const reduced=window.matchMedia?.('(prefers-reduced-motion: reduce)').matches;
          picture.css({transition:'transform '+(reduced?0:Math.max(0,duration))+'ms ease',transform:'scale(1)'});
          const move=event=>{
            const area=box[0].getBoundingClientRect();
            if (!area.width || !area.height) return;
            const pointer=event.originalEvent?.touches?.[0] || event;
            if (pointer!==event) event.preventDefault();
            const x=(pointer.clientX-area.left)/area.width, y=(pointer.clientY-area.top)/area.height;
            picture.css({transformOrigin:x*100+'% '+y*100+'%',transform:'scale('+magnify+')'});
            if (zoomSource && picture.attr('src')!==zoomSource) picture.attr('src',zoomSource);
            trigger.addClass('izoomify-in');
          };
          const release=()=>{
            trigger.removeClass('izoomify-in');
            picture.css('transform','scale(1)');
            if (zoomSource && picture.attr('src')===zoomSource) {
              if (source==null) picture.removeAttr('src'); else picture.attr('src',source);
            }
          };
          const destroy=()=>{
            release();
            trigger.off('.yjZoom');
            for (const [node,value] of saved) {
              if (value==null) node.removeAttribute('style'); else node.setAttribute('style',value);
            }
            cleanups.delete(this);
          };
          cleanups.set(this,destroy);
          trigger.on('mouseover.yjZoom mousemove.yjZoom',move).on('mouseout.yjZoom mouseleave.yjZoom',release)
            .one('izoomify.destroy.yjZoom',destroy);
          if (prefs.touch) trigger.on('touchstart.yjZoom touchmove.yjZoom',move)
            .on('touchend.yjZoom touchcancel.yjZoom',release);
          if (typeof prefs.callback==='function') prefs.callback.call(trigger);
        });
      };
      $.fn.izoomify.defaults={target:false,duration:120,magnify:1.2,touch:true,url:false,callback:false};
    }
  };
  // Inline cards without widget code need no jQuery startup or injected CSS.
  // A card may load its own library before first use.
  const staged = ['jQuery','$','Cropper','toastr'];
  const stagedGetters = Object.create(null);
  for (const key of staged) {
    if (key in root) continue;
    stagedGetters[key] = () => { root.__yjActivateTavernUI(); return root[key]; };
    Object.defineProperty(root,key,{
      configurable:true, enumerable:true, get:stagedGetters[key],
      set(value) { Object.defineProperty(root,key,{configurable:true,enumerable:true,writable:true,value}); }
    });
  }
  document.addEventListener('DOMContentLoaded',() => {
    if (!ready && document.querySelector('toolcool-color-picker')) root.__yjActivateTavernUI();
    if (!ready && document.querySelector('.fa,.fas,.far,.fab,.fa-brands,.fa-regular,.fa-solid')) iconStyles();
  },{once:true});
})(window);
