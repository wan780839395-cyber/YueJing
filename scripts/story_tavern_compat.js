// Browser features used by extension clients on newer platforms. A missing
// feature is supplied only in this document, including embedded WebKit pages.
(function() {
  'use strict';
  function provide(target,name,value) {
    if (target && !(name in target)) Object.defineProperty(target,name,{configurable:true,writable:true,value});
  }
  provide(Object,'hasOwn',(obj,key)=>Object.prototype.hasOwnProperty.call(obj,key));
  function group(items,select,asMap) {
    if (typeof select!=='function') throw new TypeError('A grouping callback is required');
    const groups=asMap ? new Map() : Object.create(null);
    let index=0;
    for (const item of items) {
      const key=select(item,index++);
      if (asMap) {
        const bucket=groups.get(key);
        if (bucket) bucket.push(item);
        else groups.set(key,[item]);
      } else (groups[key] ??= []).push(item);
    }
    return groups;
  }
  provide(Map,'groupBy',(items,select)=>group(items,select,true));
  provide(Object,'groupBy',(items,select)=>group(items,select,false));
  const proto=Array.prototype;
  const dense=value=>Array.from(Array.prototype.slice.call(value));
  provide(proto,'toSorted',function(compare){return dense(this).sort(compare);});
  provide(proto,'toReversed',function(){return dense(this).reverse();});
  provide(proto,'toSpliced',function(...args){
    const copy=dense(this);
    copy.splice(...args);
    return copy;
  });
  provide(proto,'with',function(index,value){
    const copy=dense(this);
    index=Math.trunc(+index) || 0;
    if (index<0) index+=copy.length;
    if (index<0 || index>=copy.length) throw new RangeError('Invalid array index');
    copy[index]=value;
    return copy;
  });
  function last(array,predicate,receiver,returnIndex) {
    if (typeof predicate!=='function') throw new TypeError('Expected a predicate');
    for (let i=array.length-1;i>=0;i--) {
      const item=array[i];
      if (predicate.call(receiver,item,i,array)) return returnIndex ? i : item;
    }
    return returnIndex ? -1 : undefined;
  }
  provide(proto,'findLast',function(fn,receiver){return last(this,fn,receiver,false);});
  provide(proto,'findLastIndex',function(fn,receiver){return last(this,fn,receiver,true);});
  provide(Promise,'withResolvers',function(){
    let resolve,reject;
    const promise=new this((yes,no)=>{resolve=yes;reject=no;});
    return {promise,resolve,reject};
  });
  if (typeof AbortSignal!=='undefined' && typeof AbortController!=='undefined') {
    provide(AbortSignal,'any',function(signals) {
      const inputs=new Set(signals);
      const combined=new AbortController();
      for (const signal of inputs)
        if (!signal || typeof signal.aborted!=='boolean' || typeof signal.addEventListener!=='function')
          throw new TypeError('Expected AbortSignal values');
      const stop=({target})=>{
        for (const signal of inputs) signal.removeEventListener('abort',stop);
        inputs.clear();
        combined.abort(target.reason);
      };
      for (const signal of inputs) {
        if (signal.aborted) { combined.abort(signal.reason);return combined.signal; }
      }
      for (const signal of inputs) signal.addEventListener('abort',stop,{once:true});
      return combined.signal;
    });
    provide(AbortSignal,'timeout',function(ms){
      const delay=Number(ms);
      if (!Number.isFinite(delay) || delay<0) throw new TypeError('Invalid timeout');
      const controller=new AbortController();
      setTimeout(()=>controller.abort(new DOMException('The operation timed out','TimeoutError')),delay);
      return controller.signal;
    });
  }
  if (typeof URL!=='undefined') provide(URL,'canParse',function(...args){
    try { new URL(...args);return true; } catch { return false; }
  });
})();
