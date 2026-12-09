# SillyTavern 预设与酒馆助手深度对齐（第二批本地记录）

- **日期**：2026-12-09
- **分支 / 基线**：`dev/workflow-optimization`（基于 `b3527d3`，接续第一批 [PRESET_PARSING_AND_INLINE_IMAGE_LOCAL.md](file:///d:/ai项目/YueJing/docs/PRESET_PARSING_AND_INLINE_IMAGE_LOCAL.md)）
- **状态**：仅本地工作区修改，未提交、未推送、未触发云端构建或单测

---

## 1. 本批对齐目标与实现内容

### A. 预设高级格式与请求组装（`Sources/ReaderDomain/`）

- [StoryPresetParser.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryPresetParser.swift)、[StoryPresetStore.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryPresetStore.swift)、[StoryGeneration.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryGeneration.swift)
  - 新增 `StoryPresetChatFormat`、`StoryGenerationType`（`.normal` / `.continue` / `.regenerate` / `.swipe` / `.impersonate` / `.quiet`）、条目级 `injectionTriggers` 与 `StoryPresetVersion.effectiveIgnoredFields`（兼容 v4 快照升级与既有快照断言）。
  - 支持 `assistant_prefill`、`continue_nudge_prompt`、`squash_system_messages`、以及 `extensions.SPreset.ChatSquash`（`enabled` / 分隔符 / 前后缀）对连续 `system` 消息分组与压平。

### B. 正则宏展开与世界书扫描对齐（`Sources/ReaderDomain/`）

- [StoryRegexPipeline.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryRegexPipeline.swift)、[StorySceneBrief.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StorySceneBrief.swift)、[StoryTavernCardParser.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryTavernCardParser.swift)
  - 支持正则 `substituteRegex`（`0`/`1`/`2`），按 `StoryRegexPipeline.macroValues(user:character:variables:)` 对 `user`、`char` 与只读变量宏做有界展开（不执行任意脚本）。
- [StoryWorldBook.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryWorldBook.swift)
  - 支持书级 `scan_depth`、`recursive_scanning` / `recursive`、大小写敏感（`case_sensitive`）与整词匹配（`match_whole_words`）开关（沿用原三轮扫描与按回合计深度上限）。

### C. STscript 输入反控、安全楼层回写与 WebView 桥接（`Sources/ReaderDomain/` + `App/Story/`）

- [StoryFrontendBlocks.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryFrontendBlocks.swift)
  - `StorySTscriptCommand` 新增 `.setInput(String)` 与 `.appendInput(String)`，对应 `/setinput` 与 `/appendinput`。
- [LibraryStore.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/LibraryStore.swift)、[LibraryService.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/LibraryService.swift)
  - `editStoryTurn(sessionID:turnID:action:narration:expected:)` 增加 `expected: StoryTurn? = nil` 原快照比对，在 GRDB 同一写事务中拒绝覆盖已变化的内容。
- [StoryHTMLBlockWebView.swift](file:///d:/ai项目/YueJing/App/Story/StoryHTMLBlockWebView.swift)
  - `StoryHTMLDocumentBuilder` 注入 `data-yj-theme` / `data-theme` 与明暗 class、`resizeIframe`/`resize`/`yjResize` 安全 `postMessage` 高度监听（限制 `<= 20000`），并补齐 `window.TavernHelper`、`window.SillyTavern.getContext()`、全局 `getVar`/`setVar`/`getVariables` 兼容层及 `__yjApplyTheme`（派发 `catgod-oracle:theme` / `yj:theme`）。
- [StorySessionTheaterView.swift](file:///d:/ai项目/YueJing/App/Story/StorySessionTheaterView.swift)、[StoryGameplayEnhancementSheets.swift](file:///d:/ai项目/YueJing/App/Story/StoryGameplayEnhancementSheets.swift)、[StoryPresetWorkshopView.swift](file:///d:/ai项目/YueJing/App/Story/StoryPresetWorkshopView.swift)
  - 打通 `.setInput` / `.appendInput` 到剧场草稿框（`.send` 仍受用户主动触发与 `directStorySend` 约束）；重摇传入 `.regenerate`，显示管线传入宏字典。
  - 在 `CHAT_CHANGED` 与 `MESSAGE_RECEIVED` 后自动运行 `autoEnabled` 预设/插件脚本（带任务取消与代号防过期门控），`setChatMessages` 通过稳定 `turn_id` UUID 与 `expected` 原快照走安全回写。
  - 预设工作台 4 处 `StoryPresetEntry` 重建保留 `injectionTriggers`，并将忽略字段展示切换为 `effectiveIgnoredFields`。

### D. 单元测试（`Tests/ReaderDomainTests/`）

- 新增 [StoryAdvancedTavernTests.swift](file:///d:/ai项目/YueJing/Tests/ReaderDomainTests/StoryAdvancedTavernTests.swift)：包含 4 个 `@Test`，覆盖新预设字段、`substituteRegex`、世界书开关、`/setinput`/`/appendinput` 与 `editStoryTurn` 乐观并发检查，不改既有测试断言。

---

## 2. 边界与验证说明

- **已知边界**：
  - 正则宏展开仅支持显式只读宏（`user`、`char`、`getvar::`、`xbgetvar::`），不执行任意 JS 表达式；
  - 世界书递归扫描沿用既有 3 轮上限与按回合计深度；
  - `SPreset.ChatSquash` 覆盖连续 `system` 消息分组与前后缀/分隔符子集。
- **验证状态**：`git diff --check` 通过；Windows 环境无 `swiftc` / `xcodebuild`，两批改动均**尚未原生编译或运行 Swift 单测**，也未提交或推送。
