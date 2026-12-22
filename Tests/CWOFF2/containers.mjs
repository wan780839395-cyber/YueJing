// Black-box tests of the C ABI CLI. Consume only the local synthetic fixture.
import {fixture,scratch} from './fixtures/generate.mjs';
import {brotliCompressSync as pack,brotliDecompressSync as unpack,constants} from 'node:zlib';
import {spawnSync} from 'node:child_process';
import {existsSync,readFileSync,writeFileSync} from 'node:fs';
import {join,resolve} from 'node:path';
import assert from 'node:assert/strict';
const dir=scratch(),exe=resolve(process.argv[2]);
const cap=8*1024*1024;
const {woff}=fixture('tt-glyf-hmtx');
function split(b) {
  let p=48, dataOff=0; const rows=[];
  function number(){let n=0,v;do{v=b[p++];n=n*128+(v&127);}while(v&128);return n;}
  for(let i=0;i<b.readUInt16BE(12);i++){
    const at=p,flags=b[p++],tag=flags&63; assert.notEqual(tag,63);
    const orig=number(),trans=([10,11].includes(tag)?flags>>6===0:flags>>6!==0);
    const lenAt=p,len=trans?number():orig; rows.push({tag,at,lenAt,len,end:p,dataOff});dataOff+=len;
  }
  return {rows,dir:b.subarray(48,p),raw:unpack(b.subarray(p,p+b.readUInt32BE(20))),stream:b.subarray(p,p+b.readUInt32BE(20))};
}
const f=split(woff),glyf=f.rows.find(r=>r.tag===10),loca=f.rows.find(r=>r.tag===11);
function rebuild(b,d,s){const h=Buffer.from(b.subarray(0,48));h.writeUInt32BE(48+d.length+s.length,8);h.writeUInt32BE(s.length,20);return Buffer.concat([h,d,s]);}
function varint(n){let a=[n%128];while((n=Math.floor(n/128))>0)a.unshift(128+n%128);return Buffer.from(a);}
function withStream(s){return rebuild(woff,f.dir,s);}
function changeTag(row,id){const b=Buffer.from(woff);b[row.at]=(b[row.at]&192)|id;return b;}
function modifyRaw(update){const raw=Buffer.from(f.raw);update(raw);return withStream(pack(raw));}
const cases=[
 ['duplicate tag',()=>changeTag(f.rows[1],f.rows[0].tag),11],
 ['missing paired outline',()=>changeTag(loca,58),11],
 ['invalid base128',()=>{const b=Buffer.from(woff);b[glyf.lenAt]=128;return b;},11],
 ['transformed cap plus one',()=>rebuild(woff,Buffer.concat([woff.subarray(48,glyf.lenAt),varint(cap+1),woff.subarray(glyf.end,48+f.dir.length)]),f.stream),13],
 ['nonempty transformed loca',()=>{const b=Buffer.from(woff);b[loca.lenAt]=1;return b;},11],
 ['truncated Brotli',()=>withStream(f.stream.subarray(0,-1)),11],
 ['trailing Brotli',()=>withStream(Buffer.concat([f.stream,Buffer.from([0])])),11],
 ['transformed bytes short',()=>withStream(pack(f.raw.subarray(0,-1))),11],
 ['transformed bytes long',()=>withStream(pack(Buffer.concat([f.raw,Buffer.from([0])]))),11],
 ['unknown glyf header version',()=>modifyRaw(b=>b.writeUInt16BE(1,glyf.dataOff)),11],
 ['unknown loca format',()=>modifyRaw(b=>b.writeUInt16BE(2,glyf.dataOff+6)),11],
 ['metadata range',()=>{const b=Buffer.from(woff);b.writeUInt32BE(48,28);b.writeUInt32BE(1,32);b.writeUInt32BE(1,36);return b;},11],
 ['maxp glyph count mismatch',()=>modifyRaw(b=>b.writeUInt16BE(2,f.rows.find(r=>r.tag===4).dataOff+4)),11],
 ['head index format mismatch',()=>modifyRaw(b=>b.writeUInt16BE(1,f.rows.find(r=>r.tag===1).dataOff+50)),11],
];
// Add a harmless opaque table. A deterministic nonuniform prefix keeps the
// control comfortably within the original compressed-input budget as well.
let opaque;
function exactOutput(){const b=fixture('tt-null').woff, s=split(b);
  opaque=Buffer.alloc(cap-b.readUInt32BE(16)-16);let state=1;
  for(let i=0;i<opaque.length/8;i++){state=(Math.imul(state,1664525)+1013904223)>>>0;opaque[i]=state>>>24;}
  const d=Buffer.concat([s.dir,Buffer.from([63]),Buffer.from('YJts'),varint(opaque.length)]);
  const compressed=pack(Buffer.concat([s.raw,opaque]),{params:{[constants.BROTLI_PARAM_LGWIN]:15,[constants.BROTLI_PARAM_QUALITY]:3}});
  const result=rebuild(b,d,compressed);result.writeUInt16BE(s.rows.length+1,12);result.writeUInt32BE(cap,16);return result;
}
cases.push(['8 MiB actual SFNT',exactOutput,0],['original output cap plus one',()=>{const b=Buffer.from(woff);b.writeUInt32BE(cap+1,16);return b;},13]);
console.log(dir); let passed=0;
for(const [i,[name,make,code]] of cases.entries()) {try {
  const input=`${i}.woff2`,output=`${i}.sfnt`;writeFileSync(join(dir,input),make(),{flag:'wx'});
  const r=spawnSync(exe,[input,output],{cwd:dir,timeout:30000,encoding:'utf8'});
  writeFileSync(join(dir,`${i}.log`),[r.stdout,r.stderr,r.error?.message].filter(Boolean).join('\n'));
  assert.equal(r.status,code,r.stderr);assert.equal(existsSync(join(dir,output)),!code);
  if(!code){const font=readFileSync(join(dir,output)); assert.equal(font.length,cap);
    let found=false;for(let j=0;j<font.readUInt16BE(4);j++){const p=12+j*16;if(font.toString('ascii',p,p+4)==='YJts'){
      const off=font.readUInt32BE(p+8),len=font.readUInt32BE(p+12);assert(font.subarray(off,off+len).equals(opaque));found=true;}}
    assert(found);}
  console.log(`PASS ${name}`);passed++;
} catch(e){console.error(`FAIL ${name}`,e.message);process.exitCode=1;}}
console.log(`${passed}/${cases.length} passed`);
