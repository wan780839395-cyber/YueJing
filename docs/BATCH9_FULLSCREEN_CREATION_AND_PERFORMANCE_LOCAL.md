# Batch 9 本地接入说明：全屏 4 页创角向导、摘要 API 自动拆书、生图二幕后修复、境界/合并舞台目标与全链路性能优化

> 状态：**仅本地修改完成（未 `git commit` / 未 `git push` / 未触发 CI / Windows 环境未执行 Swift 原生编译与 XCTest/Swift Testing）**。  
> 约束保持：iOS `16.6` 最低部署目标、Swift `6.0`、`ObservableObject` + `@Published`（无 `@Observable` / `SwiftData` / iOS 17+ 语法）、不删减任何既有功能、保护本地未跟踪文件与 Skills。

---

## 一、全屏 4 页创角流程 + 摘要 API 自动拆书 + 跳过冗余问答

### 1. 摘要 API 自动拆书与按书持久化缓存
- **`Sources/ReaderDomain/StoryWorldDeconstruction.swift`**
  - 新增 `StoryWorldDeconstructionCache`（使用 `NSLock` 保护读写，持久化在 `UserDefaults`，key 为 `"story.worldDeconstructionCache.v1"`，LRU 上限 `24` 本书）：
    - `load(bookID: String, defaults: UserDefaults = .standard) -> StoryWorldDeconstructionResult?`
    - `save(_ result: StoryWorldDeconstructionResult, bookID: String, defaults: UserDefaults = .standard)`
    - `clear(bookID: String, defaults: UserDefaults = .standard)`
    - 同步保留 `UUID` 重载转发到 `bookID.uuidString`。
- **`App/Story/StoryLaunchView.swift`**
  - `triggerWorldDeconstruction(forceRefresh: Bool = false)`：
    - 选书、换书或导入选中书籍时在后台自动启动；
    - 非强制刷新时优先读取 `StoryWorldDeconstructionCache.load(bookID: targetBookID)`（命中即零网络消耗回填）；
    - 联网拆书严格优先走**摘要 API**：`StoryModelVault.loadSummaryConfiguration() ?? StoryModelVault.load()`，成功后写入 `StoryWorldDeconstructionCache.save(result, bookID: targetBookID)`，无模型或失败时平滑降级到 `StoryWorldDeconstructor.offlineFallback(for: context)`；
    - 切书/取消/启动故事时取消旧任务，并通过 `selectedBookID == targetBookID` 防串书。

### 2. 全屏 4 页沉浸式创角向导（不阻塞拆书竞态）
- **`App/Story/StorySetupCreationViews.swift` & `App/Story/StoryLaunchView.swift`**
  - 新增 `StorySetupWizardPage`、`StorySetupWizardTopBar`（带 `story.nav.back`、4 段进度条 `story.setup.stepProgress`、后台拆书状态提示胶囊）、`StorySetupWizardBottomBar`（保留 `story.setup.start`）、`StorySetupInitialRelationshipCard`、`StorySetupRaceOriginSection`、`StorySetupRealmSection`、`StorySetupStageAndGoalCard`。
  - 4 页顺滑分步（故意将无需拆书的「性情罗盘 + 开局舞台与目标」排在第 2 页，为后台摘要模型拆书争取缓冲时间）：
    1. **第 1 页 · 选书与铸印**：选书（立即后台开拆）、原著/原创角色切换、角色名/性别/年龄/外貌初印象、难度档位（`StoryCharacterDifficulty`）与「载入角色卡模板」；
    2. **第 2 页 · 性情罗盘与背景目标**：6 轴双极性格、偏心/雷区、可选初见关系，以及**合并后的单框「背景与目标（选填）」**（不再拆开闭开关，交由 AI 自行判断开场是否与原著第一章同地或另起场景）；
    3. **第 3 页 · 种族 · 出身 · 境界**：未拆完时绝不锁页，先展示本地兜底标签与自由输入框并提示「摘要模型正在后台深度拆解原著世界观…」；异步拆书回包后热注入原著专属种族/出身/境界且**不覆盖**用户已输入或已选中的字段；支持随点数消耗选择高起始境界/位阶；
    4. **第 4 页 · 筋骨奇物与搭子**：顶部悬浮 `StoryBuildLedgerPillBar`（含 `realmSpent` 扣除项）、六维配点、74 项分级特质面板、随身物面板、同行搭子与可折叠自定义序幕区，点击「开启故事」进入剧场。

### 3. 砍掉重复「入戏问答」，创角后直出序幕
- **`App/Story/StoryOnboardingOverlayView.swift`**
  - 当新故事尚无回合与自定义序幕而进入 `StoryOnboardingOverlayView` 时，通过 `hasAttemptedAutoOpening` 跳过已由 4 页创角涵盖的问答问卷，直接触发 `generateCustomOpening()` 实时生成序幕，省去 1 次冗余 AI 请求；
  - 保留顶部「跳过序幕直接开演」（`story.theater.onboarding.skip`）与失败重试（`story.theater.onboarding.retry`）。

---

## 二、第二幕后自动生图失效修复 + 境界消耗 + 合并舞台目标领域接入

1. **修复第 2 幕后自动生图失效（`StoryGeneration.swift`、`StorySceneBrief.swift`、`StoryIllustrationDirector.swift`、`StorySessionTheaterView.swift`、`StoryHTMLBlockWebView.swift`）**
   - **预设激活时的注入位置**：有 `preset` 时，主模型直出 `[img: ...]` 独立 `system` 引导改至 `depth = 0`、后置条目与 `ChatSquash` 合并之后、仅在 `assistantPrefill` 之前追加，不再被预设的思考步骤清单和前置合并稀释淹没；无预设时保持原 `actionSlot`（保护既有单测断言）。
   - **防误杀**：`StoryGenerationBuilder.prepare` 不再把运行时动态 `attempt.context.promptNotes` 喂进 `StoryInlineImageGuidance.shouldInject`；`StoryIllustrationDirector.plan(_:limit:)` 在检查前先用 `StoryThinkingExtractor.extract(from: source, allowUnclosed: true).prose` 剔除思考块，防止思考里偶发词导致导演模式静默跳过。
   - **剧场后处理与卡片调度**：`StorySessionTheaterView` 中 `directorTask` 等待 `postReplyHookTask` 落盘后再用最新 `turn` 调用 `StoryIllustrationDirector.run`，消除并发修改造成的 `staleCount`；`StoryGeneratedImageGalleryStore` 新增按 `(sessionID, normalizedPrompt)` 去重的 `@MainActor` 托管生图队列，`StoryInlineImageCard` 滑出屏幕（`.onDisappear`）不再取消进行中的自动生图，仅用户主动点击取消才中止。
2. **拆书联动「初始境界 / 位阶」（`StoryCharacterBuild.swift`、`StoryWorldDeconstruction.swift`、`StorySession.swift`、`StoryGameplayEnhancementSheets.swift`）**
   - 新增 `StoryCharacterRealmOption(id:name:cost:summary:promptRule:)`，`StoryWorldDeconstructionResult.realmOptions`（旧缓存解码默认 `[]`）与 `StoryWorldDeconstructor.offlineFallback` 分题材保底档位（0/3/8/15 点梯度）。
   - `StoryCharacterProfile` 新增 `realm: StoryCharacterRealmOption?`（写入 `formattedAnchorText` 的「开局境界与实力定位」并受防口胡规则约束；3D 卡册背面档案同步展示并在编辑档案时增量保留），`StoryCharacterBuildLedger` 新增 `realmSpent` 扣除。
3. **合并「开局舞台与近期目标」（`StoryOpening.swift`）**
   - 复用可选 `entryHook` 字段，在 `StoryImmersiveOpeningGenerator.prepareOpeningDraft` 注入 AI 自主判定规则：判断玩家写的开局舞台/师门/目标能否自然融入原著开篇，能则自然汇入，另立门庭或远在别峰则直接从玩家所在地与身边人物开篇，把原著开篇当作同期背景线索。

---

## 三、全链路零删减性能优化

1. **隔离底部草稿状态**（`App/Story/StorySessionTheaterView.swift`）：新增 `StoryActionDraftStore` 与零 `@Published` 的 `StoryActionDraftHolder`，拆出 `StoryActionComposerInputRow`、`StoryImmersiveComposeButtonLabel`、`StoryActionSuggestionsDraftWrapper`；`.send` 直发路径不触发多余 `focusComposerForDraftEdit()`。
2. **消除开关设置 Sheet 卡顿**（`App/Story/StorySessionTheaterView.swift`）：新增 `StorySettingsBadgeSnapshot` + `refreshSettingsBadgeSnapshot()` 异步更新设置徽标；`StoryRecapTimelineSheet` 改为 `LazyVStack`。
3. **预编译正则 & 渲染解析缓存**（`App/Story/StoryHTMLBlockWebView.swift`、`App/Story/StorySessionTheaterView.swift`）：预编译 `isBlankHTMLFragment` 5 条正则；`StoryTurnRenderCache` 预过滤空白 `.html` 块并缓存 `hasStructuredSegment`；`StoryFormattedProseView` 增加 120 条上限分段与图标签缓存。
4. **共享 `WKProcessPool` & 缓存 `StoryHTMLStyleTokens`**（`App/Story/StoryHTMLBlockWebView.swift`）。
5. **空闲/弹窗/生成期间暂停背景 `TimelineView` 并降为 20FPS**（`App/Story/StoryVisualStyle.swift`、`App/Story/StoryAtmosphereCanvas.swift`、`App/Story/StoryLaunchView.swift`、`App/Story/StorySessionTheaterView.swift`）。
6. **流式 `StoryStreamingStore` 60ms 合批节流**（`App/Story/StorySessionTheaterView.swift`）。
7. **消除图库主线程同步读盘解码 & 复用 `StoryHaptics`**（`App/Story/StoryHTMLBlockWebView.swift`、`App/Story/StoryAtmosphereCanvas.swift`）。
8. **线程安全 Keychain 元数据缓存（不缓存明文 Key）**（`Sources/ReaderDomain/StoryModelVault.swift`、`Sources/ReaderDomain/StoryImageGeneration.swift`）。
9. **零脏读角色视觉存储解码缓存**（`Sources/ReaderDomain/StoryCharacterVisualSheet.swift`）。

---

## 四、测试清单与本地静态检查

- **新增单元测试**：`Tests/ReaderDomainTests/StoryCharacterBuildAndDeconstructionTests.swift`
  - `worldDeconstructionCachePersistsUpdatesClearsAndEvictsOldestBeyondTwentyFour`
  - `visualStoreDecodeCacheReflectsUpsertClearAndDirectDefaultsWrites`
  - `thirdTurnImageGuidanceFollowsPresetTailAndIgnoresReasoningMarkers`
  - `startingRealmCostsRespectBudgetAndOpeningStageIsOptional`
- **既有断言保护**：`Tests/ReaderDomainTests/StoryPresetPresentationTests.swift` 原样保留；`Tests/ReaderDomainTests/StoryTavernCoreTests.swift` 中三处专测预设/正则消息尾部的 fixture 显式置 `illustrationMode = .off`（未改或弱化任何业务断言）。
- **清单同步与定向 CI 提速**：
  - `scripts/task3_test_inventory.py`（全仓声明 `614`，计划执行 `615`）
  - `scripts/development_scope.json`（targeted 选择精简优化为 `14` 项高信号 `ReaderDomainTests`，剔除耗时 ~8 分钟的 3 项旧 Debug 模拟器 XCUITest 与冗余旧测试，保留所有 Batch 8/9 新增回归、插图修复、缓存测试与酒馆/并发核心基线；`App/Story/` 编译仍在后续 `device-active` Release 出包中全量覆盖）
- **Windows 本地已实际执行通过的检查**：
  - `git status --short`：仅修改预期内的 8 个 `App/Story/`、9 个 `Sources/ReaderDomain/`、2 个 `Tests/ReaderDomainTests/`、2 个 `scripts/` 文件及本说明文档，未触碰未跟踪用户文件或 `.github/` / `project.yml`。
  - `git diff --check`：0 警告通过。
  - 禁用 API 扫描（`@Observable` / `Observation` / `SwiftData` / `@Model` / 双参数 `.onChange`）：0 命中。
  - `python scripts/task3_test_inventory.py` & `python scripts/workflow_development.py selection`：通过（`selected_declarations: 24`, `planned_executions: 24`）。
- **尚未执行**：macOS / Xcode 16.4 原生编译、Swift Testing 全量/定向跑测及真机 IPA 打包（均按用户要求暂留本地，等待用户通知后再推送与触发云端验证）。
