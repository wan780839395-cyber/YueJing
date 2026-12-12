// The host is YueJing's production runtime. Every test wrapper, module and
// compressed member below is synthetic. No file selected by a user is read.
import {readFileSync} from 'node:fs';
import assert from 'node:assert/strict';
import test from 'node:test';
import vm from 'node:vm';
import {gzipSync,gunzipSync} from 'node:zlib';

const swift=name=>readFileSync(new URL('../App/Story/'+name+'.swift',import.meta.url),'utf8');
const code=swift('StoryTavernBrowserRuntime').split('static let javascript = #"""')[1].split('"""#')[0];
const install=new vm.Script(code,{importModuleDynamically:vm.constants.USE_MAIN_CONTEXT_DEFAULT_LOADER});
const member=gzipSync('parent.loaded.push([getScriptId(),frameElement.dataset.scriptId]);').toString('base64');
const wrapper=[
    'const bytes=Uint8Array.from(atob("'+member+'"),s=>s.charCodeAt(0));',
    '(async function(){const d=new DecompressionStream("gzip"), w=d.writable.getWriter();',
    'const text=new Response(d.readable).text();',
    'await w.write(bytes.slice(0,2));await w.write(bytes.slice(2));await w.close();',
    '(0,eval)(await text);})();'
].join('\n');
const inline=(scope,id,token)=>({scope,id,helper:{id:'author-'+id},source:wrapper,gzipToken:token,disabled:false});

function page({tasks=[],items=[],native=false,manual=false,answer}={}) {
    const mounted=[],probes=[],requests=[];
    const ctx={chat:[],event_types:{},eventSource:{async emit(){}},extensionSettings:{}};
    const box={SillyTavern:{getContext:()=>ctx},TavernHelper:{getVariables:()=>({})},loaded:[],
        __stScriptModule:{},__stEventSource:ctx.eventSource,URL,document:{
            body:{appendChild(el){mounted.push(el);}},
            createElement(tag) {
                assert.equal(tag,'iframe');
                const el={dataset:{},style:{},setAttribute(k,v){this[k]=v;},remove(){this.removed=true;}};
                const child={frameElement:el,document:{body:{style:{}}},parent:box,
                    Uint8Array,Response,ReadableStream,WritableStream,atob,btoa};
                if(native)child.DecompressionStream=DecompressionStream;
                child.window=child;
                vm.createContext(child);
                child.Function=vm.runInContext('Function',child);
                el.contentWindow=child;
                return el;
            }
        }};
    box.window=box;
    install.runInNewContext(box);
    const runtime=box.__yjInstall({manual,automatic:!manual},tasks,items,post=>probes.push(post),async request=>{
        assert.equal(request.type,'inflateHelper');
        requests.push(request);
        if(answer)return await answer(request);
        assert.equal(request.payload,member);
        return {data:gunzipSync(Buffer.from(member,'base64')).toString('base64')};
    });
    return {box,requests,probes,runtime,mounted};
}
test('card, plugin and preset wrappers keep separate scope, run once and use only their own payload',async()=>{
    const items=[inline('global','same','plugin-token'),inline('card','card-script::same','card-token')];
    const tasks=[{id:'same',scope:'preset',helper:{id:'preset'},commands:'<<taskjs>>'+wrapper+'<</taskjs>>',autoRuns:true}];
    const p=page({items,tasks});
    await p.runtime.boot();
    await p.runtime.boot();
    assert.equal(p.requests.length,3);
    assert.deepEqual(p.requests.map(r=>[r.scope,r.taskID,r.gzipToken]),[
        ['global','same','plugin-token'],['card','card-script::same','card-token'],['preset','same',undefined]]);
    assert.equal(p.requests.some(r=>'source' in r || 'commands' in r || 'helper' in r),false);
    assert.deepEqual(p.box.loaded.map(([id,owner])=>[id,owner]),[
        ['author-same','author-same'],['author-card-script::same','author-card-script::same'],['preset','preset']]);
    assert.equal(p.box.DecompressionStream,undefined);
});
test('manual standalone entry has no commands or source in the descriptor',async()=>{
    const item=inline('global','one','single');
    delete item.source;
    const p=page({items:[item],manual:true});
    await p.runtime.execute({...p.runtime.selectedItem('one'),manual:true},wrapper);
    assert.equal(p.requests[0].gzipToken,'single');
    assert.equal(p.box.loaded.length,1);
});
test('native gzip stays in the child and does not request a fallback',async()=>{
    const p=page({native:true,items:[inline('card','one','local')]});
    await p.runtime.boot();
    assert.equal(p.requests.length,0);
    assert.equal(p.box.loaded.length,1);
    assert.equal(p.probes.find(r=>r.type==='helperProbe').fallback,false);
});
test('no grant or disabled owner fails before submission; rejected replies are not evaluated',async()=>{
    const p=page({answer:()=>null});
    const item=inline('card','one','token');
    await p.runtime.execute({...item,gzipToken:undefined},wrapper);
    await p.runtime.execute({...item,disabled:true},wrapper);
    assert.equal(p.requests.length,0);
    await assert.rejects(p.runtime.execute(item,wrapper));
    assert.equal(p.requests.length,1);
    assert.equal(p.box.loaded.length,0);
    assert.ok(p.mounted.every(el=>el.removed));
});
test('a frame retired during inflation cannot consume the late reply',async()=>{
    const pending=Promise.withResolvers(),sent=Promise.withResolvers();
    const p=page({answer:()=>{sent.resolve();return pending.promise;}});
    const item=inline('global','one','original');
    const work=p.runtime.execute(item,wrapper);
    await sent.promise;
    await p.runtime.execute(item,'void frameElement;');
    pending.resolve({data:gunzipSync(Buffer.from(member,'base64')).toString('base64')});
    await assert.rejects(work);
    assert.equal(p.box.loaded.length,0);
    assert.ok(p.mounted[0].removed);
});
test('an ES module uses only import even with an inline fallback-looking source',async()=>{
    const moduleURL='data:text/javascript,'+encodeURIComponent('export function before(chat){chat[0].mes+="!";}');
    const p=page({items:[{...inline('global','bundle','unused'),moduleURL,manifest:{interceptor:'before'}}]});
    await p.runtime.boot();
    const output=await p.runtime.prepareRequest({messages:[{role:'user',content:'ok'}]});
    assert.equal(output.messages[0].content,'ok!');
    assert.equal(p.mounted.length,0);
    assert.equal(p.requests.length,0);
    assert.equal(p.box.loaded.length,0);
});
test('native admission checks page lifetime and current owner around off-main work; HTML tools have no bridge',()=>{
    const gate=swift('StoryHelperGzipPage');
    assert.equal(gate.match(/await permits\(entry, service: service\)/g).length,2);
    assert.match(gate,/entries\[token\] != nil, current\(\)/);
    assert.match(gate,/nonisolated static func decode/);
    assert.match(gate,/matchesEnabledHelper\(/);
    assert.doesNotMatch(gate,/enabledPlugins\(|loadAll\(/);
    assert.match(gate,/mounted\.task\.commands\.utf8\.elementsEqual/);
    assert.match(gate,/preset == mounted\.preset/);
    const taskGate=swift('StoryTavernBrowserRuntime').split('static func unpackHelper(')[1].split('static func recordHelperProbe')[0];
    assert.equal(taskGate.match(/await allowed\(task\)/g).length,2);
    assert.match(taskGate,/service\.store\.storyPreset\(id: presetID\)/);
    assert.match(taskGate,/live\.autoRunsInBrowser/);
    assert.match(gate,/installationIDs/);
    for(const name of ['StoryPersistentWebHost','StoryGameplayEnhancementSheets']) {
        const source=swift(name);
        for(const method of ['reset','register','unpack']) assert.ok(source.includes('helperGzipPage.'+method+'('));
    }
    assert.doesNotMatch(swift('StoryOfflineBuilderHost'),/inflateHelper|StoryHelperGzipPage|WKScriptMessageHandler/);
});
