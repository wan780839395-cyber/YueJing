// Windows/Chromium smoke only. The loopback endpoint substitutes for WKURLSchemeHandler.
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {createServer} from 'node:http';
import {spawn,spawnSync} from 'node:child_process';
import {existsSync,readFileSync,writeFileSync} from 'node:fs';
import {join,resolve} from 'node:path';
import {fixture,scratch} from './fixtures/generate.mjs';
import {verify} from './fixtures/oracle.mjs';

const dir=scratch(); const {woff}=fixture('tt-glyf-hmtx');
const input=join(dir,'input.woff2'), output=join(dir,'output.ttf'); writeFileSync(input,woff);
const run=spawnSync(resolve(process.argv[2]),[input,output],{timeout:30000,cwd:dir,encoding:'utf8'});
assert.equal(run.status,0,run.stderr); const sfnt=readFileSync(output); verify(sfnt,false);
const digest=b=>createHash('sha256').update(b).digest('hex');assert.notEqual(digest(woff),digest(sfnt));
const browser=process.env.BROWSER_EXE || ['C:/Program Files/Google/Chrome/Application/chrome.exe',
  'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe'].find(existsSync);
assert(browser,'No installed Chromium configured');
const page=`<!doctype html><style>@font-face{font-family:YJFixture;src:url('/OPS/Fonts/test.woff2') format('truetype')}</style>
<script>(async()=>{try{const faces=await document.fonts.load('100px YJFixture','AB');
const c=document.createElement('canvas').getContext('2d');c.font='100px YJFixture';
await fetch('/result',{method:'POST',body:JSON.stringify({faces:faces.length,status:faces[0]?.status,width:c.measureText('AB').width})});}
catch(e){await fetch('/result',{method:'POST',body:JSON.stringify({error:e.name})});}})()</script>`;
let fetched=0,finish;const observed=new Promise(r=>{finish=r;});
const server=createServer(async(req,res)=>{
  if(req.url==='/'){res.setHeader('Content-Type','text/html');return res.end(page);}
  if(req.url==='/OPS/Fonts/test.woff2'){++fetched;res.writeHead(200,{'Content-Type':'font/ttf','Content-Length':sfnt.length,'Cache-Control':'no-store'});return res.end(sfnt);}
  if(req.url==='/result' && req.method==='POST'){let body='';for await(const part of req){body+=part;if(body.length>1024)break;}res.end();return finish(body);}
  res.writeHead(404);res.end();
});
await new Promise(r=>server.listen(0,'127.0.0.1',r));let child,timer;
try{
  child=spawn(browser,['--headless=new','--disable-gpu','--disable-background-networking','--no-first-run','--no-default-browser-check',
    `--user-data-dir=${join(dir,'profile')}`,`http://127.0.0.1:${server.address().port}/`],{stdio:'ignore'});
  const earlyExit=new Promise((_,reject)=>{child.once('error',reject);child.once('exit',code=>reject(Error(`browser exited: ${code}`)));});
  const raw=await Promise.race([observed,earlyExit,new Promise((_,reject)=>{timer=setTimeout(()=>reject(Error('browser timeout')),20000);})]);
  const result=JSON.parse(raw); assert(fetched>0); assert.equal(result.faces,1,raw);assert.equal(result.status,'loaded');
  assert(Math.abs(result.width-108)<0.1,`actual AB width: ${result.width}`);
  console.log(JSON.stringify({scope:'WINDOWS_C_ABI_AND_CHROMIUM_NOT_IOS',input:woff.length,sfnt:sfnt.length,sha256:digest(sfnt),...result}));
}finally{clearTimeout(timer);child?.kill();server.closeAllConnections();server.close();}
