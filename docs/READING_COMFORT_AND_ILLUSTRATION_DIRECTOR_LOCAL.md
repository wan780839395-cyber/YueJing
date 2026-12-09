# 剧场阅读舒适度、`<summary>`/`<options>` 修复与独立画面提炼 API（第三批本地记录）

- **日期**：2026-12-09
- **分支 / 基线**：`dev/workflow-optimization`（基于 `693503a`）
- **状态**：已提交并准备云端 `development-targeted` 编译测试与 `story-device-070` 出包

---

## 1. 本批解决问题与新增玩法

### A. `<summary>` 裸露与 `<options>` 消失修复
- [StoryFrontendBlocks.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryFrontendBlocks.swift)：`StoryFrontendBlockParser.split` 将未进入 `.html` 块的独立 `<summary>...</summary>` 收口为 `.details(summary: "剧情小总结", body: ...)`，不再在正文裸露标签。
- [StoryActionProjection.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryActionProjection.swift)：`extractSmallBlock` / `replyOptions` 支持剥离 `<options>...</options>` 内嵌 `<option>`/`<b>`/`<br>` 等子标签；当未能提取到有效选项时保留原 `<options>` 块，避免选项静默消失。

### B. 剧场阅读呼吸感、顶部防压字与视觉分层
- [StoryVisualStyle.swift](file:///d:/ai项目/YueJing/App/Story/StoryVisualStyle.swift)：新增 `StoryReadingDensity`（`.compact` 紧致 / `.comfortable` 舒适默认 / `.relaxed` 宽松，对应左右留白 `16`/`22`/`28pt` 与行距/段距），接入 `StoryResolvedStyle`。
- [StorySessionTheaterView.swift](file:///d:/ai项目/YueJing/App/Story/StorySessionTheaterView.swift)：`theaterStage` 顶部新增 `ignoresSafeArea(edges: .top)` 柔和背景渐变遮罩，避免滚动时状态栏（时间/电量）压住正文第一行；`theaterScrollColumn` 采用更宽裕的水平留白与顶部间距。
- [StoryTextFormatting.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryTextFormatting.swift) & [StoryHTMLBlockWebView.swift](file:///d:/ai项目/YueJing/App/Story/StoryHTMLBlockWebView.swift)：新增 `StoryProseLayers`（台词/旁白分层 `dialogueRuns` 与列表项 `listItem`），在 `StoryProseRichText` / `StoryProseParagraphView` 中美化无序/有序列表与 `【...】` 强调，并支持引号台词与旁白的对比度分层。

### C. 本幕记忆时间轴（`<summary>` 剧情回顾）
- [StoryTextFormatting.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryTextFormatting.swift)：新增只读 `StoryTurnSummaryRecap.entries(from:)` 按回合顺序提取 `<summary>` / 剧情小总结。
- [StorySessionTheaterView.swift](file:///d:/ai项目/YueJing/App/Story/StorySessionTheaterView.swift)：新增 `StoryRecapTimelineSheet` 并在剧场设置页提供「剧情回顾」入口。

### D. 可编辑插图提示词 + 独立“正文画面提炼 API（Illustration Director）”+ 严格预设优先级
- [StoryGeneration.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryGeneration.swift)、[StorySceneBrief.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StorySceneBrief.swift)、[StoryModelVault.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryModelVault.swift)、[LibraryStore.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/LibraryStore.swift)
  - 扩展 `StoryInlineImageGuidance`：支持三模式（`.off` / `.inline` / `.directorAPI`，自动迁移旧 Bool）、可编辑自定义提示词（含恢复默认）、每回合提炼张数（`1...3`）。
  - **严格预设优先级**：若当前启用的预设、角色卡、世界书、插件或外部工具已自带生图指令/工具，或该回合正文已含 `[img:` / `<img>`，主模型引导与独立画面提炼 API 均**自动让位跳过**。
- [StoryIllustrationDirector.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryIllustrationDirector.swift)：独立请求复用用户配置的摘要/任务文本模型档案（不回退主对话模型，跳过含不可改 recall 引文的锁定回合），通读回合正文选出 1~N 个高光瞬间并按段锚点原位插入 `[img: ...]`，通过 `expected:` 乐观并发校验安全落盘。
- [StoryHTMLBlockWebView.swift](file:///d:/ai项目/YueJing/App/Story/StoryHTMLBlockWebView.swift) & [StoryModelConfigSheet.swift](file:///d:/ai项目/YueJing/App/Story/StoryModelConfigSheet.swift)：新增 `StoryInlineImageGuidanceSettingsCard`（模式切换、张数、可编辑提示词与恢复默认），并在 `StoryInlineImageCard` 增加「换个瞬间」与「切画风重绘」快捷操作。

### E. 单元测试
- [StoryPresetPresentationTests.swift](file:///d:/ai项目/YueJing/Tests/ReaderDomainTests/StoryPresetPresentationTests.swift)：新增 4 个 `@Test`（`bareSummaryAndRichOptionsDoNotLoseUnparsedContent`、`quoteLayersAndListsKeepOriginalPunctuation`、`timelineIncludesOnlySummariesFromTheirOwnTurns`、`illustrationModesPriorityAndSourceAnchors`），既有断言未改。
