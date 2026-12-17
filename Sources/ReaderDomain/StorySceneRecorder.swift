import Foundation
import JavaScriptCore

/// All strings below are plain data. The recorder has no host bridge, storage, network or script hook.
/// Read the visible version first. A preset may have removed its summary from that version.
enum StorySceneRecorder {
    struct Person: Codable, Equatable, Sendable {
        var id: UUID?
        var name: String
        var fields: [String: String] = [:]
        var paragraph: Int
        var origin: StoryPersonOrigin = .story
        var create = false
        var newIdentity = false
        var externalID: String?
        var newBody = false
        var reason = ""
        var appearance = ""
        var outfit = ""
        var props = ""
        var relationTarget = ""
        var relation: [String: String] = [:]
    }

    struct Appointment: Codable, Equatable, Sendable {
        let title: String
        let afterMinutes: Int
        let certain: Bool
        let subjects: [String]
        let source: String
    }

    struct Report: Codable, Equatable, Sendable {
        let text, channel: String
        let rumor: Bool
        let witnesses: [String]
    }

    struct Result: Codable, Equatable, Sendable {
        var time = "", location = "", weather = "", summary = "", snapshot = "", closing = ""
        var present: [String]?
        /// Public mentions awaiting the authorized people assessment. A
        /// phrase or aside is never itself a new record in the hand.
        var castHints: [String]?
        var castWithheld: Bool?
        var items: [String]?
        var elapsed = 0
        var changes: [Person] = []
        var appointments: [Appointment] = []
        var reports: [Report] = []
        var paragraphs: [String] = []
        var images: [Int] = []
        var imageOrder: StoryShotOrder?
        var tags: [String] = []
        var managed: [String] = []
        var important = false
        var jumps: [Int] = []
    }

    /// Disabled preset entries cannot reactivate a format by hiding it in a regex result.
    static func disabledTags(in entries: [StoryPresetEntry], settings: StoryWorldSettings) -> Set<String> {
        Set(settings.extraction.names.filter { tag in
            let declarations = entries.filter { $0.content.localizedCaseInsensitiveContains("<\(tag)>") }
            return !declarations.isEmpty && !declarations.contains(where: \.enabled)
        })
    }

    struct Name: Encodable {
        let id: UUID
        let name: String
        let aliases: [String]
    }

    /// A scheduled task can publish mapped variables after the original scene
    /// was recorded. Never parse the turn's prose or its tags a second time.
    static func parseChangedVariables(_ values: [String: String], sheets: [StoryCharacterVisualSheet],
                                      settings: StoryWorldSettings) throws -> Result {
        guard !values.isEmpty, settings.enabled, settings.extraction.pluginVariables else { return Result() }
        var local = settings
        local.extraction.narration = false
        local.extraction.presetSummaries = false
        return try parse(text: "", sheets: sheets, variables: values, settings: local)
    }

    static func parse(text: String, raw: String? = nil, sheets: [StoryCharacterVisualSheet],
                      variables: [String: String] = [:], excluding: Set<String> = [],
                      settings: StoryWorldSettings = .init(), previousTime: String = "") throws -> Result {
        guard settings.enabled else { return Result() }
        let extraction = settings.extraction
        let segments = StoryImageTagParser.split(text)
        let parts: [[String: String]] = segments.map {
            switch $0 {
            case .text(let value): ["text": value]
            case .imagePrompt: ["image": "1"]
            }
        }
        let names = sheets.filter { $0.dossier.isKnown }.map { Name(id: $0.id, name: $0.name, aliases: $0.aliases) }
        let input: [String: Any] = [
            "parts": parts, "previousTime": previousTime, "raw": (extraction.presetSummaries && raw != text) ? (raw ?? "") : "",
            "vars": extraction.pluginVariables ? variables : [:], "tags": extraction.names,
            "excluded": Array(excluding), "summaries": extraction.presetSummaries,
            "labels": extraction.fieldMap, "paths": extraction.pathMap, "narration": extraction.narration,
            "reviewCast": settings.people && settings.automaticPeople && settings.strategy != .lean,
            "names": try JSONSerialization.jsonObject(with: JSONEncoder().encode(names)),
            "calendar": ["year": settings.daysPerYear, "month": settings.daysPerMonth, "day": settings.hoursPerDay]
        ]
        let request = try JSONSerialization.data(withJSONObject: input)
        guard let context = JSContext(), let recorder = context.evaluateScript(program),
              let value = recorder.call(withArguments: [String(decoding: request, as: UTF8.self)]),
              context.exception == nil, let json = value.toString() else { throw StoryTaskProblem.noEvidence }
        var result = try JSONDecoder().decode(Result.self, from: Data(json.utf8))
        if !result.images.isEmpty { result.imageOrder = StoryShotOrder(text: text, segments: segments) }
        return result
    }

    // Kept as one pure function so the exact parser can be exercised by the desktop regression suite.
    static let program = #"""
(function record(json) {
    "use strict";
    const input = JSON.parse(json);
    const result = {time:"",location:"",weather:"",summary:"",snapshot:"",closing:"", elapsed:0,
        changes:[], appointments:[], reports:[], paragraphs:[], images:[], tags:[], managed:[], important:false, jumps:[]};
    const own = (obj,k) => obj != null && Object.prototype.hasOwnProperty.call(obj,k);
    const dict = () => Object.create(null);
    const text = v => typeof v === "string" ? v.trim() : typeof v === "number" && Number.isFinite(v) ? String(v) : "";
    const key = v => text(v).normalize("NFKC").trim().toLowerCase();
    const unique = list => [...new Set(list)];
    const items = v => unique((Array.isArray(v) ? v : text(v).split(/[、,，;；|/]/)).map(text).filter(Boolean));
    // Extension storage often represents flags as strings, even at nested paths.
    const declared = value => value === true || /^(?:true|1|yes|是|已知|公开)$/i.test(text(value));
    // A variable can outlive its producer. Use the same public boundary now
    // and on subsequent turns, including every parent in a mapped path.
    const withheldKeys = ["private","hidden","secret","spoilerGuard","保密","隐藏"];
    const disclosedKeys = ["known","isKnown","playerKnows","publicExcerpt","玩家已知","已公开"];
    const scopeKeys = ["visibility","可见性"];
    const visible = obj => obj && typeof obj === "object" &&
        withheldKeys.every(k =>
            !own(obj,k) || obj[k] === false || /^(?:0|false|no|否)$/i.test(text(obj[k]))) &&
        disclosedKeys.every(k =>
            !own(obj,k) || declared(obj[k])) &&
        scopeKeys.every(k =>
            !own(obj,k) || /^(?:public|visible|known|公开|已知|玩家已知)$/i.test(text(obj[k])));
    const flagNames = new Map([...withheldKeys,...disclosedKeys,...scopeKeys].map(k=>[key(k),k]));
    function withheldText(s) {
        if (!/[：:=]/.test(s)) return false;
        const labels = /(?:^|[。！？!?，,;；|｜\n])\s*[-*•#]*\s*[【\[]?([A-Za-z\u4e00-\u9fff]+)[】\]]?\s*[：:=]\s*([^。！？!?，,;；|｜\n]*)/g;
        for (const match of s.matchAll(labels)) {
            const flag = flagNames.get(key(match[1]));
            if (flag && !visible({[flag]:match[2]})) return true;
        }
        return false;
    }
    const unknown = /^(?:未知|暂不明|待定|未揭晓|未公开|无资料|不详|null|undefined|\?+|？+|n\/a|unknown|tbd)$/i;
    const privateCue = /(?:玩家(?:还|并|尚)?不知|未揭[晓露]|未公开|隐藏事实|幕后真相|秘密身份|仅供(?:模型|AI)|禁止剧透|未解锁)/i;
    // Screen the complete string before splitting a scene or snapshot on
    // punctuation. An enclosing private label must stay attached to its data.
    const privateBlock = /<!--|<\s*\/?(?:private|hidden|secret|background|thinking|thought|reasoning|scratchpad|cot|code|style|tool_call|tool_result|variables|mvu|updatevariable|json_?patch)\b|(?:^|[。！？!?，,;；|｜\n])\s*[-*•#]*\s*[【\[]?(?:幕后|隐藏|保密|隐私|仅供模型|未揭晓|未公开|玩家(?:暂|尚|还|并)?不知(?:情)?|秘密|private|hidden|secret)(?:事项|真相|信息|设定|事件|身份|计划|行动|剧情|事实)?(?:[】\]]|\s*[：:;；]|\s*$)/i;
    const clean = v => {
        const s = text(v).replace(/^[\s*•·]+|[\s*]+$/g,"").trim();
        // An interrupted JSON value must not become the literal name of a
        // location, an item, or a trait through the plain-text fallback.
        if (/^(?:\{|\[\s*[\[{"])/.test(s) || privateBlock.test(s) || withheldText(s)) return "";
        return unknown.test(s) || privateCue.test(s) || /<\s*(?:script|iframe|think|analysis)\b/i.test(s) ? "" : s;
    };
    const parseObject = x => {
        if (x && typeof x === "object") return x;
        if (!/^\s*[\[{]/.test(text(x))) return null;
        try { const decoded = JSON.parse(text(x)); return typeof decoded === "object" ? decoded : null; }
        catch { return null; }
    };
    const variable = (obj,p) => {
        if (p.split(".").some(part => ["__proto__","prototype","constructor"].includes(part))) return null;
        if (own(obj,p)) return obj[p];
        let v = obj;
        for (const part of p.split(".")) {
            if (typeof v === "string") v = parseObject(v);
            if (!visible(v) || !own(v,part)) return null;
            v = v[part];
        }
        return v;
    };
    const protectedTags = new Set(["think","thinking","analysis","reasoning","scratchpad","script","style","iframe",
        "private","secret","hidden","thought","thought_process","think_nya","think_nya~","report_nya","report_nya~",
        "background","comment","character_dossier","cot","details","html","code","pre","选项","options","choices",
        "updatevariable","variables","mvu","yj_memory_v1","yj_recall_v1","tool_call","tool_result"]);
    const configured = new Set(input.tags.map(key));
    const excluded = new Set(input.excluded.map(key));
    const summaries = [];
    // Discard unclosed protected regions including reasoning, not just paired tags.
    function splitRegions(source, collect) {
        let out = "", start = 0, block = "", inner = "", nested = 0, match;
        const token = /<\s*(\/?)\s*([^\s/>]+)(?:\s+[^<>]*?)?\s*\/?>/g;
        // Markup in examples, HTML comments and plugin code is not an observation.
        source = source.replace(/<!--[\s\S]*?(?:-->|$)/g,"\n")
            .replace(/```[^\n`]*\n?([\s\S]*?)(?:```|$)/g, (full, body) =>
                /^\s*```(?:json)?\s*[\[{]/i.test(full) && !/<\s*[A-Za-z\u4e00-\u9fff]/.test(body) ? full : "\n");
        while ((match = token.exec(source))) {
            const name = key(match[2]), closing = !!match[1];
            const prior = source.slice(start,match.index);
            if (!block) out += prior;
            else if (collect && configured.has(block)) inner += prior;
            start = token.lastIndex;
            if (!block) {
                if (!closing && (configured.has(name) || protectedTags.has(name)) && !/\/\s*>$/.test(match[0])) {
                    block = name; inner = ""; nested = 1;
                } else if (name === "br" || name === "p" || name === "div") out += "\n";
            } else if (name === block) {
                nested += closing ? -1 : 1;
                if (!nested) {
                    if (collect && configured.has(name) && !excluded.has(name) && !protectedTags.has(name)) {
                        summaries.push([name,inner.trim()]);
                    }
                    block = ""; out += "\n";
                }
            } else if (collect && configured.has(block)) {
                if (protectedTags.has(name)) inner += "【仅供模型】";
                else if (name === "br" || name === "p") inner += "\n";
            }
        }
        return block ? out : out + source.slice(start);
    }
    // A private block can span an image delimiter. Delimiters inside protected blocks are never evidence.
    let marker = "\u0001YJ_SHOT\u0002";
    while (input.parts.some(p => (p.text || "").includes(marker))) marker += "_";
    let ordinal = 0;
    const marked = input.parts.map(x => x.image ? marker + (ordinal++) + marker : x.text).join("");
    result.images = new Array(ordinal).fill(-1);
    const visibleText = splitRegions(marked,input.summaries);
    const sections = visibleText.replace(/```[\s\S]*?(?:```|$)/g,"\n").split(marker);
    for (let i=0; i<sections.length; ++i) {
        if (i % 2) {
            // Preserve the original ordinal even if the previous tag was inside a hidden block.
            // -2 is the opening instant before any paragraph. -1 remains an unobservable tag.
            result.images[Number(sections[i])] = result.paragraphs.length ? result.paragraphs.length-1 : -2;
        } else {
            for (const line of sections[i].split(/\r\n?|\n/)) {
                const paragraph = clean(line);
                if (paragraph) result.paragraphs.push(paragraph);
            }
        }
    }
    const end = Math.max(0,result.paragraphs.length-1);
    const cast = new Map(), aliases = new Map();
    for (const person of input.names) {
        if (!person.name) continue;
        cast.set(person.id,person);
        for (const term of [person.name,...(person.aliases || [])]) {
            if (!key(term)) continue;
            const old = aliases.get(key(term));
            aliases.set(key(term), old === undefined || old === person.id ? person.id : null);
        }
    }
    const who = name => cast.get(aliases.get(key(name)));
    const validName = s => s && !unknown.test(s) && !/^(?:无|无人|暂无|无人在场|未出现|不在场|空|其他人|其余人|等人|所有人|众人|人群|围观学子|围观群众|围观人群|旁观者|路人|观众|看客|我|你|她|他|它|none|nobody|null)$/i.test(s) &&
        !/[。！？!?;；:：<>{}[\]\n]/.test(s) && !privateCue.test(s);
    const fields = {姓名:"name",人名:"name",角色名:"name",别名:"aliases",性别:"gender",生日:"birthday",年龄:"age",实际年龄:"age",外貌年龄:"apparentAge",
        种族:"species",势力:"faction",职业:"occupation",境界:"realm",身份:"identity",师承:"mentor",五官:"face",体型:"body",肤色:"skin",
        发色:"hairColor",瞳色:"eyeColor",特殊印记:"marks",发型:"hairstyle",饰品:"accessories",随身物品:"belongings",性格:"personality",
        喜好:"likes",爱好:"likes",习惯:"habits",说话习惯:"speech",口头禅:"speech",目标:"goal",当前目标:"goal",长期目标:"ambition",
        位置:"location",伤势:"injuries",情绪:"mood",状态:"condition",身体状态:"condition",动作:"action",当前行动:"action",
        生死:"life",在场:"presence",同行:"companionship",外貌:"appearance",衣服:"outfit",衣着:"outfit",服饰:"outfit",服装:"outfit",
        道具:"props",武器:"props",关系对象:"relationTarget",关系:"relation",已彻底换身体:"newBody"};
    const allowed = new Set([...Object.values(fields),"strengths","flaws","dislikes","past","regret","memories","values","obsession","attachment","skills"]);
    function personFields(raw) {
        const obj = dict();
        for (const [k,v] of Object.entries(raw)) obj[own(fields,k)?fields[k]:k] = v;
        if (typeof obj.id === "string" && cast.has(obj.id.toUpperCase())) obj.id = obj.id.toUpperCase();
        return obj;
    }
    function person(raw, origin, paragraph = end, create = false) {
        if (!visible(raw)) return;
        const obj = personFields(raw);
        const name = clean(obj.name);
        if (!validName(name)) return;
        const resolved = cast.get(obj.id) || who(name);
        const distinct = obj.newIdentity === true;
        const externalID = clean(obj.identityKey || (cast.has(obj.id) ? '' : obj.id));
        if (distinct && origin === "plugin" && !externalID && !cast.has(obj.id)) return;
        if (!distinct && !externalID && aliases.has(key(name)) && aliases.get(key(name)) === null && !cast.has(obj.id)) return;
        const event = {name,paragraph,origin,create,fields:dict(),newIdentity:distinct,newBody:false,reason:clean(obj.evidence),
            appearance:"",outfit:"",props:"",relationTarget:"",relation:dict()};
        if ((!distinct && resolved) || cast.has(obj.id)) event.id = resolved.id;
        if (externalID) event.externalID = externalID;
        if (!event.id && !create) return;
        for (const [k,rawValue] of Object.entries(obj)) {
            if (k === "name" || !allowed.has(k)) continue;
            const value = k === "aliases" ? items(rawValue).map(clean)
                .filter(alias=>validName(alias) && !hiddenPeople.has(key(alias))).join("、") : clean(rawValue);
            if (k === "newBody") {
                event.newBody = rawValue === true || /^(?:confirmed|已确认|已彻底更换)$/.test(value);
            } else if (k === "relation" && visible(rawValue)) {
                for (const [axis,val] of Object.entries(rawValue)) if (clean(val)) event.relation[axis] = clean(val);
            } else if (value) {
                if (["appearance","outfit","props","relationTarget"].includes(k)) event[k] = value;
                else event.fields[k] = value;
            }
        }
        if (hiddenPeople.has(key(event.relationTarget))) {
            event.relationTarget = "";
            event.relation = dict();
        }
        if (!Object.keys(event.fields).length && !event.newBody && !event.appearance && !event.outfit && !event.props && !Object.keys(event.relation).length) return;
        if (event.newBody || event.fields.life || event.fields.companionship || event.fields.hairColor || event.relationTarget) result.important = true;
        result.changes.push(event);
    }
    const calendar = input.calendar;
    function number(s) {
        if (/^\d+$/.test(s)) return Number(s);
        const digits = "零一二三四五六七八九", units = {十:10,百:100,千:1000,万:10000,亿:100000000};
        let n = 0, small = 0, whole = 0;
        for (const ch of s.replace(/两/g,"二").replace(/〇/g,"零")) {
            if (digits.includes(ch)) n = n * 10 + digits.indexOf(ch);
            else if (units[ch] && units[ch] < 10000) { small += (n || 1)*units[ch]; n = 0; }
            else if (units[ch]) { whole += (small + n || 1)*units[ch]; small = n = 0; }
            else return 0;
        }
        return whole+small+n;
    }
    // A fully stated calendar change is evidence. Partial labels, different eras, reversed
    // dates and vague time-of-day words never silently become an elapsed interval.
    function stamp(value) {
        const m = text(value).normalize("NFKC").match(/^([^\s年]*?历)?\s*([零〇一二两三四五六七八九十百千万亿\d]+)年\s*([零〇一二两三四五六七八九十百\d]+)月\s*初?([零〇一二两三四五六七八九十百\d]+)(?:日|号)(?:\s*(\d{1,2}):(\d{2}))?$/);
        if (!m) return null;
        const y = number(m[2]), month = number(m[3]), day = number(m[4]);
        const hour = Number(m[5] || 0), minute = Number(m[6] || 0);
        const dayIndex = (month-1)*calendar.month + day-1;
        if (!y || !month || !day || day > calendar.month || dayIndex >= calendar.year ||
            hour >= calendar.day || minute >= 60) return null;
        const offset = (((y-1)*calendar.year + dayIndex)*calendar.day + hour)*60 + minute;
        return Number.isSafeInteger(offset) ? {era:m[1]||"",offset,precise:!!m[5]} : null;
    }
    function duration(s) {
        const matches = text(s).matchAll(/(半|[零〇一二两三四五六七八九十百千万亿\d]+)(?:个)?(年|月|天|日|时辰|小时|刻钟|分钟|分)/g);
        const factors = {年:calendar.year*calendar.day*60,月:calendar.month*calendar.day*60,天:calendar.day*60,日:calendar.day*60,时辰:120,小时:60,刻钟:15,分钟:1,分:1};
        let total = 0;
        for (const m of matches) total += (m[1] === "半" ? 0.5 : number(m[1]))*factors[m[2]];
        return Number.isSafeInteger(total) && total > 0 ? total : 0;
    }
    const uncertain = /(?:准备|打算|计划|将要|将会|希望|想要|欲|如果|假如|倘若|也许|可能|大概|传说|据说|听说|传闻|谣言|谣传|流言|讹传|误传|误报|传言|假消息|似乎|仿佛|声称|以为|担心|梦见|梦中|回忆起|昔日|当年|曾经|原定|约定|相约|承诺|预言|预定|预计|预备|猜测|恐怕|未曾|未能|没能|没有|并未|尚未|不曾|并非|未必|否认|被打断|中断|打断|失败|[？?])/;
    const durationPattern = "(?:半|[零〇一二两三四五六七八九十百千万亿\\d]+)(?:个)?(?:年|月|天|日|时辰|小时|刻钟|分钟)";
    const passed = new RegExp("(?:^|[，,。；;！!：:\\s])(?:转眼|转瞬|一晃|又|已过了?|时间过去了?|时光流逝了?|时隔)?("+durationPattern+")(?:(?:之|以)?后|过去了?|已过|匆匆而过)");
    const secluded = new RegExp("闭关(?:了|整整)?("+durationPattern+")[^。！？!?]*(?:出关|破关而出|重见天日|结束了闭关)");
    const illusion = /(?:幻术|幻象|幻觉|假象|伪装|易容|障眼法|错觉|一场梦|幻境|并未换身|假消息|谣言|暂时的|临时的|短暂的)/;
    const retraction = /^(?:原来|其实|但|却|可|这|那|才发现|后来发现|才知道|只不过|不过|只是|实则|实为|实际|仅是|竟是|全是)/;
    const retractsBody = text => text.split(/[,，]/).some(part => retraction.test(part.trim()) && illusion.test(part));
    const fading = /^(?:的)?(?:青丝|黑发|长发|短发|头发|发丝)(?:一点点|慢慢|正|开始)?(?:逐渐|渐渐|渐|正在|一点点)(?:变|转|褪)?(?:为|成)?(?:银|雪)?白(?:色)?/;
    const whitening = /^(?:的)?(?:一夜白头|一夜白发|青丝成雪|头发尽白|满头白发|(?:黑发|长发|短发|青丝|发丝|发色|头发|秀发)(?:已经|尽数|全部|一夜|彻底|已|完全|终于|瞬间|尽)*(?:(?:从|由)(?:乌|漆)?黑(?:色)?(?:逐渐|渐渐|一点点|慢慢)?)?(?:变|化|转|染|褪)(?:得|为|成|作)?(?:雪|银)?白(?:色)?)/;
    const darkening = /^(?:的)?(?:白发|长发|短发|头发|发色|银发)(?:重新|恢复|又|已|再次)*(?:(?:从|由)(?:雪|银)?白(?:色)?)?(?:变|转|化|染|恢复)(?:回|为|成)?(?:乌|漆)?黑(?:色)?/;
    const dressed = /^(?:已|刚刚|随即|又|刚)?(?:换上|换成|披上|穿上)(?:了)?(?:一件|一袭|一身)?([^,。!？?、；;]*?(?:衣袍|衣裙|衣服|道袍|长袍|衣衫|长裙|披风|礼服|铠甲|盔甲|外套|裙装|衣|裙|衫|袍|甲))/;
    // Carry a subject only through adjacent unambiguous visual predicates.
    // A new noun or an intervening action ends the chain.
    function observedLook(clause,change) {
        for (const part of clause.split(/[,、]/)) {
            const value = part.trim().replace(/^(?:并且|随之|然后|随即|接着|同时|紧接着|转眼间|悄悄|并|又|也)\s*/,"");
            const match = value.match(fading) || value.match(whitening) || value.match(darkening) || value.match(dressed);
            if (!match || value.slice(match[0].length).startsWith("的")) break;
            if (match[1]) change.outfit = match[1];
            else change.hairColor = fading.test(value) ? "青丝渐白" : darkening.test(value) ? "黑发" : "白发";
            if (!/^(?:了|后|之后)?$/.test(value.slice(match[0].length))) break;
        }
    }
    function observed(paragraph, index) {
        // Statements inside quotations are not authoritative events.
        const narrative = paragraph.replace(/[“「『"][^”」』"\n]*(?:[”」』"]|$)/g,"");
        const sentences = narrative.split(/[。！!；;]/);
        for (const [position,sentence] of sentences.entries()) {
            if (!sentence || uncertain.test(sentence)) continue;
            const jumped = sentence.match(secluded) || sentence.match(passed);
            if (jumped) {
                const delta = duration(jumped[1]);
                if (delta && Number.isSafeInteger(result.elapsed + delta)) {
                    result.elapsed += delta;
                    result.jumps.push(index);
                }
            }
            if (!/(?:发|青丝|白头|衣|裙|袍|换上|披上|身死|离世|复活|假死|离队|同行|躯体|身体|肉身|失踪|去世|身亡)/.test(sentence)) continue;
            const matches = [], normalized = key(sentence);
            for (const [term,id] of aliases) {
                if (id == null || !canInfer(term,id)) continue;
                let cursor = 0;
                while (cursor < normalized.length) {
                    const at = normalized.indexOf(term,cursor);
                    if (at < 0) break;
                    cursor = at + term.length;
                    if (/^[a-z0-9_]/.test(term) && at > 0 && /[a-z0-9_]/.test(normalized[at-1])) continue;
                    if (/[a-z0-9_]$/.test(term) && cursor < normalized.length && /[a-z0-9_]/.test(normalized[cursor])) continue;
                    matches.push({at,id,term});
                }
            }
            matches.sort((a,b)=> a.at - b.at || b.term.length - a.term.length);
            const actors = [];
            let edge = 0;
            for (const m of matches) {
                if (m.at < edge) continue;
                actors.push(m);
                edge = m.at + m.term.length;
            }
            for (let i=0; i<actors.length; i++) {
                const current = actors[i], actor = cast.get(current.id);
                // Only unambiguous, directly predicated changes. A relative, a comparison,
                // or the person somebody saw is never the subject of a life/body change.
                const clause = normalized.slice(current.at + current.term.length, actors[i+1]?.at).trim();
                const change = {id:current.id,name:actor.name};
                const next = sentences[position+1] || "";
                const disguise = /(?:暂时|临时|短暂|片刻|一时)(?:的|地|换|占|而已|有效)/.test(clause) ||
                    retractsBody(clause) || retractsBody(next);
                if (!disguise && /^(?:已|已经)?(?:(?:彻底|完全|永久)(?:地)?(?:换成了?|换了|更换了?|换上了?|转入了?|占据了?)(?:另)?(?:一具|一个)?(?:全新|新的?|截然不同的|别人的)?(?:躯体|身体|肉身)|夺舍成功,?(?:已|并)?(?:拥有|占据|换上)(?:了)?(?:一具)?(?:新身体|新躯体|新肉身))(?:了)?(?:$|[,;。!]|之后|后,)/.test(clause)) change.newBody = true;
                observedLook(clause,change);
                if (/^(?:被证实|确认|确已|当场|已经|不幸|当夜|就此|终于)(?:身亡|离世|去世|身死)(?:了)?(?:$|[,;。!])/.test(clause)) change.life = "deceased";
                if (/^(?:死而复生|复活了|原来只是?假死|证实是?假死|重获新生)(?:了)?(?:$|[,;。!])/.test(clause)) change.life = "alive";
                if (/^(?:从此|突然|已经)?失踪(?:了)?(?:$|[,;。!])/.test(clause)) change.life = "missing";
                if (/^(?:已经|主动|正式)?离队(?:了)?(?:$|[,;。!])/.test(clause)) change.companionship = "departed";
                if (/^(?:决定|开始|继续)?(?:与我|随我|和我)同行(?:$|[,;。!])/.test(clause)) change.companionship = "travelling";
                if (change.newBody) change.evidence = sentence.trim();
                person(change,"story",index);
            }
        }
    }
    const labels = {
        时空与在场:"scene",时空:"scene",场景:"scene",当前场景:"scene",时间:"time",当前时间:"time",currentTime:"time",日期:"time",
        天气:"weather",气候:"weather",地点:"location",精确地点:"location",当前地点:"location",currentLocation:"location",
        在场:"present",在场人物:"present",在场角色:"present",出场人物:"present",presentCharacters:"present",
        本轮事件链:"summary",事件链:"summary",剧情摘要:"summary",本轮事件:"summary",摘要:"summary",小总结:"summary",events:"summary",
        当前状态快照:"snapshot",状态快照:"snapshot",当前状态:"snapshot",状态变化:"snapshot",快照:"snapshot",state:"snapshot",
        定格与伏笔:"closing",最后定格:"closing",定格:"closing",姿势:"closing",动作定格:"closing",pose:"closing",
        道具位置:"items",关键物品:"items",重要道具:"items",keyItems:"items",props:"items",
        人物:"people",角色:"people",人物状态:"people",characters:"people",时间跨度:"elapsed",实际经过:"elapsed",
        约定:"appointments",日程:"appointments",见闻:"reports",传闻:"rumors",news:"reports"
    };
    const accepted = new Set([...Object.values(labels),"elapsedMinutes"]);
    const lookup = s => {
        const name = text(s).replace(/^[\s\-*#【\[]+|[\]】\s*]+$/g,"");
        const mapped = own(input.labels,name) ? input.labels[name] : name;
        return own(labels,mapped) ? labels[mapped] : mapped;
    };
    const summary = dict(), plugin = dict();
    function collect(target,obj) {
        if (!visible(obj)) return;
        for (const [k,v] of Object.entries(obj)) {
            const field = lookup(k);
            if (!accepted.has(field)) continue;
            const value = parseObject(v) || v;
            if (typeof value === "string" && !clean(value)) continue;
            target[field] = value;
        }
    }
    function labeledLines(block,target) {
        const object = parseObject(block.replace(/^```(?:json)?\s*|\s*```$/gi,""));
        if (object) { collect(target,object); return; }
        if (/^\s*[\[{]/.test(block) && !/^\s*\[[^\[\]{}"]+\]\s*[：:]/.test(block)) return;
        if (withheldText(block)) return;
        let last = "";
        for (const row of block.split(/\r?\n/)) {
            const match = row.match(/^\s*[-*•#]*\s*(?:【([^】]+)】|\[([^\]]+)\]|([^：:]+?))[\s*]*[：:]\s*(.*)$/);
            if (privateBlock.test(row) ||
                /^\s*(?:[-*•#]\s*)?[【\[]?伏笔(?:事项|真相|信息|设定|事件|身份)?[】\]]?\s*(?:[：:]|$)/.test(row)) break;
            if (!match) {
                if (last && clean(row)) target[last] += "\n"+clean(row);
                continue;
            }
            const field = lookup(match[1] || match[2] || match[3]);
            last = accepted.has(field) ? field : "";
            if (last && clean(match[4])) target[last] = clean(match[4]);
        }
    }
    function takeSummaries() {
        for (const [tag,block] of summaries) {
            if (!block || block.includes(marker) || /【仅供模型】/.test(block)) continue;
            const local = dict();
            labeledLines(block,local);
            if (Object.keys(local).length) { Object.assign(summary,local); result.tags.push(tag); }
        }
    }
    takeSummaries();
    if (input.summaries && input.raw && !result.tags.length) {
        summaries.length = 0;
        splitRegions(input.raw,true);
        takeSummaries();
    }
    result.tags = unique(result.tags);
    for (const root of ["stat_data","xiaobaix","LittleWhiteBox","小白X","小白x","scene","场记"]) {
        const data = parseObject(variable(input.vars,root));
        if (!visible(data)) continue;
        for (const sub of ["世界","world","场景","场记","scene","public"]) {
            const node = parseObject(data[sub]);
            if (visible(node)) collect(plugin,node);
        }
        // Do not enumerate all actors in a plugin database as already known people.
        for (const [name,v] of Object.entries(data)) {
            const field = lookup(name);
            if (["time","weather","location","present","items"].includes(field)) collect(plugin,{[name]:v});
        }
    }
    for (const [name,v] of Object.entries(input.vars)) {
        const field = lookup(name);
        if (["time","weather","location","present","items"].includes(field)) collect(plugin,{[name]:parseObject(v) || v});
    }
    for (const [path,k] of Object.entries(input.paths)) {
        const v = variable(input.vars,path);
        if (v != null) collect(plugin,{[k]:parseObject(v) || v});
    }
    function scene(target) {
        if (!target.scene) return;
        const nested = parseObject(target.scene);
        if (nested) { collect(target,nested); return; }
        const parts = clean(target.scene).split(/[；;，,|｜]/).map(clean).filter(Boolean);
        const plain = [];
        let last = "";
        for (const part of parts) {
            const match = part.replace(/^(在场人物|在场角色|出场人物)\s*(?:为|有|是)\s*[:：]?\s*/,"在场人物：").match(/^(时间|当前时间|时间\/天气|天气|地点|精确地点|当前地点|在场|在场人物|人物|在场角色)\s*[:：]\s*(.+)$/);
            if (match) {
                last = match[1] === "人物" ? "present" : match[1] === "时间/天气" ? "time" : lookup(match[1]);
                target[last] = clean(match[2].replace(/。$/,""));
            } else if (last === "present") target.present += "、"+part.replace(/。$/,"");
            else plain.push(part);
        }
        if (plain.length && /(?:年|月|日|时|刻|晨|夜|晚|午|黄昏|黎明|\d+:\d+)/.test(plain[0])) {
            target.time ||= plain.shift();
        }
        if (plain.length && /^(?:晴|阴|雨|雪|雾|多云|微风|小雨|大雨|风雪)/.test(plain[0])) target.weather ||= plain.shift();
        if (plain.length && !target.location) target.location = plain.shift();
        if (plain.length && !target.present) target.present = plain.join("、").replace(/。$/,"");
        if (typeof target.time === "string" && /[\/、]/.test(target.time)) {
            const parts = target.time.split(/[\/、]/);
            if (/(?:晴|阴|雨|雪|雾|云|风)/.test(parts[parts.length-1])) {
                target.weather ||= parts.pop();
                target.time = parts.join("/");
            }
        }
    }
    scene(summary); scene(plugin);
    // A state snapshot can describe public costume facts without defining a person.
    for (const source of [summary,plugin]) {
        const snapshot = parseObject(source.snapshot);
        if (snapshot) collect(source,snapshot);
    }
    const all = Object.assign(dict(),summary,plugin);
    result.managed = Object.keys(plugin).sort();
    for (const k of ["time","location","weather","summary","snapshot","closing"]) result[k] = clean(all[k]);
    if (result.closing) result.closing = result.closing.split(/(?:[；;。]\s*)?(?:未完成的?约定|伏笔|隐藏|未来|悬念|待揭晓|后续)/)[0].trim();
    // A bare name is evidence of presence, not a second identity. Resolve it
    // against the public, structured rows before using a saved name or alias.
    const hiddenPeople = new Set(), peopleRows = [];
    for (const [origin,people] of [["story",summary.people],["plugin",plugin.people]]) {
        const group = parseObject(people);
        if (!group) continue;
        const list = Array.isArray(group) ? group : group.name || group.姓名 || group.人名 || group.角色名 ? [group] :
            Object.entries(group).map(([name,v]) => v && typeof v === "object" ? {...v,name} : null);
        for (const row of list) {
            if (!row || typeof row !== "object") continue;
            const raw = personFields(row);
            const name = clean(raw.name);
            const terms = unique([name,...items(raw.aliases)].map(clean).filter(validName).map(key));
            if (!visible(group) || !visible(raw)) {
                for (const term of terms) hiddenPeople.add(term);
            } else if (validName(name)) peopleRows.push({origin,raw,name,terms});
        }
    }
    if (hiddenPeople.size) result.castWithheld = true;
    if (all.present != null) {
        const list = [];
        const review = input.reviewCast && !own(plugin,"present");
        const stated = new Set(peopleRows.flatMap(row=>row.terms));
        for (const raw of items(all.present)) {
            const clue = clean(raw.replace(/。$/,""));
            const name = clean(clue.replace(/[（(][^）)]*[）)]/g,""));
            if (!validName(name) || hiddenPeople.has(key(name))) continue;
            // A literal name explicitly listed as a structured value and
            // attested in the prose remains usable by immediate plugin events.
            const named = Array.isArray(all.present) && clue===name && result.paragraphs.some(p=>p.includes(name));
            if (review && !named && !aliases.has(key(name)) && !stated.has(key(name))) {
                if (clue && !Array.from(hiddenPeople).some(term=>key(clue).includes(term))) {
                    (result.castHints ||= []).push(clue);
                }
                continue;
            }
            list.push(name);
        }
        if (list.length || (Array.isArray(all.present) && !all.present.length) || /^(?:无|无人|空|none|nobody)$/i.test(text(all.present))) result.present = unique(list);
    }
    const listed = new Map((result.present || []).map(name=>[key(name),name]));
    const claims = new Map(), records = [], explicitPresence = new Set();
    for (const row of peopleRows) {
        const {raw,origin,name,terms} = row;
        const local = cast.get(raw.id) || (raw.newIdentity !== true && who(name));
        const known = [raw.isKnown,raw.known,raw.playerKnows,raw.玩家已知,raw.已公开].some(declared);
        if (hiddenPeople.has(key(name)) || !(listed.has(key(name)) || local || known ||
            (origin === "story" && result.paragraphs.some(p=>p.includes(name))))) continue;
        const external = clean(raw.identityKey || (cast.has(raw.id) ? "" : raw.id));
        row.localID = local?.id;
        row.owner = external ? origin+":"+external : row.localID || (raw.newIdentity === true ? row : "name:"+key(name));
        if (clean(raw.presence)) explicitPresence.add(row.owner);
        records.push(row);
        for (const term of terms) {
            const prior = claims.get(term);
            claims.set(term, prior === undefined || prior?.owner === row.owner ? row : null);
        }
    }
    // Unqualified prose or snapshot text must not change an older namesake
    // when the scene introduces a different person under the same name.
    function canInfer(term,id) {
        if (hiddenPeople.has(term)) return false;
        const claim = claims.get(term);
        return claim === undefined || (claim !== null && claim.localID === id && id != null);
    }
    if (input.narration) result.paragraphs.forEach(observed);
    if (all.items != null) {
        const list = items(all.items).map(clean).filter(Boolean);
        if (list.length || Array.isArray(all.items)) result.items = list;
    }
    if (all.elapsedMinutes != null || all.elapsed != null) {
        const amount = all.elapsedMinutes != null ? (/^\d+$/.test(text(all.elapsedMinutes)) ? Number(all.elapsedMinutes) : NaN) : duration(all.elapsed);
        if (Number.isSafeInteger(amount) && amount >= 0 && !uncertain.test(text(all.elapsed))) {
            result.elapsed = amount;
            if (amount > 0 && !result.jumps.length) result.jumps.push(end);
        }
    } else if (!result.elapsed && result.summary && !uncertain.test(result.summary)) {
        const jump = result.summary.match(secluded) || result.summary.match(passed);
        if (jump) { result.elapsed = duration(jump[1]); result.jumps.push(end); }
    }
    if (!result.elapsed && all.elapsedMinutes == null && all.elapsed == null) {
        const from = stamp(input.previousTime), to = stamp(result.time);
        if (from && to && from.era === to.era && from.precise === to.precise && to.offset > from.offset) {
            result.elapsed = to.offset - from.offset;
            result.jumps.push(end);
        }
    }
    for (const [term,name] of listed) {
        const row = claims.get(term);
        if (row === undefined) {
            person({name,presence:"present"},own(plugin,"present")?"plugin":"story",end,true);
        } else if (row && !explicitPresence.has(row.owner)) {
            // An alias shared with somebody else cannot transfer presence.
            if (term !== key(row.name) && aliases.has(term) && aliases.get(term) !== row.localID) continue;
            row.raw.presence = "present";
            explicitPresence.add(row.owner);
        }
    }
    if (result.snapshot && hiddenPeople.size) {
        // The raw snapshot is also archived with the frame. Keep no private row
        // there after its structured fields have been screened above.
        result.snapshot = parseObject(result.snapshot) ? "" : result.snapshot.split(/[；;\n。]/)
            .filter(row=>!hiddenPeople.has(key(row.split(/[：:]/,1)[0].replace(/^[-*•\s]+/,"")))).join("；");
    }
    if (result.snapshot && !parseObject(result.snapshot)) {
        const origin = own(plugin,"snapshot") ? "plugin" : "story";
        for (const row of result.snapshot.split(/[；;\n。]/)) {
            const m = row.trim().match(/^([^：:，,]+)[:：](.*)$/);
            if (!m) continue;
            const name = clean(m[1].replace(/^[-*•\s]+/,""));
            const term = key(name), claim = claims.get(term);
            if ((!who(name) && !listed.has(term)) || hiddenPeople.has(term) || claim === null) continue;
            const raw = {name};
            for (const item of m[2].split(/[,，、]/)) {
                const field = item.trim().match(/^([^：:=]+)\s*[:：=]\s*(.*)$/);
                if (field) raw[field[1].trim()] = field[2];
                else if (/^(?:身穿|穿着|穿|身披|换上|衣着为)/.test(item.trim())) raw.outfit = item.trim().replace(/^(?:身穿|穿着|穿|身披|换上|衣着为)/,"");
                else if (/^(?:黑|白|银|青|乌|红|蓝|金)(?:色)?(?:长|短)?发$/.test(item.trim())) raw.hairColor = item.trim();
            }
            if (claim && !aliases.has(term) && term === key(claim.name) && visible(raw)) {
                // One newcomer, one event. Keep the snapshot's visible details
                // without overwriting more precise structured observations.
                for (const [field,value] of Object.entries(personFields(raw))) {
                    if (allowed.has(field) && !own(claim.raw,field)) claim.raw[field] = value;
                }
            } else if (canInfer(term,who(name)?.id)) {
                person(raw,origin,end,true);
            }
        }
    }
    for (const {raw,origin,name} of records) {
        if (claims.get(key(name)) === null && !raw.newIdentity && !raw.id && !raw.identityKey) continue;
        const position = Number.isInteger(raw.paragraph) && raw.paragraph >= 1 && raw.paragraph <= result.paragraphs.length ? raw.paragraph-1 : end;
        person(raw,origin,position,true);
    }
    const rows = value => {
        const parsed = parseObject(value);
        return Array.isArray(parsed) ? parsed : parsed ? [parsed] : clean(value) ? [clean(value)] : [];
    };
    for (const row of rows(all.appointments)) {
        if (!visible(row) || !clean(row.title)) continue;
        const delay = row.afterMinutes != null ? (/^\d+$/.test(text(row.afterMinutes)) ? Number(row.afterMinutes) : NaN) : duration(row.after);
        if (row.afterMinutes == null && (!delay || uncertain.test(text(row.after)))) continue;
        if (!Number.isSafeInteger(delay) || delay < 0 || (!row.after && row.afterMinutes == null)) continue;
        result.appointments.push({title:clean(row.title),afterMinutes:delay,certain:row.certain===true,
            subjects:items(row.subjects).filter(validName),source:"场记"});
    }
    for (const kind of ["reports","rumors"]) {
        for (const row of rows(all[kind])) {
            if (typeof row !== "string" && !visible(row)) continue;
            const content = clean(typeof row === "string" ? row : row.text);
            if (!content) continue;
            const rumor = kind === "rumors" || row.rumor === true || /^(?:听说|据说|传闻)/.test(content);
            result.reports.push({text:content,channel:clean(row.channel) || (rumor?"传闻":"见闻"),rumor,witnesses:items(row.witnesses).filter(validName)});
        }
    }
    // Stable sort preserves precedence within a shot. A plugin state is the final observation.
    result.changes.sort((a,b)=>a.paragraph-b.paragraph || Number(a.origin==="plugin")-Number(b.origin==="plugin"));
    if (result.elapsed >= calendar.day*60 || result.appointments.length) result.important = true;
    return JSON.stringify(result);
})
"""#
}
