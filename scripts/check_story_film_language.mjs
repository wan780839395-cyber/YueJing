// Run the production film grammar as isolated code with synthetic plain data.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const source = readFileSync(new URL('../Sources/ReaderDomain/StoryFilmLanguage.swift', import.meta.url), 'utf8');
const program = source.match(/static let program = #"""\r?\n([\s\S]+?)\r?\n"""#/);
assert(program);
const run = vm.runInNewContext(program[1], Object.create(null), { codeGeneration:{ strings:false, wasm:false } });
const film = value => JSON.parse(run(JSON.stringify(value)));
const pick = (lines, limit=1, pace='highlights', style='adaptive') => film({lines,limit,pace,style});
const frame = (focus, data={}) => film({focus, preceding:'', position:0, style:'adaptive', cast:[], stage:[], ...data});
let checks = 0;
const check = (value, expected, message) => {assert.deepEqual(value,expected,message); ++checks;};

const green = ['沈知微只是普通学子，身着青衫，腰间未佩内门紫金腰牌。','顾临皱眉，收指，斜睨沈知微。','顾临讥讽道：“你手里那破糖纸也值得护着？”','“我要替师妹捡东西！”','随后院门打开。'];
check(pick(green),[3],'a reply pays off the preceding gesture');
check(pick(['潮声打湿窗纸。', '雨停，青石路上只剩一盏灯。']),[1]);
check(pick(['山门外，旅人穿着青衫。','“且慢！”'],1,'adaptive'),[1]);
check(pick(['“好！”','阿初把茶杯递给同伴，两人相视。','风吹过门。']),[1]);
// The selected dialogue and its lead-in must survive both actual scripts.
const scriptSource = readFileSync(new URL('../Sources/ReaderDomain/StoryDirectCinema.swift', import.meta.url), 'utf8');
const scriptBody = scriptSource.match(/static let program = #"""\r?\n([\s\S]+?)\r?\n"""#/);
assert(scriptBody);
const select = vm.runInNewContext(scriptBody[1], Object.create(null), { codeGeneration:{ strings:false, wasm:false } });
const shot = lines => JSON.parse(select(JSON.stringify({original:lines, visible:lines, scope:'scene'})));
const instant = pick(green)[0];
const script = shot(green.slice(0,instant+1));
const direction = frame(green[instant],{preceding:script.leadIn});
check(direction.beat,'对话反应');
check(script.leadIn.includes('斜睨') && !script.leadIn.includes('破糖纸'),true);
check(script.excerpt.includes('未佩内门紫金腰牌') && !script.excerpt.includes('随后'),true);
check(script.excerpt.includes('捡起糖纸'),false);
check(frame(green[instant],{preceding:shot([green[1],'翌日，船靠岸。',green[instant]]).leadIn}).beat,'对白');
const action = ['群山横跨天际。','山门外风起。','掌柜在门边。','苏禾将伞递给旅人，两人对视。','屋檐下。','雨停了，只剩空桌。'];
check(pick(action,3,'sequence'),[1,3,5]);
check(pick(action,1,'highlights','epic'),[1]);
check(pick(action,1,'highlights','intimate'),[3]);
check(pick(['同一扇窗','同一扇窗','石阶旁'],2,'sequence'),[0,2]);
check(pick(['空白','仍无变化'],4,'adaptive'),[1]);
check(pick([],4,'adaptive'),[]);
check(pick(['夜灯','灯影','风起'],3,'highlights').length,1);
const a=frame('苏禾把伞递给同伴。'), b=frame('苏禾把伞递给同伴。',{position:1});
check(a.beat,'人物互动');
check(b.beat,a.beat);
check(new Set([0,1,2,3].map(position=>frame("两人无言对视。",{position}).camera)).size,4);
check(frame("两人无言对视。",{style:"intimate"}).camera.includes("细微反应"),true);
check(frame("“你看过大雪吗？”").light.includes("天气"),false);
check(frame("“你看过大雪吗？”",{preceding:"油灯的火苗一闪。"}).light.includes("明暗"),true);
check(a.camera === b.camera,false);
check(frame('“他已经转身跌倒了。”').beat,'对白');
check(frame('阿初皱眉，打算把伞递给南枝。').beat,'神态');
check(frame('阿初并没有把伞交给南枝。').beat === '人物互动',false);
check(frame('南枝听说阿初冲出了山门。').beat === '行动',false);
check(frame('若是明天下雪，门外便会一片白。').light.includes('天气'),false);
check(frame('She plans to reach for the umbrella.').beat === '人物互动',false);
check(frame('阿初想要离开，却忽然拉住了她。').beat,'人物互动');
check(frame('“且慢！”',{preceding:'苏禾皱眉。'}).beat,'对话反应');
check(frame('只剩石桌。').beat,'余韵');
check(frame('石桌上留着雨水。').light.includes('天气'),true);
check(frame('烛影摇曳。').light.includes('明暗'),true);
const privateValue = '绝密的影子证词';
const performer = {name:'南枝', temperament:'冷静', experience:'遭到背叛' + privateValue,
    habit:'摩挲玉戒', emotion:'紧张', partners:[{name:'顾临',bond:{vigilance:'警惕',trust:'高'}}]};
const performance = frame('南枝侧过身。',{cast:[performer]});
check(performance.acting.length,1);
for (const term of ['背叛',privateValue,'玉戒','警惕','信任','紧张']) check(JSON.stringify(performance).includes(term),false,term);
for (const term of ['先观察','戒面','顾临','迟疑']) check(performance.acting[0].includes(term),true,term);
check(frame('抬眼。',{cast:[{...performer,emotion:'安心'}]}).acting[0].includes('戒面'),false);
check(frame('抬眼。',{cast:[{...performer,partners:[{name:'顾临',bond:{trust:'低',vigilance:'无'}}]}]}).acting[0].includes('顾临'),false);
const stage = (prior,current) => frame('山门外。',{stage:[{name:'阿初',prior,current}]}).memory;
const continuity = ['站在门左侧','右手提灯','望向南枝','肩头伤口渗血','衣袖湿透'];
// Same scene, but the table belongs to the location even if the actor leaves.
const wholeSet = current => frame('旧亭',{stage:[
    {name:'阿初', prior:continuity, current},
    {name:'旧亭', environment:true, prior:['桌上有扇子'], current}
]}).memory;
check(wholeSet([]),[...continuity.map(s=>'阿初 · '+s),'旧亭 · 桌上有扇子']);
check(wholeSet(['移到窗边','放下灯','低头','包扎了伤口','已经擦干']),['旧亭 · 桌上有扇子']);
check(wholeSet(['移到窗边','放下灯','低头','包扎了伤口','已经擦干','桌上空无一物']),[]);
check(stage(['桌上放着扇子','站在桌边'],[]),['阿初 · 站在桌边']);
check(stage(['左手提灯，衣袖湿透'],['松开灯柄']),[]);
check(stage(['站在门左侧','移到右边','准备放下灯','可能受伤'],[]),['阿初 · 移到右边']);
check(stage(['拿着伞'],['打算放下伞']),['阿初 · 拿着伞']);
check(stage(['拿着伞'],['并未把伞交给南枝']),['阿初 · 拿着伞']);
check(stage(['右手提灯'],['没有放下灯']),['阿初 · 右手提灯']);
check(stage(['右手提灯'],['已经不再提灯']),[]);
check(stage(['右手提灯'],['手里已经没有灯']),[]);
check(stage(['拿着伞'],['本想留下却已经把伞交给南枝']),[]);
check(stage(['手持茶盏'],['接过书卷']),[]);
const onSet = observed => frame('现场情绪',{cast:[{...performer,observed}]}).acting[0];
check(onSet('先是有些紧张，继而松了口气').includes('戒面'),false);
check(onSet('先是有些紧张，继而松了口气').includes('肩颈稍松'),true);
check(onSet('不再紧张').includes('戒面'),false);
check(onSet('一点也不紧张').includes('戒面'),false);
check(onSet('并未生气也不愤怒').includes('下颌'),false);
check(onSet('起初放松，此时愤怒').includes('下颌'),true);
check(stage(['右手拿着油纸伞'],['把伞交给南枝']),[]);
check(stage(['右手拿着油纸伞','把伞递给南枝'],[]),[]);
check(stage(['肩头伤口渗血','衣袖湿透','看向南枝'],['伤口已经愈合','袖子已经干透','闭眼']),[]);
check(stage(['曾打算拿着伞','仿佛受伤','听说衣袖湿透','可能在右侧'],[]),[]);
const set = (prior,current) => frame('旧亭',{stage:[{name:'旧亭',environment:true,prior,current}]}).memory;
check(set(['半扇门虚掩','石桌上放着一把折扇','等候者左手持伞'],[]),['旧亭 · 半扇门虚掩','旧亭 · 石桌上放着一把折扇']);
check(set(['半扇门虚掩','石桌上放着一把折扇'],['门已经关上','石桌上空无一物']),[]);
check(set(['石桌上放着折扇','半扇门虚掩'],['门已经关上','窗边的落叶飘走']),['旧亭 · 石桌上放着折扇']);
check(set(['石桌上放着折扇'],['走到桌边']),['旧亭 · 石桌上放着折扇']);
check(set(['石桌上放着折扇'],['只剩一张空桌']),[]);
check(set(['门虚掩','窗户紧闭'],['推开窗户']),['旧亭 · 门虚掩']);
const withActors = (prior,current,interactions) =>
    frame('旧亭',{stage:[{name:'旧亭',environment:true,prior,current,interactions}]}).memory;
const table = '石桌上放着折扇', observe = '阿初看向桌上的东西', take = '阿初取走了桌上的折扇';
check(withActors([table],[observe],[observe]),['旧亭 · '+table]);
check(withActors([table],[take],[take]),[]);
check(withActors([table,take],[],[take]),[]);
check(withActors([table],['阿初打算取走桌上的折扇'],['阿初打算取走桌上的折扇']),['旧亭 · '+table]);
check(withActors([table,take,'石桌上还有笔墨'],[],[take]),['旧亭 · 石桌上还有笔墨']);
check(frame('街角',{cast:[],stage:[]}).memory,[]);
check(frame('街角',{cast:[],stage:[]}).acting,[]);
const long = Array.from({length:10000},(_,i)=>i%13?'过客匆匆。':'两人对视。');
const picks = pick(long,4,'sequence');
check(picks.length,4);
check(picks.every((n,i)=>!i || picks[i-1]<n),true);
if (process.argv.includes('--sample')) {
    const sample = [
        '# 一句对白和一场交接', '',
        '合成文本经阅境本地的选段、取景和分镜脚本处理。这里展示脚本输出，尚未调用生图服务。', '',
        '## 青衫与糖纸', '', '~~~text', script.excerpt, '~~~', '',
        '本镜节奏 · ' + direction.beat, '', direction.camera, '', direction.light, '',
        '顾临的嘲称和帮忙的打算都保留在对话里。要拾起的物品没有定名，也没有人被认定已经动手。', '',
        '## 一场雨里的三个镜头', ''
    ];
    const sequence = pick(action,3,'sequence');
    sequence.forEach((index,position) => {
        const take = frame(action[index],{position, preceding:shot(action.slice(0,index+1)).leadIn});
        sample.push('### ' + (position+1) + ' · ' + take.beat, '', action[index], '', take.camera, '', take.light, '');
    });
    sample.push('## 表演与连续性', '', '以下两组使用合成档案和已拆分的状态句。', '',
                ...performance.acting, '', '上幕留下的可见状态', '', ...stage(continuity,[]).map(t=>'- '+t),
                ...set(['桌上有扇子'],[]).map(t=>'- '+t),
                '', '本幕阿初移到窗边，放下灯，低头，包扎了伤口，已经擦干。旧亭的桌上没有新变化。', '',
                '这时还会延续的状态', '', ...stage(continuity,['移到窗边','放下灯','低头','包扎了伤口','已经擦干']).map(t=>'- '+t),
                ...set(['桌上有扇子'],['窗边的落叶飘走']).map(t=>'- '+t), '');
    console.log(sample.join('\n'));
} else {
    console.log(JSON.stringify({checks, shots:pick(action,3,'sequence'), long:picks.length, native:0, network:0}));
}
