# Batch 10 本地开发记录：单抽概率平衡、序幕后自动生图修复与界面性能调优

## 1. 范围与变更清单

本轮基于 `story-device-075`（`8654271d901866a1ad9e85b0840b53126be33d98`）在本地完成以下模块改动（**未提交、未推送、未触发云端构建**）：

### A. 盲盒改单抽、稀有度权重与知名小说梗扩池（`Sources/ReaderDomain/` & `App/Story/`）
- [StoryCharacterBuild.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryCharacterBuild.swift)
  - `StoryBuildRollEngine.rollTraits` 与 `rollKeepsakes` 由三选一改为**单抽直出**（每次固定返回 1 枚候选 `candidates.count == 1`，池内仅需 `>= 1` 项）。
  - `StoryCharacterBuildLedger.rollCost` 从 `2` 调整为 `3`（`超爽` 难度仍扣 `0` 点）；抽中 `.flaw` 负向短板并收下时退还对应门票 `chargedTickets`（`3` 点）并保留 `+1` 厄运补偿。
  - 引入按档权重抽取函数 `draw(_:weights:using:)`（缺失档位时按可用非空档位自动归一化）：
    - 特质单抽：若 `negativeCount < maxNegativeTraits` 且池中含 `.flaw`，约 `15%` 概率抽到负向短板；否则按 **`.common` 58% / `.fine` 28% / `.rare` 11% / `.legendary` 3%** 抽取。
    - 随身物单抽：按 **`.common` 62% / `.treasured` 30% / `.relic` 8%** 抽取。
  - 扩充 `StoryCharacterKeepsake.builtInCatalog` 至 **32 件**（覆盖凡物、秘宝、异宝，包含经典奇幻/网文致敬风味道具及严格防口胡 `promptRule`）。
- [StoryCharacterTraitCatalog.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryCharacterTraitCatalog.swift)
  - 扩充 `StoryCharacterTraitCatalog.all` 从 74 项至 **110 项**（补充经典小说灵感风味特质并严格遵守各档点数范围与防口胡约束）。
- [StorySetupCreationViews.swift](file:///d:/ai项目/YueJing/App/Story/StorySetupCreationViews.swift)
  - 将第 4 页特质与随身物抽卡面板改造为**单抽盲盒 UI**，动态读取 `StoryCharacterBuildLedger.rollCost`，支持查看单枚规则锚点、收下加入、放弃与重新单抽。

### B. 序幕完成后自动生图修复（`Sources/ReaderDomain/` & `App/Story/`）
- [StoryTextFormatting.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryTextFormatting.swift) & [StoryIllustrationDirector.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryIllustrationDirector.swift)
  - 复用 `StoryThinkingExtractor` 向内部输出可见正文的原始 UTF-16 `NSRange` 列表；`StoryIllustrationDirector.plan(_:limit:)` 仅在可见正文区间扫描标签与维护 `containers` 栈，彻底修复 `<thinking>` / `<think_nya>` 内出现未闭合 `<think_nya>` / `<game>` 时栈无法清空导致静默返回 `nil` 吞图的问题，同时保持插图 `[img: ...]` 回插锚点的 UTF-16 偏移完全准确。
- [StoryGeneration.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryGeneration.swift)
  - 在有预设且启用 `.inline` 内联插图时，强化尾部提示：无论序幕或上一幕是否已配图，本回合均须在正文对应段落后另起一行输出 `[img: 英文画面描述]`（不新增额外网络请求）。
- [StoryHTMLBlockWebView.swift](file:///d:/ai项目/YueJing/App/Story/StoryHTMLBlockWebView.swift)
  - 在 `StoryTurnNarrationContentView` 的 `.html` 渲染路径新增 `extractInlineImagePrompts(fromHTML:)`：若 HTML 容器内夹带 `[img: ...]`，自动拆出为原生 `StoryInlineImageCard` 并保留剩余 HTML 结构渲染。

### C. 设置响应、角色卡册与小猫预设前端性能优化（`App/Story/`）
- [StorySessionTheaterView.swift](file:///d:/ai项目/YueJing/App/Story/StorySessionTheaterView.swift)
  - 引入 `StorySettingsPresentationStore`、`StorySettingsPresentationHolder` 与 `StorySettingsSheetHost`，将设置弹窗开关与角标刷新从剧场主视图隔离，避免打开设置触发长对话 `LazyVStack` / `WKWebView` 全量 diff；
  - `refreshSettingsBadgeSnapshot(debounced:)` 增加 `120ms` 防抖与回合加载后后台预热；
  - 新增 `presentSheetAfterSettingsDismiss(_:)`（约 `280ms` 平稳等待并带任务取消门控），消除从设置跳转角色卡册/形象库时与 Sheet 收起动画抢主线程的卡顿。
- [StoryGameplayEnhancementSheets.swift](file:///d:/ai项目/YueJing/App/Story/StoryGameplayEnhancementSheets.swift)
  - 新增 `StoryLocalImageCache`（`NSCache<NSString, UIImage>` + `ImageIO` 后台降采样预解码）与 `StoryCachedLocalImageView`，移除 `cardPortraitBanner`、`characterPortraitAvatar` 等全部 `body` 渲染期同步 `UIImage(contentsOfFile:)` 调用；
  - 将 `StoryCharacterProfileSheet.reloadLocalState()` 迁入 `Task.detached` 后台加载并于 `.onDisappear` 取消任务。
- [StoryHTMLBlockWebView.swift](file:///d:/ai项目/YueJing/App/Story/StoryHTMLBlockWebView.swift)
  - `heightObserverUserScript` 移除 `MutationObserver` 的全局 `attributes: true` 监听，加入 `48ms` 去抖与 `rAF` 合批，忽略 `< 2px` 高度微抖；
  - 新增 `StoryHTMLHeightCache`（按 `(html, widthBucket)` 缓存 256 条已测高度），移除高度变化时的 `withAnimation(.easeOut(duration: 0.18))` 重排动画，并减少 `WKUserScript` 重复注入。

### D. 辅助模型（摘要 / 拆书 / 导演 / 周期任务 / 自动定妆照）失败提示与重试（`Sources/ReaderDomain/` & `App/Story/`）
- [StoryAuxiliaryModelNoticeCenter.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryAuxiliaryModelNoticeCenter.swift)（新增）、[StoryGeneration.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryGeneration.swift)、[StoryBranchAnalysis.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryBranchAnalysis.swift)、[LibraryStore.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/LibraryStore.swift) & [LibraryService.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/LibraryService.swift)
  - 新增 `StoryAuxiliaryModelFailure`（区分 `.stageSummary` / `.scheduledTask`，提供不泄露 URL/响应体/任意 NSError 细节的 `safeMessage(for:)`）与 `@MainActor StoryAuxiliaryModelNoticeCenter.shared`。
  - 打通此前被 `try?` 静默吞掉的回合后自动阶段摘要与到期预设周期任务失败上报（绝不回滚或阻断主回合/其余任务），并提供 `service.retryAuxiliaryScheduledTask(_:)` 按原预设/全局/角色来源精确重试。
- [StoryWorldDeconstruction.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryWorldDeconstruction.swift) & [StoryOpening.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryOpening.swift)
  - 新增显式抛错版本 `deconstructForUI(_:)` 与 `generateQuestionsForUI(_:)`（保留原 fallback API 兼容），让 UI 能拿到脱敏失败原因再降级本地兜底。
- [StorySessionTheaterView.swift](file:///d:/ai项目/YueJing/App/Story/StorySessionTheaterView.swift) & [StoryMemoryRepairView.swift](file:///d:/ai项目/YueJing/App/Story/StoryMemoryRepairView.swift)
  - 剧场顶部 `submitBannerMessage` 横幅新增可选操作按钮（`story.session.banner.retry`）并接入 `StoryAuxiliaryModelNoticeCenter.shared`，覆盖后台自动/手动阶段摘要（「重试摘要」）、周期任务（「重试任务」）、导演自动/手动配图与序幕配图（「重试配图」）、主对话与重摇失败（保留手动不自动重试，提供「重试发送」/「重试」）。记忆页阶段摘要卡补充可见错误条与「重试摘要」按钮（`story.memory.retryStageSummary`）。
- [StoryLaunchView.swift](file:///d:/ai项目/YueJing/App/Story/StoryLaunchView.swift)、[StorySetupCreationViews.swift](file:///d:/ai项目/YueJing/App/Story/StorySetupCreationViews.swift) & [StoryOnboardingOverlayView.swift](file:///d:/ai项目/YueJing/App/Story/StoryOnboardingOverlayView.swift)
  - 拆书摘要模型、入戏问答、开局参谋与序幕生成失败均展示脱敏原因并提供对应重试按钮（`story.setup.deconstructRetry`、`story.setup.opening.retry`、`story.theater.onboarding.retryQuestions`、`story.theater.onboarding.advisorRetry`）。
- [StoryGameplayEnhancementSheets.swift](file:///d:/ai项目/YueJing/App/Story/StoryGameplayEnhancementSheets.swift)
  - `StoryCharacterAutoPortraitCoordinator` 记录并发布各角色定妆照生图失败提示与 `retryFailedPortraits(sessionID:)`，在角色卡册与形象管理中展示错误条与「重试定妆照」按钮。

### E. 测试回归与清单同步（`Tests/ReaderDomainTests/` & `scripts/`）
- [StoryCharacterBuildAndDeconstructionTests.swift](file:///d:/ai项目/YueJing/Tests/ReaderDomainTests/StoryCharacterBuildAndDeconstructionTests.swift)：更新单抽票价与目录规模断言，新增 `seededSingleDrawUsesTierWeightsRatherThanCatalogSize`、`directorSkipsMalformedTagsInsideReasoningWithoutMovingUTF16Anchors`、`recurringAnalysisFailureReportsAuxiliaryNoticeWithoutFailingTurn`、`duePresetTaskFailureReportsAuxiliaryNoticeWithoutBlockingRemainingTasks`。
- [task3_test_inventory.py](file:///d:/ai项目/YueJing/scripts/task3_test_inventory.py) & [development_scope.json](file:///d:/ai项目/YueJing/scripts/development_scope.json)：测试清单更新至 `618` 声明 / `454` `ReaderDomainTests`（`455` 执行）；`development-targeted` 范围同步增至 `18` 项，包含本轮全部 4 项新增回归。

### F. 消除多页面「UI 上下呼吸」与剧场滑动/设置页深度卡顿（`App/`）
- [YueJingAmbientCanvas.swift](file:///d:/ai项目/YueJing/App/YueJingAmbientCanvas.swift)、[StoryAtmosphereCanvas.swift](file:///d:/ai项目/YueJing/App/Story/StoryAtmosphereCanvas.swift)、[StoryVisualStyle.swift](file:///d:/ai项目/YueJing/App/Story/StoryVisualStyle.swift)、[StoryOnboardingOverlayView.swift](file:///d:/ai项目/YueJing/App/Story/StoryOnboardingOverlayView.swift)、[AppVisualStyle.swift](file:///d:/ai项目/YueJing/App/AppVisualStyle.swift) & [LibraryShelfContent.swift](file:///d:/ai项目/YueJing/App/Library/LibraryShelfContent.swift)
  - 全面移除常驻 20–24fps `TimelineView` 背景重绘与光晕 `waveY`/`driftY` 上下飘动，并移除 `.onAppear` 中的 `repeatForever` 呼吸/旋转动画，消除多页面视觉上下呼吸与后台无效 GPU 刷帧。
- [StorySessionTheaterView.swift](file:///d:/ai项目/YueJing/App/Story/StorySessionTheaterView.swift) & [StoryHTMLBlockWebView.swift](file:///d:/ai项目/YueJing/App/Story/StoryHTMLBlockWebView.swift)
  - 将 `currentAnchorID` 拆进轻量 `StoryScrollAnchorHolder`，把 `UserDefaults` 锚点持久化改为 350ms 防抖后台写入，滑动经过 `LazyVStack` 回合不再触发整页重绘与同步写盘。
  - 前端 `WKWebView` 注入 `touch-action: pan-y; overscroll-behavior-y: auto;` 且仅在需要内滚时启用 `panGestureRecognizer`，防止上下滑经前端卡片时被抢夺手势粘住。
- [StoryModelConfigSheet.swift](file:///d:/ai项目/YueJing/App/Story/StoryModelConfigSheet.swift)、[StoryConfigCenterView.swift](file:///d:/ai项目/YueJing/App/Story/StoryConfigCenterView.swift) & [StorySettingsHierarchyViews.swift](file:///d:/ai项目/YueJing/App/Story/StorySettingsHierarchyViews.swift)
  - 移除 `StoryModelConfigSheet` 在 `body` 内同步调用 Keychain `StoryModelVault.load()`，改为后台 `Task.detached` 读取并缓存；将 `StoryConfigCenterView.refreshLocalSummaries()` 迁至后台线程；移除 `StoryConfigGroupCard` 与英雄卡上的离屏渲染 `.shadow(...)`。

---

## 2. 本地静态检查结果（Windows 环境，无 `swiftc`）

- `git diff --check`：通过（0 警告）。
- `python scripts/task3_test_inventory.py`：通过（618 声明 / `ReaderDomainTests` 454 声明、455 执行）。
- `python scripts/workflow_development.py selection`：通过（18 项定向测试清单匹配）。
- `python scripts/check_development_early_build.py`：12/12 项离线检查通过。
- Swift 6.0 / iOS 16.6 禁用 API 扫描：0 处禁用语法或双参 `.onChange`。
- 以上均为 Windows 静态检查，**尚未在 macOS / Xcode 云端原生编译及真机测试**；等待你确认后随时推送验证并打包真机 IPA。
