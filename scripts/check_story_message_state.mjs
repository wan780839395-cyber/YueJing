// Executes only the application's fixed state interpreter on synthetic JSON.
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';
import assert from 'node:assert/strict';
const file=readFileSync(new URL('../Sources/ReaderDomain/StoryMessageState.swift',import.meta.url),'utf8');
const source=file.match(/static let source = #"""\r?\n([\s\S]+?)\r?\n    """#/);
assert.ok(source);
const context=Object.create(null);
const run=runInNewContext(source[1],context);
const preview=(base, ...blocks) => {
    const result=JSON.parse(run(JSON.stringify({base,blocks:blocks.map(x=>JSON.stringify(x))}),64*1024*1024));
    return {state:JSON.parse(result.state),changes:result.changes};
};
const initial={name:'丙',hp:3,bag:[1,2],gate:{key:'东'}};
const tests=[
    [[{op:'delta',path:'/hp',value:2}],x=>assert.equal(x.state.hp,5)],
    [[{op:'add',path:'/bag/-',value:4}],x=>assert.deepEqual(x.state.bag,[1,2,4])],
    [[{op:'insert',path:'/bag/0',value:null}],x=>assert.deepEqual(x.state.bag,[null,1,2])],
    [[{op:'replace',path:'/name',value:'乙'}],x=>assert.equal(x.changes[0].before,'"丙"')],
    [[{op:'remove',path:'/gate/key'}],x=>assert.deepEqual(x.state.gate,{})],
    [[{op:'add',path:'/a~0~1b',value:true}],x=>assert.equal(x.state['a~/b'],true)],
    [[{op:'add',path:'/__proto__',value:{test:true}}],x=>assert.equal(x.state.__proto__.test,true)],
    [[{op:'copy',from:'/gate',path:'/copy'},{op:'replace',path:'/copy/key',value:'北'}],x=>assert.equal(x.state.gate.key,'东')],
    [[{op:'move',from:'/gate/key',path:'/name'}],x=>assert.equal(x.state.name,'东')],
    [[{op:'test',path:'/bag',value:[1,2]}],x=>assert.equal(x.changes.length,0)],
    [{json_patch:[{op:'replace',path:'',value:{a:true}}]},x=>assert.deepEqual(x.state,{a:true})],
    [[{op:'replace',path:'/name',value:'globalThis.pwned = true'}],x=>assert.equal(x.state.name,'globalThis.pwned = true')],
];
for(const [block,check] of tests) check(preview(initial, block));
const invalid=[
    {op:'replace',path:'/absent',value:0}, {op:'delta',path:'/name',value:3},
    {op:'add',path:'/bag/9',value:1}, {op:'add',path:'/bag/01',value:1},
    {op:'move',from:'/gate',path:'/gate/key'}, {op:'copy',from:'/constructor',path:'/bag/-'},
    {op:'replace',path:'/hp'}, {op:'test',path:'/name',value:'乙'}, {op:'rm',path:'/name'},
    {op:'add',path:'/bad~3',value:true}, {op:'remove',path:''},
    {op:'add',path:'/__proto__/bad',value:1}, {op:'insert',path:'/hp',value:9},
];
for (const op of invalid) assert.throws(()=>preview(initial,[{op:'delta',path:'/hp',value:1}],[op]));
const guarded=[
    ()=>preview({id:Number.MAX_SAFE_INTEGER+1},[{op:'add',path:'/foo',value:1}]),
    ()=>preview({n:Number.MAX_SAFE_INTEGER},[{op:'delta',path:'/n',value:1}]),
    ()=>run(JSON.stringify({base:{},blocks:['[{"op":"add","path":"/x","value":1e999}]']}),512),
    ()=>run(JSON.stringify({base:{x:'秋霖'},blocks:[JSON.stringify(Array.from({length:100},(_,i)=>
        ({op:'copy',from:'',path:'/clone'+i})))]}),4096),
    ()=>run(JSON.stringify({base:{x:'秋霖'.repeat(300)},blocks:['[]']}),900),
];
for(const check of guarded) assert.throws(check);
assert.equal(initial.hp,3);
assert.equal(context.pwned,undefined);
console.log('State preview passed',tests.length+invalid.length+guarded.length,'synthetic patches. No app, model or imported scripts executed.')
