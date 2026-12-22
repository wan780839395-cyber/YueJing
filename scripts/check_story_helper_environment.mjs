// Only the project's fixed WebKit probe is evaluated. In-memory workers,
// storage operations and timers do not touch a browser, user file or network.
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';

const swift=readFileSync(new URL('../App/Story/StoryHelperEnvironmentProbe.swift',import.meta.url),'utf8');
const test=swift.split('static let script = #"""')[1].split('"""#')[0];
const stop=swift.match(/"(const test=globalThis\.__yjHelperTest; [^"]+)"/)[1];
const execute=new vm.Script('(async function(id){\n'+test+'\n})');
const cancel=new vm.Script('(function(id){'+stop+'})');
const id='00000000-0000-4000-8000-000000000001';
const tick=()=>new Promise(resolve=>setImmediate(resolve));
let total=0;
function verify(value,note){assert.ok(value,note);total++;}

function launch(mode='ok') {
  const log=[], timers=new Map();
  let sequence=0,lateOpen,lateRead,lateDelete,entry,child;
  const db={
    close(){log.push('close');},
    createObjectStore(key){assert.equal(key,'sample');log.push('create');},
    transaction(key,kind){
      assert.equal(key,'sample');
      assert.ok(['readonly','readwrite'].includes(kind));
      log.push(kind);
      const tx={
        abort(){log.push('abort');queueMicrotask(()=>tx.onabort());},
        objectStore(name){
          assert.equal(name,key);
          return {
            put(value,key){
              assert.equal(kind,'readwrite');assert.equal(key,'key');assert.equal(value,'fixed-value');
              log.push('put');entry=value;
              if(mode==='writeFailure')queueMicrotask(()=>tx.onabort());
              else if(mode!=='slowWrite')queueMicrotask(()=>tx.oncomplete());
            },
            get(key){
              assert.equal(kind,'readonly');assert.equal(key,'key');
              log.push('get');
              const read={result:mode==='wrongRead'?'wrong':entry};
              lateRead=()=>{read.onsuccess();tx.oncomplete();};
              if(mode!=='slowRead')queueMicrotask(lateRead);
              return read;
            }
          };
        }
      };
      return tx;
    }
  };
  const indexedDB={
    open(name,version){
      assert.equal(name,'yj-local-check-'+id);assert.equal(version,1);log.push('open');
      if(mode==='denied')throw new Error('storage blocked');
      let aborted=false;
      const request={result:db,transaction:{abort(){aborted=true;log.push('abortUpgrade');}}};
      lateOpen=()=>{
        if(mode!=='collision')request.onupgradeneeded({oldVersion:mode==='existingUpgrade'?2:0});
        if(aborted)request.onerror();else request.onsuccess();
      };
      if(mode!=='slowOpen')queueMicrotask(lateOpen);
      return request;
    },
    deleteDatabase(name) {
      assert.equal(name,'yj-local-check-'+id);
      assert.ok(log.includes('create')&&log.includes('close'));
      log.push('delete');
      const request={};
      lateDelete=()=>{if(mode==='deleteFailure')request.onerror();else request.onsuccess();};
      if(mode!=='blockedDelete')queueMicrotask(lateDelete);
      return request;
    }
  };
  class Worker {
    constructor(url){
      assert.equal(url,'blob:probe');
      if(mode==='blockedWorker')throw new Error('no worker');
      child.postMessage=data=>this.onmessage({data:mode==='wrongEcho'?'unexpected':data});
    }
    postMessage(data) {
      assert.equal(data,'probe');log.push('echo');
      if(mode!=='silentWorker')queueMicrotask(()=>child.onmessage({data}));
    }
    terminate(){log.push('terminate');if(mode==='cleanupWorker')throw new Error('worker');}
  }
  const world=vm.createContext({
    Blob:class {constructor([code]){this.code=code;}},
    URL:{
      createObjectURL(blob){
        child={};
        new vm.Script(blob.code).runInNewContext({self:child});
        return 'blob:probe';
      },
      revokeObjectURL(url){assert.equal(url,'blob:probe');log.push('revoke');}
    },
    setTimeout(fn){timers.set(++sequence,fn);return sequence;},
    clearTimeout(handle){timers.delete(handle);},
    ...(mode==='unavailable'?{}:{Worker,indexedDB,crypto:{subtle:{async digest(algorithm,bytes){
      assert.equal(algorithm,'SHA-256');
      assert.deepEqual(Array.from(bytes),[97,98,99]);
      if(mode==='silentCrypto')return new Promise(()=>{});
      const digest=createHash('sha256').update(bytes).digest();
      if(mode==='wrongCrypto')digest[0]^=1;
      return digest;
    }}}})
  });
  const pending=execute.runInContext(world)(id).then(JSON.parse);
  const stopNow=cancel.runInContext(world);
  return {log,pending,cancel:token=>stopNow(token??id),world,
    fire(){const [index,fn]=timers.entries().next().value;timers.delete(index);fn();},
    resumeOpen:()=>lateOpen(),resumeRead:()=>lateRead(),resumeDelete:()=>lateDelete()};
}

const ok=launch();
const good=await ok.pending;
verify(good.worker==='ok'&&good.crypto==='ok'&&good.database==='ok'&&good.end==='ok','three actual comparisons');
verify(good.workerCleanup==='done'&&good.databaseCleanup==='done'&&!ok.world.__yjHelperTest,'resources released on success');
verify(ok.log.filter(x=>!['echo','terminate','revoke'].includes(x)).join()==='open,create,readwrite,put,readonly,get,close,delete',
  'separate committed write and read transactions before close/delete');
const missing=await launch('unavailable').pending;
verify(missing.worker==='unavailable'&&missing.database==='unavailable'&&missing.crypto==='unavailable'&&
  missing.databaseCleanup==='none'&&missing.workerCleanup==='none','absent APIs cannot report a pass');
for(const mode of ['collision','existingUpgrade','denied']){
  const attempt=launch(mode), result=await attempt.pending;
  verify(result.database==='failed'&&result.databaseCleanup==='none'&&
    !attempt.log.some(x=>['get','put','create','delete'].includes(x)),'no existing database access: '+mode);
}
for(const [mode,key] of [['wrongEcho','worker'],['wrongRead','database'],['wrongCrypto','crypto'],
  ['writeFailure','database'],['blockedWorker','worker'],['deleteFailure','databaseCleanup'],['cleanupWorker','workerCleanup']]){
  const attempt=launch(mode), result=await attempt.pending;
  verify(result[key]==='failed'&&attempt.log.includes('revoke')&&attempt.log.includes('delete'),'failure cleanup: '+mode);
}
for(const mode of ['slowRead','slowWrite']){
  const attempt=launch(mode);await tick();
  attempt.cancel('another-request');
  assert.ok(attempt.world.__yjHelperTest && !attempt.log.includes('delete'));
  attempt.cancel();attempt.cancel();
  const result=await attempt.pending;
  if(mode==='slowRead')attempt.resumeRead();
  verify(result.end==='cancelled'&&result.database==='cancelled'&&result.databaseCleanup==='done'&&
    attempt.log.includes('abort')&&attempt.log.filter(x=>x==='delete').length===1,'cancel only this request: '+mode);
}
const late=launch('slowOpen');await tick();
late.cancel();late.resumeOpen();
verify((await late.pending).end==='cancelled'&&late.log.includes('abortUpgrade')&&!late.log.includes('create'),
  'a delayed open cannot create storage after cancellation');
const instant=launch('silentWorker');instant.cancel();
const aborted=await instant.pending;
verify(aborted.end==='cancelled'&&aborted.worker==='cancelled'&&aborted.workerCleanup==='done'&&
  aborted.databaseCleanup==='none'&&instant.log.includes('terminate')&&instant.log.includes('revoke')&&
  !instant.log.includes('create'),'immediate cancellation releases the worker before its first reply');
const abandoned=launch('slowOpen');await tick();abandoned.cancel();abandoned.fire();
const abandonedResult=await abandoned.pending;abandoned.resumeOpen();
verify(abandonedResult.end==='cancelled'&&abandonedResult.databaseCleanup==='unknown'&&
  abandoned.log.includes('abortUpgrade')&&!abandoned.log.includes('create')&&!abandoned.log.includes('delete'),
  'after the cleanup grace period a delayed open still cannot create or delete a database');
for(const [mode,key] of [['silentWorker','worker'],['silentCrypto','crypto']]){
  const attempt=launch(mode);await tick();attempt.fire();const result=await attempt.pending;
  verify(result.end==='timeout'&&result[key]==='timeout'&&result.workerCleanup==='done'&&result.databaseCleanup==='done',
    'unresponsive operation does not report success: '+mode);
}
const blocked=launch('blockedDelete');await tick();blocked.fire();blocked.fire();
const incomplete=await blocked.pending;blocked.resumeDelete();
verify(incomplete.database==='ok'&&incomplete.databaseCleanup==='unknown'&&incomplete.end==='timeout',
  'the probe reports an unconfirmed cleanup separately from a successful read');
console.log('OFFLINE_HELPER_ENVIRONMENT synthetic checks='+total+' native=0 network=0');
