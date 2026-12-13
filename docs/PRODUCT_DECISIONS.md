# 阅境产品决策

[项目首页](../README.md) · [产品宪章](PRODUCT_CHARTER.md) · [酒馆兼容进度](STORY_TAVERN_PARITY_LOCAL.md) · [开发与验证](DEVELOPMENT.md) · [当前状态](CURRENT_STATUS.md)

**明确删除的功能要先讨论并确认，才能重新引入。** 遗留代码、旧测试、旧验收清单只能说明当时的实现。若决定改变，另记适用版本、原因、保留范围和可核对的依据。

## 0.5.2（Build 64）流畅度

书架、普通阅读、故事和设置在交互时均以 60 帧为目标。保留必要动效、减少动态效果选项和原有定位精度。诊断由用户在开发者模式内主动开始，按页面汇总前台显示回调间隔，关闭开发者模式即清空。无上传、后台记录或逐帧界面刷新。实现及实测状态见[版本页](CURRENT_STATUS.md)。

## 0.5.1（Build 63）功能取舍

以下两项决定适用于 **0.5.1（Build 63）**。两项源码清理均已完成。后续验证和交付结果统一记在[当前状态](CURRENT_STATUS.md)。

## 移除 TXT 和 EPUB 书内听书

本次明确取消书内连续朗读。自动阅读负责推进画面，剧场朗读负责播放故事台词，两者都不需要整书取文和锁屏续播。

- **移除**两种格式的听书控件、取文与分句、播放会话、位置跟随和锁屏续播。应用同时移除 `UIBackgroundModes` 中的 `audio` 声明。
- **保留**[自动阅读](../App/Reading/ReaderFloatingToolsView.swift)的滚动、翻页、调速与暂停，以及前台[剧场朗读](../App/Story/StoryTurnSpeechButton.swift)。打开阅读器或离开前台时，剧场停止朗读。
- **核对** [App 配置](../Config/AppInfo.plist)和 [TXT](../Tests/YueJingUITests/ReadingFlowUITests.swift)、[EPUB](../Tests/YueJingEPUBUITests/EPUBFlowUITests.swift) 两套界面测试中的听书入口断言。

| 历史版本 | 当时发生的变化 |
| --- | --- |
| [0.2.36 · Build 38](https://github.com/wan780839395-cyber/YueJing/commit/9b6719a02f7823738deff6c64f0f93f2dd13fa75) | 引入 TXT 和 EPUB 系统听书及后台音频。 |
| [0.2.53 · Build 55](https://github.com/wan780839395-cyber/YueJing/commit/0c9e4d400380880d96ce6dd15b59509513b1f53e) | 移除 Kokoro 依赖和阅读工具里的听书入口。到 [Build 62](https://github.com/wan780839395-cyber/YueJing/blob/20bb064a643b81e8d09858119625c1c5688743dc/App/Reading/ReaderViewModel.swift) 仍有系统听书会话代码。 |
| [0.5.1 · Build 63 早期改动](https://github.com/wan780839395-cyber/YueJing/commit/0bbcaa8821acc2e70dc876c011b996eda10100f2) | 工具栏曾重新接入听书。本次决定撤回该入口，并清理其余专用代码。 |

## 移除书架「从这本书开局」

[Build 63 早期改动](https://github.com/wan780839395-cyber/YueJing/commit/0bbcaa8821acc2e70dc876c011b996eda10100f2)新增了从单本书直接进入故事设置的捷径。故事大厅已经提供选书流程，书架不需要重复入口。

- **移除**[书架](../App/Library/LibraryShelfContent.swift)上的单书开局按钮、长按菜单项、无障碍动作，以及为此预选书籍的专用传参和回调。
- **保留**普通开书、排序、搜索、已有进度和故事存档。要用小说开局，进入[故事大厅](../App/Story/StoryLaunchView.swift)，选择「从小说新建故事」，再选书和设定开场。「角色卡或空白开局」也继续保留。
- **核对**[单书入口移除断言](../Tests/YueJingEPUBUITests/EPUBFlowUITests.swift)、[书架排序与大厅导航测试](../Tests/YueJingHostTests/LibraryShelfNavigationTests.swift)和[故事创建流程](../App/Story/StorySetupCreationViews.swift)。

## 其他取舍

| 适用范围 | 决定与实际状态 | 保留或调整的理由 |
| --- | --- | --- |
| Build 63 延续旧版 | 保留普通阅读、滚屏、目录、书签和查找。音量键翻页不恢复，见[移除旧输入的历史](https://github.com/wan780839395-cyber/YueJing/commit/dce9182)。 | 手动滚动和触屏翻页继续沿用。已移除输入的测试改为实际拖动正文和重开核对。 |
| 故事大厅 | 沿用[直接开局流程](https://github.com/wan780839395-cyber/YueJing/commit/2aa824f)。不重新接回旧入戏问答、AI 判型或独立旧设置页。 | 角色卡和玩家输入可以直接启动。保留公开数据接口与旧档兼容字段，避免误伤存档。 |
| 剧场分支 | 保留分支图，从开篇或已有回合另开分支。移除旧版未连接的分叉弹窗。 | 单一可用入口便于辨认当前路线，保留分支标记和回溯操作。 |
| 本版暂缓 | 不代管用户的远端模型、Extras 或原版插件后端。真实服务联调按授权和环境另排。 | 本地能验证资源解析和宿主交互，涉及外部服务的完整体验要由相应服务提供。 |

决策改变时在这里追加适用版本、影响、理由及替代路径。功能落地和验证结果再分别同步到矩阵与状态页。
