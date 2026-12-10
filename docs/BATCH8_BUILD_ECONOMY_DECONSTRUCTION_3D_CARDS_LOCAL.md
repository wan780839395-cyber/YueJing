# Batch 8 本地实现交接文档：三层立体拆书、四档难度点数经济、74 分级特质、随身物、双极性情罗盘、同行搭子与 3D 卡片等比大图

- **基线提交**: `c98544cc19573fe7c674fbdf21404a7fb860ef3b`（分支 `dev/workflow-optimization`，对应上一已验 IPA 批次 `story-device-072`）
- **当前状态**: **仅本地未提交修改（未 `git commit`、未 `push`、未触发 GitHub Actions）**
- **系统目标**: iOS `16.6` / Swift `6.0` / `SWIFT_STRICT_CONCURRENCY: complete` / XcodeGen `2.46.0` / GRDB `7.0.0`

> [!NOTE]
> 本文档用于双工具/跨窗口协作交接。所有修改均已完成本地源码落盘与离线静检；因当前运行环境为 Windows（无 `swiftc` 与 Xcode 原生工具链），Swift 原生编译、单元测试及真机 IPA 打包均尚未运行，需待用户下达推送指令后再启动云端验证。

---

## 1. 三层立体拆书与开局流程重排

- **领域层**（`Sources/ReaderDomain/StoryWorldDeconstruction.swift`、`Sources/ReaderDomain/StoryOpening.swift`）：
  - `LibraryService.storyWorldDeconstructionContext(for:)`：读取前 `28` 章目录标题 + 充裕开篇正文 + 复用 `localBookSnippets` 按世界设定关键词（`种族 / 血脉 / 灵根 / 境界 / 职业 / 途径 / 序列 / 宗门 / 学院 / 势力 / 出身 / 等级 / 异能 / 魔法`）全书抽取设定碎片（禁止剧透）。
  - `StoryWorldDeconstructor`：提示词显式允许模型在前文/碎片未写全时，结合自身对公开作品设定的知识库在不剧透主线的前提下补全常见种族、出身、体系与开篇角色，并规定若与本地书正文冲突则严格以本地书原文为准；离线提供 `offlineFallback(for:)` 兜底。
  - `StoryWorldDeconstructionResult` 输出 `worldGenre`、`worldSummary`、`powerSystem`、`ageSuggestions`、`races`、`origins`、`canonRoles`、`keepsakes`。
- **UI 流程**（`App/Story/StoryLaunchView.swift`、`App/Story/StorySetupCreationViews.swift`）：
  - 选书后先展示 `StoryWorldIntelCard` 进行一键拆书；拆出的 `canonRoles` 在「原著角色」模式渲染为推荐点击气泡，`races`、`origins`、`ageSuggestions`、`keepsakes` 直接注入后续捏人胶囊。

---

## 2. 难度预算、点数账本、74 分级特质与开局随身物

- **领域层**（`Sources/ReaderDomain/StoryCharacterBuild.swift`、`Sources/ReaderDomain/StoryCharacterTraitCatalog.swift`、`Sources/ReaderDomain/StoryCharacterAttributes.swift`、`Sources/ReaderDomain/StorySession.swift`）：
  - `StoryCharacterDifficulty`：`困难(24点)`、`普通(36点)`、`小爽(52点)`、`超爽(∞)`。
  - `StoryCharacterTraitCatalog.all`：共计 `74` 个 100% 原创/流派化趣味特质，分 `负向短板(.flaw, +2/+3)`、`凡品(.common, 1~2)`、`良品(.fine, 3~4)`、`珍品(.rare, 5~6)`、`绝品(.legendary, 8~9)` 五档。
  - `StoryCharacterKeepsake`：内置通用随身物底库（凡物 `1~2` / 秘宝 `3~4` / 异宝 `5~7`），与拆书动态随身物合并去重。
  - `StoryCharacterBuildLedger` & `StoryBuildRollEngine`：
    - 自选特质/随身物支持自由卸下退点；负向短板上限 `2` 个，且仅当 `remainingPoints == nil || remainingPoints >= bonusPoints` 时才允许卸下（防止先花光点数再白嫖卸除）。
    - 盲盒 Roll 固定消耗 `2` 点门票（超爽免费）翻出 3 选 1 候选；重 Roll 扣新券不退旧券，盲盒所得卸下不退门票。
    - 盲盒若抽中纯负向短板且当前负向 `< 2` 个，结算退还当次 `2` 点门票 + `+1` 点厄运补偿。
  - `StoryCharacterProfile.formattedAnchorText` 注入 `【设定防口胡约束】`，禁止 AI 顺从玩家在行动栏强行口胡抹除负向短板或无视低属性短处。
- **UI 呈现**（`App/Story/StorySetupCreationViews.swift`、`App/Story/StoryGameplayEnhancementSheets.swift`、`App/Story/StoryLaunchView.swift`）：
  - 顶部固定 `StoryBuildLedgerPillBar` 实时显示余点，点击展开点数小票明细 Sheet。
  - `StoryCharacterAttributesAllocatorView` 打通外部预算 `budgetRemaining` 与按难度总点摇点。
  - `StoryCharacterTraitsBuildPanel` 与 `StoryCharacterKeepsakesBuildPanel` 完整支持品质筛选、关键词搜索、自选退点与 2 点盲盒三选一。

---

## 3. 原创 6 轴「双极性情罗盘」与同行搭子

- **原创 6 轴**（`StoryPersonalityAxis`、`StoryPersonalityCompass`）：
  1. `端方雅正 ⇄ 嘴欠逗趣`
  2. `一视同仁 ⇄ 偏心双标`
  3. `清心寡欲 ⇄ 风流多情`
  4. `圆融周旋 ⇄ 暴烈干脆`
  5. `深藏不露 ⇄ 率性张扬`
  6. `懒散乐子 ⇄ 步步算计`
  - 每轴可独立启用并调节 `-2...2` 五档刻度，搭配「偏心与雷区」双标补丁（例如“对合眼缘之人温柔偏爱，谁敢坏事重拳出击”）与「灵魂口癖」，100% 原创未抄录外部截图词条。
- **同行搭子**（`StoryOpeningCompanion`、`StoryOpeningCompanionCard`）：
  - 捏人页支持折叠开启「+ 带一位自捏同行伙伴」，配置名字、性别、年龄、种族、外貌、性格与初见关系；`LibraryService.startStory` 自动为其写入首张 `StoryCharacterVisualSheet`，进局即作为首张配角 3D 羁绊卡登场。

---

## 4. 3D 实体角色卡等比修正与点击全屏看大图

- `App/Story/StoryViewableIllustration.swift`：抽取可复用 `StoryFullScreenImageViewer`（支持双指缩放、双击放大、关闭按钮与 `.escape`）。
- `App/Story/StoryGameplayEnhancementSheets.swift`：
  - 主角卡正反面统一 `minHeight: 448`（正面立绘 `height: 320` + `.top` 顶对齐完整露脸 + 轻透底角铭牌），配角动态羁绊卡正反面统一 `minHeight: 400`（正面立绘 `height: 290` + `.top` 顶对齐），解决原横裁竖图半张脸问题及正反翻面跳变。
  - 单击正面定妆照即弹出 `StoryFullScreenImageViewer` 全屏看高清大图。
  - 背面 `ScrollView` 自适应展示 JOJO 六边形雷达图、五档段位、已装备特质分级徽章、开局随身物、双极性情罗盘与档案详情。

---

## 5. 测试与本地静态检查结果

- **新增测试**（`Tests/ReaderDomainTests/StoryCharacterBuildAndDeconstructionTests.swift`）：
  - 新增 5 项 `@Test`：`difficultyBudgetsAndLedgerTrackPickedKeepsakesAndTraits`、`blindBoxRollChargesNonRefundableTicketsAndCapsNegativeFlaws`、`traitCatalogMeetsMinimumCountAndHasUniqueValidEntries`、`personalityCompassCompanionAndAntiCheatAnchorText`、`threeLayerDeconstructionContextAndResultParseJSON`。
- **清单同步**：`scripts/task3_test_inventory.py`（声明总数 `610` / 执行总数 `611`，`ReaderDomainTests` `446`）、`scripts/development_scope.json`（精准 `24` 项 Targeted 用例）。
- **已执行的本地检查**（均于最终编辑后运行）：
  1. `git diff --check -- Sources/ReaderDomain App/Story Tests/ReaderDomainTests scripts docs`：退出码 `0`。
  2. `git grep` API / 原创性扫描：未命中 `@Observable` / `SwiftData` / iOS 17+ 专属 API，亦未命中外部参考图词条。
  3. `python -B scripts/task3_test_inventory.py`：退出码 `0`，`"selected": 610, "selected_executions": 611, "native_executions": 0`。
  4. `python -B scripts/workflow_development.py selection`：退出码 `0`，`"qualification": "DEVELOPMENT_ONLY", "selected_declarations": 24, "planned_executions": 24`。
  5. `python -B scripts/check_development_early_build.py`：12 项离线契约检查全部 `PASS`。
- **未执行项**：因 Windows 无 Swift 工具链，Swift 原生编译、单测/UI 测试执行及真机 IPA 打包均**未运行**，待批准推送后在云端统一验证。
