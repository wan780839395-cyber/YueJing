# 角色卡册、配角动态羁绊卡、性别与开局参谋（第五批本地记录）

- **日期**：2026-12-09
- **分支 / 基线**：`dev/workflow-optimization`（接续第四批 [PRESET_HTML_THINKING_ONBOARDING_FIX_LOCAL.md](file:///d:/ai项目/YueJing/docs/PRESET_HTML_THINKING_ONBOARDING_FIX_LOCAL.md)）
- **状态**：仅本地工作区修改，未提交、未推送、未触发云端构建或单测

---

## 1. 本批实现内容

### A. 领域层：性别基础锚点、可复用角色卡模板库与开局参谋（`Sources/ReaderDomain/`）

- [StorySession.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StorySession.swift)
  - `StoryCharacterProfile` 新增 `public var gender: String = ""`（`Codable` 向后兼容旧存档，`decodeIfPresent` 默认 `""`），并将非空「性别与称谓」置于 `formattedAnchorText` 首行，保证开局与后续回合称呼稳定。
- [StoryCharacterCardStore.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryCharacterCardStore.swift)
  - 新增 `StoryCharacterCardTemplate` 与 `StoryCharacterCardStore`（`load`/`save`/`delete`）：支持把当前角色卡（性别、身份、性格、来历、入场契机、`traits` 及主角 `appearanceAnchor`）存为全局可复用模板并跨局载入（`applying(to:)`），不复制书目、本地参考图路径或羁绊历史。
- [StoryOpening.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryOpening.swift)
  - 新增 `foundationOfflineQuestions(for:roleKind:roleName:)` 与 `prepareQuestionsDraft(..., foundation: true)`，聚焦 4 个与正文和基础设定强绑定的维度（不与预设的难度/风格条目打架）：`性别与称谓`、`身份与来历`、`性格底色与说话腔调`、`眼下入场契机`（保留旧 `adaptiveOfflineQuestions` 与原断言兼容）。
  - 新增「✨ 开局参谋」`prepareAdvisorDraft(excerpt:dimension:style:configuration:)` 与 `generateAdvisorSuggestion(_:)`，结合开篇、当前维度与玩家主动输入的一句需求返回 `AdvisorSuggestion(answer: String, alternatives: [String])`（不剧透后文、不自动覆盖档案）。

### B. 界面层：黑金双面角色卡册、配角动态羁绊卡与开局参谋（`App/Story/`）

- [StoryGameplayEnhancementSheets.swift](file:///d:/ai项目/YueJing/App/Story/StoryGameplayEnhancementSheets.swift)
  - 升级 `StoryCharacterProfileSheet` 为黑金/典籍质感双面**「角色卡册与配角羁绊」**（按需求不显示世界观徽章）：
    - **主角双面卡**：正面展示本地立绘（来自匹配主角 `StoryCharacterVisualSheet.referenceImagePath`）或金边纹章占位、角色名、性别与称谓胶囊、定位、`traits` 胶囊与一句判词；支持「@ 调用进本幕」「翻看背面」「编辑（含性别与称谓）」「打开形象库生图」。
    - **角色卡模板库**：支持「存为角色卡模板」与「载入模板」（`StoryCharacterCardTemplatePickerSheet`），跨书跨分支一键复用。
    - **配角动态羁绊卡**：直接读取 `StoryCharacterVisualStore.load(sessionID:)` 展示配角立绘/纹章、`roleTag`、动态好感档位胶囊（`favorabilityTier.displayTitle`）、最新印象与背面羁绊变动原因/外貌武器锚点，每张卡均可一键「@ 调用进本幕」。
- [StorySessionTheaterView.swift](file:///d:/ai项目/YueJing/App/Story/StorySessionTheaterView.swift)
  - 接入 `onCallCharacter`（把 `@角色名` 插入草稿栏并聚焦输入栏）与 `onOpenVisuals`，同步设置页入口文案为「角色卡册与配角羁绊」。
- [StoryOnboardingOverlayView.swift](file:///d:/ai项目/YueJing/App/Story/StoryOnboardingOverlayView.swift) & [StoryLaunchView.swift](file:///d:/ai项目/YueJing/App/Story/StoryLaunchView.swift)
  - 全部活跃开局问答入口切换为 `foundationOfflineQuestions` 与 `prepareQuestionsDraft(..., foundation: true)`，按 `dimension` 精确回填 `gender`/`identity`/`personality`/`entryHook`。
  - 新增顶栏/开局向导「载入角色卡」快捷入口与「✨ 开局参谋」内联条（仅用户主动点击「参谋建议」时请求）。

### C. 单元测试与清单（`Tests/ReaderDomainTests/` & `scripts/`）

- [StoryPresetPresentationTests.swift](file:///d:/ai项目/YueJing/Tests/ReaderDomainTests/StoryPresetPresentationTests.swift)：新增 4 个 `@Test`（`legacyGenderDefaultsEmptyAndDeclaredAddressIsFirst`、`reusableTemplateStoresOnlyPortableCharacterFields`、`foundationQuestionsLeadWithAddressAndFallBackByDimension`、`advisorUsesOnlyOpeningAndReturnsOneAnswerAndTwoIdeas`），既有断言均未修改。
- [task3_test_inventory.py](file:///d:/ai项目/YueJing/scripts/task3_test_inventory.py)：同步登记新增 4 项（`ReaderDomainTests`: `434`，`TOTAL`: `598`）。

---

## 2. 验证状态

- **已完成**：`git diff --check` 通过。
- **未执行**：Windows 环境无 `swiftc` / `xcodebuild`，第四批与第五批改动**尚未原生编译、运行单测、提交或推送**。
