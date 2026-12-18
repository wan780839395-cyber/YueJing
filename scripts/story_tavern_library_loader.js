// Included before the local distributions in YueJingTavernCore.js, once per document.
// Factories are closures. No eval, script fetch or extension-supplied source enters the bank.
(function (root) {
  if (root.__yjTavernLibraries) return;
  const aliases = {lodash:'_', DiffMatchPatch:'diff_match_patch', yaml:'YAML', Zod:'zod'};
  const entries = new Map();
  const publicNames = new Set();
  const has = key => entries.has(key);
  function get(name) {
    const row = entries.get(name);
    if (!row) return undefined;
    if (!row.ready) {
      // UMD builds such as Lodash and Handlebars read the previous global
      // during construction to implement noConflict(). Before our getter
      // was installed it did not exist. Do not re-enter the same factory.
      if (row.initializing) return undefined;
      row.initializing = true;
      let result;
      try { result = row.factory(); }
      finally { row.initializing = false; }
      for (const key of row.names) {
        if (result?.[key] == null) throw new Error('Invalid bundled library export: ' + key);
      }
      row.values = result;
      row.ready = true;
      row.factory = null;
    }
    return row.values[name];
  }
  function expose(target, globalName, read) {
    if (globalName in target) return;
    // A later explicitly selected local library or a card's own script can take precedence.
    Object.defineProperty(target, globalName, {
      configurable:true, enumerable:true, get:read,
      set(value) { Object.defineProperty(this, globalName, {configurable:true, enumerable:true, writable:true, value}); }
    });
  }
  function register(names, factory, shared = true) {
    const row = {names, factory, ready:false};
    for (const key of names) {
      if (entries.has(key)) throw new Error('Duplicate bundled library: ' + key);
      entries.set(key,row);
      if (shared) publicNames.add(key);
      const alias=aliases[key] || key;
      expose(root,alias,()=>get(key));
      if (alias!==key) expose(root,key,()=>root[alias]);
    }
  }
  function namespace() {
    const lib = Object.create(null);
    for (const name of publicNames) {
      Object.defineProperty(lib, name, {enumerable:true, get:()=>root[aliases[name] || name] ?? get(name)});
    }
    return lib;
  }
  Object.defineProperty(root,'__yjTavernLibraries',{value:Object.freeze({has,get,register,expose,namespace})});
})(window);
