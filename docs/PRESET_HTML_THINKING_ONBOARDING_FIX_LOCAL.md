# 预设 HTML 面板防撕裂、嵌套思考清洗、单次合并插图与入戏问答升级（第四批本地记录）

- **日期**：2026-12-09
- **分支 / 基线**：`dev/workflow-optimization`（基于 `f6b0c31`）
- **状态**：仅本地工作区修改，未提交、未推送、未触发云端构建或单测

---

## 1. 本批解决问题与改动清单

### A. 文中插图：解除头像 `<img` 误屏蔽、强化合并单次出图、显式化独立提炼授权
- [StorySceneBrief.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StorySceneBrief.swift)、[StoryGeneration.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryGeneration.swift)
  - 不再把预设/卡片正则 `replaceString` 的 HTML 模板（如 `Meowssiah` 面板中的 `<img src="...">` 猫神头像）送入 `StoryInlineImageGuidance.shouldInject` 检查，避免静态头像被误判为“预设自带生图”而屏蔽阅境内置插图。
  - 在 `.inline`（主模型单次合并请求）模式下，改为在最新玩家行动前以独立 `system` 提示注入（不改变历史消息深度），明确要求即便配合 `<game>` 等预设格式也要在正文相应段落间插入 `1~3` 个 `[img: ...]` 画面描述，并支持用户自定义提示词。
- [StoryIllustrationDirector.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryIllustrationDirector.swift)、[StoryModelVault.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryModelVault.swift)、[StoryHTMLBlockWebView.swift](file:///d:/ai项目/YueJing/App/Story/StoryHTMLBlockWebView.swift)、[StorySessionTheaterView.swift](file:///d:/ai项目/YueJing/App/Story/StorySessionTheaterView.swift)
  - 新增 `StoryInlineImageGuidance.directorFollowChatKey`（默认 `false`）：仅在无摘要模型且用户明确开启“无摘要模型时允许跟随主对话模型”开关时，才允许 `StoryIllustrationDirector.run(draft:turn:service:)` 使用当前 `draft` 的主对话配置；缺少可用模型或执行失败时返回/展示明确错误提示，不再静默无响应。
  - 在设置卡片中将「主模型直出（单次合并）」标注为「推荐」。

### B. 序幕开场白正则补齐与 `<thinking>` 嵌套清洗
- [StoryTextFormatting.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryTextFormatting.swift)
  - 修复 `StoryThinkingExtractor.extract`：外层思维链标签（如 `<thinking>`）开启期间，内部出现异名标签（如 `<think_nya>`）时不再覆盖外层标签状态，同名嵌套则正确计深度，彻底解决英文思考过程泄漏进正文的问题。
- [StorySessionTheaterView.swift](file:///d:/ai项目/YueJing/App/Story/StorySessionTheaterView.swift)
  - `StoryImmersiveOpeningCard` 接入 `displayRegexPipeline`（先 `displayedThinking` 再 `displayText`），让序幕与正文回合统一执行预设正则与 `<background>` 折叠规则。

### C. HTML 面板防撕裂与 `<options>` 保护
- [StoryFrontendBlocks.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryFrontendBlocks.swift)、[StoryActionProjection.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryActionProjection.swift)
  - 共用 `opaqueBlocks` 识别边界，兼容紧贴前一个闭合标签后的 ```` ```html ````（如 `</game>```html`、`</details>```html`）以及完整 `<!DOCTYPE html>...</html>` 和嵌套 `<template>`，防止 HTML 面板被内部标签拆裂并漏出 `</section><footer></main></body></html> ``` `。
  - 原生兜底 `<background>...</background>` 转为 `.details(summary: "背景剧情", body: ...)`，并剥离 `<game>...</game>` 包裹。
  - `StoryActionSuggestions.extractSmallBlock` 跳过围栏代码块、`<!DOCTYPE html>...</html>` 与 `<template>...</template>` 内部区域，不再从前端面板中挖走 `<options>`。

### D. 入戏问答升级与界面主题/台词对比优化
- [StoryOpening.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryOpening.swift)、[StoryOnboardingOverlayView.swift](file:///d:/ai项目/YueJing/App/Story/StoryOnboardingOverlayView.swift)
  - 升级 `adaptiveOfflineQuestions` 与 `prepareQuestionsDraft` 为 4 个更具戏剧张力的开局维度（登场姿态与小动作、性格反差与口癖、随身旧物/秘密牵绊、面对开篇冲突的本能反应），每题提供 3~4 个鲜活带戏感的选项。
  - 问答卡片支持点击胶囊多选/取消拼接，并新增「🎲 随机手气」按钮。
- [StorySessionTheaterView.swift](file:///d:/ai项目/YueJing/App/Story/StoryVisualStyle.swift)、[StoryHTMLBlockWebView.swift](file:///d:/ai项目/YueJing/App/Story/StoryHTMLBlockWebView.swift)
  - 移除剧场界面里的「AI 判型 / AI 判断多主题」触发按钮与预检弹窗，保留手动视觉风格与排版控制（底层 `StoryVisualRecipe` 保留以兼容现有测试）。
  - 强化 `StoryResolvedStyle` 台词与旁白对比度：`dialogueHighlightColor`（深色暖白 / 浅色深墨 + `.medium` 字重）与 `narrationSoftColor`（`0.70`/`0.72` 柔和退后）拉开层次。

### E. 单元测试与清单同步
- [StoryPresetPresentationTests.swift](file:///d:/ai项目/YueJing/Tests/ReaderDomainTests/StoryPresetPresentationTests.swift)：新增 4 个 `@Test`（`staticAvatarLeavesInlineGuidanceNearActionAndDirectorRequiresConsent`、`nestedThoughtTagsCannotExposeOuterReasoning`、`attachedPanelsAndTemplatesAreOpaqueToOptions`、`openingDimensionsOfferPlayableChoices`）。
- [StoryGenerationTests.swift](file:///d:/ai项目/YueJing/Tests/ReaderDomainTests/StoryGenerationTests.swift)、[StoryImmersiveTests.swift](file:///d:/ai项目/YueJing/Tests/ReaderDomainTests/StoryImmersiveTests.swift)：两处既有非插图快照夹具显式关闭 `illustrationMode`，原断言保持不变。
- [task3_test_inventory.py](file:///d:/ai项目/YueJing/scripts/task3_test_inventory.py)：同步登记新增 4 项测试（`ReaderDomainTests`: `430`，`TOTAL`: `594`）。

---

## 2. 验证状态

- **已完成**：`git diff --check` 无格式错误；移除 AI 判型 UI 引用核对。
- **未执行**：Windows 环境无 `swiftc` / `xcodebuild`，本批改动**尚未原生编译、测试、提交或推送**（按主人要求留在本地等待后续指示）。
