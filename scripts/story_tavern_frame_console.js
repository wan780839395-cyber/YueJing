// Optional embedded-page console adapter. Only a consumer already provided
// by this same document receives its own events. Never contact a log service.
(function(realm) {
  if (realm===realm.top || typeof realm.getIframeName!=='function') return;
  const sink=realm._th_impl;
  if (typeof sink?._log!=='function' || !realm.console) return;
  const key=Symbol.for('YueJing.frameConsole');
  if (realm.console[key]) return;
  let name;
  try { name=realm.getIframeName(); sink._init?.(name); }
  catch { return; }
  const restore=new Map();
  let logging=false;
  for (const level of ['debug','info','log','warn','error']) {
    const send=realm.console[level];
    if (typeof send!=='function') continue;
    function forward(...values) {
      if (!logging) {
        logging=true;
        try { sink._log(name,level,...values); } catch {}
        finally { logging=false; }
      }
      return send.apply(realm.console,values);
    }
    realm.console[level]=forward;
    restore.set(level,()=>{if (realm.console[level]===forward) realm.console[level]=send;});
  }
  realm.console[key]=true;
  const release=event=>{
    if (event.persisted) return;
    realm.removeEventListener('pagehide',release);
    for (const reset of restore.values()) reset();
    delete realm.console[key];
    try { sink._clearLog?.(name); } catch {}
  };
  realm.addEventListener('pagehide',release);
})(window);
