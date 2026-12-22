# Batch 11 本地改动说明：卡顿深查、常亮保活、即时生效、日志中心、酒馆对齐与过时问答清理

- **状态**：完成本地全量审查与死代码清理，正提交白名单改动并触发云端编译与定向回归测试（通过后再冻结并构建新版本设备 IPA）。
- **对比基线**：`9f6f79c4fc130f61875e5fb4d957ec6ba9b7bd7c`（Batch 10 `story-device-077`）。

---

## 一、卡顿深查整治、请求常亮保活与设置即时生效（第一阶段）

1. **深度治卡（前端滚动 & 设置分层）**
   - `App/Story/StoryHTMLBlockWebView.swift`：新增 `StoryLiveWKWebViewPool`（共享 `WKProcessPool`、`prewarmIfNeeded()`、最多 8 个活体复用槽位 LRU 池）与 `StoryWKHostContainerView`；新增 `StoryHTMLDocumentBuilder.optimizeHeavyRenderCSS(in:)` 仅对渲染副本柔和化 `backdrop-filter` 与 `infinite` CSS 动画（使用安全的 `"$1 1"` 模板，不改原正文）。
   - `App/Story/StorySessionTheaterView.swift`：移除设置跳转 **280ms** 人工延时（改为 `StorySettingsSheetHost` `onDismiss` 直接衔接），新增 `scheduleTurnRenderPrewarm()`，将 `StoryTheaterSettingsSheet` 改为值驱动 `NavigationLink(value:)` + `.navigationDestination`，并移除 `StoryTheaterFloatingStatusBar` 的 `.ultraThinMaterial` 与浮层阴影；`App/Story/StoryOnboardingOverlayView.swift` 同步去除 `.ultraThinMaterial` 背景。
   - `App/Story/StoryConfigCenterView.swift`、`App/Story/StoryTavernWorkshopView.swift`、`App/Story/StoryPresetWorkshopView.swift`、`App/Story/StoryGameplayEnhancementSheets.swift`：全部子页面改用 `NavigationLink(value:)`，插件/工作坊 JSON 解码与 Keychain 读取全部移至 `Task.detached` 后台线程，大列表统一切换为 `LazyVStack`。
   - `App/Story/StoryModelConfigSheet.swift`：Keychain 与档案列表改由 `.task` + `Task.detached` 异步加载，消除 `body` 同步 Keychain IPC。
2. **请求期间防息屏与短时后台保护**
   - 新增 `App/Story/StoryActiveRequestLifecycle.swift`（`@MainActor` 引用计数 `begin(reason:)` / `end(_:)`，禁用自动息屏并申请 `beginBackgroundTask` 短时后台过渡，结束自动恢复）。
   - 已接入正文生成、自动拆书、序幕生成、正文配图、角色自动定妆照及模型目录/自检请求。
3. **设置 / 超时 / 预设改动即时生效**
   - `Sources/ReaderDomain/StoryModelTransport.swift`：当 `timeout > 180s` 时按实际超时创建匹配 `URLSession` 并于请求结束后清理，解决 180 秒静音截断问题。
   - `Sources/ReaderDomain/StoryModelVault.swift`、`Sources/ReaderDomain/StoryImageGeneration.swift`、`Sources/ReaderDomain/StoryGeneration.swift`：新增 `ConfigCache`、`updateRuntime(_:directStorySend:expected:)`、`StoryGenerationDraft.withUpdatedRuntime(_:)` 及 `storyModelConfigurationDidChange` / `storyTavernSettingsDidChange` 通知。
   - `App/Story/StoryModelConfigSheet.swift`、`App/Story/StorySessionTheaterView.swift`、`App/Story/StoryPresetWorkshopView.swift`、`App/Story/StoryTavernWorkshopView.swift`、`App/Story/StoryConfigCenterView.swift`：统一 `120/300` 默认占位口径、右上角「完成」自动保存运行参数、`story.globalPresetDisabled` 区分不使用预设、预设/工坊变动即时刷新规则并清掉陈旧草稿；新增 `isTimeoutOnlyConfigurationChange(from:to:)`，仅超时变更直接复用，非超时变更立即拦截并提示重新预览。

---

## 二、方案 B 扩展：防顶掉多失败队列、日志中心、酒馆对齐与过时问答清理（第二阶段）

### 1. 多失败防顶掉队列 & 隐私安全本地日志中心
- `Sources/ReaderDomain/StoryAuxiliaryModelNoticeCenter.swift`：
  - 将 `StoryAuxiliaryModelFailure.Kind` 统一对齐为 `StoryRequestLogRole`（`.stageSummary`、`.scheduledTask`、`.chat`、`.illustration`、`.portrait`、`.deconstruction`、`.opening`、`.advisor`、`.script`、`.catalog`）。
  - 保留 `latestFailureBySession` 兼容性，同时新增 `queuedFailuresBySession`、`queuedFailures(for:)`、`dismissFailure(id:sessionID:)`、`clearFailures(sessionID:)`（单会话最多累计 20 条失败，互不覆盖）。
- 新增 `Sources/ReaderDomain/StoryRequestLogCenter.swift`：
  - `@MainActor StoryRequestLogCenter.shared` + `StoryRequestLogEntry`（仅记录时间、`sessionID`、固定角色枚举、`taskName`、状态 `succeeded|failed|cancelled`、耗时 `durationMs`、固定脱敏 `errorCategory` 与 `safeMessage`，`modelName` 默认 `nil`，UserDefaults 持久化最多 100 条，绝不落书名/正文/URL/路径/密钥/原始 `NSError`）。
  - 域层 `LibraryStore.swift`（周期任务）、`StoryBranchAnalysis.swift`（阶段摘要）、`StoryIllustrationDirector.swift`（导演提炼）已接入 `StoryRequestLogCenter.measure(...)`。
- 新增 `App/Story/StoryRequestLogSheet.swift`：
  - 顶部「待处理失败队列」支持逐条重试、单条忽略与全部忽略；下方「近期记录」支持本局/状态/角色筛选与清空。
  - `App/Story/StorySessionTheaterView.swift`、`App/Story/StoryConfigCenterView.swift`、`App/Story/StoryLaunchView.swift`、`App/Story/StoryOnboardingOverlayView.swift`、`App/Story/StoryHTMLBlockWebView.swift`、`App/Story/StoryGameplayEnhancementSheets.swift`、`App/Story/StoryModelConfigSheet.swift` 均已接入日志上报、单条 `dismissFailure(id:sessionID:)` 与设置/横幅入口。

### 2. SillyTavern / TavernHelper 对齐增强
- **真·全局变量与宏**：新增 `Sources/ReaderDomain/StoryGlobalVariablesStore.swift`（独立 UserDefaults 命名空间，与会话分支变量及 Keychain 隔离）；`Sources/ReaderDomain/StoryMacroExpander.swift` 与 `Sources/ReaderDomain/StoryGeneration.swift` 打通 `globalVariables`、补齐 `{{group}}` / `{{model}}` / `{{input}}` / `{{idle_duration}}` / `{{charIfNotGroup}}` 与 `{{random:a,b,c}}` 逗号写法（全局宏变更在回合确认提交后落盘）。
- **角色卡兼容增强**：`Sources/ReaderDomain/StoryTavernCardParser.swift`、`StorySession.swift`、`StorySceneBrief.swift` 支持角色卡 `extensions.SPreset.RegexBinding.regexes`、`extensions.depth_prompt`（按设定深度与角色注入上下文）及 `extensions.tavern_helper.scripts` 解析（卡片脚本仅作为导入数据保留，不自动静默执行）。
- **斜杠命令 & 前后台脚本运行时对齐**：
  - `Sources/ReaderDomain/StoryFrontendBlocks.swift`（`StorySTscriptCommandParser`）新增 `/getglobalvar`、`/setglobalvar`、`/addvar`、`/incvar`、`/decvar`、`/getchatmessages`、`/getlorebook`/`/getworldbook`、`/getpreset`。
  - `Sources/ReaderDomain/StoryTavernScriptRuntime.swift` 在保持严格沙箱（无网络/无 FS/协作式超时）的前提下补齐 `TavernHelper.getVariables({ type })`、`getGlobalVar`、`setGlobalVar`、`getLastMessageId`、`updateVariablesWith`、`substitudeMacros` / `substituteParams`、`getLorebookEntries`（全局读写仅在宿主显式传入时开启）。
  - `App/Story/StoryHTMLBlockWebView.swift` 与 `App/Story/StorySessionTheaterView.swift`：仅当 `interactiveBridgeEnabled == true` 时向 `WKWebView` 注入并随复用心跳 `__yjSyncVariables` 热同步分支/全局/楼层上下文，开放读向 `getChatMessages`、`getLorebookEntries`/`getWorldbook`、`getPreset`、本地宏替换与 `updateVariablesWith` / `eventOff`（闭合开关时仍为 0 快照纯静态沙箱，绝不向 HTML 卡片开放 `generateRaw`、网络或越权提交）。

### 3. 过时「入戏问答」UI 与死代码清理
- `App/Story/StoryOnboardingOverlayView.swift`：移除已停用的问答轮播、`progressBar`、`questionStage`、`loadQuestions`、`advisorSection`、`applyCharacterTemplate` 等不可达 UI 代码，仅保留专注简洁的「序幕编撰」浮层（跳过、生成中、错误重试）。
- `App/Story/StoryLaunchView.swift`：删除废弃的旧三步向导代码（`SetupStep`、`aiQuestions`、`aiAnswers`、`beginGenerateRoleQuestions`、`StorySetupStepProgressBar`、`StoryGuidedQuestionnaireStepView` 等）及首页状态栏 `"问答"` 小胶囊，完整保留当前 4 步创建向导与自动拆书流程。
- `App/Story/StoryModelConfigSheet.swift`、`App/Story/StoryConfigCenterView.swift`、`App/Story/StorySessionTheaterView.swift`、`App/Story/StoryGameplayEnhancementSheets.swift`：移除用户侧 `"入戏问答"` 页签、行项与文案入口（保留 `Sources/ReaderDomain/` 既有库接口，保证现有单元测试零破坏）。

### 4. 单元测试断言补充
- 在 `Tests/ReaderDomainTests/` 的 4 个既有测试文件中追加断言（不增改 `@Test` 声明总数）：
  - `StoryDiagnosticsAndConcurrencyTests.swift`、`StoryImmersiveTests.swift`、`StoryCharacterBuildAndDeconstructionTests.swift`、`StoryTavernCompatibilityAlignmentTests.swift`。

---

## 三、第三阶段：预设兼容补全、内置生图/参考图防鬼图重构与 iOS 键盘深度适配

### 1. 插件与预设混合包进一步对齐
- **`CatGodML` 菜单与发送清理**（`Sources/ReaderDomain/StoryPresetParser.swift`、`Sources/ReaderDomain/StoryGeneration.swift`、`App/Story/StoryPresetWorkshopView.swift`）：
  - `StoryPresetEntry` 新增向后兼容字段 `menuGroup`、`menuLabel`、`isRadioMenu`，解析 `<<<|catgodml|menu:...>>>` / `<<<|catgodml|radio:...>>>`。
  - `StoryPresetDetailView` 展示「单选 / 菜单 · 分组 · 标题」胶囊（`story.preset.entry.menu`），开启单选条目时自动互斥关闭同组其它已启用单选条目；发送前通过 `StoryCatGodMarkup.stripped(...)` 剥除 `catgodml` 控制与内部标记（含 `registerThinkingStep`），避免控制标记泄漏给模型，剔除后为空的纯菜单头条目自动跳过。
- **预设内嵌安全脚本联动 & 导入分流容错**（`Sources/ReaderDomain/StoryTavernPluginMapper.swift`、`StoryPresetParser.swift`、`LibraryStore.swift`、`App/Story/StoryTavernWorkshopView.swift`、`App/Story/StoryPresetWorkshopView.swift`）：
  - `StoryTavernPluginMapper.presetHook(_:)` 仅使用静态字面量语法将 `chat_changed` 中的纯 `setVar` / `injectPrompts`（`generation_started` / `chat_changed` / `message_received`）映射为原生 `beforePromptBuild` / `afterModelReply` 挂钩，未匹配脚本与浏览器 DOM 脚本绝不自动执行、不扩张 JS 沙箱权限。
  - `StoryPresetParser.globalOrder` 在缺失 `100001` 时优先回退至含启用 `chatHistory` 的 `100000` 组再回退至唯一非空组；识别 `LittleWhiteBox` 非 HTTP(S) 占位 `api.url` 并置为禁用、阻止无端计费或报错；跳过浏览器流式补丁/DOM 辅助脚本，并在预设/插件导入页互为提示分流（「酒馆工坊 → 插件与扩展」/「叙事预设」/ 流式防截断已原生内置提示）。

### 2. 内置生图提示词、镜头法则与多参考图去鬼图重构
- **视觉描述前置 + 原创摄影规则**（`Sources/ReaderDomain/StoryImageGeneration.swift`、`StoryIllustrationDirector.swift`、`StorySceneBrief.swift`、`StoryImageStylePreset.swift`、`StoryCharacterVisualSheet.swift`）：
  - `characterPortraitPrompt` 将 85mm 齐眼腰上三分之二侧身构图、清晰五官、自然五指、单主光影、流畅衣褶与克制高光前置，外貌/服饰/道具随后，人物身份背景等非视觉文本仅作末尾简洁 `Profile role context`（保留原有单元测试所需字段）。
  - `StoryIllustrationDirector.directorInstruction` 与 `StoryInlineImageGuidance.instruction` 重写为特写/近景/中景、双角色分边站位与视线手势调度、面容置三分点及虚化前景等单一瞬时画面规则。
  - `StoryImageStylePreset.builtInPresets` 保留 10 套既有 ID 与中文名，升级英文画风提示词工艺细节；`StoryCharacterVisualStore.applyConsistencyDetailed` 去掉生硬的 `consistent design` 尾缀，改为更自然的人物视觉括注格式。
- **参考图精准分角绑定（上限 2 张，不混帧）**（`Sources/ReaderDomain/StoryCharacterVisualSheet.swift`、`StoryIllustrationDirector.swift`、`StoryImageGeneration.swift`、`App/Story/StoryHTMLBlockWebView.swift`）：
  - `resolveSceneVisualContext` 按在画面描述中的出场提及顺序选出最多 2 名已建档角色定妆照（`prefix(2)`）。
  - `StoryImageGeneration.perform` `/chat/completions` 多图分支在每张 `image_url` 前附带独立编号与角标定位说明；`StoryGeneratedImageGalleryStore.enqueueManagedGeneration` 仅在无任何角色参考图时才附带 `sequential` 上一幕画面参考 `refData`，防止上一幕构图与角色头像强行融成畸形多头图。
- **测试补充**：在 `StoryPresetPresentationTests.swift`、`StoryTavernCompatibilityAlignmentTests.swift` 中于既有 `@Test` 内补充断言，保持 `selected: 618`。

### 3. iOS 键盘收起与输入框可视适配
- 新增 `App/Story/StoryKeyboardSupport.swift`（`StoryKeyboard.dismiss()` + `View.storyKeyboardDismissible()` 提供 `.scrollDismissesKeyboard(.interactively)` 与「收起键盘」按钮）。
- `App/Story/StorySessionTheaterView.swift`：将 `theaterBackdrop` 移入 `VStack` 的 `.background { ... .ignoresSafeArea() }` 脱离前景安全区，确保键盘弹出时底部输入框完整顶起可见；`dismissKeyboard()` 统一清除焦点并 `resignFirstResponder`；阅读区 `.onTapGesture` 在键盘激活时直接收起键盘（不再被 `isChromeForcedVisible` 阻断）；聚焦且已有回合时平滑滚至底部锚点；输入框 `.lineLimit(1...5)`，键盘栏按钮更新为「收起键盘」。
- `App/Story/StoryGameplayEnhancementSheets.swift`、`StoryTavernWorkshopView.swift`、`StoryPresetWorkshopView.swift`、`StoryWorldBookManagerSheet.swift`、`StoryLaunchView.swift`（4 页向导）共 25 处编辑与表单页接入 `.storyKeyboardDismissible()`（保留 `ModelConfig` / `ImageStyle` 原有单宿主键盘栏，不重复叠加）。

---

## 四、第四阶段：命运骰子系统、开局单次润色与功能模型分流、摘要直发授权修复

### 1. 命运骰子系统与曲线调优（`Sources/ReaderDomain/StoryFateDice.swift`、`StoryGeneration.swift`、`App/Story/StorySessionTheaterView.swift`、`StoryConfigCenterView.swift`）
- **开关控制**：新增 `StoryFateDiceSettings`（`story.fateDice.enabled` 总开关默认 `false`；`story.fateDice.showBadge` 明骰战报徽章开关默认 `true`），并在配置中心与剧场设置中明示触发时发送内容及可能计费提示。
- **发送前快速裁判 + 相对实力曲线调优**：
  - `StoryFateDiceJudge.judge(...)` 优先走 `StoryFeatureModelRouting`（`.fateDiceJudge`，默认回退摘要模型），4 秒超时，失败或未配置时静默跳过；解析前自动剥除思考过程与代码围栏并提取首个完整 JSON 对象。
  - `StoryFateDiceRoller` 采用更均衡的五档阶梯（`88+ 大成功`、`58...87 顺遂得手`、`40...57 险胜带耗`、`22...39 小挫受阻`、`< 22 凶险吃瘪`）与难度修正：对低境压制对手（`weaker`）保底 `max(total, 72)` 绝不吃瘪；同境（`even`）`40...57` 为险胜带耗而非输掉，`22...39` / `<22` 强调留风度与翻盘余地、禁写窝囊降智；越阶（`stronger`）在 `58...87` 体现巧周旋与体面抽身。
  - **双核融合与防与预设打架注入**：新增 `StoryFateDiceMode`（`.hybrid`「AI 胜算 + 骰子微调」与 `.aiRealismOnly`「纯 AI 写实（无随机骰）」），在配置中心与剧场设置内可选；裁判先基于人数差、伤势、实力差与战术给出 `situationScore`（`15...90`），混合模式下仅叠加 `[-15, +15]` 运气微调与轻量属性难度修正（纯写实模式随机归 0）。`StoryGeneration.swift` 改将 `diceRuling.ruling` 注入于 `injections[brief.actionIndex]`（`order: Int.max - 1`，紧邻行动且在 `chatSquash` 与预设 `assistantPrefill` 之前），文案声明「仅约束本轮行动得失与实质代价，完全服从当前预设的文风、人称、思考标签、前端视图与结尾选项格式，禁止以微喘等虚假艰难敷衍后仍潇洒全胜」。
  - 回合生成提交后，当 `showRollBadge == true` 时在对应幕卡片显示紧凑战报胶囊（如 `🎲 <属性> · 局势<分>±骰子<分> → <总分> · <结果>` 或 `⚖️ <属性> · 局势<分> → <总分> · <结果>`）。

### 2. 开局单次请求「档案润色 + 序幕联动」（`StoryOpening.swift`、`StorySession.swift`、`StoryImageGeneration.swift`、`StoryLaunchView.swift`、`StoryOnboardingOverlayView.swift`）
- `StoryCharacterProfile` 新增向后兼容字段 `polishedDossier: String? = nil`，接入 `formattedAnchorText` 与主角肖像低权重上下文。
- `StoryImmersiveOpeningGenerator.generateOpeningWithDossier(_:onPartial:)` 在单次请求中引导模型先输出 `<character_dossier>`（180~300 字四维精简档案，严格守真、将玩家留白或矛盾设定合理圆场且严禁虚抬战力或私自赠宝），再紧接输出 `<opening_prose>`；流式期间仅屏蔽小传块并提示打磨状态，无标签旧格式响应平滑降级为纯序幕。

### 3. 各功能按配置档分流 + 修复摘要/周期任务未授权秒失败
- **按配置档分流**（`StoryFeatureModelSlot` / `StoryFeatureModelRouting`、`StoryModelVault.resolveFeatureConfiguration`、`StoryModelConfigSheet.StoryFeatureModelRoutingCard`）：拆书、正文画面导演、命运骰子裁判、阶段摘要支持一键绑定已保存的文本 `StoryModelProfile`（隔离按 UUID 取凭据，绝不串用其它端点或密钥）。
- **根因定位与严谨修复**（`StoryModelVault.swift`、`LibraryStore.swift`、`App/Story/StoryModelConfigSheet.swift`、`StorySessionTheaterView.swift`）：
  - 原先 `SavedProfile.textRecord` 未记录 `directStorySend`，保存的 `.summary` 与独立配置档默认为 `false`，导致回合结束后的自动阶段摘要与周期任务在 `requireDirectApproval: true` 检查处直接本地报错失败、未发送任何网络请求（手动「重试摘要」因未传 `requireDirectApproval: true` 才正常发网）。
  - 现于 `SavedProfile` 新增持久化 `directStorySend: Bool?`（未设定与历史 `nil` 严格保持 `false`，不静默自动放行，也不放开可由脚本触发方法的授权校验）；在 `StoryAuxiliaryRoleModelTab`、`StoryModelProfileSwitcherCard` 与 `StoryFeatureModelRoutingCard` 增加绑定确切目标端点/模型的显式直发开关与「授权/撤销直发」控制（编辑 URL 或模型名自动归零重写），同时让仅由 SwiftUI 按钮触发的 `LibraryStore.retryAuxiliaryScheduledTask` 比照 `runStoryStageSummary` 走人工确认通道；剧场辅助横幅针对未开启直发授权的情况提供一键跳往「模型设置」入口。

### 4. 废弃孤立 UI 清理与定向测试清单扩充
- 全仓引用扫描后移除 `App/Story/` 内 4 个零调用孤立废视图（共精简 665 行，保留 `Sources/ReaderDomain/` 既有库接口以免破坏原单元测试）：
  - `StoryVisualStyle.swift`：`StoryStyleConfirmSheet`（废弃的 AI 判型弹窗）
  - `StoryLaunchView.swift`：`StoryRoleGuidedPromptsCard`（旧向导沉浸式提问子视图）
  - `StoryPresetWorkshopView.swift`：`StoryLockedPresetSheet`（零引用锁定预设只读页）
  - `StoryTavernWorkshopView.swift`：`StoryVectorMemorySettingsView`（与 `StoryXiaoBaiXSettingsView.vectorMemoryCard` 重复且零引用的独立页面）
- `scripts/development_scope.json` 将本批定向回归清单扩充至上限 24 项（覆盖本次新增断言所在的全部 `@Test` 方法）。

---

## 五、最新离线校验结果（仅代表源码静态检查）

以下命令均在最后一次源码编辑完成后执行且全部退出码 0（Windows 环境无 `swiftc`，未执行原生编译、真机构建或单元测试运行）：

- `git status --short`：共 37 个已修改文件 + 6 个新增源码文件（`StoryActiveRequestLifecycle.swift`、`StoryKeyboardSupport.swift`、`StoryRequestLogSheet.swift`、`StoryFateDice.swift`、`StoryGlobalVariablesStore.swift`、`StoryRequestLogCenter.swift`）+ 本文档。
- `git diff --check`：通过。
- `App/Story/*.swift` 禁用语法检查（`@Observable`、`import Observation`、`import SwiftData`、`@Model`、`Task.sleep(for:`）：0 命中。
- `python scripts/task3_test_inventory.py`：`selected: 618`（`TXTCoreTests: 25`、`ReaderDomainTests: 454`、`TXTBlockDecoderTests: 6`、`ProcessingReuseMeasurementTests: 1`、`YueJingHostTests: 103`、`YueJingUITests: 17`、`YueJingCanvasTests: 3`、`YueJingEPUBUITests: 9`）、`selected_executions: 615`、`native_executions: 0`。
- `python scripts/check_development_early_build.py`：12/12 项 `PASS (offline)`。
- `python scripts/workflow_development.py selection`：`selected_declarations: 24`、`planned_executions: 24`（`DEVELOPMENT_ONLY`）。

---

## 六、待确认下一步

1. 提交白名单改动并普通推送，触发 `development-targeted` 云端编译与定向回归测试。
2. 通过后生成新版本设备 IPA，并在 iPhone 13 / iOS 16.6.1 上实测上述全部改进（含摘要直发开关开启后回合自动摘要/周期任务、命运骰子曲线、开局档案润色与键盘/生图效果）。
