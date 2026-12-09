# 通用预设正则解析、标签渲染与预设优先文中生图（本地记录）

- **日期**：2026-12-09
- **分支 / 基线**：`dev/workflow-optimization`（基于 `b3527d3`，对应设备包 `story-device-068` / `0.2.56 (58)`）
- **状态**：仅本地工作区修改，未提交、未推送、未触发云端构建或单测

---

## 1. 问题根因

以用户实测预设（如 `Meowssiah-2.1.9-3.json`）为例，正文出现未解析的 `<think_nya>`、`<comment>`、`</details>` 等标签，主要由三处通用协议缺口导致：

1. **预设正则扩展路径漏读**：`StoryPresetParser.swift` 此前仅读取 `extensions.regex_scripts`，未读取酒馆社区常用的 `extensions.SPreset.RegexBinding.regexes`，且未处理正则规则里的 `trimStrings`。
2. **非标准思维链与包裹标签未剥离**：`StoryTextFormatting.swift` 中的 `StoryThinkingExtractor` 仅识别 `<thinking>` / `<think>` / `<thought_process>`，无法识别 `<think_nya>` / `<report_nya>`（含可选 `~` 与 `<!-- </think> -->` 尾注）及 `<game>` 正文包裹标签。
3. **独立 `<details>` / `<comment>` 块未收口**：`StoryFrontendBlocks.swift` 此前仅识别完整代码块与特定块级 HTML 标签，独立的 `<details>`、`<comment>` 及偶发残留闭合标签会直接裸露在正文中。

---

## 2. 本批实现内容

### A. 领域层与解析管线（`Sources/ReaderDomain/`）

- **通用 `SPreset` 正则与 `trimStrings` 兼容**
  - [StoryPresetParser.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryPresetParser.swift)、[StoryTavernCardParser.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryTavernCardParser.swift)、[StoryRegexPipeline.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryRegexPipeline.swift)
  - 兼容读取 `extensions.regex_scripts` 与 `extensions.SPreset.RegexBinding.regexes`。
  - 新增 `StoryRegexRule.trimStrings` 支持，并在 `StoryRegexPipeline`（含 `Literal`、`Pattern.replace`、`cacheFingerprint`）中按规则裁剪匹配结果，保留 `disabled`、`promptOnly`、`markdownOnly`、`placement`、`minDepth`、`maxDepth`。

- **通用标签与思维链清洗**
  - [StoryTextFormatting.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryTextFormatting.swift)：扩展 `StoryThinkingExtractor` 支持 `<think_nya>` / `<report_nya>`（含 `~` 后缀及 `<!-- </think> -->` 尾注）与 `<game>` 包裹剥离，保留代码围栏保护。
  - [StoryFrontendBlocks.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryFrontendBlocks.swift)、[StoryPresetDiagnostics.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryPresetDiagnostics.swift)：`StoryProseSegment` 新增 `.details(summary: String, body: String)` 与 `.comment(String)`，完整 HTML 面板继续走 `.html(String)`，同时清理孤立残留的 `</details>` / `</comment>`。

- **预设优先的内置文中生图引导**
  - [StoryGeneration.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryGeneration.swift)、[StorySceneBrief.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StorySceneBrief.swift)
  - 新增 `StoryInlineImageGuidance.enabledKey`（`"story.inlineImageGuidance.enabled"`，默认 `true`）与 `StoryTavernConfiguration.inlineImageGuidanceEnabled`。
  - **优先级规则**：仅当开关开启，且当前启用的预设、角色卡、活动世界书、插件或外部工具未自带生图指令/工具（如 `[img:`、`xb_generate_image`、`<image_prompt>` 等）时，才注入阅境内置 `[img: ...]` 引导，交由现有 `StoryImageTagParser` 与 `StoryInlineImageCard` 在文本原位生图。

### B. 界面层（`App/Story/`）

- [StoryHTMLBlockWebView.swift](file:///d:/ai项目/YueJing/App/Story/StoryHTMLBlockWebView.swift)、[StoryPresetWorkshopView.swift](file:///d:/ai项目/YueJing/App/Story/StoryPresetWorkshopView.swift)
  - 新增原生 `StoryDetailsDisclosureCard`（可折叠 `<details>/<summary>` 卡片）与 `StoryCommentCalloutCard`（`<comment>` 旁注卡片），适配 `StoryResolvedStyle` 排版、明暗主题与 `accessibilityReduceMotion`。
  - 更新 `StoryProseSegment` 的穷举 `switch`，使原生折叠/旁注卡片在无完整 HTML 面板或超出楼层 HTML 上限时仍可正常显示。
- [StorySessionTheaterView.swift](file:///d:/ai项目/YueJing/App/Story/StorySessionTheaterView.swift)、[StoryModelConfigSheet.swift](file:///d:/ai项目/YueJing/App/Story/StoryModelConfigSheet.swift)
  - 在剧场设置与生图模型设置页新增 `@AppStorage(StoryInlineImageGuidance.enabledKey)` 绑定的「文中自动插图引导 · 预设优先」开关（accessibility ID：`story.settings.inlineImageGuidance`、`story.imageModel.inlineImageGuidance`）。

### C. 单元测试（`Tests/ReaderDomainTests/`）

- 新增 [StoryPresetPresentationTests.swift](file:///d:/ai项目/YueJing/Tests/ReaderDomainTests/StoryPresetPresentationTests.swift)：包含 4 个 `@Test`，覆盖双正则来源、`trimStrings`/深度/阶段过滤、`.details`/`.comment` 分段、`<think_nya>`/`<report_nya>`/`<game>` 清洗及文中生图预设优先逻辑。
- 更新 [StoryTavernCoreTests.swift](file:///d:/ai项目/YueJing/Tests/ReaderDomainTests/StoryTavernCoreTests.swift)：原槽位定位快照用例显式关闭 `inlineImageGuidanceEnabled`，保持原有断言不变。

---

## 3. 验证与交接说明

- **已完成**：`git diff --check` 无格式错误；全仓库 `StoryProseSegment` 穷举分支核对无遗漏。
- **尚未执行**：Windows 环境无 `swiftc` / `xcodebuild`，以上代码与测试**尚未经过原生 Swift 编译、单元测试运行或真机验证**。
- **跨工具交接**：如需在另一软件/环境继续提交、推送或触发 macOS 云端构建验证，可直接引用本文件作为本批本地改动清单。
