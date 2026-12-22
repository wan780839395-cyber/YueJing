# Batch 12 本地改动说明：自动折叠旧幕、重开锚点防跳回、剧场悬浮快捷控件、3:4 手牌角色卡与设置去卡顿

- **状态**：已完成本地白名单编码与全部 Windows 离线静态校验，**尚未提交、推送或执行云端 Swift 编译与真机验证**。
- **对比基线**：`85328d949b3ab8a883a309d471d7c3c727d8f0ce`（`story-device-079`）。

---

## 一、历史前端防变源码、默认 5 幕自动折叠与重开锚点锁定

1. **修复超限历史前端变成 HTML 源码（Root Cause Fix）**
   - `App/Story/StoryHTMLBlockWebView.swift`：修复 `StoryTurnNarrationContentView` 当 `renderHTMLPanels == false`（超出小白X 渲染楼层上限）时回落到 `StoryFormattedProseView` 将 `<!DOCTYPE html>/<script>` 源码当纯正文渲染的问题。
   - 新增轻量纯原生卡片 `StoryCollapsedHistoricalHTMLCard`：超限历史 HTML 段默认收起为「历史前端面板已收起（保留最近 N 幕自动渲染）」，提供按需「展开交互视图」与「查看源码」开关；内嵌 `[img: ...]` 标签仍正常提取并渲染配图卡。
2. **默认保留最近 5 幕、早先幕次自动折叠**
   - `Sources/ReaderDomain/StoryFrontendBlocks.swift`：新增 `StoryTurnFoldPolicy`（`storageKey = "story.theater.foldRecentTurns"`、`defaultLimit = 5`、`options = [3, 5, 10, 0]`、`normalizedLimit(_:)`、`shouldFold(turnPosition:totalCount:keepRecentCount:isManuallyExpanded:)`）。
   - `App/Story/StorySettingsHierarchyViews.swift`：在 `StoryReadingDisplaySubpage`「版面留白与层级」卡片中增加「自动折叠旧幕正文字段与前端」切换按钮（`3 幕 / 5 幕（默认）/ 10 幕 / 不折叠`）。
   - `App/Story/StorySessionTheaterView.swift`：将回合列表拆入 `StoryTheaterTurnsSectionView`；被折叠的旧幕仅渲染轻量摘要折叠条（含幕次、行动简记与可选 `<summary>` 首句，点按可单幕展开，顶部另附有「全部展开 / 恢复折叠」总览条），不再实例化正文分段或 `WKWebView`。
3. **重开不跳回前几幕（初始定位校准）**
   - `App/Story/StorySessionTheaterView.swift`：若保存锚点位于最后两幕或落入当前已折叠旧幕，重开一律定位 `"story.theater.bottom"`；并在初始恢复后维持 `320ms` 延迟底部校准（用户主动拖动即取消），校准窗口期间禁止旧 `turnRow.onAppear` 覆盖已保存锚点。

---

## 二、剧场悬浮快捷控件、半透明手牌角色卡与 3:4 固定比例

1. **可拖拽悬浮快捷控件 & 扇形扑克手牌叠层**
   - 新增 `App/Story/StoryTheaterFloatingHub.swift`：
     - `StoryTheaterFloatingQuickOrb`：可拖拽并自动吸附左右屏幕边缘的「浑仪书阁」悬浮球（通过 `@AppStorage("story.floatingOrb.dockRight")` 与 `story.floatingOrb.verticalFraction` 记住停靠边与纵轴位置，手势限定在 `46×46` 圆区及外层命名坐标空间，不拦截底层滚动也不遮挡底部输入栏/键盘），点开弹出可扩展快捷菜单：**「角色卡手牌」「插件与任务」「本局变量」**。
     - `StoryHandFanCharacterDeckOverlay`：在 `StorySessionTheaterView` 之上的半透明暗色薄磨砂遮罩（隐约透出底层 AI 故事页），下方将主角卡与所有配角 `StoryCharacterVisualSheet` 按**弧形扑克手牌**扇形排布；支持左右滑动切牌与焦点上浮、点击抽牌居中放大、原地 3D 翻面看背面雷达图与档案、全屏高清立绘查看、`@ 调用进本幕` 以及跳回档案编辑/形象管理。
2. **卡牌正背面严格 3:4 等比 & 定妆照 3:4 竖版出图**
   - `App/Story/StoryGameplayEnhancementSheets.swift`：`StoryCollectible3DCard` 正背面容器均统一锁死 `.aspectRatio(3.0 / 4.0, contentMode: .fit)`（消除翻面高度跳变与立绘裁切，正面改为全出血 `3:4` 立绘加底部渐变信息层，背面在同尺寸 `3:4` 框内独立纵滑）；放开 `StoryCachedLocalImageView` 为 `internal` 供悬浮手牌复用；收紧拖拽手势方向门限以避让背面纵向滚动。
   - `Sources/ReaderDomain/StoryImageGeneration.swift`：新增 `StoryImageGenerator.portraitConfiguration(for:)`（默认/正方形尺寸自动转为 `"768x1024"` `3:4` 竖版，已配置的自定义竖版尺寸原样保留），并在 `characterPortraitPrompt(...)` 中明确加入 `"Vertical 3:4 portrait card framing (aspect ratio 3:4)."`；仅当无参考图路径、尺寸确实发生变化且生图接口返回 HTTP `400/422` 时优雅回退原配置一次。

---

## 三、精简设置条目与 `@AppStorage` 解耦去卡顿

- `App/Story/StorySessionTheaterView.swift`：
  - 按需求移除 `StoryTheaterSettingsSheet` 中的 `SettingsSubpageRoute.characterCards` 与 `characterCardsSubpage`（「角色卡册与配角羁绊」入口彻底移出设置，改由剧场悬浮控件呼出手牌）；「1. 本局档案与画廊」精简为 `本局剧情与推进`、`生图角色形象库` 与 `生图画廊` 三项直达。
  - 将 `StoryTheaterTurnsSectionView` 与设置页中的部分高频 `@AppStorage`（如 `showThinkingChain`、前端渲染开关/楼层/桥接/模板与 `fateDice` 子行状态）下沉至局部子树，去掉从 `StorySessionTheaterView` 向 `StorySettingsSheetHost` 透传的 `@Binding var showThinkingChain`，减少进出设置及拨动开关时剧场全树 diff；`resolvedStyle` 共用的阅读密度与台词分层仍保留在剧场父层。

---

## 四、通用预设开场白思维链防截断与交互区保留（Root Cause Fix）

- `Sources/ReaderDomain/StoryOpening.swift`（`StoryImmersiveOpeningGenerator.openingParts`）：
  - **跨预设跳过 CoT / 代码块示例标签**：扫描 `<character_dossier>` 与 `<opening_prose>` 之前先屏蔽思维链块（`<think_nya~?>`、`<report_nya~?>`、`<thinking>`、`<think>`、`<thought_process>` 及闭合后的 `<!-- </think> -->`）、闭合成对的辅助思考标签（`<thought>` / `<reasoning>` / `<analysis>` / `<scratchpad>` / `<cot>`）以及围栏代码块 / 行内反引号示例（如 ``1. `<opening_prose>...</opening_prose>` ``），防止模型在思考大纲里复述格式模板导致正文被误截成 `"..."` 或空串。
  - **兼容未输出 `<opening_prose>` 的预设**：即便模型（如强预填充/越狱类预设）在 `</character_dossier>` 之后直接输出正文而省略 `<opening_prose>`，只要思维链和 `<character_dossier>` 之外存在真实剧情内容，收尾后仍正常交付；反之若仅有思考块或空标签，则严格判为未完成而不把思维链当成正文保存。
  - **保留预设外层交互区与思维链**：仅剥离 `<character_dossier>` 与 `<opening_prose>`/`</opening_prose>` 外壳标记，保留 `<think_nya>`/`<thinking>`、第三方复杂预设 `<options>`/`<summary>`/`<comment>` 与 Ny 系列 `<small>`/`<details>` 等完整区块；`App/Story/StorySessionTheaterView.swift` 的 `refreshActionSuggestions()` 对齐传入 `depth: 0`。
- `Sources/ReaderDomain/StorySceneBrief.swift`：组装首幕之后的历史上下文时，对 `session.customOpening` 先通过 `StoryThinkingExtractor.extract` 剥除开场白思维链并应用 `.promptHistory` 规则，避免大段开场思考回灌污染后续回合上下文。

---

## 五、测试与离线静态校验口径

- **测试补充**：在既有入选定向用例的 `Tests/ReaderDomainTests/StoryImmersiveTests.swift` 与 `Tests/ReaderDomainTests/StoryContinuityAndVisualConsistencyTests.swift` 中扩充断言（覆盖 `StoryTurnFoldPolicy` `3/5/10/0` 与默认 `5`、`StoryImageGenerator.portraitConfiguration` `3:4` 映射与无参考图 `400/422` 回退边界），并新增 `openingPartsIgnoreThinkingPlaceholdersAndPreservePresetSectionsAcrossPresets` 覆盖第三方复杂预设、`第三方格式预设`、`<thought>` CoT 与空回守卫；`scripts/development_scope.json` 保持 `24` 项定向计划上限（将新增开场白回归换入定向队列），`scripts/task3_test_inventory.py` 同步更新至 `619` 项全量声明。
- **已实际执行的 Windows 离线检查（未运行 `swiftc`、Xcode、Simulator 或 iPhone 真机）**：
  - `git diff --check`
  - `python scripts/check_development_early_build.py`
  - `python scripts/workflow_development.py selection`
  - `python scripts/task3_test_inventory.py`
  - `python scripts/check_device_registry.py`
  - `App/Story` / `Sources/ReaderDomain` / `Tests/ReaderDomainTests` 禁用语法审计（无 `@Observable`、`Observation`、`SwiftData`、`@Model`；新增/改动文件无 `Task.sleep(for:)`）
