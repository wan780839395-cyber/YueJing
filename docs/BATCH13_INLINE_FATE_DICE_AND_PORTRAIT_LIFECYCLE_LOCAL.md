# Batch 13 本地预备改动：单次合并命运骰子判定与自动定妆照后台保活

- **状态**：仅完成本地代码实现与 Windows 离线静态校验，**按用户要求暂不提交、不推送、不触发云端编译与打包**。
- **对比基线**：`00bd602f504ed77fd46de55fe6ae23974d05b642`（`story-device-080`）。

---

## 一、命运骰子判定默认改为「随主对话单次请求合并」

1. **解决弱网 / 长耗时 API 下前置裁判 4 秒必取消问题**
   - `Sources/ReaderDomain/StoryFateDice.swift`：
     - 新增 `StoryFateDiceExecutionMode`（`inlineSingleRequest` = `单次合并（0额外请求）`，默认；`separatePrecheck` = `独立裁判前置`）与 `StoryFateDiceSettings.executionModeKey` / `executionMode(defaults:)`。
     - 新增 `StoryFateDiceJudge.inlineResult(mode:luck:profile:)` 与 `StoryFateDiceJudge.inlineRuling(profile:mode:luck:)`：发主对话前零延迟生成本地随机暗骰修正（`.hybrid` 为 `-15...+15`，`.aiRealismOnly` 为 `0`）并携带境界、难度与六维属性摘要，直接注入本轮主对话提示词由执笔模型在思考阶段一次完成写实推演与代价落笔，完全省去额外的 precheck API 请求。
     - 对主动选择 `separatePrecheck` 的场景，将原 `StoryFateDiceJudge.judge` 写死的 `4` 秒硬截止放宽至 `max(15, min(60, config.runtime.totalTimeoutSeconds))`，避免慢速链路 2~3 秒被客户端强行取消产生 `HTTP 499 context canceled`。
2. **前后端入口与配置 UI 对齐复用**
   - `App/Story/StoryConfigCenterView.swift` & `App/Story/StorySessionTheaterView.swift`：抽取共享视图 `StoryFateDiceSettingsRows(appearance:accessibilityPrefix:)`，在「AI 故事配置中心」与「剧场内设置 → 阅读与显示」同步展示「执行时机」分段控件；`StorySessionTheaterView.triggerPrepareRemoteGeneration` 按 `StoryFateDiceSettings.executionMode()` 分流，默认的单次合并模式不再等待也不再额外发网。

---

## 二、离开剧场页不再强杀在途自动定妆照

- `App/Story/StorySessionTheaterView.swift`：移除 `cancelAllAsyncWork()` 中的 `StoryCharacterAutoPortraitCoordinator.shared.cancel(sessionID: session.id)`，使切回故事列表或切换分支时，已发出的角色定妆照请求能与正文 `[img: ...]` 插图一样继续跑完落盘，避免中途撤回造成上游 `499 context canceled` 浪费额度。
- `App/Story/StoryLaunchView.swift`：仅在用户确认删除对应故事会话（`confirmDeleteSession`）时调用 `StoryCharacterAutoPortraitCoordinator.shared.cancel(sessionID: target.id)` 清理任务。

---

## 三、测试与离线校验记录

- `Tests/ReaderDomainTests/StoryDiagnosticsAndConcurrencyTests.swift`：新增 `inlineSingleRequestFateDiceProvidesDeterministicPromptAndBadge`，验证 `.inlineSingleRequest` 默认值、`.hybrid` 与 `.aiRealismOnly` 约束注入及战报徽章格式。
- `scripts/task3_test_inventory.py`：同步全量清单至 `620` 项声明（`ReaderDomainTests` `456` 项）。
- **已实际执行的 Windows 离线检查（未运行 `swiftc`、Xcode、Simulator 或真机）**：
  - `git diff --check`
  - `python scripts/check_development_early_build.py`
  - `python scripts/workflow_development.py selection`
  - `python scripts/task3_test_inventory.py`
  - `python scripts/check_device_registry.py`
  - 新增改动禁用语法审计（无 `@Observable`、`Observation`、`SwiftData`、`@Model`、`Task.sleep(for:)`）
