// Run only the generated local probe in a disposable browser. A real worker
// does not share Chromium's virtual clock. Wait for the page's own completion
// event over child pipes, without exposing a debugging port or user profile.
import {spawn} from 'node:child_process';
import {readFileSync,readdirSync} from 'node:fs';
import {join} from 'node:path';
import {once} from 'node:events';

const [, , browser, root]=process.argv;
// file: has an opaque origin. Supply these fixed files from memory so a
// Blob document has the same origin as its parent without disabling CORS.
const page='https://localhost/';
const assets=new Map([[page,readFileSync(join(root,'test.html'))]]);
for(const file of readdirSync(root)) {
  if(/^fixture-\d+\.js$/.test(file))assets.set(page+file,readFileSync(join(root,file)));
}
const child=spawn(browser,['--headless=new','--no-default-browser-check','--no-first-run',
  '--disable-sync','--disable-extensions','--disable-background-networking','--disable-component-update',
  '--disable-default-apps','--disable-domain-reliability','--disable-crash-reporter','--disable-breakpad',
  '--host-resolver-rules=MAP * ~NOTFOUND','--disable-gpu','--user-data-dir='+join(root,'profile'),
  '--remote-debugging-pipe','about:blank'],{
    windowsHide:true,stdio:['ignore','ignore','ignore','pipe','pipe']
  });
let id=0,buffer='',externalRequests=0;
const waits=new Map();
function send(method,params={},sessionId) {
  const message={id:++id,method,params,sessionId};
  return new Promise((resolve,reject)=>{
    waits.set(message.id,{resolve,reject});
    child.stdio[3].write(JSON.stringify(message)+'\0');
  });
}
const exit=once(child,'exit');
child.on('exit',()=>{for(const request of waits.values())request.reject(Error('Browser closed early'));});
child.stdio[4].setEncoding('utf8');
child.stdio[4].on('data',text=>{
  buffer+=text;
  for(let end;(end=buffer.indexOf('\0'))>=0;) {
    const message=JSON.parse(buffer.slice(0,end));
    buffer=buffer.slice(end+1);
    if(message.method==='Fetch.requestPaused') {
      const {requestId,request:{url}}=message.params;
      const file=assets.get(url);
      if(!file && !url.startsWith(page))externalRequests++;
      const mime=url===page?'text/html':'application/javascript';
      send('Fetch.fulfillRequest',{requestId,responseCode:file?200:404,
        responseHeaders:[{name:'Content-Type',value:mime+'; charset=utf-8'}],
        body:file?.toString('base64') ?? ''},message.sessionId).catch(error=>{
          if(child.exitCode===null)console.error(error.message);
        });
      continue;
    }
    const request=waits.get(message.id);
    if(!request)continue;
    waits.delete(message.id);
    if(message.error)request.reject(Error(message.error.message));else request.resolve(message.result);
  }
});
let latest=null;
const watchdog=setTimeout(()=>{
  console.error('Timed out before the local probe settled',latest);
  child.kill();
  process.exitCode=1;
},45000);
try {
  const {targetId}=await send('Target.createTarget',{url:'about:blank'});
  const {sessionId}=await send('Target.attachToTarget',{targetId,flatten:true});
  await send('Fetch.enable',{patterns:[{urlPattern:'https://*'},{urlPattern:'http://*'}]},sessionId);
  const nav=await send('Page.navigate',{url:page},sessionId);
  if(nav.errorText)throw Error(nav.errorText);
  while(child.exitCode===null) {
    await new Promise(resolve=>setTimeout(resolve,50));
    const data=await send('Runtime.evaluate',{expression:'window.__probe',returnByValue:true},sessionId);
    latest=data.result?.value;
    if(latest?.done || latest?.error || latest?.uncaught?.length) {
      console.log(JSON.stringify({...latest,externalRequests}));
      break;
    }
  }
} finally {
  if(child.exitCode===null && !child.killed)await send('Browser.close').catch(()=>{});
  await exit;
  clearTimeout(watchdog);
}
