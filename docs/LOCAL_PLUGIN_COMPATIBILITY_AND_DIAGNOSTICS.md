# 本地插件兼容性扩容、常驻开放 ST-Host 与角色卡尺寸优化说明（未提交 / 未原生编译）

> 状态说明：本批改动目前仅停留在本地工作区，**未执行 `git commit` / `git push`，也未触发云端 macOS 原生编译或真机打包**。Windows 环境仅完成了离线库存与静态语法/格式校验。

## 1. 常驻唯一 ST-Host、解除网络封锁与方案 1 虚拟 `/api/backends/...` 桥

- **剧场常驻唯一 WebView 宿主**：新增 [StoryPersistentWebHost.swift](file:///d:/ai项目/YueJing/App/Story/StoryPersistentWebHost.swift)，将原本分散在 `StoryPresetScriptHookRunner` 每次切幕/发包/回包重建销毁的临时 `1x1` 沙箱，与 `StoryUniversalExtensionsHostSheet` 交互面板合并为同一会话级常驻 `WKWebView` 实例（仅保留当前活跃会话，切出时释放），保留插件监听、定时器、内存状态并移除原有约 1000 行重复无头 HTML/垫片代码。
- **放开外网与取消 `CSP default-src 'none'`**：移除原有无头端 `CSP default-src 'none'` 封锁；通过 [StoryVirtualNetworkBridge.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryVirtualNetworkBridge.swift) 中的 `StoryPluginBridgeSettings` 提供默认开启的开放模式，并在 [StoryTavernWorkshopView.swift](file:///d:/ai项目/YueJing/App/Story/StoryTavernWorkshopView.swift) 与剧场「扩展与状态」页统一收敛为单行三档工作模式（`开放兼容` / `仅本地脚本` / `纯净直连`），避免繁杂开关堆叠，同时内置无 Vault 主凭据的同源 `/proxy/...` 与外部 HTTP/HTTPS 转发，解决 WKWebView 下三方副 API 无 CORS 头问题。
- **Worldbook 写入补齐**：在 [StoryPersistentWebHost.swift](file:///d:/ai项目/YueJing/App/Story/StoryPersistentWebHost.swift) 补齐 `TavernHelper.createWorldbookEntries` / `setLorebookEntries` / `updateWorldbookWith`（对齐 `StoryTaskJSWebViewRepresentable`），持久化回写 `StoryWorldBookRecord`。
- **方案 1 主链路数据流（主 API Key 永不进 JS）**：
  - [StoryGeneration.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryGeneration.swift) `generateStoryTurn` 在检测到虚拟桥开启且 `ST-Host` 中存在改写了 `window.fetch` 的插件时，先把请求体递交给 `ST-Host` 触发虚拟 `window.fetch('/api/backends/chat-completions/generate', ...)`（兼容 `XMLHttpRequest` 委托）。
  - 插件放行请求后，`StoryToolCoordinationGuard` 默认保留并校验阅境原生 `tools`；**若插件注入了自有工具外壳或设为 `tool_choice: "none"`**，则自动避让原生工具循环并向 `StoryPluginExecutionLogCenter` 写入可观测回执。
  - 原生层通过 [StoryModelTransport.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryModelTransport.swift) 的 `streamRawExchange` 在 Swift 内取出 `StoryModelVault` 凭据直发真实上游，并将实时 HTTP 状态码与 SSE 字节流吐回给 JS `ReadableStream`，最后经过插件转换后的响应通过 `StoryVirtualResponseParser`（复用 `StoryModelSSEParser`）实时刷新流式界面并完成提交。

## 2. 放开预设透传字段与 >4 MiB 磁盘存储

- **预设透传解禁**：在 [StoryPresetParser.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryPresetParser.swift) 的 `StoryPresetChatFormat` 新增并向 [StoryGeneration.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryGeneration.swift) 发包体安全合并 `reasoning_effort`、`custom_include_body`（有效 JSON/YAML 对象）与 `custom_exclude_body`，并保留 `new_chat_prompt` 与 `names_behavior`，同时继续隔离 `api_key`、`custom_url`、`reverse_proxy`、`proxy_password` 等他人账号字段。
- **突破 `UserDefaults` 4 MiB 系统上限**：[StoryPluginStorage.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryPluginStorage.swift) 将完整 `scriptSource` 按 SHA-256 存入 `Application Support/YueJing/StoryPlugins/`（上限对齐 `64 MiB`），彻底解决大插件（如 `V11.0.json`、`-_v5.4.5.json`）在 iOS `UserDefaults` 4 MiB 上限下丢失或写失败的问题；同时共享持久化 `localStorage` 与 `extensionSettings`。
- **URL 诊断、Manifest 开放导入与运行回执中心**：
  - 修复 `__twintailPlugin__` 早退、放宽无后缀直链与 60s 超时并增加 Discord 403/HTML 网页提示；
  - 在 [StoryTavernRemoteInstaller.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryTavernRemoteInstaller.swift) 新增 `installForOpenHost(from:fetch:)`，在保留原生单测 `install`/`installAll` 原契约的同时，保留 `manifest.json` 关联主 `.js` 脚本源码 `scriptSource`、拉取 `manifest.css` 与相对 ESM 模块，并放开常规 JS 扩展启用；
  - 清理 [StoryTavernWorkshopView.swift](file:///d:/ai项目/YueJing/App/Story/StoryTavernWorkshopView.swift) URL 导入框及说明中的第三方仓库示例链接，统一替换为中立占位 `https://example.com/plugin.json`；
  - [StoryPluginExecutionLogCenter.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryPluginExecutionLogCenter.swift) 在插件管理与剧场「扩展与状态」页提供默认折叠的执行回执中心。

## 3. 悬浮角色手牌尺寸与设置界面精简美化

- 优化 [StoryTheaterFloatingHub.swift](file:///d:/ai项目/YueJing/App/Story/StoryTheaterFloatingHub.swift) 中的角色手牌与抽出 3:4 立体牌面尺寸：`handFanStage` 单张宽度由原先最高 `136pt`（约页面 1/3）放大至最高 `250pt`（自适应屏幕宽度 56% / 高度上限 50%）并居中排布消除中间大片留白；`drawnCardStage` 上限放宽至最高 `420pt` 宽与更紧凑的上下边距。
- 精简与美化设置页视觉层次：
  - [StoryConfigCenterView.swift](file:///d:/ai项目/YueJing/App/Story/StoryConfigCenterView.swift)：`StoryConfigReadinessHeroCard` 从奇偶不对称五宫格重构为平衡 `2×2` 模块化卡片（`cpu` / `paintpalette` / `theatermasks` / `puzzlepiece.extension`）并附带 `N/4 就绪` 状态角标；`StoryFateDiceSettingsRows` 折叠次级配置至 `"展开细调"`；
  - [StorySettingsHierarchyViews.swift](file:///d:/ai项目/YueJing/App/Story/StorySettingsHierarchyViews.swift)：`StoryConfigGroupCard` 增加小圆点分组头与紧凑圆角、`StoryConfigActionRow` 升级 `30×30` `.hierarchical` 描边图标徽章与激活圆点状态；
  - [StorySessionTheaterView.swift](file:///d:/ai项目/YueJing/App/Story/StorySessionTheaterView.swift)：`StoryTheaterSettingsSheet` 顶部增加 `sessionOverviewStrip` 紧凑状态总览条。

## 4. 第二波深度酒馆语义对齐与前端体验修复

- **宏引擎与变量持久化**：[StoryMacroExpander.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryMacroExpander.swift) 支持嵌套宏多轮展开、`setvar`/`setglobalvar`/`addvar`/`incvar`/`decvar` 点分路径写回、`calc` 纯 Swift 安全四则运算、`datetimeformat`/`timeDiff`/`description`/`personality`/`scenario`/`mesExamples`/`original`/`isMobile`/灵活 `roll`；[StoryGeneration.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryGeneration.swift) 将宏与提示词产生的变量变动真实写回会话，并补齐 `new_chat_prompt`、`names_behavior`、`max_context` 解析以及角色卡/开场白/注入项宏展开。
- **WorldBook、正则与 JS 对象变量**：[StoryWorldBook.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryWorldBook.swift) 新增 `delayUntilRecursion`、`excludeRecursion`、`useProbability`、`groupWeight`/`groupOverride` 与 6 轮递归上限；[StoryRegexPipeline.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryRegexPipeline.swift) 正式启用 `.source` 永久源码改写规则；[StoryDeclarativePlugin.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryDeclarativePlugin.swift) 与 [StoryTavernScriptRuntime.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryTavernScriptRuntime.swift) 合并分支持久化变量与全局变量，并向 JS 自动水合嵌套 JSON 对象（支持 MVU `stat_data`）。
- **多文件 ESM 扩展包、`callGenericPopup`、角色卡脚本与无损重摇**：[StoryPluginStorage.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryPluginStorage.swift) 与 [StoryTavernRemoteInstaller.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryTavernRemoteInstaller.swift) 新增 `manifest.css` 与相对 ESM `./*.js` 递归下载缓存，[StoryPersistentWebHost.swift](file:///d:/ai项目/YueJing/App/Story/StoryPersistentWebHost.swift) 挂载 `WKURLSchemeHandler` (`yuejing-st://`)、真实交互弹窗 `callGenericPopup`/`WKUIDelegate`、`triggerSlash`/`STscript`（含管道 `|` 拆分）、`loadPreset`/`getPresetNames`/消息增删与角色卡 `helperScripts`；[StorySessionTheaterView.swift](file:///d:/ai项目/YueJing/App/Story/StorySessionTheaterView.swift) 与 [StoryGenerationRows.swift](file:///d:/ai项目/YueJing/Sources/ReaderDomain/StoryGenerationRows.swift) 实现重摇先保底、成功再原子替换旧回合，并在悬浮球导出脚本按钮与打通正文卡片楼层/事件中继。
- **表单与界面主题统一**：[StoryWorldBookManagerSheet.swift](file:///d:/ai项目/YueJing/App/Story/StoryWorldBookManagerSheet.swift)、[StoryTavernWorkshopView.swift](file:///d:/ai项目/YueJing/App/Story/StoryTavernWorkshopView.swift)、[StoryGameplayEnhancementSheets.swift](file:///d:/ai项目/YueJing/App/Story/StoryGameplayEnhancementSheets.swift)、[StorySettingsHierarchyViews.swift](file:///d:/ai项目/YueJing/App/Story/StorySettingsHierarchyViews.swift) 与 `StoryTurnEditSheet` 全部去除系统默认灰底 `Form`，统一「浑仪书阁」表面质感、补充世界书编辑与动态间距适配。

## 5. 新增单元测试（待 macOS Xcode 原生编译运行）

在 [StoryTavernCompatibilityAlignmentTests.swift](file:///d:/ai项目/YueJing/Tests/ReaderDomainTests/StoryTavernCompatibilityAlignmentTests.swift) 累计新增 **12** 项 `@Test` 并同步至 [task3_test_inventory.py](file:///d:/ai项目/YueJing/scripts/task3_test_inventory.py)（声明总数更新至 632 / 选中执行 629）：

- `largePluginStorageMigratesAndBypassesFourMiBDefaultsLimit`
- `mapperKeepsTwintailScriptAndClassifiesBrowserFetchHooks`
- `remoteInstallerSupportsMultiScriptJSONExtensionlessURLsAndDiagnosticHTTP`
- `scriptRuntimePolyfillsLocalStorageMakeFirstAndExecutionLogs`
- `presetPassthroughFieldsMergeSafelyAndRespectCredentials`
- `virtualNetworkBridgeReconcilesToolsAndParsesTransformedResponses`
- `virtualGenerationBridgeRoutesTurnAndAvoidsForeignToolLoopCrash`
- `openHostRemoteInstallerPreservesManifestScriptsAndRejectsEmptyOnes`
- `nestedMacrosDottedVariablePersistenceAndExtendedSTMacros`
- `worldBookRecursionControlsPermanentRegexAndAtomicRegenerate`
- `declarativePluginMergesBranchGlobalsAndHydratesNestedObjects`
- `remoteBundleInstallerAndPipedSTscriptCommands`
