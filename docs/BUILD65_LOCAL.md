# 0.5.3 · 拟 Build 65 剧场交互、酒馆助手和内置网页组件

[当前版本](CURRENT_STATUS.md) · [决策](PRODUCT_DECISIONS.md) · [兼容性矩阵](STORY_TAVERN_PARITY_LOCAL.md) · [开发与验证](DEVELOPMENT.md) · [上一版交付记录](BUILD64_VALIDATION.md)

2026-12-13。以 Build 64 的 `9416db4` 为基线。本批限本地源码与回归。设备上仍为原包，工程版本、设备登记和云端均未变更。此阶段未增加数据库迁移，后续补记调整增加 v26 迁移，自动辅助增加 v27 迁移。未连接真实模型。

本页保留前一批剧场与酒馆兼容证据。后续[定妆、人物册、电影导演与动态世界](STORY_LIVING_WORLD_LOCAL.md)继续使用同一候选。其后的[逐幕操作与补记](BUILD65_TURN_RECOVERY_LOCAL.md)保留当时的记忆迁移和离线证据。最新调度、存档与验证进度见[自动辅助记录](BUILD65_AUTOMATIC_ASSISTANCE_LOCAL.md)。

## 这次要解决的体验

| 位置 | 改动 | 待原生和真机确认的行为 |
| --- | --- | --- |
| 正文中的小猫神谕前端 | 显示规则和楼层内容在后台准备。多个面板共用同一份按会话和可见范围筛选的对话上下文。复用已加载页面和高度，合并连续的网页尺寸变化。 | 长对话上下滑过首次出现和再次出现的面板，检查停顿、跳高、漏字和旧会话残留。切换视角后检查转述和不可见内容。 |
| 点击前端选项 | 已获写入许可的当前页面收到真实点击后，一次填入草稿并露出输入栏。同次点击中的输入、模拟按钮和生成请求合并。保留手写内容，同一面板改选只替换尚未编辑的那段。 | 在空草稿、手写草稿、沉浸模式和改选后检查实际文本。没有自动发送，独立的发送请求仍需确认。重用的旧网页不能沿用点击授权。 |
| 对话右上角齿轮及二级设置 | 弹层状态从整页拆出，按需读取当前预设名称、图库数量和二级页面所需数据。只在值变化时更新，减少关闭时重算正文。 | 比较冷开、重复打开、修改选项和返回的响应。修改预设或显示规则后正文必须跟着变。改玩家称呼和开场白后核对选项文本，返回时仍能处理等待中的草稿。 |
| 角色卡手牌 | 深色外观限制在手牌内，按需加载卡图。单击不放大全屏，有立绘的正面双击查看原图，保留翻面和辅助功能操作。 | 打开、翻面、快速切卡及退出后检查剧场配色和立绘归属。正文插图、图库的原操作保持。 |
| 左侧悬浮球 | 边缘返回手势只挂在正文层，浮球和菜单独立。准备、生成和提交期间停用正文侧滑退出。停靠位置即时记录。 | 从屏幕左缘球体拖到右侧，生成不能中断。空闲时正文边缘滑动和明确点击返回仍可用。 |
| 生成中明确退出 | 同一进程按会话暂存已流出的未完成正文。重进先核对持久化结果，已经入库的回合不再提示，未入库时可复制或填入续写草稿。 | 重进、切换会话和提交与退出相撞时核对没有串线或重复入库。仅限本次进程，无法找回旧包已经丢失的文字。 |
| 酒馆助手 URL | 识别酒馆内置模块与扩展自己的同名相对文件，处理反引号形式的字面量动态导入、翻译和缺失依赖提示。下载失败保留旧插件。 | 在 iOS 16.6.1 上实际从 URL 导入、启用和更新，检查依赖提示、面板、脚本动作和失败后旧版仍可用。 |

## 酒馆助手 4.13.0

对照上游[清单](https://github.com/N0VI028/JS-Slash-Runner/blob/49d19ce4d63118a8dc77de104063bc6ccd83ae05/manifest.json)和[入口](https://github.com/N0VI028/JS-Slash-Runner/blob/49d19ce4d63118a8dc77de104063bc6ccd83ae05/dist/index.js)的固定提交核对。手机当时没有逐文件日志，仍可能有其他下载失败原因。

- **从 URL 或 ZIP 导入**　旧版会把 `i18n`、`tokenizers`、`reasoning`、`sse-stream` 的部分宿主导入当作插件内文件。相同入口的离线分析中，误归类从 4 个降到 0 个，未识别的反引号动态导入从 9 处降到 0 处。补上按需加载的 `templates`，同时保留扩展自己的同名相对模块。另测控制语句后的正则、普通除号、注释和嵌套模板，避免漏掉后续文件。
- **包内资源**　核过 6 个原始文件的 Git 对象摘要，含清单、入口、样式、`lib/jsoneditor.js`、`lib/tailwindcss.min.js` 和 `i18n/en.json`。26 个静态导入中 25 个来自宿主，另一个来自插件。英文 289 条翻译供 5 个地区标识共用。缺文件、内容不符或导入中断时保留现有版本。
- **宿主引用**　22 个模块中 149 个具名引用已逐项匹配，上轮未找到的 26 个列在下表。静态导入次数与缺失的名字数量恰好相同，计数对象不同。另核对按需导入后访问的属性。初始化后的宿主对象也在合成页面中核过类型。
- **页面启动**　助手会在 jQuery 就绪时替换 `window.TavernHelper`。宿主保留本页原始引用，扩展可以继续公开自己的对象。在常驻模板中用合成 ES 模块检查 149 个名称、子模块导入、启用挂钩、按钮挂载和重复启动。常驻与手动两页都等就绪回调先完成注册，再发初始化事件。回归验证了这条时序，分别去掉两页的等待时均可复现失败。没有执行原版扩展。
- **内嵌页面**　两个模板里的 11 个外部标签匹配 8 种本地资源，另有通过 `script.src` 加载的 Vue。对命中的固定地址提供子页面自己的 jQuery、jQuery UI、触控、样式、Vue 和路由。日志由阅境自己的子页面适配器转给该页面。带其他版本、查询或完整性约束的资源保持原引用。未知远端资源仍受联网权限和页面策略约束。

### 上次缺失的 26 个名字

| 用途 | 本地宿主导出 | 生效范围 |
| --- | --- | --- |
| 提示词与消息 | `Prompt`、`ChatCompletion`、`Message`、`MessageCollection`、`setOpenAIMessageExamples`、`setOpenAIMessages`、`setupChatCompletionPromptManager` | 消息角色、示例、排序、插入和预算参与本地准备。真实模型行为依赖用户配置。 |
| 流与模型选项 | `getStreamingReply`、`tryParseStreamingError`、`isImageInliningSupported`、`proxies`、`flushEphemeralStoppingStrings` | 处理流片段、结束与错误，识别可用能力。不会把密钥或任意代理配置交给扩展。 |
| 角色与会话 | `deleteCharacter`、`getPastCharacterChats`、`printCharacters`、`reloadCurrentChat`、`saveCharacterDebounced`、`selectCharacterById`、`setUserName`、`showSwipeButtons` | 仅使用面板可见的数据。玩家同意后可改本局讲者、玩家、角色副本和候选回复。不允许连同聊天删卡。 |
| 角色快捷操作 | `favsToHotswap`、`showFontAwesomePicker` | 从当前能访问的角色中快捷选择图标或角色，保留取消操作。 |
| 作者注与世界书 | `shouldWIAddPrompt`、`deleteWorldInfo`、`getWorldInfoPrompt`、`setWorldInfoButtonClass` | 预览世界书提示与作者注。删除需核对本局归属、绑定及当前数据，确认后才写入。共享书和其他分支受保护。 |

## 补查酒馆自带的能力

对照 SillyTavern 1.19.1 的[上下文](https://github.com/SillyTavern/SillyTavern/blob/82b64a45c34facbc98ff4b9f33c067d3ccab6a17/public/scripts/st-context.js)、[公共库](https://github.com/SillyTavern/SillyTavern/blob/82b64a45c34facbc98ff4b9f33c067d3ccab6a17/public/lib.js)、[事件](https://github.com/SillyTavern/SillyTavern/blob/82b64a45c34facbc98ff4b9f33c067d3ccab6a17/public/scripts/events.js)与[变量](https://github.com/SillyTavern/SillyTavern/blob/82b64a45c34facbc98ff4b9f33c067d3ccab6a17/public/scripts/variables.js)。这个版本是接口对照基准。阅境仍用自己的数据、权限和模型通道。

| 能力 | 使用与实现 | 边界 |
| --- | --- | --- |
| Lodash 和公共库 | 内置 Lodash 4.18.1，可从 `_`、`lodash`、`SillyTavern.libs` 和 `/lib.js` 使用。空工坊即可用。25 个公共导出来自 23 个固定版本的包，包括 Popper、highlight.js、DOMPurify、Handlebars、Showdown、localForage、YAML、压缩和哈希。 | 显式启用的用户库仍可覆盖全局对象，版本冲突需按实际插件查。localForage 使用当前宿主的网页存储，常驻页的公共偏好可跨会话共享，手动页只保证本页。 |
| 页面组件 | jQuery、jQuery UI、选择框、裁剪、分页、颜色、触控、图标、提示、缩放和弹窗。正文页不装载分词表，普通正文不因读取 Lodash 初始化整套界面。正文页内置组件读取失败时下次重挂再试。 | 选用 jQuery 3.7.1，与对照网页中的 3.5.1 有版本差异。子页面、字体、键盘和手势尚待 iOS WebKit 验证。 |
| 上下文与事件 | 常驻和手动插件宿主在有相应权限的合成会话中匹配 `getContext()` 的 146 个顶层成员，其中 108 个方法、38 个值。另核对候选回复与两组变量方法，登记 104 个事件标识。 | 能取得字段、能运行一组操作、覆盖每个真实触发时机是三层证据。具体写入受会话状态、来源和权限约束。正文卡片仅有互动所需的接口。 |
| 正文卡片变量 | 局部和全局变量都支持 `get/set/has/add/inc/dec/del`。保留旧快照字段，允许数组和对象索引。已存在的带点字面名优先，局部变量也能读取嵌套路径。空串和删除使用独立写入回执。 | 仅在打开互动的当前页面生效。删除数组项保留其他下标，越界写入不能把数组改成字典。失败、旧回执、权限关闭和重新同步已做离线回归，原生事务仍待测。 |
| 生成与预设 | 处理空输入补句 `send_if_empty`、系统消息合并、流式解析、工具与请求审核。旧解析版本的同源预设重导时补缺失的空输入字段，保留用户排序、开关和正则编辑。空输入补句只用于准备符合条件的请求。 | 不把补句写成新的玩家行动。模型审批结束到实际发送之前，核对当前账号、原任务、页面和所需联网权限。OpenAI 文本按匹配的本地 [BPE 词表](https://github.com/niieani/gpt-tokenizer)计数，未知模型保留估计。Gemini 计费和实际生成需由对应服务核对。 |
| 角色与内容 | 面板可发起本局角色选择、编辑、聊天显示名更改、候选回复切换、世界书操作、文本资料导入和工坊建议。发起审批后再次核对来源与会话。 | 不跨分支改原卡，不提供酒馆服务器文件系统或管理员能力。系统消息和面板显示名的作用域有限。多媒体、推理字段和任意插件的后端请求未全面覆盖。 |

[锁定文件](../scripts/story_tavern_libraries.lock.json)包含 39 个包。7 份资源共 10,687,430 字节，含许可和子页面资源，这是未压缩的资源大小。程序启动不从 CDN 补库。使用「开源许可 → 剧场网页组件与版本」查看通知，包含 [Font Awesome Free](https://fontawesome.com/license/free) 的图标、字体和代码许可。设备包大小、峰值内存和首屏耗时仍需实测。

## 本地验证记录

以下为接入人物与世界前的记录，原生声明数与离线检查数保留当时口径。

| 证据 | 结果 | 限制 |
| --- | --- | --- |
| `scripts/check_story_compatibility.py` | Python 155 项、Node 2,808 项通过，包含正文网页 240 项，另有预设、变量、角色、世界书、聊天、生成、压缩与模块回归。 | 项目脚本和合成样例。真实模型调用为零。 |
| `scripts/check_story_bundled_libraries.py` | 复核固定基准。桌面 Chromium 正文 23、插件组件 294、常驻模板 220、手动模板 215，共 752 项检查通过。包括 Lodash、jQuery 草稿、子页面、存储、弹窗和拒绝生成。 | 使用隔离的空白配置、拦截网络和模拟原生回调。浏览器结果单列，未执行 WebKit 或 Swift。 |
| `scripts/build_story_libraries.py` 和资源校验 | 用本地已核摘要的归档重新生成并比对 7 份资源。合成验包检查会拒绝缺失、篡改或内容不符的资源。 | 没有生成 .app 或 IPA。 |
| `scripts/check_story_extension_modules.py` | 酒馆助手的固定入口、模块和内嵌引用核对通过。[小白 X 3.4.0](https://github.com/RT15548/LittleWhiteBox/tree/4056b875d95cdeee4d1908295afe3a37ce00850c) 的 326 个模块、24 个宿主和 138 个具名引用核对通过。[RUBY 3.1.2](https://github.com/xm212617-code/RUBY/tree/b597a627415453109ed1edee9113f3eba4cf1205) 检查 37 个模块，另外逐项检查两个命名空间的 12 个访问名。 | 只读取公开发行文件。三个预设也仅在本地检查结构、交互方式与压缩内容的依赖线索。没有运行用户的插件、角色卡或预设脚本。 |
| `scripts/task3_test_inventory.py --self-check`、`scripts/check_swiftui_entry.py` 与开发分组、覆盖、日志、影响和提前构建检查 | 清单与脚本通过。原有 1,061 个原生声明保留，候选新增 40 个，合计 1,101 个，含参数计划执行 1,109 次。 | 这些数字表示登记规模。Windows 没有 Swift 或 Xcode 工具链。本批编译、原生执行、历史结果复用、打包与真机验收均为零。 |

**另有一项旧检查未通过。** `scripts/check_library_navigation_schemes.py` 仍要求 `LibraryLayout` 存在三种早期布局。对未改的 Build 64 源码执行同一合同也在 `stable-three-layout-values` 停下。保留原脚本与现有产品取舍，本批没有恢复旧布局或删改这条断言。

## 后续验收

本地开发清单保留基础分组和历史来源。首批新增 16 个业务层、21 个 App 宿主与 3 个界面测试声明。原生范围和并行安排等候选源码确定，再按[开发规范](DEVELOPMENT.md)核对。测试复用需要有源码、输入、环境、断言与原始回执等价的证据。

下一次获准进行原生验证时，先验 URL 安装、缺文件时保留旧版本、无用户共享库的首次启用、脚本按钮、常驻与手动页、内嵌资源、变更权限、重启恢复和跨分支隔离。再检查同一 IPA 内的资源摘要。在 iPhone 13 / iOS 16.6.1 上记录设置点击到可操作的时间、网页首次出现和重入时的帧间隔、主题恢复及生成中拖动。全局目标仍为交互时 60 帧。当前没有真机改善幅度或达标结论。
