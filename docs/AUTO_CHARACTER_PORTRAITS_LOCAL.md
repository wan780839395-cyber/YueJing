# 主角/配角统一自动定妆照、丰富提示词与主画风对齐（第六批本地记录）

- **日期**：2026-12-09
- **分支 / 基线**：`dev/workflow-optimization`（接续第五批 [CHARACTER_CARDS_AND_ONBOARDING_ADVISOR_LOCAL.md](file:///d:/ai项目/YueJing/docs/CHARACTER_CARDS_AND_ONBOARDING_ADVISOR_LOCAL.md)）
- **状态**：仅本地工作区修改，未提交、未推送、未触发云端构建或单测

---

## 1. 本批实现内容

### A. 领域层：统一就绪判定、重大改动指纹与主画风提示词构建（`Sources/ReaderDomain/`）

- [StoryCharacterVisualSheet.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryCharacterVisualSheet.swift)
  - 新增 `hasPortraitBasics(profile:)`、`majorPortraitFingerprint(profile:stylePreset:)`、`lastPortraitFingerprint` 及 `StoryCharacterVisualStore.portraitCandidates(sessionID:profile:stylePreset:defaults:)`。
  - **主角与配角统一规则**：
    - 角色名非空且具备可画基础信息（主角有 `combinedDescriptor` 或档案核心字段至少两项非空；配角有外貌或服饰+定位）时才进入候选。
    - 重大改动指纹仅绑定外貌、服饰、随身武器、定位、主角性别/身份/性格及当前生图主画风 ID；**好感档位、印象与备注变动不触发重绘**。
    - 既有旧立绘首次升级作为基线保留，避免集体误重绘；带并发去重与会话级控制。
- [StoryImageGeneration.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryImageGeneration.swift)
  - 新增 `StoryImageGenerator.characterPortraitPrompt(for:stylePrompt:profile:stylePreset:)` 并扩展 `generateCharacterPortrait(...)`（保留旧调用兼容，新增 `profile`、`stylePreset`、`automatic` 默认参数）。
  - **丰富定妆照提示词**：融合角色姓名、外貌/服饰/器物锚点、主角档案气韵或配角定位印象、半身定妆照构图光影质量词、世界观文化锚点，并统一通过 `StoryImageStylePreset.composePrompt(base:style:)` 对齐当前生图主画风。
  - 生成成功后以不可变 UUID 文件名落盘并同步写入 `referenceImagePath` 与 `lastPortraitFingerprint`（取消或过期请求不覆盖旧图）。

### B. 界面层：主画风对齐与串行自动定妆照调度（`App/Story/`）

- [StoryGameplayEnhancementSheets.swift](file:///d:/ai项目/YueJing/App/Story/StoryGameplayEnhancementSheets.swift)
  - 新增 `StoryCharacterAutoPortraitCoordinator`（`@MainActor ObservableObject`）：读取 `StoryImageRuntimeSettings.autoGenerateEnabled()` 与 `StoryImageModelVault.load()`，采用 **per-session 串行 drain + `dirtySessions`/`latestContextBySession`** 队列调度主角与配角定妆照生成（不取消在途请求，按 `(sheet.id, fingerprint)` 去重失败重试）。
  - `StoryCharacterProfileSheet` 主角卡与配角动态羁绊卡正面均新增一键「生成定妆照 / 按主画风重绘」，并展示自动绘制进度；保存角色资料重大改动后触发候选检测。
  - `StoryCharacterVisualManagerSheet` 同步接入 `protagonistProfile` 与当前主画风 `StoryImageStyleObservableStore.shared.selectedPreset`。
- [StorySessionTheaterView.swift](file:///d:/ai项目/YueJing/App/Story/StorySessionTheaterView.swift)、[StoryOnboardingOverlayView.swift](file:///d:/ai项目/YueJing/App/Story/StoryOnboardingOverlayView.swift)、[StoryLaunchView.swift](file:///d:/ai项目/YueJing/App/Story/StoryLaunchView.swift)
  - 在入戏问答建卡、开局向导创建会话、以及剧场回合分支分析更新角色视觉表后，统一触发 `StoryCharacterAutoPortraitCoordinator.shared.enqueueAutoPortraits(...)`；离开剧场时在 `cancelAllAsyncWork()` 同步取消自动生图任务。

### C. 单元测试与清单（`Tests/ReaderDomainTests/` & `scripts/`）

- [StoryPresetPresentationTests.swift](file:///d:/ai项目/YueJing/Tests/ReaderDomainTests/StoryPresetPresentationTests.swift)：新增 3 个 `@Test`（`portraitCompositionUsesTheSameMainStyleForBothRoles`、`portraitReadinessRequiresDrawableInformationNotJustAName`、`portraitFingerprintIgnoresRelationshipUpdatesAndRejectsConcurrentWork`），既有断言未改。
- [task3_test_inventory.py](file:///d:/ai项目/YueJing/scripts/task3_test_inventory.py)：同步登记新增 3 项（`ReaderDomainTests`: `437`，`TOTAL`: `601`）。

---

## 2. 验证状态

- **已完成**：`git diff --check` 通过。
- **未执行**：Windows 环境无 `swiftc` / `xcodebuild`，第 4/5/6 批改动**尚未原生编译、运行单测、提交或推送**。
