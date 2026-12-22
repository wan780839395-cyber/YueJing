// Executes the production, data-only scene selector. No network or model endpoints.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { performance } from 'node:perf_hooks';

const swift = readFileSync(new URL('../Sources/ReaderDomain/StoryDirectCinema.swift', import.meta.url), 'utf8');
const block = swift.match(/static let program = #"""\r?\n([\s\S]+?)\r?\n"""#/);
assert(block, 'Missing production scene selector');
const select = vm.runInNewContext(block[1], Object.create(null), {codeGeneration:{strings:false, wasm:false}});
const shot = (original, scope = 'scene', visible = original) =>
    JSON.parse(select(JSON.stringify({original, visible, scope})));
let checks = 0;
function check(actual, expected, message) {
    assert.deepEqual(actual, expected, message);
    ++checks;
}

const former = '渡口的林先生挥了挥手。';
const location = '次日，山门外。';
const clothes = '沈知微只是普通学子，身着青衫，腰间未佩内门紫金腰牌。';
const hands = '顾临皱眉，收指，斜睨沈知微。';
const mockery = '顾临讥讽道：“你手里那破糖纸也值得护着？”';
const instant = '“我要替师妹捡东西！”';
const script = [former, location, clothes, hands, mockery, instant];
const fragment = shot(script, 'fragment'), scene = shot(script), all = shot(script, 'throughMoment');
check(fragment.excerpt.endsWith(instant), true);
check(fragment.hasContext, false);
check(fragment.cues, '');
check(scene.hasDialogue, true);
check(scene.hasContext, true);
check(scene.leadIn.includes("皱眉") && scene.leadIn.includes("收指") && scene.leadIn.includes("斜睨"),true);
check(fragment.leadIn,"");
check(shot([hands,location,instant]).leadIn,location);
check(shot(["你站在门左侧，右手拿着灯。"]).addressesPlayer,true);
check(shot(["“你站在门左侧，右手拿着灯。”"]).addressesPlayer,false);
check(scene.excerpt.includes(former), false);
check(scene.excerpt.split('\n').filter(x => !x.startsWith('【')), script.slice(1));
check(scene.excerpt.split('糖纸').length, 2, 'do not equate the two mentioned objects');
check(scene.excerpt.includes('师妹捡起'), false);
check(scene.guidance.includes('意图不作已发生的动作'), true);
check(scene.guidance.includes('嘲称不作定名'), true);
check(scene.guidance.includes('不合并'), true);
check(scene.cues.includes('顾临') && scene.cues.includes('沈知微'), true);
check(/师妹|糖纸|林先生/.test(scene.cues), false);
check(all.cues, scene.cues, 'past scenes cannot supply present cast');
check(all.excerpt.split('\n').filter(x => !x.startsWith('【')), script);
check(all.excerpt.includes('此前的场景'), true);
check(all.crossedScene, true);
check(shot([instant]).hasContext, false, 'missing scene journal is fine');

const raw = ['原文里被隐藏的句子', '小禾蹙眉。', '{{getvar::private}}', '脚本生成前的文字', instant];
const shown = ['显示正则换成的私有变量', '小禾蹙眉。', '插件机密', '正则生成的新台词', instant];
const filtered = shot(raw, 'throughMoment', shown);
check(filtered.excerpt.split('\n').filter(x => !x.startsWith('【')), ['小禾蹙眉。', instant]);
check(filtered.cues.includes('小禾'), true);
check(shot(raw, 'scene', shown.slice(0, -1)), null, 'removed anchor');
check(shot([], 'scene', []), null);
check(shot(['{{getvar::never}}']), null, 'private macro anchor');
check(shot(['{{setvar::x::', '不可见内容', '}}', instant]).hasContext, false);
check(shot(['{{setvar::x::{{getvar::y}}', '仍在外层的私有变量', '}}', instant]).hasContext, false);
check(shot(['{{setvar::x::', '{{getvar::y}}', '仍然是宏内容！']), null);
check(shot(['<script>hidden()</script>', '[img: secret]', instant]).hasContext, false);
check(shot(['甲', '乙', '甲', '丙'], 'scene', ['甲', '乙', '丙']).excerpt.split('\n').filter(x => !x.startsWith('【')), ['甲', '乙', '丙']);
for (const boundary of ['三百年后，一座空城。', '另一边，石桥。', '镜头转至山外。', '---', '第二章　青城', '场景：旧宅', 'Meanwhile, at sea']) {
    const result = shot([former, boundary, instant]);
    check(result.excerpt.includes(former), false, boundary);
    check(result.crossedScene, true);
}
for (const speech of ['「师妹，两年后再见！」', '“师妹提到『顾临』了。”', '顾临说：“师妹来了吗？”', '顾临说：师妹要来吗？', '“师妹', '传闻师妹已经回来了。']) {
    const result = shot([hands, speech]);
    check(result.excerpt.includes(hands) && result.excerpt.includes(speech), true, speech);
    check(result.cues.includes('师妹'), false, speech);
}
check(shot(['“明日清晨，', '师妹来吗？”', '顾临抬起头。']).cues.includes('师妹'), false);
check(shot(['山门。', '“次日，别忘了来。”']).crossedScene, false);
const unquoted = shot(['顾临：师妹来了吗？']);
check(unquoted.hasDialogue, true);
check(unquoted.cues.trim(), '顾临', 'the speaker, not the subject of a question, is present');
check(unquoted.excerpt.includes('顾临：师妹来了吗？'), true);
check(shot(['地点：东门', instant]).cues.includes('东门'), true);
check(shot(['顾临问：师妹来了吗？']).cues.includes('师妹'), false);
const multiline = shot([hands, '顾临说：“听好，', '次日，师妹若回来，再告诉我。”']);
check(multiline.excerpt.includes(hands), true, 'time in a quotation does not advance the scene');
check(multiline.cues.includes('师妹'), false);
check(shot([hands, '“你明天来吗？”', '次日，山门下雨了。']).excerpt.includes(hands), false);
check(shot(['你身着青衫，缓步走来。', instant]).addressesPlayer, true);
check(shot(['“你身着青衫。”', instant]).addressesPlayer, false);
check(shot(['你们转身离去。', instant]).addressesPlayer, false);
check(shot(['You turn at the sound of footsteps.']).addressesPlayer, true);
const many = Array.from({length: 10000}, (_, n) => '在场的旅人经过石阶第' + n + '级。');
const began = performance.now();
const large = shot([...many, location, clothes, instant]);
const elapsed = performance.now() - began;
check(large.excerpt.includes(many.at(-1)), false);
check(large.excerpt.includes(clothes), true);
if (process.argv.includes('--sample')) {
    const report = [
        '# 青衫与糖纸 · 三种取景范围', '',
        '合成序幕，未请求模型。下方原文及说明直接取自阅境的取景脚本。完整 HTTP 请求、实际附图与模型成图仍待验证。', '',
        '## 原来选中的一句', '', instant, '',
        '## 三档实际取景', ''
    ];
    for (const [name, output] of [['当前片段', fragment], ['智能同场（默认）', scene], ['本幕至此', all]]) {
        report.push('### ' + name, '', '~~~text', output.excerpt, '~~~', '');
    }
    report.push('## 发给图片模型的理解提示', '', scene.guidance, '',
        '## 怎样判断这一镜画对了', '',
        '- 普通学子穿青衫，腰间未佩内门紫金腰牌。顾临皱眉、收指、斜睨。',
        '- “破糖纸”是顾临的嘲称。要捡的东西暂未明确，不能据此认定二者相同。',
        '- 顾临只说打算替师妹捡东西。画面不能推断师妹已经动手。',
        '- 林先生在较早的场景出现。选择本幕至此也不会据此给当前镜头匹配他。', '');
    console.log(report.join('\n'));
} else {
    console.log(JSON.stringify({checks, preselection:instant, scopeLengths:[fragment,scene,all].map(x => x.excerpt.length),
        historicalLines:many.length, localNodeMilliseconds:Math.round(elapsed)}));
}
