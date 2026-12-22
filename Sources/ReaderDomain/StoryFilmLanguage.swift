import Foundation
import JavaScriptCore

/// Local film grammar. No prompts are evaluated and no host functions are exposed.
/// Personality and history are read here only to choose observable behaviour.
enum StoryFilmLanguage {
    struct Casting: Encodable {
        var name: String
        var temperament: String
        var habit: String
        var experience: String
        var emotion: String
        var partners: [Partner]
        var observed: String = ""
    }

    struct Partner: Encodable {
        var name: String
        var bond: [String: String]
    }

    struct Stage: Encodable {
        let name: String
        let prior: [String]
        let current: [String]
        var environment: Bool = false
        var interactions: [String] = []
    }

    struct Advice: Decodable, Equatable, Sendable {
        let beat: String
        let camera: String
        let light: String
        let acting: [String]
        let memory: [String]
    }

    private struct Selection: Encodable {
        let lines: [String]
        let limit: Int
        let pace: String
        let style: String
    }

    private struct Frame: Encodable {
        let focus: String
        let preceding: String
        let cast: [Casting]
        let stage: [Stage]
        let position: Int
        let style: String
    }

    private static func evaluate<T: Encodable, Output: Decodable>(_ input: T, as type: Output.Type) -> Output? {
        guard let request = try? JSONEncoder().encode(input), let context = JSContext(),
              let function = context.evaluateScript(program),
              let result = function.call(withArguments: [String(decoding: request, as: UTF8.self)]),
              context.exception == nil, let json = result.toString() else { return nil }
        return try? JSONDecoder().decode(type, from: Data(json.utf8))
    }

    static func positions(_ lines: [String], limit: Int, pace: StoryCinemaPace, style: String) -> [Int]? {
        let request = Selection(lines: lines, limit: limit, pace: pace.rawValue, style: style)
        guard let selected = evaluate(request, as: [Int].self), !selected.isEmpty,
              selected.count <= limit, selected.allSatisfy(lines.indices.contains),
              selected == selected.sorted(), Set(selected).count == selected.count else { return nil }
        return selected
    }

    static func advise(focus: String, preceding: String, cast: [Casting], stage: [Stage],
                       position: Int, style: String) -> Advice? {
        evaluate(Frame(focus: focus, preceding: preceding, cast: cast, stage: stage,
                       position: position, style: style), as: Advice.self)
    }

    static let program = #"""
(function film(json) {
    "use strict";
    const input = JSON.parse(json);
    const speech = /[“「『"]|(?:说|问|答|道)[：:]|^[\p{L}·]+\s*[：:]/u;
    const dialogue = /“[^”]*”?|「[^」]*」?|『[^』]*』?|"[^"]*"?|(?:说道?|问道?|低语|回答|道)\s*[:：].*$/gu;
    const cues = {
        reveal: /忽然|突然|终于|却|揭开|露出|认出|发现|竟然|现身|崩塌|裂开|翻转|猛然|戛然而止|suddenly|reveal|realiz|finally|collapse/i,
        exchange: /递[向给出]|交给|接过|扶住|拉住|牵住|松开|擦肩|退开|对视|相视|相拥|拥住|靠近|挡在|回望|斜睨|避开.*目光|hand(?:s|ed)? over|reach(?:es)? for|embrace|meet[s]? .*eyes|pull[s]? away/i,
        reaction: /皱眉|蹙眉|收指|睫毛|目光|眼神|指尖|手指|低头|抿唇|微颤|一怔|愣住|眼泪|笑|泪|迟疑|攥紧|hesitat|smil|tears?|flinch|frown|glance/i,
        motion: /走进|越过|掠过|转身|推开|冲出|跃下|落下|坠落|扑向|追上|疾奔|踏入|翻身|涌入|turns?\b|rush|leap|fall[s]?\b|open[s]?\b|arriv/i,
        silence: /只剩|余音|良久|久久|无言|沉默|寂静|静了下来|空无一人|渐远|消散|熄灭|散去|雨停|停住|松了口气|背影|silence|quiet|fades?|empty|linger/i,
        world: /山门|长街|天际|云海|全城|城墙|山河|地平线|山谷|群山|天地|广场|夜幕|渡口|门外|大殿|horizon|valley|mountain|skyline|city|landscape/i,
        light: /日出|晨曦|晨光|夕阳|暮色|日落|月光|灯|光|雾|雨|雪|阴影|火焰|风|light|shadow|mist|rain|snow|sunset/i
    };
    // Keep the original words in the excerpt. Only witnessed acts may
    // suggest a camera, reassign a prop, or override the earlier performance.
    const prospective = /打算|准备|想要|本想|正要|可能|将要|仿佛|似乎|听说|据说|传闻|假如|若是|如果|要是|倘若|\b(?:would|might|plans? to|about to|if|rumou?red)\b/i;
    const denied = /并未|尚未|从未|没有|未曾|还未|没能|\b(?:never|did not|didn't|has not|hasn't)\b/i;
    function witnessed(line) {
        return line.replace(dialogue,"").split(/[。！？!?,，;；\n]|(?:但是|然而|却|\bbut\b)/iu)
            .filter(part => !prospective.test(part) && !denied.test(part)).join(" ");
    }
    function sense(line) {
        const plain = witnessed(line);
        const seen = {};
        for (const key in cues) seen[key] = cues[key].test(plain);
        seen.voice = speech.test(line);
        seen.accent = /[!！…]/u.test(line);
        return seen;
    }
    function kind(s, previous) {
        if (s.exchange) return "exchange";
        if (s.reveal) return "reveal";
        if (s.silence) return "silence";
        if (s.motion) return "motion";
        if (s.reaction) return "reaction";
        if (s.voice && previous && (previous.exchange || previous.reaction)) return "response";
        if (s.voice) return "voice";
        if (s.world) return "world";
        if (s.light) return "light";
        return "observe";
    }
    if (input.lines) {
        const {lines, limit, pace, style} = input;
        const states = lines.map(sense);
        let lastAction = null;
        const beats = states.map((s, i) => {
            const k = kind(s, lastAction);
            if (!s.voice || s.motion || s.reaction || s.exchange || s.reveal) lastAction = s;
            let score = (s.reveal ? 8 : 0) + (s.exchange ? 7 : 0) + (s.reaction ? 4 : 0)
                + (s.motion ? 5 : 0) + (s.silence ? 5 : 0) + (s.world ? 3 : 0)
                + (s.light ? 2 : 0) + (s.accent ? 2 : 0);
            // A line can be the payoff to the immediately preceding gesture.
            // Empty shouting alone should not outweigh a visible interaction.
            if (k === "response" && s.accent) score += 10;
            else if (s.voice && /且慢|等等|住手|当心|别走|wait\b|stop\b/i.test(lines[i])) score += 4;
            if (s.silence && i && (states[i-1].exchange || states[i-1].reveal)) score += 3;
            if (style === "intimate" && (s.reaction || s.exchange || s.silence)) score += s.exchange ? 6 : 4;
            if (style === "epic" && s.world) score += 6;
            if (style === "documentary" && !s.accent && (s.motion || s.light)) score += 2;
            return {i, k, score};
        });
        let choices = pace === "adaptive" ? beats.filter(b => b.score > 0) : beats;
        if (!choices.length && beats.length) choices = [beats[beats.length-1]];
        const count = Math.min(pace === "highlights" ? 1 : limit, choices.length);
        const picked = [], seen = new Set();
        for (let step = 0; step < count; ++step) {
            const start = Math.floor(step * choices.length / count);
            const end = Math.floor((step+1) * choices.length / count);
            let best, maximum = -Infinity;
            for (let j = start; j < end; ++j) {
                const b = choices[j], prior = picked[picked.length-1];
                const novelty = !prior || prior.k !== b.k ? 0 : -4;
                const score = b.score + novelty - (seen.has(lines[b.i]) ? 32 : 0);
                if (score >= maximum) { maximum = score; best = b; }
            }
            if (best) { picked.push(best); seen.add(lines[best.i]); }
        }
        return JSON.stringify(picked.map(b => b.i));
    }

    const s = sense(input.focus);
    const beat = kind(s, sense(input.preceding));
    const framing = {
        world:["建立空间","用环境的远近与人的尺度交代方位，给行动留出空间。","借前景遮挡和纵深揭示环境，保留原先的方位。"],
        exchange:["人物互动","把注意力放在双方距离和动作交接处，让视线连接两人。","从其中一侧顺着视线看向另一方，让遮挡体现距离。"],
        response:["对话反应","沿用说话前的姿态，让反应或动作停顿成为焦点。","从听者一侧观察说话者的神态，不要求所有人同框。"],
        reveal:["转折","先让观众看见发生变化的细节，用前后景保留来由。","从当事人附近看向变化发生处，让视线引出重心。"],
        reaction:["神态","靠近真正变化的眼神或动作，保留自然遮挡。","留出人物视线所指的空间，用侧面与停顿表达反应。"],
        motion:["行动","沿动作方向留白，用前后景表现去向。","借环境参照物交代运动方向和距离，保持轴线。"],
        silence:["余韵","在动作结束处留白，允许背影、环境或物件承接情绪。","让静下来的空间或留下的痕迹承担情绪。"],
        voice:["对白","以说话和倾听的方向组织画面，保留台词的情绪。","用说话者侧面或听者的反应延续视线关系。"],
        light:["氛围","让真实光源引导视线，保留环境的层次。","用受光面的变化自然带出画面重心。"],
        observe:["观察","从现场寻找值得停留的一处，不必让人物面对镜头。","改变观察距离或焦点，保留现场的相对位置。"]
    }[beat];
    const visibleLight = witnessed(input.focus) + " " + witnessed(input.preceding);
    const light = /夜|暮|灯|烛|月光|night|lantern|moon/i.test(visibleLight)
        ? "保留现场明暗差和光源方向，不额外打亮人脸。"
        : /雾|雨|雪|mist|rain|snow/i.test(visibleLight)
        ? "让空气和表面反光体现当下天气，不改变时段。"
        : "用现场光源和材质反射组织色彩。";

    // Each state channel takes its last witnessed clause. A release, a new
    // owner, a move, or recovery removes the previous positive description.
    const channels = [
        ["站位", /左侧|右侧|左边|右边|窗边|桌边|身后|面前|对面|身旁|并肩|门边|站在|坐在|背对|退开|走开|离开|移到|转身|behind|beside|opposite|on the (?:left|right)|left the|turns? away/i],
        ["视线", /看向|望向|注视|斜睨|对视|移开目光|垂眼|低头|闭眼|目光|眼神|gaze|looks? (?:at|away)|eyes closed/i],
        ["持物", /手持|拿着|提着|提灯|持伞|举着|攥着|握着|握住|接过|交给|递给|放下|松开|丢下|扔掉|空手|两手空空|左手|右手|holds?|carrying|lets? go|puts? down|handed/i],
        ["伤势", /受伤|伤口|包扎|流血|渗血|止血|痊愈|愈合|伤好|wound|blood|bandag|healed/i],
        ["干湿", /淋湿|湿透|湿漉|浸湿|滴水|擦干|烘干|干透|已干|drenched|soaked|wet\b|dried|dry\b/i],
        ["门", /门[扉]?(?:开|关|敞|紧闭)|门.{0,4}(?:打开|敞开|关上|关闭|半开|虚掩|合拢)|(?:推开|关上).*门|door/i],
        ["窗", /窗[户]?(?:开|关|敞|紧闭)|窗.{0,4}(?:打开|敞开|关上|关闭|半开|虚掩|合拢)|(?:推开|关上).*窗|window/i],
        ["桌面", /桌上|桌面|空桌|案上|柜台|table/i],
        ["布局", /倒塌|坍塌|台阶|墙角|屋[内外]|架上|石凳|屏风|stairs|collapsed/i]
    ];
    const scenery = new Set(["布局","门","窗","桌面"]);
    const rearranged = /拿起|拿走|取走|取下|收走|带走|拾起|放下|放到|放回|推开|打开|关上|合上|拉开|撤掉|清空|踢翻|掀翻|移走|毁掉|pick(?:ed|s)? up|took|remov|open(?:ed|s)|clos(?:ed|es)/i;
    const memory = [];
    for (const actor of input.stage) {
        const latest = new Map();
        const interactions = new Set(actor.interactions || []);
        function observe(clauses, earlier) {
            for (const clause of clauses) {
                // A failed or intended transfer leaves the current owner intact.
                // A stated absence ("手里已经没有伞") still supersedes old state.
                const observation = clause.split(/但是|然而|却|\bbut\b/iu).pop().trim();
                if (prospective.test(observation)) continue;
                if (denied.test(observation) && /交给|递给|接过|放下|松开|扔掉|丢下|移到|走开|离开|转身|闭眼|擦干|愈合|移开|hand|release|let go|leave|turn away/i.test(observation)) continue;
                const named = actor.environment && interactions.has(clause);
                if (named && (!rearranged.test(observation) || denied.test(observation))) continue;
                for (const [key, re] of channels) {
                    if (Boolean(actor.environment) !== scenery.has(key)) continue;
                    if (re.test(observation) || (key === "持物" && /手里.{0,6}(?:没有|空了)|手中.{0,6}(?:没有|空了)/u.test(observation)))
                        latest.set(key, {clause:observation, earlier:earlier && !named});
                }
            }
        }
        observe(actor.prior, true);
        observe(actor.current, false);
        const used = new Set();
        for (const [, entry] of latest) {
            if (!entry.earlier || used.has(entry.clause)) continue;
            if (/交给|递给|放下|松开|丢下|扔掉|移开目光|走开|离开|turns? away|lets? go|puts? down|handed/i.test(entry.clause)) continue;
            // Do not carry half an older clause when part of it has changed.
            if (channels.some(([k,re]) => scenery.has(k) === Boolean(actor.environment) &&
                re.test(entry.clause) && latest.get(k)?.clause !== entry.clause)) continue;
            used.add(entry.clause);
            memory.push(actor.name + " · " + entry.clause);
        }
    }
    const acting = [];
    for (const a of input.cast) {
        const moves = [];
        const emotions = (a.observed || "").match(/(?:并未|没有|不再|不|未曾|并不)?(?:紧张|不安|焦虑|犹豫|释然|安心|松了口气|放松|悲伤|伤心|难过|哀恸|愤怒|气愤|恼火)|(?:no longer |not )?(?:nervous|anxi|hesitat|relie[fv]|grie[fv]|sorrow|anger|angry)/gi);
        const currentMood = emotions ? emotions[emotions.length-1] : a.emotion;
        const mood = /^(?:并未|没有|不再|不(?!安)|未曾|并不|not |no longer )/i.test(currentMood) ? "" : currentMood;
        if (/戒备|审慎|谨慎|警觉|背叛|欺骗|失信|cautious|betray|wary/i.test(a.temperament + " " + a.experience))
            moves.push("先观察对方的反应，重心略有保留");
        else if (/温柔|体贴|照顾|善解|gentle|caring/i.test(a.temperament))
            moves.push("留意对方的动作，姿态自然放松");
        else if (/急躁|冲动|直率|impulsive/i.test(a.temperament))
            moves.push("动作比表情更早显出反应");
        else if (/沉静|冷静|内敛|寡言|克制|quiet|reserved/i.test(a.temperament))
            moves.push("让细小的视线变化代替夸张表情");
        if (/紧张|不安|焦虑|犹豫|nervous|anxi|hesitat/i.test(mood)) {
            if (/摩挲|抚弄|捻|rub|fidget/i.test(a.habit) && /玉戒|指环|戒指|ring\b/i.test(a.habit))
                moves.push("若戒指在场且手空闲，可让指腹轻触戒面");
            else if (/衣角|衣袖|袖口|sleeve/i.test(a.habit)) moves.push("空闲时可下意识捏住袖口");
            else moves.push("可在动作间留下短暂停顿");
        } else if (/释然|安心|松了口气|放松|relie[fv]/i.test(mood)) moves.push("肩颈稍松，动作从容下来");
        else if (/悲伤|伤心|难过|哀恸|grie[fv]|sorrow/i.test(mood)) moves.push("可用停住的视线和缓慢的动作表现低落");
        else if (/愤怒|气愤|恼火|anger|angry/i.test(mood)) moves.push("用收紧的下颌或重心变化表现情绪");
        else if (/偏头|歪头|tilt/i.test(a.habit)) moves.push("倾听时可自然地略偏头");
        for (const partner of a.partners) {
            const active = key => {
                const text = String(partner.bond[key] || "").trim();
                if (!text || /^(?:无|没有|低|不|否|未|很低|极低|none|low|false)/i.test(text)) return false;
                return isNaN(Number(text)) ? /高|强|深|亲近|信任|亲密|依赖|防备|戒备|警惕|爱慕|亲友|朋友|敌对|敌人|亲人|信赖|strong|high|close/i.test(text) : Number(text)>0;
            };
            const caution = active("vigilance") || active("resentment");
            const close = active("trust") || active("closeness") || active("affection");
            if (caution || close) moves.push("面对" + partner.name + (caution && close ? "时关切中仍留一点迟疑" :
                caution ? "时注意对方动向，保留距离" : "时互动自然，视线可以多停留一瞬"));
        }
        if (moves.length) acting.push(a.name + " · " + moves.join("，"));
    }
    const slot = Math.abs(input.position) % 4;
    let camera = framing[slot % 2 + 1];
    if (slot === 2) camera = beat === "silence"
        ? "让留下的痕迹成为焦点，给画面留出安静的空间。"
        : "让最能传达变化的细节成为焦点，借前景联系此前的空间。";
    if (slot === 3) camera = "从环境一侧观察余下的动作或痕迹，用留白延续视线和去向。";
    if (input.style === "epic" && (beat === "world" || beat === "motion"))
        camera += "利用尺度对照表现这一刻的影响。";
    else if (input.style === "intimate" && (s.exchange || s.reaction || s.voice))
        camera += "靠近细微反应，不要求对镜头表演。";
    else if (input.style === "documentary") camera += "保留自然的遮挡与偶然入画的细节。";
    return JSON.stringify({beat:framing[0], camera, light, acting, memory});
})
"""#
}
