// Runs only the app's fixed Quick Reply interpreter on synthetic data.
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';
import assert from 'node:assert/strict';
const file = readFileSync(new URL('../Sources/ReaderDomain/StoryQuickReplyProgram.swift', import.meta.url), 'utf8');
const source = file.match(/static let interpreterSource = #"""\r?\n([\s\S]+?)\r?\n    """#/);
assert.ok(source);
const plan = runInNewContext(source[1], Object.create(null));
const base = {user:'白', char:'青', input:'旧稿', last:'来了', lastID:7, local:{k:'3'}, global:{x:'test'}};
const preview = (script, context={}) => JSON.parse(plan(JSON.stringify({...base, ...context, script})));
const buttons=[
    ['first','东门','问路','/qr-arg road 小径 | /let key=my inner | /setvar key=flag {{arg::road}} | /return {{arg::road}}'],
    ['second','西门','问路','/return 南岸'],
    ['third','西门','占星.月','/run road="{{arg::place}}" 东门.问路 | /return "{{pipe}} / 星"'],
    ['fourth','剧本','自环','/incvar k | /run 自环'],
    ['fifth','剧本','A','/send 静止 | /run B'], ['sixth','剧本','B','/setglobalvar x old | /run A'],
    ['seventh','剧本','late','/incvar k | /unknown unavailable'],
    ['eighth','剧本','空白','/return {{arg::unknown}}'],
    ['ninth','剧本','guard','/setinput {{arg::UserName}} | /echo {{arg::_x}}'],
    ['tenth','剧本','原样','/trigger'],
].map(([id,set,label,script],i)=>({id,set,label,script,injectInput:true,disableSend:i===9}));
const deck={catalog:buttons};
const scoped={catalog: [
    {...buttons[0],scopes:[]}, {...buttons[1],scopes:['chat']},
    {...buttons[2],scopes:['character']}, {...buttons[7],scopes:['global','chat']}
]};
const tests = [
    ['/run 问路 | /setinput {{pipe}}',p=>assert.equal(p.draft,'南岸'),scoped],
    ['/run 东门.问路 | /setinput {{pipe}}',p=>assert.equal(p.draft,'小径'),scoped],
    ['/qr 0 | /setinput {{pipe}}',p=>assert.equal(p.draft,'南岸'),scoped],
    ['/qr 2',p=>assert.ok(p.unsupported),scoped],
    ['/qr-set-list global | /setinput {{pipe}}',p=>assert.deepEqual(JSON.parse(p.draft),['剧本']),scoped],
    ['/qr-set-list chat | /setinput {{pipe}}',p=>assert.deepEqual(JSON.parse(p.draft),['西门','剧本']),scoped],
    ['/qr-set-list character | /setinput {{pipe}}',p=>assert.deepEqual(JSON.parse(p.draft),['西门']),scoped],
    ['/qr-set-list all | /setinput {{pipe}}',p=>assert.deepEqual(JSON.parse(p.draft),['东门','西门','剧本']),scoped],
    ['/let key=my outer | /run 问路 | /setinput "{{pipe}}：{{var::my}}"',
        p=>{assert.equal(p.draft,'小径：outer');assert.equal(p.calls[0].id,'first');assert.deepEqual(p.updates,{flag:'小径'});},deck],
    ['/run 西门.问路 | /setinput {{pipe}}',p=>{assert.equal(p.draft,'南岸');assert.equal(p.calls[0].id,'second');},deck],
    ['/pass "岔 路" | /call place={{pipe}} 西门.占星.月 | /setinput {{pipe}}',
        p=>{assert.equal(p.draft,'岔 路 / 星');assert.deepEqual(p.calls.map(x=>x.id),['third','first']);},deck],
    ['/exec road="北 | 城" 东门.问路 | /setinput {{pipe}}',p=>assert.equal(p.draft,'北 | 城'),deck],
    ['/:东门.问路 road=桥上 | /setinput {{pipe}}',p=>assert.equal(p.draft,'桥上'),deck],
    ['/qr 1 | /setinput {{pipe}}',p=>assert.equal(p.draft,'南岸'),deck],
    ['/run 自环',p=>{assert.ok(p.unsupported);assert.deepEqual(p.updates,{});assert.deepEqual(p.calls,[]);},deck],
    ['/incvar k | /run A',p=>{assert.ok(p.unsupported);assert.deepEqual(p.globals,{});assert.deepEqual(p.messages,[]);assert.deepEqual(p.updates,{});},deck],
    ['/run 问路 | /run late',p=>{assert.equal(p.unsupported,'/unknown');assert.deepEqual(p.updates,{});},deck],
    ['/run missing',p=>assert.ok(p.unsupported),deck],
    ['/run road={{input}} 问路 | /echo {{pipe}}',p=>{assert.equal(p.alerts[0],'/trigger | {{input}}');assert.equal(p.requestReply,false);},{...deck,input:'/trigger | {{input}}'}],
    ['/run UserName={{user}} _x=hidden guard',p=>{assert.equal(p.draft,'白');assert.deepEqual(p.alerts,['']);},deck],
    ['/qr-list 西门 | /setinput {{pipe}}',p=>assert.deepEqual(JSON.parse(p.draft),['问路','占星.月']),deck],
    ['/qr-set-list | /setinput {{pipe}}',p=>assert.deepEqual(JSON.parse(p.draft),['东门','西门','剧本']),deck],
    ['/run 原样',p=>{assert.equal(p.draft,'/trigger');assert.equal(p.requestReply,false);},deck],
    ['/qr 9',p=>{assert.equal(p.draft,'旧稿 /trigger');assert.equal(p.requestReply,false);},deck],
    ['/run road=东 问路 | /run road=西 问路 | /setinput {{pipe}}',p=>{assert.equal(p.draft,'西');assert.equal(p.calls.length,2);},deck],
    ['/run 问路', p=>{assert.ok(p.unsupported);assert.deepEqual(p.updates,{});},{...deck,id:'first'}],
    ['/qr 45',p=>assert.ok(p.unsupported),deck],
    ['/getvar k | /if left={{pipe}} right=2 rule=gt else={: /setinput 天黑 :} {: /incvar k | /setinput "{{user}}提灯 | {{getvar::k}}" :}',
        p=>{ assert.deepEqual(p.updates,{k:'4'}); assert.equal(p.draft,'白提灯 | 4'); }],
    ['/if left=k rule=lte right=1 else="/setinput 天亮" "/setinput 天黑"', p=>assert.equal(p.draft, '天亮')],
    ['/getglobalvar x | /setvar key="two words" | /setinput {{getvar::two words}}',
        p=>{assert.equal(p.draft,'test'); assert.deepEqual(p.updates,{'two words':'test'});}],
    ['/setvar key=方向 北 | /setvar key=方向 正东\n/setvar 地点 North Gate\n出发',
        p=>{assert.deepEqual(p.updates,{'方向':'正东','地点':'North Gate'}); assert.equal(p.draft,'出发');}],
    ['/getvar k | /if left=k right=3 rule=eq {: /if left=1 right=2 rule=lt {: /sendas name="陈 乙" "{{char}} 走来" | /trigger :} :}',
        p=>{assert.deepEqual(p.messages,[{name:'陈 乙',text:'青 走来',kind:'assistant'}]); assert.equal(p.requestReply,true);}],
    ['/let key=skill "独行" | /var skill | /setinput {{pipe}}',p=>{assert.deepEqual(p.updates,{}); assert.equal(p.draft,'独行');}],
    ['/setvar key=foo x | /send 前段 | /unknown ignored',p=>{assert.deepEqual(p.updates,{}); assert.deepEqual(p.messages,[]); assert.equal(p.unsupported,'/unknown');}],
    ['/setglobalvar key=a 1 | /addglobalvar key=a 4 | /decglobalvar a',p=>{assert.deepEqual(p.updates,{}); assert.deepEqual(p.globals,{a:'4'});}],
    ['/setinput {{lastMessageID}}：{{lastMessage}} | /appendinput 。',p=>assert.equal(p.draft,'7：来了。')],
    ['/send {{user}} | /narrator 风平 | /comment 私注', p=>assert.deepEqual(p.messages.map(r=>r.kind),['user','narrator','system'])],
    ['/setinput "\\u5317 | 岸"',p=>assert.equal(p.draft,'北 | 岸')],
    ['/setinput north\\|east', p=>assert.equal(p.draft,'north|east')],
    ['/pass {{getvar::bad}} | /setinput {{pipe}}',p=>{assert.equal(p.draft,'/trigger | /setvar key=a x'); assert.deepEqual(p.updates,{}); assert.equal(p.requestReply,false);},{local:{bad:'/trigger | /setvar key=a x'}}],
    ['/setinput {{input}}',p=>{assert.equal(p.draft,'{{user}} | /trigger'); assert.equal(p.requestReply,false);},{input:'{{user}} | /trigger'}],
    ['/setvar key=k lost | /if left=1 right=2 rule=unsupported {: /trigger :}',p=>{assert.deepEqual(p.updates,{}); assert.equal(p.unsupported,'/if');}],
    ['/setinput "unfinished', p=>assert.ok(p.unsupported)],
    ['/incvar k',p=>{assert.equal(p.draft,'/incvar k'); assert.deepEqual(p.updates,{});},{disableSend:true}],
    ['{{user}}来访',p=>assert.equal(p.draft,'白来访 旧稿'),{injectInput:true,placeBeforeInput:true}],
    ['再看',p=>{assert.equal(p.draft,'旧稿 再看'); assert.equal(p.requestReply,true);},{injectInput:true}],
    ['/getvar k | /echo {{pipe}}',p=>assert.deepEqual(p.alerts,['3'])],
    ['/setvar key=__proto__ "data" | /setinput {{getvar::__proto__}}',p=>assert.equal(p.draft,'data')],
    ['/setvar key=bag index=0 蓝 | /getvar index=0 bag | /setinput {{pipe}}',
        p=>{assert.equal(p.updates.bag,'["蓝","北"]');assert.equal(p.draft,'蓝');},{local:{bag:'["旧","北"]'}}],
    ['/setvar key=bag index=0 as=int 17 | /setvar key=bag index=1 as=bool on | /addvar key=bag 新',
        p=>assert.deepEqual(JSON.parse(p.updates.bag),[17,true,'新'])],
    ['/setglobalvar key=bag index=stone as=list [1,2] | /getglobalvar key=bag index=stone | /echo {{pipe}}',
        p=>{assert.deepEqual(JSON.parse(p.globals.bag),{stone:[1,2]});assert.deepEqual(p.alerts,['[1,2]']);}],
    ['/setchatvar name=bag index=__proto__ as=dict {"a":2} | /getchatvar index=__proto__ bag | /setinput {{pipe}}',
        p=>{assert.equal(p.updates.bag,'{"__proto__":{"a":2}}');assert.equal(p.draft,'{"a":2}');}],
    ['/let key=t index=word 远 | /var key=t index=word | /setvar key=out {{pipe}}',
        p=>assert.deepEqual(p.updates,{out:'远'})],
    ['/setvar key=x 1 | /setvar key=score {{random::1::2}}',p=>{assert.ok(p.unsupported);assert.deepEqual(p.updates,{});}],
    ['/setvar key=x 1 | /setvar key=score {{foo}}',p=>{assert.ok(p.unsupported);assert.deepEqual(p.updates,{});}],
    ['/setvar key=x 1 | /setvar key=bag mystery=true x',p=>{assert.ok(p.unsupported);assert.deepEqual(p.updates,{});}],
    ['/setvar key=x 1 | /setvar key=bag index=1 blue',p=>{assert.ok(p.unsupported);assert.deepEqual(p.updates,{});},{local:{bag:'a scalar'}}],
    ['/setvar key=x 1 | /setvar key=bag index=999999999 as=float 1.5',p=>{assert.ok(p.unsupported);assert.deepEqual(p.updates,{});}],
    ['/setvar key=x 1 | /setvar key=bag index=0 as=list nope',p=>{assert.ok(p.unsupported);assert.deepEqual(p.updates,{});}],
    ['/setvar key=x 1 | /setvar key=y {{getvar::{{getvar::k}}}}',p=>{assert.ok(p.unsupported);assert.deepEqual(p.updates,{});}],
    ['/setvar key=x {{input}}',p=>{assert.equal(p.updates.x,'{{foo}} | /trigger');assert.equal(p.requestReply,false);},{input:'{{foo}} | /trigger'}],
];
for (const [script, check, options] of tests) {
    const result = preview(script, options);
    try { check(result); } catch (error) { console.error('Failed synthetic case:',script, result); throw error; }
}
console.log('Quick Reply interpreter passed',tests.length,'synthetic cases. Node JS only; no application or network execution.');
