// Run the pure function embedded in ReaderDomain. No imported script is run.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { performance } from 'node:perf_hooks';
const source = readFileSync(new URL('../Sources/ReaderDomain/StorySceneRecorder.swift', import.meta.url), 'utf8');
const match = source.match(/static let program = #"""\r?\n([\s\S]+?)\r?\n"""#/);
assert(match);
const recorder = vm.runInNewContext(match[1], Object.create(null), {codeGeneration: {strings:false, wasm:false}});
const hero = {id:'00000000-0000-0000-0000-000000000001',name:'陆欢',aliases:['阿欢']};
const friend = {id:'00000000-0000-0000-0000-000000000002',name:'林月',aliases:['小月']};
let checks = 0;
function check(observed, expected, label) { assert.deepEqual(observed,expected,label); ++checks; }
const sample = (text,options={}) => {
    const input = {parts:[{text}],raw:'',tags:['summary','scene','场记'],names:[hero,friend],excluded:[],
        labels:{},paths:{},summaries:true,narration:true,vars:{},calendar:{day:24,month:30,year:365},...options};
    return JSON.parse(recorder(JSON.stringify(input)));
};
const note = '<summary>\n- 【时空与在场】：三月初六午后/小雨，青云宗·落霞峰，陆欢、林月。\n- 【本轮事件链】：重逢，一起下山。\n- 【当前状态快照】：林月：发色：白发，身穿青衫；陆欢：情绪：欣慰。\n- 【定格与伏笔】：并肩下山；伏笔：未读信。\n</summary>';
// A prose roster may include a crowd, an aside or a title. Keep the
// evidence for the enabled people analysis instead of minting local IDs.
const review = {reviewCast:true};
const arrivals = sample('<summary>时空与在场：晨间，旧埠，在场人物为陆欢（玩家）、撑篙客、桥头的林月，以及码头等船的旅人（前客已离开）。</summary>',review);
check(arrivals.present,['陆欢']);
check(arrivals.changes.map(p=>p.name),['陆欢']);
check(arrivals.castHints,['撑篙客','桥头的林月','以及码头等船的旅人（前客已离开）']);
const revealed = sample('<summary>在场角色：程雪（撑篙客）、林月</summary>',review);
check(revealed.castHints,['程雪（撑篙客）']);
check(revealed.changes.map(p=>p.name),['林月']);
const authored = sample('<scene>{"present":["程雪"],"people":[{"name":"程雪","age":24}]}</scene>',review);
check(authored.changes.map(p=>[p.name,p.fields.age,p.fields.presence]),[['程雪','24','present']]);
check(authored.castHints,undefined);
const owned = sample('<summary>在场人物：同行人群</summary>',{...review,vars:{scene:'{"present":["船娘"]}'}});
check(owned.changes.map(p=>p.name),['船娘']);
check(owned.castHints,undefined);
const undisclosed = sample('<scene>{"people":[{"name":"旧东家","hidden":true}],"present":["旅客（旧东家）","小月"]}</scene>',review);
check(undisclosed.castHints,undefined);
check(undisclosed.changes.map(p=>p.name),['小月']);
const cat = sample('林月下山了。\n'+note);
check(cat.tags,['summary']);
check(cat.present,['陆欢','林月']);
check(cat.location,'青云宗·落霞峰');
check(cat.time,'三月初六午后');
check(cat.weather,'小雨');
check(cat.closing,'并肩下山');
check(cat.summary,'重逢，一起下山。');
check(cat.paragraphs,['林月下山了。']);
check(cat.changes.some(e=>e.name==='林月' && e.outfit==='青衫' && e.fields.hairColor==='白发'),true);
check(sample('下山',{raw:note}).location,cat.location);
check(sample('下山',{raw:note,excluded:['summary']}).location,'');
check(sample('下山'+note,{summaries:false}).location,'');
check(sample('<summary>本章标题</summary>').tags,[]);
check(sample('<details><summary>折叠</summary>时间：后日</details>').time,'');
check(sample('<think>陆欢一夜白头。'+note+'</think>无事发生。').changes,[]);
check(sample('正常正文。<analysis>陆欢一夜白头。').paragraphs,['正常正文。']);
check(sample('林月说：“我想闭关三百年，陆欢一夜白头。”').changes,[]);
check(sample('闭关三百年，终于出关。').elapsed,300*365*24*60);
check(sample('三百年后，故乡已成荒丘。').elapsed,300*365*24*60);
check(sample('半个时辰后，她推门。').elapsed,60);
check(sample('三年后，终于等到她。',{calendar:{day:20,month:20,year:300}}).elapsed,3*300*20*60);
for (const sentence of ['闭关三百年','他打算闭关三百年。','我希望闭关三百年后出关。','约定三年后见。','昔日闭关三百年后出关。','闭关三百年被打断，提前出关。','“三百年后，我会出关。”','三百年后？','假如闭关三百年再出关。']) {
    check(sample(sentence).elapsed,0,sentence);
}
for (const text of ['林月换上青袍。','林月一夜白头。','林月外貌变小。','林月受伤。','林月换了发型。','林月易容为旅人。','林月似乎彻底换了一具新身体。','林月并未彻底换了一具新身体。']) {
    check(sample(text).changes.some(c=>c.newBody),false,text);
}
check(sample('林月彻底换了一具新身体。').changes.filter(e=>e.newBody).map(e=>e.name),['林月']);
for (const text of ['林月彻底换了一具身体，但其实是幻术。','林月彻底换了一具身体。原来只是一场幻术。',
    '林月彻底换了一具新身体，实则是临时的易容。','林月已彻底换了一具身体，只是暂时的。',
    '林月失踪了，后来才知道这是谣言。','林月一夜白头的故事传遍了城里。']) {
    check(sample(text).changes,[],text);
}
check(sample('林月已彻底换了一具新的身体，走出了幻术大阵。').changes[0]?.newBody,true);
const look = text => sample(text).changes.map(c=>[c.name,c.fields.hairColor ?? '',c.outfit,c.newBody]);
check(look('林月一夜白头，换上蓝裙。'),[['林月','白发','蓝裙',false]]);
check(look('林月的长发由黑转白，随即披上了紫衣。'),[['林月','白发','紫衣',false]]);
check(look('林月的头发从黑色一点点变成白色。'),[['林月','白发','',false]]);
check(look('林月换上云纹裙，青丝渐白。'),[['林月','青丝渐白','云纹裙',false]]);
check(look('林月换上青衫，陆欢的白发转回乌黑，披上红衣。'),
    [['林月','','青衫',false],['陆欢','黑发','红衣',false]]);
check(look('林月一夜白头，师妹换上了红裙。'),[['林月','白发','',false]]);
check(look('林月换上青衣，看着师妹，披上了红裙。'),[['林月','','青衣',false]]);
check(sample('小月的青丝渐渐变白。').changes[0]?.fields.hairColor,'青丝渐白');
check(sample('林月的黑发尽数变白。').changes[0]?.fields.hairColor,'白发');
check(sample('林月一夜白头。',{narration:false}).changes,[]);
check(sample('传闻林月已经身亡。').changes.some(e=>e.fields.life==='deceased'),false);
check(sample('林月已经身亡。').changes[0]?.fields.life,'deceased');
check(sample('林月原来只是假死。').changes[0]?.fields.life,'alive');
check(sample('小月换上一袭白裙。').changes[0]?.id,friend.id);
check(sample('小月换上一袭白裙。',{names:[hero,friend,{...friend,id:'third'}]}).changes,[]);
const scene = obj=>'<scene>'+JSON.stringify(obj)+'</scene>';
const hidden = sample(scene({people:[{name:'门客',isKnown:false,life:'deceased'},{name:'林月',hidden:true,life:'deceased'}],reports:[{text:'暗线',known:false}]}));
check(hidden.changes,[]);
check(hidden.reports,[]);
for (const flags of [{玩家已知:'否'},{playerKnows:'false'},{known:0},{隐藏:'是'},{visibility:'private'},{可见性:'保密'}]) {
    const masked = sample(scene({people:[{name:'幕后人',...flags,life:'deceased'}],present:['林月','幕后人'],
        appointments:[{title:'秘密约定',afterMinutes:1,...flags}],rumors:[{text:'密报',...flags}]}));
    check(masked.present,['林月']);
    check(masked.changes.map(one=>one.name),['林月']);
    check(masked.reports,[]);
    check(masked.appointments,[]);
}
check(sample('<summary>玩家已知：否\n地点：地下室</summary>').location,'');
check(sample('<summary>本轮事件链：喝茶。\n【幕后真相】\n伏兵已至。\n地点：密室</summary>').summary,'喝茶。');
for (const marker of ['幕后计划','隐私','玩家暂不知','秘密行动','玩家不知情','伏笔']) {
    const scoped = sample('<summary>天气：晴\n'+marker+'：尚未公开\n地点：密室\n实际经过：三百年</summary>');
    check([scoped.weather,scoped.location,scoped.elapsed],['晴','',0]);
}
check(sample(scene({people:[{name:'渡者',玩家已知:'是',性别:'女'}]})).changes[0]?.fields.gender,'女');
check(sample(scene({present:[],people:[{name:'大师兄',playerKnows:true,gender:'男',age:25}]})).changes[0]?.fields.age,'25');
check(sample(scene({present:['小月'],people:[{name:'小月',gender:'女',relationTarget:'陆欢',relation:{trust:'提高',vigilance:'仍在'}}]})).changes.at(-1)?.relation,{trust:'提高',vigilance:'仍在'});
check(sample(scene({present:[],people:{甲:{life:'deceased'}}})).changes,[]);
check(sample(scene({elapsed:'闭关三百年',appointments:[{title:'会盟',after:'七日',certain:true}],rumors:['听说故人身死']})).appointments[0]?.afterMinutes,7*24*60);
check(sample(scene({rumors:['听说故人身死']})).reports[0]?.rumor,true);
const variables = {stat_data: JSON.stringify({世界:{当前地点:'河西',当前时间:'二更'},角色:{林月:{发色:'红色'},隐者:{生死:'确认离世'}}})};
const xb = sample('林月离开。'+note,{vars:variables,paths:{'stat_data.角色':'people'}});
check(xb.location,'河西');
check(xb.time,'二更');
check(xb.managed.includes('people'),true);
check(xb.changes.filter(c=>c.origin==='plugin').map(c=>c.fields.hairColor),['红色']);
check(JSON.stringify(xb).includes('隐者'),false);
check(sample('<archive>所在城池：云州</archive>',{tags:['archive'],labels:{所在城池:'location'}}).location,'云州');
check(sample('正文',{paths:{'__proto__.x':'time'},vars:{x:'不应出现'}}).time,'');
for (const sentence of ['林月的妹妹已经离世。','林月因好友当夜离世而悲痛。','Anna已经离世。','林月栈的老板当场身亡。',
    '林月看见妹妹彻底换了新的身体。','林月失踪的师姐回来了。','林月为同伴换上了白衣。','林月听闻母亲一夜白头。']) {
    check(sample(sentence,{names:[{...friend,aliases:['Ann']}]}).changes,[],sentence);
}
check(sample(scene({people:[{name:'林月',visibility:'unknown',life:'deceased'}]})).changes,[]);
const inputParts = [{text:'林月黑发。\n'},{image:'1'},{text:'林月的青丝渐渐变白。'},{image:'1'},{text:'林月一夜白头。'},{image:'1'}];
const change = sample('',{parts:inputParts});
check(change.images,[0,1,2]);
check(change.changes.map(e=>[e.paragraph,e.fields.hairColor]),[[1,'青丝渐白'],[2,'白发']]);
check(sample('<summary>标题</summary>正文',{raw:note}).location,cat.location);
check(sample('<summary>地点：玩家见到的山门</summary>',{raw:note}).location,'玩家见到的山门');
check(sample('正文。<!--林月已经离世。'+note+'-->').changes,[]);
check(sample('正文。<UpdateVariable>林月彻底换了一具身体。</UpdateVariable>').changes,[]);
check(sample('```html\n'+note+'\n```\n正文。').location,'');
check(sample('<scene>```json\n{"location":"门口"}\n```</scene>').location,'门口');
const hiddenTag = sample('', {parts:[{text:'起身。\n<think>林月已死。'}, {image:'1'}, {text:'</think>坐下。\n'},
    {image:'1'}, {text:'她抬头。'}, {image:'1'}]});
check(hiddenTag.paragraphs,['起身。','坐下。','她抬头。']);
check(hiddenTag.images,[-1,1,2]);
check(hiddenTag.changes,[]);
check(sample('', {parts:[{text:'```html\n<div>林月已经离世。'}, {image:'1'},
    {text:'</div>\n```\n先起身。\n看向门口。'}, {image:'1'}]}).images,[-1,1]);
const clock = (time,previousTime='天元历312年三月初六日 11:30', fields={}) =>
    sample(scene({time,...fields}),{previousTime}).elapsed;
check(clock('天元历312年三月初六日 12:15'),45);
check(clock('天元历312年三月初七日 11:30'),1440);
check(clock('天元历612年三月初六日 11:30'),300*365*24*60);
check(clock('天元历三百一十二年三月初七日','天元历三百一十二年三月初六日'),1440);
check(clock('天元历313年三月初六日 11:30',undefined,{elapsedMinutes:30}),30);
check(clock('天元历313年三月初六日 11:30',undefined,{elapsedMinutes:0}),0);
for (const label of ['天元历312年三月初七日','天元历312年三月初七日 25:00','天元历312年三月初七日 12:66',
    '天元历311年三月初六日 11:30','永昌历312年三月初六日 11:50','天元历312年三月初六日 11:30','天元历312年三月初七日午后']) {
    check(clock(label),0,label);
}
check(sample(scene({elapsedMinutes:true})).elapsed,0);
check(sample(scene({appointments:[{title:'暂不确定',after:'下次再说',certain:true},{title:'无效',afterMinutes:false}]})).appointments,[]);
check(sample('正文',{vars:{'__proto__.x':'不应读取'},paths:{'__proto__.x':'time'}}).time,'');
check(sample('林月一夜白头。').changes[0].externalID,undefined);
const second = sample('林月现身。',{vars:{people:'[{"id":"second","name":"林月","newIdentity":true,"isKnown":true,"age":26}]'},paths:{people:'people'}});
check(second.changes.map(x=>[x.id,x.externalID,x.newIdentity]),[[undefined,'second',true]]);
// A listed name and an identity declaration describe a single actor. No extra
// nameless record, and no unqualified event for an older namesake.
const newcomer = {name:'南白',newIdentity:true,id:'newcomer',gender:'女'};
const debut = sample(scene({present:['南白'],people:[newcomer],snapshot:'南白：身穿青衫'}));
check(debut.changes.map(e=>[e.name,e.externalID,e.fields,e.outfit]),
    [['南白','newcomer',{gender:'女',presence:'present'},'青衫']]);
check(sample(scene({present:['南白'],people:[{name:'南白',newIdentity:true}]})).changes.map(e=>e.fields),
    [{presence:'present'}]);
const namesake = {...newcomer,name:friend.name,id:'second'};
const encounter = sample('林月已经离世。'+scene({present:[friend.name],people:[namesake],snapshot:'林月：发色：黑发'}));
check(encounter.changes.map(e=>[e.id,e.externalID,e.fields]),
    [[undefined,'second',{gender:'女',presence:'present'}]]);
const another = {...friend,id:'00000000-0000-0000-0000-0000000000AB'};
const two = [hero,friend,another];
const stateFor = (records,names=two,present=[friend.name]) => sample(scene({present}),{
    names,vars:{cast:JSON.stringify(records)},paths:{cast:'people'}
});
for (const names of [[hero], [hero,friend], two]) {
    check(stateFor([namesake],names).changes.map(e=>[e.id,e.externalID,e.newIdentity,e.fields.presence]),
        [[undefined,'second',true,'present']]);
}
check(stateFor([{name:friend.name,id:'second',age:28}]).changes.map(e=>[e.id,e.externalID,e.fields]),
    [[undefined,'second',{age:'28',presence:'present'}]]);
check(stateFor([{name:friend.name,id:another.id.toLowerCase(),age:28}]).changes.map(e=>[e.id,e.fields]),
    [[another.id,{age:'28',presence:'present'}]]);
check(stateFor([{name:friend.name,id:another.id,presence:'away'}]).changes.map(e=>[e.id,e.fields.presence]),
    [[another.id,'away']]);
check(stateFor([{name:friend.name,id:friend.id,age:25},{name:friend.name,id:another.id,age:28}])
    .changes.map(e=>[e.id,e.fields]),[[friend.id,{age:'25'}],[another.id,{age:'28'}]]);
check(stateFor([{name:friend.name,age:25}]).changes,[]);
check(stateFor([],two,['小月']).changes,[]);
check(stateFor([{...namesake,name:'小月'}],[hero,friend],['小月']).changes.map(e=>[e.id,e.externalID,e.fields]),
    [[undefined,'second',{gender:'女',presence:'present'}]]);
check(stateFor([{...namesake,aliases:['小月'],isKnown:true}],[hero,friend],['小月'])
    .changes.map(e=>[e.externalID,e.fields.presence]),[['second',undefined]]);
check(stateFor([{...namesake,aliases:['月影'],isKnown:true}],two,['月影'])
    .changes.map(e=>[e.externalID,e.fields.presence]),[['second','present']]);
check(stateFor([{...namesake,id:undefined}],[hero,friend]).changes,[]);
check(stateFor([namesake],[hero,friend],[]).changes,[]);
for (const mask of [{isKnown:false},{玩家已知:'未揭晓'},{hidden:'保密'},{visibility:'hidden'}]) {
    const secret = stateFor([{...namesake,...mask,别名:['月影']}],two,[hero.name,friend.name,'月影']);
    check(secret.present,[hero.name]);
    check(secret.changes.map(e=>e.id),[hero.id]);
    check(JSON.stringify(secret).includes('月影'),false);
}
check(stateFor({hidden:true,林月:{life:'deceased'}},[hero,friend]).changes,[]);
check(stateFor([{name:'未知',id:'unknown',isKnown:true}],two,['未知']).changes,[]);
check(stateFor([{name:'南白',id:'unknown',newIdentity:true,isKnown:false}],two,['南白（玩家不知）']).changes,[]);
const discreet = sample(scene({present:[hero.name,'隐者'],snapshot:'隐者：身穿黑袍；陆欢：身穿青衫',
    people:[{name:'隐者',isKnown:false,aliases:['影客']},
        {name:hero.name,aliases:['阿欢','影客'],relationTarget:'隐者',relation:{trust:'可信'}}]}));
check(JSON.stringify(discreet).includes('隐者'),false);
check(JSON.stringify(discreet).includes('影客'),false);
check(discreet.changes.some(event=>event.id===hero.id && event.outfit==='青衫'),true);
check(discreet.changes.some(event=>event.id===hero.id && event.fields.aliases==='阿欢'),true);
check(discreet.changes.some(event=>Object.keys(event.relation).length>0),false);
check(sample('闭关整整三百年，今日终于出关。').elapsed,300*365*24*60);
check(sample('半小时后，林月仍在街头。').elapsed,30);
const lead = sample('',{parts:[{image:'1'},{text:'林月彻底换了一具新身体。'},{image:'1'}]});
check(lead.images,[-2,0]);
check(lead.changes.map(c=>[c.paragraph,c.newBody]),[[0,true]]);
// Reproduce a scheduled task which returned mapped variables after the
// response was committed. The original prose, preset tags and plugin are not run again.
const latePaths = {'小白X.场景':'scene','小白X.人物':'people','行囊.可见.天气':'weather'};
const delayed = (vars, names=[hero,friend]) => sample('', {
    summaries:false, narration:false, names, vars, paths:latePaths
});
const later = delayed({
    '小白X.人物':JSON.stringify([{name:'小月',likes:'桃花酥',personality:'沉静',habits:'拈花'}]),
    '行囊':JSON.stringify({可见:{天气:'微雨'}})
});
check(later.weather,'微雨');
check(later.paragraphs,[]);
check(later.tags,[]);
check(later.changes.map(person=>[person.id,person.origin,person.fields.likes,person.fields.habits,person.fields.personality]),
    [[friend.id,'plugin','桃花酥','拈花','沉静']]);
check(later.elapsed,0);
check(delayed({'别的任务.总结':'{"location":"无关地点"}'}).location,'');
const privacy = [{hidden:true},{private:true},{secret:true},{spoilerGuard:true},{known:false},{isKnown:false},
    {playerKnows:false},{publicExcerpt:false},{玩家已知:false},{隐藏:'是'},{visibility:'private'},{可见性:'未公开'},
    {visibility:'public',可见性:'隐藏'},{isKnown:true,publicExcerpt:false}];
for (const flags of privacy) {
    const vars = {
        '小白X.场景':JSON.stringify({...flags,location:'暗室',items:['私物']}),
        '小白X.人物':JSON.stringify([{name:friend.name,...flags,likes:'密约'}]),
        '行囊':JSON.stringify({...flags,可见:{天气:'不可见的雨'}})
    };
    // The same value can still exist in plugin storage, including old saves
    // that predate task receipts. Reopening it must not weaken visibility.
    for (const block of [delayed(vars),sample('船靠岸。',{vars,paths:latePaths})]) {
        check(block.location,'','A hidden scene exposed a location');
        check(block.changes,[],'A hidden person was accepted');
        check(block.weather,'','A mapping crossed a private parent');
        check(block.items,undefined,'A hidden object leaked its inventory');
    }
    const note = sample(scene({...flags,location:'暗室',elapsedMinutes:345,people:[{name:friend.name,likes:'密约'}]}));
    check([note.location,note.elapsed,note.changes],['',0,[]]);
}
for (const partial of ['{"location":"暗室"','[{"name":"小月"','<private>未披露；地点：密室；</private>',
    '【幕后计划】；地点：密室；', '<tool_result>地点：密室</tool_result>', '{"snapshot":"幕后：真相；林月：喜好=薄茶"}',
    '{"people":[{"name":"小月","likes":"清茶；幕后：地窖有密令"}]}']) {
    const vars = {'小白X.场景':partial,'小白X.人物':partial};
    for (const block of [delayed(vars),sample('船靠岸。',{vars,paths:latePaths})]) {
        check(block.location,'','An incomplete or private value was treated as a public location');
        check(block.changes,[],'An incomplete or private value changed the cast');
    }
}
const ordinary = sample('船靠岸。',{paths:latePaths,vars:{
    '小白X.场景':JSON.stringify({publicExcerpt:true,location:'新码头',weather:'微风'}),
    '小白X.人物':JSON.stringify([{name:'小月',isKnown:true,likes:'花茶'},{name:'陆欢',spoilerGuard:true,likes:'隐藏内容'}])
}});
check([ordinary.location,ordinary.weather],['新码头','微风']);
check(ordinary.changes.map(item=>[item.id,item.fields.likes]),[[friend.id,'花茶']]);
check(ordinary.paragraphs,['船靠岸。']);
for (const text of ['publicExcerpt:false\n地点：暗室','可见性：隐藏\n地点：暗室','地点：暗室\nspoilerGuard:true',
    '已公开：否\n地点：暗室','地点：暗室；publicExcerpt:false','【玩家已知】：否\n地点：暗室']) {
    check(sample('<scene>'+text+'</scene>').location,'','A labeled scene hid the scope declaration');
    check(delayed({'小白X.场景':text}).location,'','A mapped scalar hid the scope declaration');
}
check(sample('<scene>【玩家已知】：是\n地点：云港</scene>').location,'云港');
const repeatedNames = delayed({'小白X.人物':'[{"name":"林月","goal":"登山"}]'},
    [hero,friend,{id:'another',name:friend.name,aliases:[]}]);
check(repeatedNames.changes.some(item=>item.id===friend.id || item.id==='another'),false);
const names = Array.from({length:3000},(_,i)=>({id:'person-'+i,name:'访客第'+i+'位',aliases:[]}));
const before = performance.now();
const many = sample('访客第2978位换上青衫。',{names});
check(many.changes.map(x=>x.name),['访客第2978位']);
const withAsides = sample(
    '<game>沈盈立在擂台中央。</game><background>二楼东洲导师低声嘱咐助教。</background><summary>- 【时空与在场】：午后；演武场；在场人物：沈盈、围观学子。</summary><comment>场记小注</comment>',
    {reviewCast:true}
);
check(withAsides.paragraphs.some(p=>p.includes('东洲导师')||p.includes('助教')||p.includes('场记小注')),false);
check((withAsides.castHints||[]).includes('围观学子'),false);
check((withAsides.castHints||[]).includes('沈盈'),true);
console.log('Synthetic cast=3000 parserMs='+Math.round(performance.now()-before));
console.log('OFFLINE_SCENE_RECORDER checks='+checks+' native=0 network=0');
