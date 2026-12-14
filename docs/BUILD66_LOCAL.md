# 阅境 0.5.4 · Build 66 修订与交付记录

[当前状态](CURRENT_STATUS.md#build-66-交付记录) · [设备预登记](DEVICE_BATCHES.md#build-66-预登记) · [功能矩阵](STORY_TAVERN_PARITY_LOCAL.md#交付后本地修订) · [开发与验证](DEVELOPMENT.md)

2026-12-14　上次交付为 0.5.3 Build 65，产品 `01cbfc90c3`，登记 `4197312d91`。本批以该登记提交为比较基线，包含交付后的手牌、入口、导演、预设与协议、诊断、插件设置、EPUB 和工程修订。工程顺延到 0.5.4 Build 66。首轮提交 `0999318`，开发验证进度见下文。设备冻结和 IPA 的核验结果见[本批汇总](#原生核验与设备包)。

**本地结论**　十项问题已接入修复。交付前补查确认插件沿用预设会漏传采样参数，应用失败也可能清掉输入。两处已针对性修订。第二阶段暂缓。本批原生过程见[验证记录](#原生验证记录)，最新结果与设备状态以[版本页](CURRENT_STATUS.md#build-66-交付记录)为准。Build 65 用户遇到的首幕故障缺少当时的完整证据，不能追认现场根因。

## 一、纯酒馆核心链路

编号沿用独立审查。表中的验收路径列出需要证明的用户行为，原生用例执行情况统一见下方验证记录。

| 编号和入口 | 根因、实施与理由 | 影响范围及验收路径 |
| --- | --- | --- |
| P1-1　序幕后第一次发送 | 恢复导航新建了网页控制器，内置库只在初次启动时安装。将依赖安装移到[每次导航的共用入口](../App/Story/StoryPersistentWebHost.swift)，依赖随控制器安装一次。继续只允许确定未开始、未发送且设置一致的一次恢复。 | [WebKit 宿主测试](../Tests/YueJingHostTests/StoryTavernBrowserTests.swift)在首次正式载入前制造导航失败。查换页、依赖数量、脚本可用性和最终请求次数。点选与手输同文，防止重复执行。已启动、已取消及送达不明不重发。 |
| P1-2　Gemini 带工具的回复 | 插件处理后的正文参与了原始分段校验，执行工具后才发现续调无法恢复。[宿主](../App/Story/StoryPersistentWebHost.swift)区分输出处理前的原文和显示结果。[续调](../Sources/ReaderDomain/StoryBridgedToolConversation.swift)用原文，在[原生动作之前](../Sources/ReaderDomain/StoryModelTransport.swift)及[下一次组包时](../Sources/ReaderDomain/StoryTavernWireAdapter.swift)核对同一轮的请求和连接。 | 用合成 Gemini 返回的文字、函数和签名，经网页改写后续调。显示保留改写，第二次请求恢复原分段，处理器恰好一次。调换内容或前序消息时首次写入必须为零。原文与签名不写诊断。 |
| P1-3　整批工具调用 | 只查外层对象会让错误人物编号或数组项进入处理器。[共用声明检查](../Sources/ReaderDomain/StoryToolArgumentSchema.swift)核对嵌套必填项、类型、枚举、范围、数组及本地引用。[网页侧](../App/Story/StoryTavernBrowserRuntime.swift)也检查注册声明。先核对整批，再执行动作，保护主请求、独立请求、直接调用和原生 Gemini。未调用的额外声明不设阻碍。 | [调用批次](../Tests/ReaderDomainTests/StoryVirtualStreamTests.swift)包含先合法后非法、布尔冒充数值、混合归属、循环引用及长链。断言动作次数和能独立保留的完整正文。另测只在编辑器可见的字段不进入请求。未知扩展字段保留，不联网解引用。未承诺完整实现所有 JSON Schema 方言，外部动作执行后的失败也无法通用回滚。 |
| P2-9　文本补全打开网页处理 | 两份采样字段清单不一致，合法参数会挡住无工具请求。桥接和独立请求使用[预设采样能力](../Sources/ReaderDomain/StoryPresetParser.swift)判断，保留 `min_p` 和 `top_a`。 | [协议测试](../Tests/ReaderDomainTests/StoryHostGenerationRequestTests.swift)对比了组包结果，但独立请求手工传参，漏掉了预设到网页这一步。下方补查增加完整路径。模型协议不能表达的工具或字段仍需在发送前告知，不自动换协议。 |

### 交付前补查一　插件沿用预设

- [网页设置序列化](../App/Story/StoryGameplayEnhancementSheets.swift)原先漏投影 `min_p`、`top_a`、`repetition_penalty` 与 `seed`。[网页运行时](../App/Story/StoryTavernBrowserRuntime.swift)还漏读后两项，聊天服务指定预设时只核对名称。旧用例分别手填过网页值和桥接参数，因此组包通过也会漏报。
- 常驻页、手动页和预设刷新共用序列化。保留零值、已支持的采样别名、显式排除和原有模型默认值。请求明确沿用预设时才合并默认项。插件指定的值、输出长度和停词优先，关闭继承时不带入。保留模型绑定、原生授权、协议支持范围和原有的连接信息隔离。
- [宿主用例](../Tests/YueJingHostTests/StoryTavernBrowserTests.swift) `webKitImportedSamplingReachesIndependentChatAndTextRequests` 从文件导入到网页设置，在 WebKit 中调用连接管理、指定预设、原始生成和关闭继承四条路径。将网页桥接消息原样送到生产请求处理器，逐份核对聊天与文本的最终字节、次数、私密字段和故事回合。传输使用合成应答。Windows 只实跑网页部分并对照 Swift 源码。

## 二、数据边界与插件设置

| 编号和入口 | 根因、实施与理由 | 影响范围及验收路径 |
| --- | --- | --- |
| P1-5　旧预设重开和重导 | 历史归档已清掉结构化上传配置，普通提示条目还有完整副本。只按未清理原文或已知处理器名识别会漏掉陌生处理器。[清理器](../Sources/ReaderDomain/StoryPresetUploadPrivacy.swift)按原归档的连接字段处理规则还原比较条件，沿用[预设存储](../Sources/ReaderDomain/StoryPresetStore.swift)的并发保护。 | [从旧快照开始](../Tests/ReaderDomainTests/StoryPresetDependencyTests.swift)，重开、编辑、同文件再导入，核对最终提示与导出。普通网址、其他处理器、顺序和用户编辑保留。原文件不变。未发现能证明发生过上传的证据。 |
| P2-7　多个插件交错加载 | 等待 B 异步初始化时，A 晚到的控件会被分给 B。[宿主](../App/Story/StoryTavernBrowserRuntime.swift)只在同步调用内收集新增区域。异步挂载按明确或唯一归属识别，无法确认时保留原版入口。 | [两插件交错场景](../Tests/YueJingHostTests/StoryTavernBrowserTests.swift)核对无标识、明确标识和迟到控件。打开 B 不得改动 A，原版仍可操作。 |
| P2-8　单选后续选项 | 组合时只看首项声明，后续限制可能丢失。逐项合并真实控件和清单的可见、禁用及只读状态，提交前重读。当前选择受保护时不能靠更换其余选项绕过。 | 在同组加入隐藏、只读、禁用与合法选项。保存前改变限制，拒绝旧索引。当前选择隐藏或只读时，不能通过其他选项清除它。作者恢复普通选择后允许正常操作。合法切换只产生一次原控件操作。 |
| P2-10　修改后关闭和重进 | 全页存储变化可能来自无关插件。[原生回执](../App/Story/StoryNativePluginSettings.swift)只确认当前字段读回。保留插件自己的保存、应用和冲突处理逻辑。 | [真实设置入口](../Tests/YueJingUITests/ReadingFlowUITests.swift)切换两个开关。其一只改页面并写无关存储，另一个由插件保存。关闭、结束进程、重进，只恢复后者。浏览器可以验证页面事件与新文档，原生持久化需这条界面测试实跑。 |

### 交付前补查二　点击应用后保留草稿

- 原生输入框点击应用就清空本地状态。插件返回拒绝、异步抛错或页面重读时，旧值会替代用户输入。双开关的保存测试不经过文本编辑和失败后的回执。
- [设置面板](../App/Story/StoryPersistentWebHost.swift)在本次打开期间持有草稿。[共用输入控件](../App/Story/StoryNativePluginSettings.swift)按文档和控件版本隔离文本、多行、数字及需文本输入的范围值。只有本次提交仍对应当前草稿、页面确认并读回一致时才清除它。重读、切回原版再返回均不重发。原选项消失或页面失效时保留可复制的输入，不套用给新控件。用户可主动还原或放弃。关闭面板不将未确认内容写入偏好或存档。
- [界面用例](../Tests/YueJingUITests/ReadingFlowUITests.swift) `testStoryPluginDraftSurvivesVetoAndAsyncFailureUntilExplicitRetry` 经剧场和工坊输入一次。第一次拒绝后重读，第二次异步失败后切换面板，第三次手动应用后结束进程重开。每次核对输入、回执和次数，重开只看插件主动保存的值。宿主用例另查数字拒绝、旧回执、替换控件和换页。浏览器核对插件行为，SwiftUI 留稿与进程重启读回已在模拟器通过。

## 三、电影导演与图库

| 编号和入口 | 根因、实施与理由 | 影响范围及验收路径 |
| --- | --- | --- |
| P1-4　专业导演读取隐藏内容 | 专业导演原来从存档正文直接选段，遗漏剧场显示正则。[导演](../Sources/ReaderDomain/StoryIllustrationDirector.swift)和[直绘](../Sources/ReaderDomain/StoryDirectCinema.swift)共用当前剧场可见范围。只有同时具备原文插入位置且在屏幕仍能核对的原句可进入专业导演。纯替换文本或重复次数无法对应的段落不发。 | [导演请求测试](../Tests/ReaderDomainTests/StoryCinemaTests.swift)检查序幕、本幕和允许的两幕前文，包含正则隐藏、替换、前幕开关、过期页面及多字节字符。对照真正组出的请求与插图回写后的原始正文。 |
| P1-6　在途图片与手选版本 | [镜头生成](../Sources/ReaderDomain/StoryCinemaShot.swift)回包后再查旧文摘要，导致已返回图到不了保存阶段。来源核对保留在入队放行和实际发送前。返回后由[图库](../Sources/ReaderDomain/StoryImageGalleryArchive.swift)按提交来源、编辑关联和后来的手选记录落盘。取消和删除仍生效。 | [托管重绘](../Tests/YueJingHostTests/StorySettingsPerformanceTests.swift)对照只改字、改字后另选、改字后重选原图、未改字直接选图。只改字时不要把迁移带来的旧选择误作新操作。重开库核对图片字节、三版关系和回调指向。[候选切换](../Tests/ReaderDomainTests/StoryIllustrationRecoveryTests.swift)对照排队时切换、已发后切换、恢复原候选和删除，核对调用次数。 |

## 四、四项风险的验证与处理

| 风险 | 本地依据与处理 | 仍需原生确认 |
| --- | --- | --- |
| 显示规则时序 | [剧场](../App/Story/StorySessionTheaterView.swift)首次等待之前即把旧规则标为加载中。预设、原生正则、变量与编译任务被替换时等待当前任务。失败可重新加载。自动卡片读取实时状态，加载中捕获的旧快照不能变成有效授权。 | [宿主用例](../Tests/YueJingHostTests/StorySettingsPerformanceTests.swift)覆盖延迟、替换、失败、退场。另需冷开序幕、连续切预设、切后台并观察自动与手动发送次数。未证实玩家曾实际发送过隐藏文字。 |
| 设置主线程开销 | 代码确认曾反复遍历故事和脚本并算摘要。改为单局查询、先筛启用项，脚本分析、摘要和偏好载入放到界面线程之外。被动读表单不重载对话。应用前继续核对讲者、当前分支、预设、脚本及权限。[存储测试](../Tests/ReaderDomainTests/StoryPluginPreferencesTests.swift)检查局部读取不改写禁用项或旧格式。 | 长档、大型脚本、快速滑动、反复应用和开关页面时，量主线程耗时、内存峰值和最长帧间隔。完整历史核对与网页装载仍有成本。超出目标时按实测热点优化。 |
| 局外页面生命周期 | [关闭时](../App/Story/StoryPersistentWebHost.swift)先收尾已接受的写入。只有临时页仍无人使用且没有新展示、剧场或生成接管时才从池中释放。 | [宿主用例](../Tests/YueJingHostTests/StoryTavernBrowserTests.swift)对照退出、再打开和剧场接管。设备上另查计时器、监听、晚写及多次切换后的内存。若仍在运行，按实际持有者处理失效和取消。 |
| 原生编译与旧系统崩溃 | 已做 SwiftUI 入口和 WebKit 源码检查、工程身份核验、Windows CWOFF2 实际解码与地址消毒器检查。保留 iOS 16.6、Swift 6 和原链接检查。 | Xcode 16.4 编译全套受影响目标，核对并发隔离、C 模块可见性、元数据和新警告。设备版另查 WebKit 依赖、导入符号、页面结构以及 iPhone 13 / iOS 16.6.1 冷暖启动、长档、图库和反复退进。出现问题先定位调用栈或内存峰值。 |

## 五、实跑、登记与未覆盖

### 本地实跑

所有输入为项目源码或合成样本。未使用玩家存档、真实凭据、模型服务、外部安装或发布任务。各层有重叠，次数不能加成原生通过数。

| 命令或入口 | 本机结果及证据边界 |
| --- | --- |
| `python -B scripts/check_story_compatibility.py` | Python 178 项、Node 3,434 项通过。包括 25 份生产源码中的 221 条 SQL 准备检查、网页宿主 779、上下文 500、聊天补全 291（30 次合成请求）、取景 76、表演与分镜 85。另在普通模块环境运行 `node scripts/check_story_web_host.mjs`，通过 723 项，与上述 779 项重叠，不累计。部分检查在本地执行生产 JavaScript，部分检查源码或合成数据。Swift、App 和模型执行数皆为 0。 |
| `python -B scripts/check_story_plugin_settings.py` | 独立 Chromium 配置，阻断外网，6 个场景通过。原版表单交互、新页读回、声明与拒绝、异步归属及单选、模拟器同一合成脚本的双开关、文本拒绝、异步失败、显式重试和全新页面。只传递插件主动保存的值，未执行原版插件代码。 |
| [CWOFF2 独立工具](../Tests/CWOFF2/build_win.py) | 本批前次实跑，补查未改此路径，未重跑。Windows x64 MSVC 常规和 ASan 两份独立构建各通过 6/6 字形、16/16 容器、18/18 边界。覆盖宽字形、8 MiB 输出边界、15 个分配点、69 个取消位置。核对 ASan 运行库与插桩符号。解码器源码 SHA-256 为 `cf2c3d06a18eb3cbefc4aa6e635679fdc938ac3e1837b838e0b86928fbbb8a5b`。未验证 iOS 链接。 |
| 清单、原生分组、覆盖与诊断检查脚本 | 清单自检 40，分组 15，覆盖 14，提前构建模拟 12，日志 9，影响分析 4，设备入口 31，阅读入口 57 项源码和 64 项合成回归，启动 130。SwiftUI 入口静检通过。设备登记离线检查未回放历史包。 |
| [预登记复核](../scripts/check_device_registry.py) | `python -B scripts/check_device_registry.py --pending docs/BUILD66_DEVICE_PENDING.json` 验证候选名称、工程版本及原始计划摘要，同时拒绝额外产品字段、重用已冻结键、错误版本和错误摘要。工程身份和受版本控制的 CMS 策略逐字节核对通过。 |

### 复查时的失败和修订

- 交错挂载曾把别人的选项列到当前插件，归属修订后又暴露单选后续选项的限制缺口。合成页面分别检查归属和真实点击次数。新增模拟器同源脚本的离线场景起初少传 `flushSettingsStorage`，接口没有注册。对照常驻宿主后补齐该接口，断言两次存储刷新、一次真实偏好保存和只读零写入。
- 同一个合法值对 16 层本地引用正常，4,096 层在 Node 报栈溢出。连续引用改为循环解析，保留两端约束，逐值检查循环。相同对照重跑均通过。Swift 随附对应批次用例，未在设备复现或执行。
- 存储脚本原先从外层函数取 SQL，查询下沉后捕获为零。改为检查两个真实调用方和共享查询。群聊脚本截取范围漏掉阶段回执函数，纳入生产实现并增加每阶段一次回执断言。定向和综合重跑通过。
- 两个较早的验证入口仍写死 144 条旧清单，Windows 子进程还可能掩盖原错误。分别对照编码和真实声明，明确子进程编码，并按当前声明与参数化次数严格核对。点击辅助函数按实际作用域验证存在且可点击。保留关键断言和原有时限。
- 图库测试原来绕过真实发送前的检查。注入传输仍需走任务和图片队列。模拟器插件测试只预置安装信息，字段保存交还生产宿主。不得从手工补写配置或直接写图库推断整条路径有效。

- 本次补查先对照导入器的采样字段，再从同一份合成预设生成网页输入。首轮缺四个投影字段，补齐后暴露网页漏读重复惩罚和种子，最后暴露指定聊天预设没有继承。保留各步对照、关闭继承和切换预设的断言。另在隔离 Chromium 中运行新增宿主用例里的两条网页脚本，各捕获四次合成调用，未执行 Swift。
- 画布的反例只有测试包目录和 Info.plist，原检查无法识别缺少可执行文件。补上实物检查及正反例。首轮综合检查的设备与阅读诊断又发现两处旧计数，逐文件核对新增的两条宿主和一条界面声明后更新精确期望。定向和综合重跑通过。

### 原生计划

从 `4197312` 的清单逐文件和用例名对照，旧声明无删除。审查前新增 31 条业务、4 条宿主、6 条界面，首轮修复再增 8 条业务、6 条宿主、1 条界面，交付前补查再增 2 条宿主、1 条界面，合计 **39 + 12 + 8 = 59 条**。全部进入计划，没有重复。源码共登记 1,336 条，单列大文件性能基准 1 条，常规清单 1,335 条，参数展开 1,343 次。

| 分区 | 组数 | 选入声明 | 计划执行 |
| --- | ---: | ---: | ---: |
| ReaderDomain 全部业务 | 12 | 1,071 | 1,079 |
| YueJingUI，含 182 条宿主、22 条故事及关联界面、6 条 EPUB 界面 | 40 | 210 | 210 |
| 合计 | 52 | 1,281 | 1,289 |

覆盖共用业务、宿主、故事入口和读取本次 EPUB 定位诊断值的全部六条界面路径。未选的 54 条为 25 条 TXT 核心、6 条文本块解码、1 条处理复用测量、3 条画布、16 条其他阅读界面、3 条其他 EPUB 测试目标中的操作。主要涉及未改动的阅读操作、独立编解码与测量目标。单列性能基准也不计通过。

[工程](../project.yml)修改了画布目标的 Swift 搜索路径。原组合构建没有覆盖它。现在 `YueJingUI` 的测试构建清单加入 `YueJingCanvasTests`，保留独立画布方案和原执行清单。[开发检查](../scripts/workflow_development.py)从本次模拟器构建目录核对测试包内的同名可执行文件和摘要。离线只验证工程定义及模拟产物判定。**提交前**原生执行 0，历史复用 0。

首轮[开发计划](../scripts/development_scope.json)的展开摘要为 `0866a2ee33f53f93e65c1ff5534494ca80757001bd1a0a0ac07db16395ce15fc`，原始文件 SHA-256 为 `8d0a2fcde1180c1a00ea3d0424b9e90b6794570b1b710ca15f847cc43b9755d2`。开发计划只提供开发验证，不能据此认定正式发布合格。

### 原生验证记录

- [首轮 49255314894](https://github.com/wan780839395-cyber/YueJing/actions/runs/49255314894) 对应 `0999318`。Xcode 16.4、iOS 18.5 模拟器的 12 组业务执行 1,079 次，全部通过。App 生成模块时，`StoryPersistentWebHost` 的扩展含五个实例存储属性，导致编译失败。宿主和界面 210 次未开始，画布目标只有依赖记录。
- 五个属性原样移回主类型，保留弱引用及初始值，未改动面板、回执和草稿行为。检查变更的 Swift 文件中同类声明，复跑酒馆离线检查和 6 个合成网页场景。网页脚本检查不解析 Swift 类型，须从原目标编译再核对。
- 第二轮[预登记](BUILD66_DEVICE_PENDING.json)同步调度摘要 `ff3db419f18fb4c736128087a382ae3bbbcab342cb567802c7fd9531349473bc`。完整 52 组及展开摘要不变。拟从首轮使用业务组 1–11 的 1,078 次结果，重建业务目标并实跑第 12 组比对环境，应用全部 40 组重新构建执行。先复核输入、命令和实际结果树，再按[冻结步骤](DEVICE_BATCHES.md#冻结步骤)单独追加批次。

#### 第二轮应用回归

[49260775391](https://github.com/wan780839395-cyber/YueJing/actions/runs/49260775391) 对应 `696d781`。业务重建并通过 1 次，另 1,078 次从首轮回放，482 项输入及 12 项环境指纹全部一致。两份应用编译通过，均查到画布可执行文件。GitHub 未给第三份应用作业分配 macOS 机器，15 分 01 秒后取消，112 次未执行。其余两份 Xcode 报告 92 次通过和 6 次失败。一个 10 条的字体组未整组通过，扣除其中 9 次后，共 83 次通过完整分组核算。失败记录保留。

| 失败现场 | 修订和复验要求 |
| --- | --- |
| 第二次切回短候选后，滚动条在 100% 而末幕和页尾都未挂载 | 仅保留幕位置不足以稳定两个独立的懒加载项。把页尾随末幕测量，定向对齐同一行。保留版本独立身份、上翻停止跟随及历史折叠。连续两次往返都检查正文、页尾可点击且不重叠。 |
| 插件开关在网页和原生表单同名，纯酒馆开关的外层是整行 | 原生面板遮住网页时同步隐藏 UIKit 网页容器的辅助功能子树。控件查询限定在当前表单，按控件树操作内层开关，保留读回、重启和真实开局断言。 |
| 取景展开后，原文和纠正按钮在控件树中继承父级标识 | 把标识限定在折叠标题。点选可见的“本镜依据”，仍核对指定原文、提示词、纠正入口及取消。 |
| 从审美偏好退出导演页后仍在故事设置 | 按实际层级依次关闭两个面板并确认剧场齿轮可用。保留取消后条目数量不变的断言。 |
| 第一条字体验证等待排版超时 | 日志记录 WebContent、GPU、网络进程冷启动各用约 10.5 秒，开书等待为 12 秒。先只读确认空白文档响应且尚无章节加载，分段记录耗时。保留原时限、字体请求、解码、字宽、重开和独立冷开书测试。 |

本轮修订影响共用应用，应用 210 次全部重测。按已测耗时合并为两组应用作业，业务保留一组实跑对照。完整分组与展开摘要不变，调度文件 SHA-256 为 `67bf6867e337c004590ded4f6b4e885f3e6130ddf8418c92358bcad5c7d41136`。

#### 第三轮应用回归与七条专项

[49270304205](https://github.com/wan780839395-cyber/YueJing/actions/runs/49270304205) 对应 `2bc9319`。业务重建通过 1 次，复核首轮的 1,078 次。两份应用和画布构建通过。应用实际 210 次，Xcode 记 203 次通过、7 次失败，零跳过。28 条酒馆宿主同组有 5 条失败，该组不单独采信 23 条通过。其余 180 次通过整组核算。第二轮的原生设置开关与重启、自由开局、导演取景与逐层返回、字体解码均已通过。此前 52.57 秒的自动化启动间隔未再出现，审美输入框的查找至事件检查由 16.34 秒变为 2.57 秒。均为自动化事件，不能据此认定真机帧率。

| 证据 | 修订与复核 |
| --- | --- |
| 再次切回短候选，尾部仍空白。两轮控件树分别估计 17 页和 31 页，都指向末尾，整屏未挂载正文。 | 上次合并的末幕和页尾仍在懒加载容器内。把末幕和页尾移到实际测量的布局，只对更早的历史按需加载。用原来的两次长短往返检查文字、按键、页尾位置、手动上翻和跟随意图。 |
| 4 个公共脚本在同一宿主进程整体读取失败，首幕重建无依赖，内嵌卡不能复用，独立页与离线框架不可用。编译目录内 7 个内置资源与 Git 摘要一致。另一台机器上同一版本的清空重装用例通过。 | 原链路把查找、读取和解码失败都转成空组，旧日志无法追认具体系统错误。固定非本地化资源直接读取包内对应文件，严格按 UTF-8 解码，继续保留组完整性和新打开时的重试。宿主先模拟缺文件，再按顺序逐字节核对四份已装脚本。 |
| 插件草稿用例在进入工坊前失败。第二次滑动启动后超出等待预算，截图与控件树已显示工坊，旧辅助方法用零秒等待，未检查滑动结果。 | 滑动结束后先检查控件确实存在且可点击，再决定是否继续滑动。保留时限、真实点击、回读、拒绝及异步失败后原文、手动提交次数等断言。 |

`42b0c4a` 只选上述 5 条宿主与 2 条界面失败路径。[首次派发](https://github.com/wan780839395-cyber/YueJing/actions/runs/49280655429)因 macOS arm64 容量不足被取消，等待 15 分 02 秒，未分配机器、执行步骤或生成测试产物。复核提交和计划后[另行申请机器](https://github.com/wan780839395-cyber/YueJing/actions/runs/49283558439)。专项计划为单独定位使用，不替换设备预登记，不计入最终回归。

专项通过 7/7。原生日志和 Xcode 结果树确认四份脚本的安装顺序、逐字节内容与重试，首幕重建、卡片复用、独立页与离线框架均通过。界面实际前后切换各两次，插件手动应用三次并重新进入。专项机器的旧资源查找和文本读取也成功，仍无法确认第三轮在哪个系统调用失败，需在同一宿主分组内再核对。

#### 恢复完整计划

第三轮两个应用分区分别用了 2,552 秒与 2,960 秒，第二个距 3,000 秒的总预算仅约 40 秒。按已测时间把 40 个完整应用组分为 14、13、13 组，分别实跑 72、70、68 次，包含全部 182 次宿主和 28 次界面。业务继续重建并实跑 10 MiB 导入导航重开组，对照首轮另外 11 组。原 52 组成员、用例顺序和展开摘要均未改动。恢复后的计划文件 SHA-256 为 `1f1fd5512a7de67352ccf5ace0180664ebf998bf8815711a8e603f50cd1db0a3`。

#### 完整分组复验和冷启动对照

[49286515325](https://github.com/wan780839395-cyber/YueJing/actions/runs/49286515325) 对应 `bbf699d`。首轮 11 个业务组的输入和环境复核一致，另 1 次重新编译实跑通过。应用全部 210 次执行，七条专项在整组中再次通过。Xcode 汇总 208 次通过、2 次失败，零跳过。失败的 9 条宿主混合组未整体通过，其余通过整组核验的应用执行为 200 次。

- 插件导出用例的第一张合成网页未就绪。15 秒截止时尚未点击、决策或下载。相同宿主的 GPU 进程启动耗时 23.09 秒，上次为 6.89 秒。给真实挂载的空白页增加只读检查，证明脚本未装入、未点击、未发生策略决策或下载。仍从合成页导航开始使用 15 秒，保留主文档、子页、父链接、文件内容、来源与隐藏面板检查。
- 从书架进入带封面的 EPUB，应用显示章节超时。模拟器的网络、GPU 和 WebContent 三个进程分别用时 13.01、13.66、13.74 秒，三者并行。15 秒截止时控制器已收到导航完成，网页仍在配置，定位未返回。同机相邻两条用例打开同一合成书均通过。不能把一次超时归为书已损坏，也不能据此排除真机慢启动。只对调试模拟器中的合成 EPUB 输出阶段与相对耗时。保留真实冷打开、15 秒应用预算、20 秒界面等待和原始成功标准。
- 开局选择器出现过 60.05 秒的自动化动画完成通知等待，随后真实操作成功。另有 39.08 秒发生在终止进程与下一条自动化事件之间。保留复测和真机观察项。
- 两份 EPUB 检查在 Build 65 基线上也仍查找旧的展示确认写法和资源校验函数。改为核对当前令牌、拒绝处理、无挂起展示、资源完整性、子任务全部结束及首错传播，十条 Ready 用例逐名校验。原样通过，内存中模拟放宽时限、提前解遮罩、吞掉错误、跳过校验等 13 个反例均被拒绝。检查脚本只提供源码证据。

将上述两组分别从应用作业的第 13 和第 4 位移到各自新模拟器首位。完整清单和各组成员不变，预登记更新为 `c6430c95387ef1e88d19de5410cd319ad0e66f90520beb642eff0fe04dba7c3f`。应用的模拟器诊断与共享宿主测试输入已改变，应用 210 次重新执行。业务保留重建对照和原 11 组等价性审核。

#### 未分配作业与补验

[49295522253](https://github.com/wan780839395-cyber/YueJing/actions/runs/49295522253) 对应 `29f7642`。业务和两个应用分区因 GitHub macOS arm64 容量不足未获得机器，均无执行步骤。仅[应用三](https://github.com/wan780839395-cyber/YueJing/actions/runs/49295522253/job/151673887012)完成编译和 13 组 68 次，零失败、零跳过。导出混合组在新模拟器首位全部通过，首次空文档用时 1.105 秒，两个导出用例的 12 次独立挂载均有记录。带封面 EPUB 尚未执行，不能把这轮记成全部通过。

不改产品、测试和工作流。保留首轮业务 11 组与本轮独立应用 13 组的原始来源及 GitHub 归档摘要，须经输入和环境复核才予计入。补验 28 组，含业务 1 次、应用 72 和 70 次。带封面 EPUB 仍在独立模拟器首位。本次预登记计划 SHA-256 为 `7e600bf3399f926d612fc1c1ac767eeac7d9d29be767a85e0cb4930ad8ba1e6a`。

### 两组宿主共用一台模拟器时的启动等待

[49301528677](https://github.com/wan780839395-cyber/YueJing/actions/runs/49301528677) 对应 `fecfa71`。业务 1/1、应用一 72/72、应用二 68/70。带封面 EPUB 排在新模拟器首组，4.436 秒完成显示，六条 EPUB 界面操作均通过。选开场白时 XCUITest 两次运行记录约 60 秒的系统动画通知等待，随后实际选择和后续操作通过。需在真机观察菜单响应。

两处宿主失败来自应用二相邻的第 3、4 组。对齐原始 xcresult 里同进程同线程的 WebKit 请求与系统响应、用例时刻和页面就绪记录。以下时间为 UTC，系统请求可能来自相邻页面，不能归给唯一视图。

- 首幕模拟首次导航未发出后重建工作区。14:03:41.020 发起 WebContent 启动，14:03:52.829 才获响应。14:03:41.122 开始用例，5 秒导航窗口内没有 WebContent 启动响应，工作区在绑定前关闭。脚本安装记录完整，未执行模型请求。
- 切换最近阅读时 14:06:18.845 发起 WebContent 启动，14:06:33.177 获响应。15 秒期限内未完成导航。页面已挂载，未进入配置或位置恢复。应用同时记录 WebContent 与 Networking 启动分别用时 14.51、14.61 秒，二者并行。

保留成功分区的 14 组 72 次原始记录，连同之前 1,078 次业务与 68 次应用逐组核对输入和环境。失败分区的 70 次全部实跑，把上述两组分别排到独立新模拟器首组，核对原操作和限时。再实跑 1 次业务，确认当次编译和十兆书重开。产品、测试、断言与工作流不变。计划为 52 组 1,289 次，预登记摘要 `6676fc95f3f370d1b6fb496205ba3fb4087aad266a9d7f0236eea72921ca5bdb`。

## 原生核验与设备包

2026-12-14　[开发验证 49313660507](https://github.com/wan780839395-cyber/YueJing/actions/runs/49313660507)对应产品提交 `2c82c61e3e84679e9caa946bf79da77b6b768e12`。在此之前，[49310291911](https://github.com/wan780839395-cyber/YueJing/actions/runs/49310291911) 三台机器均因 macOS arm64 容量未获分配，零步骤、零测试归档，不计验证。复核提交及计划后才重新申请机器。

| 原始记录 | 计入组数 | 计入次数 | 核验范围 |
| --- | ---: | ---: | --- |
| [首轮业务](https://github.com/wan780839395-cyber/YueJing/actions/runs/49255314894) | 11 | 1,078 | 仅业务前 11 组，482 项相关输入不变 |
| [应用三](https://github.com/wan780839395-cyber/YueJing/actions/runs/49295522253) | 13 | 68 | 独立通过的分区，640 项输入不变 |
| [应用一](https://github.com/wan780839395-cyber/YueJing/actions/runs/49301528677) | 14 | 72 | 独立通过的分区，640 项输入不变 |
| [开发验证 49313660507](https://github.com/wan780839395-cyber/YueJing/actions/runs/49313660507) | 14 | 71 | 重新构建，业务 1 次、宿主 62 次、故事界面 5 次、EPUB 界面 3 次 |

Xcode 16.4、Swift 6.1.2、arm64、iOS 18.5 模拟器。各复用来源按对应方案比对工具、依赖、解析文件、生成方案、架构、目的地、配置、方案、平台、生成器、构建命令及包解析共 12 项环境记录，逐组复核原始日志、用例树和参数展开次数。首轮业务第 12 组用最终重新实跑的结果。合计 1,079 次业务、182 次宿主、22 次故事和关联界面、6 次 EPUB 界面。计入组无失败、跳过和重复，59 条新增全部通过。未选范围见[原生计划](#原生计划)。

**复验动作**　首幕首次导航未发出后的重建耗时 1.004 秒，切换最近阅读、复用并回收页面整条测试耗时 14.458 秒，均保留原限时。四份内置脚本逐项安装，独立生成经过网页设置到达两种请求。工坊应用测试按拒绝、异步失败和手动重试点了三次应用。另一条保存测试两次启动并重进工坊。剧场界面实际执行上一个、下一个、上一个、下一个。插件导出覆盖 12 次独立挂载。

**性能和稳定性**　两次开场白菜单测试中，主循环分别在 96.43 和 83.34 毫秒后报告空闲，自动化随后仍在等动画完成通知，约 60 秒后继续并选中目标。WebKit 进程停止前后的系统警告保留，四条 WebProcess 或 GPU 后台断言日志均报告对应进程已不存在。上述组没有测试崩溃。模拟器结果无法确认真机帧率、常驻页内存或冷启动上限。慢启动及菜单需上机复核，不能根据一次分机成功推断已消除慢进程风险。

**设备交付**　[设备构建 49320961881](https://github.com/wan780839395-cyber/YueJing/actions/runs/49320961881)使用 `b476926b09721068e06a11d99fa23f60411cb1f6`。唯一父提交为上述产品，差异仅为设备批次登记。原包标识 `dev.yuejing.app`，最低 iOS 16.6，Release iPhoneOS arm64。使用下载归档、构建记录、验包记录和独立重算值交叉核对。设备构建未执行模拟器用例。包摘要、编译警告和升级建议见[当前版本](CURRENT_STATUS.md#build-66-交付记录)。

## 六、首轮提交清单

首轮按路径跟踪 14 个新增 Swift、3 个新增合成验证脚本和 2 个新增候选文件。以下前十类共 127 条路径已随 `0999318` 提交，其中 19 个新增、108 个已有。后两类 10 条路径需单独复核，不能直接全选提交。

工程按目录纳入 App 与 ReaderDomain，源文件要与调用者、测试和清单一并交付。版本策略脚本是已入库的交付检查，只追加与工程一致的版本对。设备冻结登记另有单独的提交边界。

历史说明保留在本地。本批文档链接指向当前版本页的交付记录，单独整理 Build 64 和 65 的历史说明时再核对详细证据与链接。只有审核确认可公开的说明才能随文档提交。个人协作记录、私有脚本、Skills、密钥、原书、存档、临时编译目录和原始验证产物不进入清单。

### 交接的新增 Swift（13）

- `App/Story/StoryCinemaEvidenceView.swift`
- `App/Story/StoryCinemaStudioViews.swift`
- `App/Story/StoryNativePluginSettings.swift`
- `App/Story/StoryOpeningDirectorNotice.swift`
- `Sources/ReaderDomain/StoryCinemaArt.swift`
- `Sources/ReaderDomain/StoryDirectCinema.swift`
- `Sources/ReaderDomain/StoryDirectorRouting.swift`
- `Sources/ReaderDomain/StoryFilmDirection.swift`
- `Sources/ReaderDomain/StoryFilmLanguage.swift`
- `Sources/ReaderDomain/StoryPresetUploadPrivacy.swift`
- `Sources/ReaderDomain/StoryRequestDiagnostic.swift`
- `Sources/ReaderDomain/StoryTavernWireAdapter.swift`
- `Sources/ReaderDomain/StoryTurnToolPolicy.swift`

### 本次修复新增的 Swift（1）

- `Sources/ReaderDomain/StoryToolArgumentSchema.swift`

### 应用源码（27）

- `App/EPUB/EPUBWebView.swift`
- `App/Story/StoryCinemaRetakeSheet.swift`
- `App/Story/StoryCinemaSettingsSheet.swift`
- `App/Story/StoryConfigCenterView.swift`
- `App/Story/StoryGameplayEnhancementSheets.swift`
- `App/Story/StoryHTMLBlockWebView.swift`
- `App/Story/StoryImageGalleryStore.swift`
- `App/Story/StoryImageVariants.swift`
- `App/Story/StoryModelConfigSheet.swift`
- `App/Story/StoryPeopleSheet.swift`
- `App/Story/StoryPersistentWebHost.swift`
- `App/Story/StoryPersonDetail.swift`
- `App/Story/StoryPortraitCoordinator.swift`
- `App/Story/StoryPortraitStudioSheet.swift`
- `App/Story/StoryPresetDependencyLabels.swift`
- `App/Story/StoryPresetDependencyPanel.swift`
- `App/Story/StoryRequestLogSheet.swift`
- `App/Story/StorySessionTheaterView.swift`
- `App/Story/StorySettingsHierarchyViews.swift`
- `App/Story/StoryTavernBrowserRuntime.swift`
- `App/Story/StoryTavernLaunchView.swift`
- `App/Story/StoryTavernWorkshopView.swift`
- `App/Story/StoryTheaterFloatingHub.swift`
- `App/Story/StoryTheaterSettingsSheet.swift`
- `App/Story/StoryWorldPanel.swift`
- `App/Story/StoryWorldPreferences.swift`
- `App/Story/StoryWorldTasks.swift`

### 业务及字体解码源码（33）

- `Sources/CWOFF2/woff/src/woff2_dec.cc`
- `Sources/ReaderDomain/EPUB/EPUBWOFF2Decoder.swift`
- `Sources/ReaderDomain/LibraryStore.swift`
- `Sources/ReaderDomain/StoryAppearance.swift`
- `Sources/ReaderDomain/StoryAuxiliaryModelNoticeCenter.swift`
- `Sources/ReaderDomain/StoryBridgedToolConversation.swift`
- `Sources/ReaderDomain/StoryCast.swift`
- `Sources/ReaderDomain/StoryCharacterVisualSheet.swift`
- `Sources/ReaderDomain/StoryCinemaSettings.swift`
- `Sources/ReaderDomain/StoryCinemaShot.swift`
- `Sources/ReaderDomain/StoryGeminiTools.swift`
- `Sources/ReaderDomain/StoryGeneration.swift`
- `Sources/ReaderDomain/StoryHostAgentRequest.swift`
- `Sources/ReaderDomain/StoryHostGenerationRequest.swift`
- `Sources/ReaderDomain/StoryIllustrationDirector.swift`
- `Sources/ReaderDomain/StoryImageGalleryArchive.swift`
- `Sources/ReaderDomain/StoryImageGeneration.swift`
- `Sources/ReaderDomain/StoryModelSSEParser.swift`
- `Sources/ReaderDomain/StoryModelTransport.swift`
- `Sources/ReaderDomain/StoryModelWire.swift`
- `Sources/ReaderDomain/StoryPersonDirectory.swift`
- `Sources/ReaderDomain/StoryPersonNames.swift`
- `Sources/ReaderDomain/StoryPluginHost.swift`
- `Sources/ReaderDomain/StoryPluginStorage.swift`
- `Sources/ReaderDomain/StoryPresetArchive.swift`
- `Sources/ReaderDomain/StoryPresetParser.swift`
- `Sources/ReaderDomain/StoryPresetStore.swift`
- `Sources/ReaderDomain/StoryRequestLogCenter.swift`
- `Sources/ReaderDomain/StorySceneBrief.swift`
- `Sources/ReaderDomain/StorySceneContinuity.swift`
- `Sources/ReaderDomain/StoryTavernHookWorkspace.swift`
- `Sources/ReaderDomain/StoryTavernHostPlan.swift`
- `Sources/ReaderDomain/StoryVirtualNetworkBridge.swift`

### 测试与模拟器夹具（16）

- `App/Testing/ReadingUITestFixture.swift`
- `Tests/CWOFF2/fixtures/generate.mjs`
- `Tests/CWOFF2/fixtures/oracle.mjs`
- `Tests/CWOFF2/fixtures/run.mjs`
- `Tests/ReaderDomainTests/StoryCinemaTests.swift`
- `Tests/ReaderDomainTests/StoryHostAgentRequestTests.swift`
- `Tests/ReaderDomainTests/StoryHostGenerationRequestTests.swift`
- `Tests/ReaderDomainTests/StoryIllustrationRecoveryTests.swift`
- `Tests/ReaderDomainTests/StoryPeopleTests.swift`
- `Tests/ReaderDomainTests/StoryPluginPreferencesTests.swift`
- `Tests/ReaderDomainTests/StoryPresetDependencyTests.swift`
- `Tests/ReaderDomainTests/StoryTavernHostPlanTests.swift`
- `Tests/ReaderDomainTests/StoryVirtualStreamTests.swift`
- `Tests/YueJingHostTests/StorySettingsPerformanceTests.swift`
- `Tests/YueJingHostTests/StoryTavernBrowserTests.swift`
- `Tests/YueJingUITests/ReadingFlowUITests.swift`

### 新增离线脚本（3）

- `scripts/check_story_direct_cinema.mjs`
- `scripts/check_story_film_language.mjs`
- `scripts/check_story_plugin_settings.py`

### 已有验证脚本与清单（19）

- `scripts/check_development_coverage.py`
- `scripts/check_device_build_validation_entry.py`
- `scripts/check_device_registry.py`
- `scripts/check_reading_entry_diagnostics.py`
- `scripts/check_reading_launch_diagnostics.py`
- `scripts/check_story_compatibility.py`
- `scripts/check_story_completion_surface.mjs`
- `scripts/check_story_context_surface.mjs`
- `scripts/check_story_image_gallery.py`
- `scripts/check_story_integration.py`
- `scripts/check_story_local_cast.mjs`
- `scripts/check_story_preset_dependencies.py`
- `scripts/check_story_preset_roundtrip.py`
- `scripts/check_story_web_host.mjs`
- `scripts/check_swiftui_entry.py`
- `scripts/check_workflow_native_groups.py`
- `scripts/task3_test_inventory.py`
- `scripts/verify_development_coverage.py`
- `scripts/workflow_development.py`

### 工程、选测及版本策略（3）

- `project.yml`
- `scripts/development_scope.json`
- `scripts/private_kokoro_delivery.py`

### 本批说明与候选登记（2）

- `docs/BUILD66_DEVICE_PENDING.json`
- `docs/BUILD66_LOCAL.md`

### 核心文档与专题说明（10）

- `docs/CURRENT_STATUS.md`
- `docs/DEVELOPMENT.md`
- `docs/DEVICE_BATCHES.md`
- `docs/PRODUCT_CHARTER.md`
- `docs/PRODUCT_DECISIONS.md`
- `docs/STORY_LIVING_WORLD_LOCAL.md`
- `docs/STORY_MODEL_PROTOCOLS_LOCAL.md`
- `docs/STORY_PRESET_DEPENDENCIES_LOCAL.md`
- `docs/STORY_TAVERN_BROWSER_HOST.md`
- `docs/STORY_TAVERN_PARITY_LOCAL.md`

### 已有入口与旧版说明，另审（6）

- `AGENTS.md`
- `README.md`
- `docs/BUILD64_VALIDATION.md`
- `docs/BUILD65_AUTOMATIC_ASSISTANCE_LOCAL.md`
- `docs/BUILD65_LOCAL.md`
- `docs/BUILD65_TURN_RECOVERY_LOCAL.md`

### 未跟踪的历史资料，另审（4）

- `docs/BUILD63_STORY_FIXES_LOCAL.md`
- `docs/BUILD65_VALIDATION.md`
- `docs/RELEASE_NOTES_0.5.1_BUILD63_LOCAL.md`
- `docs/archive/AGENTS_HISTORY.md`

## 七、首轮提交前自检

1. 十项问题逐条对应处理，补查两处遗漏均已修订，四项风险保留原生验证条件。
2. 保留纯酒馆选择、原版面板、前后处理顺序、画面模式和手选版本。
3. 未增加输入长度、工具数量或引用深度门槛。识别条件来自协议、声明、权限和数据归属。
4. 正常工具、普通网址、陌生处理器、停用脚本和其他分支有正反例，原版组合仍待验证。
5. 已查恢复前提、动作次数、冲突和排队取消。无法确认送达或页面效果时不自动重放。
6. 已回查主请求、常驻与手动页、聊天与文本补全、连接管理、共用输入控件、直接工具调用、专业导演、直绘与共用图库。
7. 浏览器实际走过合成表单的拒绝、异步失败和第三次手动提交，网页请求已核对传参和次数。原生界面退出重启、WebKit 与真实存档恢复已有用例，执行待定。
8. 已检查主线程文件读取、引用栈、页面持有、草稿作用域、过期回执、图片队列和 C++ 边界。低版本设备稳定性与 60 帧尚无实测。
9. 计数区分本地实跑、画布编译计划、原生登记、历史复用和未验项目，未发起外部作业。
10. 已同步五份核心文档、专题说明和预登记。保留失败定位、原始历史及下一步验收方法。下次检查预设要从导入验证到最终请求，检查设置要覆盖应用失败后仍有输入可用。
