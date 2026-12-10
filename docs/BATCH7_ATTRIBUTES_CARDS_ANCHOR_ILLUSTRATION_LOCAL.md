# Batch 7 本地实现交接文档：六维点数、情境入戏问答、3D 角色卡、锚点正文配图与前端桥接

- **基线提交**: `d4256e0df6658f59f1ac41cb4cf0e88e81d44427`（分支 `dev/workflow-optimization`，对应上一已验 IPA 批次 `story-device-071`）
- **当前状态**: **仅本地未提交修改（未 commit、未 push、未触发 GitHub Actions）**
- **系统目标**: iOS `16.6` / Swift `6.0` / `SWIFT_STRICT_CONCURRENCY: complete` / XcodeGen `2.46.0` / GRDB `7.0.0`

> [!NOTE]
> 本文档用于双工具/跨窗口协作交接。所有修改均已完成本地源码落盘与静态校验；因当前运行环境为 Windows（无 `swiftc` 与 Xcode 原生工具链），Swift 原生编译、单元测试及真机 IPA 打包均尚未运行，需待用户明确下达推送指令后再触发云端验证。

---

## 1. 六维固定 30 点分配与情境入戏问答

### 1.1 领域模型（`ReaderDomain`）
- **新增文件**: `Sources/ReaderDomain/StoryCharacterAttributes.swift`
  - `StoryCharacterAttributeKey`：定义六维属性 `.grace`（风骨）、`.martial`（身手）、`.wit`（心智）、`.eloquence`（口才）、`.resolve`（意志）、`.fortune`（福缘），并提供 `tierLabel(for:)` 五档段位标签（`...2` 短板、`3...4` 略弱、`5` 寻常、`6...7` 擅长、`8...` 卓绝）。
  - `StoryCharacterAttributes`：固定预算 `totalBudget = 30`、单项范围 `1...10`、默认均衡 `5/5/5/5/5/5`，提供 `presets`（均衡 / 清冷剑骨 / 玲珑谋士 / 孤勇铁骨 / 红尘游侠）、`random()`、`adjusted(_:by:)` 及 `narrativeAnchorLines`（全五档渐进约束：`5` 分合并简洁总述，`1~2 / 3~4 / 6~7 / 8~10` 分层描述并额外标注 `9~10` 尤甚，并在 `max > min` 时追加相对强弱倾向提示，只作叙事软约束而非判定骰）。
- **角色档案扩展**:
  - `Sources/ReaderDomain/StorySession.swift`：`StoryCharacterProfile` 新增 `age: String` 与 `attributes: StoryCharacterAttributes?`（均向后兼容 `decodeIfPresent`），`formattedAnchorText` 拆出纯粹的 `性别：`、`年龄：` 与六维倾向说明（移除旧版“性别与称谓”耦合表述）。
  - `Sources/ReaderDomain/StoryCharacterCardStore.swift`：`StoryCharacterCardTemplate` 同步保存 `age` 与 `attributes`。
  - `Sources/ReaderDomain/StoryCharacterVisualSheet.swift`：`hasPortraitBasics(profile:)` 与 `majorPortraitFingerprint(profile:)` 纳入 `age` 判别并保持旧档向后兼容。
- **情境入戏问答与开局参谋**:
  - `Sources/ReaderDomain/StoryOpening.swift`：`StoryImmersiveOpeningGenerator`
    - `foundationOfflineQuestions` 改为 4 道情境处事题：`利益与暗中试探`、`陌生人求助与牵连`、`顺逆之间的言行反差`、`底线与长期执念`，聚焦性格与原则侧写，不再询问性别、称谓或开局难度。
    - `prepareQuestionsDraft` 与 `prepareAdvisorDraft` 均新增 `traitSummary: String = ""`，使提问与开局参谋可呼应玩家已分配的能力倾向。
    - `generateQuestions` 与 `generateAdvisorSuggestion` 自动剥离 `<thought>` / `<thinking>` 与 Markdown 代码围栏后再解析 JSON。

### 1.2 UI 入口与入戏联动（`App/Story`）
- `App/Story/StoryLaunchView.swift`：角色设置卡片提供纯粹的 `性别`（男 / 女 / 不限 + 自定义）、`年龄`（少年 / 青年 / 中年 / 神秘莫测 + 自定义），以及嵌入式 `StoryCharacterAttributesAllocatorView`。
- `App/Story/StoryGameplayEnhancementSheets.swift`：`StoryCharacterAttributesAllocatorView` 实现 30 点分配器（加减按钮、均衡重置、🎲 摇点、五套流派预设与开关），每行叠加 `tierLabel(for:)` 五档彩色胶囊标签以即时反馈 `4/5/6/7/8` 段位体感。
- `App/Story/StoryOnboardingOverlayView.swift`：传入当前角色倾向摘要到 AI 问答与开局参谋；回答结果按性格维度汇总进 `profile.personality` 与 `profile.entryHook`。

---

## 2. 原创提示词升级与锚点式正文配图

> [!IMPORTANT]
> 所有提示词文本与内置画风均为 YueJing 原创编写，未包含或抄录任何外部 `.txt` 模板的原文句式。

- **风格与人像提示词**（`Sources/ReaderDomain/StoryImageStylePreset.swift`、`Sources/ReaderDomain/StoryImageGeneration.swift`）：
  - 新增原创建模质感画风 `"nextgen-3d-cg"`（次世代 3D 电影抓拍），并在 `App/Story/StoryImageStyleSheet.swift` 补齐视觉色卡配置。
  - 扩充日系赛璐璐、国风仙侠水墨、电影实拍质感提示词，并在 `characterPortraitPrompt` 中注入 `age` 与 `gender`。
- **正文生图设置与出图模式**（`Sources/ReaderDomain/StorySceneBrief.swift`、`Sources/ReaderDomain/StoryGeneration.swift`）：
  - `StoryInlineImageGuidance` 新增 `batchMode`（`.concurrent` / `.sequential`）、`sendReferenceImages`、`includeSceneFacts`、`autoIllustrate`，生图上限调整为 `1...4`，并强化随文 `[img: ...]` 段落级落位要求。
- **锚点导演管线**（`Sources/ReaderDomain/StoryIllustrationDirector.swift`）：
  - `Plan` 按段落筛选正文区域并支持根据 `anchor` 原文短句就近定位段落末尾插入 `[img: ...]`（而非堆积在正文最末），自动兼容保留原有 `[img: ...]` 语法。
  - 新增 `runManual(session:turn:service:)`（已保存回合手动补图）、`runForProse(_:session:service:)`（序幕等独立文本配图）以及 `referencePaths(forPrompt:sheets:defaults:)`（按开关附带在场人物参考图）。
- **剧场与设置交互**（`App/Story/StorySessionTheaterView.swift`、`App/Story/StoryHTMLBlockWebView.swift`）：
  - `StoryInlineImageGuidanceSettingsCard` 开放「出图方式（并发 / 顺序）」、「自动正文生图」、「附带画面事实」、「发送参考图」等控制项。
  - 序幕卡（`StoryImmersiveOpeningCard`）与每幕工具栏均新增「为此幕配图」按钮。
  - `StoryInlineImageCard` 通过 `referencePaths` 传入参考图以维持人物一致性。

---

## 3. 《三国杀》风格 3D 收藏实体角色卡

- **文件**: `App/Story/StoryGameplayEnhancementSheets.swift`
  - 新增 `StoryCollectible3DCard<Front, Back>`：
    - 使用 `.simultaneousGesture(DragGesture(minimumDistance: 10))`（横向斜向拖动敏感门控，不阻塞外层 `ScrollView` 纵向滚动）驱动实时双向 `rotation3DEffect` 倾角 + 动态金属高光（`RadialGradient`），松手弹簧回正。
    - 支持双击卡面或点击右上角按钮触发 180° 水平翻转（正面头像海报、性别/年龄、判词与特质；背面采用 JOJO 替身面板风格的纯 SwiftUI 六边形属性雷达图 `StoryAttributeRadarView` 取代旧六柱条，含双层外环、5 层同心六边形 `2/4/6/8/10` 刻度、6 条放射轴、半透明渐变多边形及六顶点维度/分值/段位胶囊，下方接档案、羁绊与编辑操作）。
  - 同时应用至 `StoryCharacterProfileSheet` 中的**主角卡**与**配角动态羁绊卡**。

---

## 4. Meowssiah（小猫神域）前端桥接、去重与容器容错

- **虚拟宿主 DOM 桥接**（`App/Story/StoryHTMLBlockWebView.swift`）：
  - 在 `StoryHTMLDocumentBuilder` 内置 `send_textarea`、`send_but`、事件触发及 `window.SillyTavern`（含持久化同页 `stExtensionSettings`、`saveSettingsDebounced`、`getContext().generate()`）与 `window.TavernHelper` 桥接垫片，使外部前端面板点击选项可真实写入草稿或立即发送。
  - 新增 `isBlankHTMLFragment(_:)` 抑制仅含 `<script>` / `hidden` 标签的空白「前端视图」卡片。
- **选项去重与 HTML 解析加固**（`Sources/ReaderDomain/StoryFrontendBlocks.swift`、`App/Story/StorySessionTheaterView.swift`）：
  - `StoryFrontendBlockParser` 改进 ` ```html ` 围栏在遇到内嵌反引号 / `<template>` 时的闭合匹配，并放宽行首容器标签匹配（覆盖 `<main>` / `<header>` / `<footer>`）。
  - 新增 `StoryFrontendBlockParser.containsInteractiveOptions(_:)`，在剧场内当可渲染前端面板已包含交互选项（如 `<options>` / `<choices>` / `oracle-option`）时，自动隐藏底部重复原生行动条。

---

## 5. 分级多层设置与入口 / 故事页 UI 对齐

- **共享分层设置组件与公共二级子页**（新增 `App/Story/StorySettingsHierarchyViews.swift`，由 `project.yml` 自动收录）：
  - 提取共享“浑仪书阁”分组卡片原语（`StoryConfigGroupCard`、`StoryConfigActionRow`、`StoryConfigRowDivider`、`StoryConfigImportBanner`、`StoryConfigCardQuickStartBar`），消除入口配置与故事页设置之间的视觉割裂与重复代码。
  - 提供两个跨入口/剧场复用的标准二级子页（共享同一套 `@AppStorage` 键）：
    - `StoryIllustrationSettingsSubpage`（正文生图与导演规则）：集中收纳默认生图主画风、正文自动生图总开关、同时绘制上限 `1...4 张`，以及完整的 `StoryInlineImageGuidanceSettingsCard`。
    - `StoryReadingDisplaySubpage`（阅读表现与排版）：集中收纳可选的排版字体与视觉风格入口、专注阅读模式开关，以及阅读留白密度、台词与旁白视觉分层、显示思维链（CoT）。
- **AI 故事页设置收口**（`App/Story/StorySessionTheaterView.swift` -> `StoryTheaterSettingsSheet`）：
  - 首屏由原先 14 个平铺卡片收拢为 **4 大类**（`1. 本局档案与画廊`、`2. 阅读表现与配图`、`3. 模型、预设与扩展`、`4. 本局管理`），细项分别下沉至 `sessionProgressSubpage`、`characterCardsSubpage`、`StoryReadingDisplaySubpage`、`StoryIllustrationSettingsSubpage` 及 `extensionsAndWorkshopSubpage`。
  - **UI 测试兼容**：一级列表继续直出「生图画廊」行（`story.settings.imageGallery`），确保 `ReadingFlowUITests.testStoryCachedIllustrationOpensFromProseAndGallery` 路径不退化。
- **AI 故事入口配置对齐**（`App/Story/StoryConfigCenterView.swift`）：
  - 保留顶部 `StoryConfigReadinessHeroCard`，首屏大类命名与分组节奏与故事页对齐（`1. 模型与生图规则`、`2. 叙事预设与阅读表现`、`3. 扩展、工坊与导入`），并将角色卡/世界书导入与状态反馈收进 `tavernImportSubpage` 二级子页。

---

## 6. CI 提速排查结论

- 已只读检查 `scripts/workflow_development.py` 与 `scripts/check_development_early_build.py`。
- `check_development_early_build.py` 强制校验逐用例单测执行格式（`xcodebuild test-without-building -only-testing:...` 及单测日志 `Test run with 1 test passed`），因此不可直接把 `development_scope.json` 的 24 个用例合并进单次 `xcodebuild` 调用；后续若需提速，需专门批准修改早停校验合同本身，本批保持既有校验链不变。

---

## 7. 回归测试与本地静检结果

- **测试新增/更新**（`Tests/ReaderDomainTests/StoryPresetPresentationTests.swift`）：
  - 同步更新 `legacyGenderDefaultsEmptyAndDeclaredAddressIsFirst`、`foundationQuestionsLeadWithAddressAndFallBackByDimension` 与 inline count 上限（`3` -> `4`）断言。
  - `sixAttributesEnforceBudgetAndTranslateExtremeScores` 同步覆盖 `tierLabel(for:)` 五档映射、全 5 分总述、`4 / 6 / 7` 分中间档位以及 `max > min` 相对强弱提示；保留原测试名，测试清单计数保持 `605/606`（`development_scope.json` 保持精准 `24` 项）。
  - 新增 4 项 `@Test`：`sixAttributesEnforceBudgetAndTranslateExtremeScores`、`situationQuestionsAndAdvisorStripThinkingAndReferenceAttributes`、`anchorIllustrationDirectorRoutesByAnchorAndRespectsToggles`、`htmlFenceWithInnerBackticksAndInlineTagsParseAndDetectInteractiveOptions`。
- **清单同步**：`scripts/task3_test_inventory.py`（声明总数 `605` / 执行总数 `606`，其中 `ReaderDomainTests` 声明 `441`）、`scripts/development_scope.json`（保留精准 `24` 项 Targeted 用例）。
- **已执行的本地检查**（均于最终编辑后再次运行）：
  1. `git diff --check -- Sources/ReaderDomain App/Story Tests/ReaderDomainTests scripts docs`：退出码 `0`（无行尾空白/冲突标记错误）。
  2. `python -B scripts/task3_test_inventory.py`：退出码 `0`，输出 `"selected": 605, "selected_executions": 606, "native_executions": 0`。
  3. `python -B scripts/workflow_development.py selection`：退出码 `0`，输出 `"qualification": "DEVELOPMENT_ONLY", "selected_declarations": 24, "planned_executions": 24`。
  4. `python -B scripts/check_development_early_build.py`：退出码 `0`，12 项离线契约检查全部 `PASS`。
  5. `git grep` API/原创性扫描：未命中 `@Observable` / `SwiftData` / iOS 17+ 专属 API，亦未命中外部 `.txt` 样本原文特征词。
- **未执行项**：因 Windows 无 Swift 工具链，Swift 编译、XcodeGen 生成、`ReaderDomainTests` / `YueJingUITests` 原生执行及真机 IPA 均**未运行**，待批准推送后在云端统一验证。
