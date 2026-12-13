# 阅境

阅境支持在 iPhone 上阅读本地 TXT 和 EPUB，也能用角色卡、原著或空白对话开启故事。普通阅读可独立使用，故事模型和扩展服务由使用者自行配置。

## 从这里开始

| 想了解什么 | 持续维护的文档 |
| --- | --- |
| 产品要给读者怎样的体验 | [产品宪章](docs/PRODUCT_CHARTER.md) |
| 哪些功能保留、移除或暂缓，为什么 | [产品决策记录](docs/PRODUCT_DECISIONS.md) |
| 入口、实际玩法、原版依赖、验证证据和差距 | [功能与兼容性矩阵](docs/STORY_TAVERN_PARITY_LOCAL.md) |
| 如何开发、选测、复用证据和验包 | [开发与验证规范](docs/DEVELOPMENT.md) |
| 当前用哪个版本，有哪些问题，接下来做什么 | [当前版本与路线图](docs/CURRENT_STATUS.md) |

每次开发先查决策和版本状态。决定变化、实现落地、验证有新结果或收到真机反馈时更新相应文档，收尾核对五份文档。各版本的技术细节和原始记录保留在对应批次。

## 历史批次 · A06 长书回归与 EPUB 内嵌封面

最后已验证基线为 `54cccb5177668bd2f74179e1b226e844d0a9f1f9`：[Task3 41789609950 / attempt1](https://github.com/wan780839395-cyber/YueJing/actions/runs/41789609950) 的167项原生测试、同源设备Release编译及未签名IPA校验通过。用户确认当前项正常；这不代表A06或全部真机专项已经完成。

- 已有TXT：严格导入、派生按需阅读、目录、阅读设置、可靠进度及添加时命名／重命名／独立跳转／确认删除书签。
- 本轮已批准合批实施：本地非DRM可重排EPUB2/3、目录与进度恢复、基本阅读设置、JPEG/PNG内嵌封面，以及固定10MiB／128章A06领域回归。**候选仍待首次统一原生验证，不是已交付EPUB版本。**
- A06真机L01–L08尚未执行；样本和自动回归不能替代进程重启、持续阅读10分钟或实际耗时观察。
- 本轮统一选择205项（原167＋新增38），全部通过才同源设备编译及交付一个IPA；单次attempt1，任一步失败停止，不自动修补重推或重跑。
- EPUB书签／批注／搜索／同步／完整CFI、DRM、固定版式、联网内容、音视频不在本轮；不保证任意CSS、SVG、复杂MathML及嵌入字体。A07 Dock动画仍延期，漫画／AI／50MiB未纳入。

详见 [当前状态](docs/CURRENT_STATUS.md)、[EPUB实现与验收边界](docs/EPUB_LOCAL_IMPLEMENTATION.md)及[书签实现](docs/BOOKMARKS_LOCAL_IMPLEMENTATION.md)。

以下保留历史批次原文；其中的“当前”“本批”、旧计数和单次授权只属于当时记录，不代表最新状态，也不授予新的执行许可。

## 历史：派生结果复用与按需阅读接入，单次验证冻结说明

基线 `3de2758` 的第一批派生存储已有 78 项原生测试及设备目标 App/IPA 校验通过。本批接入默认导入、轻量阅读句柄、有界布局与分页目录，保留源完整 SHA 和旧版本/锚点语义，新增 20 项回归声明；冻结时本批原生执行 0 项。当前配置为 25 Core Debug+66 Domain Debug+6 Block Release+1 串行测量 Release=98 项唯一测试。

实现、会话/取消/并发关闭、租约回收、预算与真机验收边界见 [第二批接入说明](docs/DERIVED_READING_INTEGRATION.md)。用户已另行批准白名单普通提交/push 与一次现有手动 Task3 验证，attempt1；全部98项及实际设备 App 编译/同 SHA unsigned IPA 校验通过才交付，任一步失败立即停，不自动修补重推或重跑。结果只存 ignored artifacts，不再提交结果。旧全量 API 仅保留回归对照，正常产品复开不持整书；缺包首次构建仍全量，真实进程重启、10/50MiB实测、RSS与首绘尚未验证。

## 历史：严格分块解码候选，冻结时未提交、未原生验证

基线仍为 `a84811a`；原51项与未签名IPA曾通过，用户真机复开缓存有效。首次记录的10.241s解码/索引尚无内部分摊与实际编码证据。本轮先完成一次仅两份源码的隔离会诊，再准备有界GB严格转换、实际编码/嵌套阶段摘要及7项新增回归；没有执行原生测试或测得提速。

当前声明31 TXTCore + 26 ReaderDomain + 1原串行测量 = 58项，原51项断言不改。修改全部留在本地未提交，公开提交/推送/云验证/打包保持暂停。详细快路径条件、异常前缀顺序、内存边界和原生验证缺口见[实现说明](docs/TASK3_LOCAL_IMPLEMENTATION.md)。

## 历史：单本有界处理结果复用批次冻结说明

用户已确认 `d63041b` 真机导入、正文、目录和位置恢复正常，但粗估导入二十多秒、同进程复开十几秒。本批保留正确导入入口及严格校验，在 LibraryService 内复用最近一本已提交书籍的正文/坐标索引和已生成目录；每次仍读取并校验实际内容、新建阅读 session、读取最新进度/设置并排当前窗口。

缓存估算上限64MiB，包含原字节、正文、索引容量和目录；超限不缓存。内存压力或失效代号变化阻止旧异步结果回填，不做磁盘缓存。App 提供本地阶段摘要，窗口已应用和真正首绘分开；不记录私人文件信息或上传遥测。详见[本批边界](docs/TASK3_LOCAL_IMPLEMENTATION.md)。

原44项断言保持，新增6项业务回归，另1项串行合成测量；一次现有 Task3 验证期望25+25+1=51项全部实际通过，再真实 App 编译与同提交未签名 IPA 校验。测量覆盖导入/初开/同 service 复开/新 service 冷缓存，单次10MiB合成 TXT、模拟器 Release/-O；不等于 App 冷启动、系统云端复制或真机首绘。此提交冻结时尚未原生验证，不预先承诺真机耗时。

## 历史：源码会诊后的复制导入验证

基线 `8f5d5db` 的 44 项测试、真实 App 编译和 IPA 已通过，用户真机仍无法选中同一 TXT，根因未证实。本批已完成一次仅含文件选择器与导入服务源码的外部会诊并独立核查：session 强持有 Coordinator，原路由覆盖晚到及重复回调，安全域与私有复制已有配对。仅将选择器改为 `[.item]`、`asCopy: true`，保留单选与选后 TXT/普通文件/非符链及严格解码边界。

原44项断言和验证配置不改；用户批准普通 push 及一次现有手动完整验证，全部通过才交付同提交 IPA。此提交冻结时尚无本批原生结果，出包不代表真机通过，也无法单独归因 UTType 或复制模式。后续须以同 iPhone13/iOS16.6.1、同合成或用户原有 TXT 路径的实际选中/导入结果验收。无需向开发者提供私人文件。

本地架构师脚本保留原 idea 功能并新增隔离的源码 review；配置与 idea 记录保留。脚本、看板、历史及评审记录均不公开发布。详细边界见 [本地实现说明](docs/TASK3_LOCAL_IMPLEMENTATION.md)。

## 历史：类型过滤单因素验证

基线d0d44cd的43项、App编译和桥接IPA已通过，真机同一TXT仍无法选中，根因未证实。本批唯一生产改动是picker从plainText改data，保持asCopy=false、单选、plist、路由、呈现及后续读取链路；选后仍仅接受本地txt普通文件并严格解码，不支持其他格式业务。

原43项不动，新增1项准入回归（非TXT/非file URL在源访问前拒绝、不入架），准确期望25+19=44项。用户批准一次手动完整验证，全部测试、实际App编译与IPA校验过后才交付，失败即停，不自动修复/重跑。此提交冻结时本批尚未原生验证。真机验收仅以同手机、同TXT、同路径是否收到delegate选中为过滤因素对照，不宣称已修好iCloud；用户本地看板、脚本及配置不改不发布。

## 历史：显式文件选择入口验证前说明

基线cb1ce89的38项测试与诊断IPA已通过，但iPhone13/iOS16.6.1仍有“点TXT无反应”反馈。旧SwiftUI入口可选编号捕获可能直接跳过回调，现有截图不能证明OS未回调或iCloud无权限。

本批仅将入口替换为显式UIDocumentPicker代理：plainText单选，asCopy=false打开外部URL，后续仍由原安全作用域/协调复制链落盘。每轮稳定UUID；代理先记录无隐私选中/空结果/取消事实，确认选择器退出后才交给业务或显示结果提示；纯关闭不推断取消，晚到/旧/重复回调有独立门控。原38项不动，新增5项路由回归，单次完整工作流期望43项全部实际通过，再真实App编译与IPA校验。失败即停，不自动修复或重跑。

此提交冻结时本批未原生验证；纯路由测试和构建成功均不代表真实iCloud已复现或修好。用户本地看板、脚本及配置保持本地原样。范围与官方API依据见 [Task3说明](docs/TASK3_LOCAL_IMPLEMENTATION.md)。

## 历史：导入诊断包验证前说明

上一批 `b8fa29f` 已在单次云运行通过原33项测试、设备目标编译与未签名IPA校验；用户随后在 iPhone13/iOS16.6.1反馈选择 iCloud TXT 无反应，尚未定位或复现根因。

本批仅为现有入口增加书架可见的“本次导入状态”：是否收到选中文件回调、最后阶段、固定安全错误与有限阶段记录。关闭文件选择器后仍可查看；没有回调只能说明未收到回调，不能推断取消。诊断不记录书名、路径、URL、正文或错误私有详情，不上传遥测；文件类型和原读取/编码/取消策略保持。

新增5项诊断回归，原33项断言保留。用户已批准本批发布及复用既有手动工作流一次：25+13=38项真实测试、实际设备App编译及IPA校验全部通过才交付；任一步失败立即停止，不自动修复或重跑。此提交冻结时，本批新增测试与诊断UI尚未原生验证，不能宣布真机问题已修复。范围与简单真机操作见 [Task3说明](docs/TASK3_LOCAL_IMPLEMENTATION.md)，授权边界见 [AGENTS.md](AGENTS.md)。

## 历史 Task 3 首次云验证前状态（下文保留当时说明）

TXT 阅读闭环源码已接入：导入/书架、同段编码确认、目录、上下滚动、字号行距背景，以及固定 GRDB 7.0.0 的书架和版本化原始字节位置持久化。完整文件清单、实现边界和下一批验证方案见 [TASK3_LOCAL_IMPLEMENTATION.md](docs/TASK3_LOCAL_IMPLEMENTATION.md)。

此提交冻结时，Task 3 **尚未原生编译、8项新增业务测试尚未运行、未生成本批 IPA**。用户已批准发布现有实现及必要配置，手动执行一次完整验证。原 TXTCore 的25项回归和同口径性能已在基线 `0886cfe9ff7e0955183ca56a16500be808853690` 的模拟器通过，但不能据此宣布本批阅读界面、存储或真机验收通过。

当前授权与保护边界以 [AGENTS.md 顶部](AGENTS.md) 为准。新入口 [task3-validate.yml](.github/workflows/task3-validate.yml) 仅手动触发，按依赖解析→25+8真实测试→实际设备 App 编译→框架/资源/未签名校验→同提交 IPA 顺序门控。任一步失败停止，不自动修复或重跑；原始证据与独立 IPA 分开保留3天。iOS16.6 / Swift6语言模式、原25项断言、性能基准及旧工作流保持。该工作流的源码存在不代表执行成功，须查对应提交的实际 run、日志、计数和产物；iPhone13/iOS16.6.1阅读验收仍待实际安装反馈。

## 历史 Task 2 记录（下文保留当时说明）

下文中的“空首屏”“尚未编译/执行”“无依赖”以及历史单次授权均是当时状态，不代表当前 Task3，也不构成新的外部操作许可。


Task 1 的 SwiftUI 空 App、云构建和安装已完成；用户报告 iPhone 13 / iOS 16.6.1 成功安装并看到“阅境 / 准备中”。这仅是空首屏验收，不代表阅读功能通过。

当前 Task 2 仅增加本地 TXT 编码、分章、坐标映射、CoreText 分页内核及单元测试源码，尚未原生编译或运行。App 界面保持空首屏，未接入内核；不做阅读界面、EPUB、AI 或数据库。

最低部署固定 iOS 16.6，Swift 语言模式 6.0，选用 Xcode 16.4 / Swift 6.1 工具链。禁用 `@Observable` 和 Swift 6.2+ 专属特性；没有新增依赖、空 ViewModel 或 UI 测试框架。

## 文件入口

- `README.md`：本页，说明范围、工具链及验证方式。
- `docs/REQUIREMENTS.md`：用户确认、工程约束和分层验收边界。
- `AGENTS.md`：本目录工作与授权规则。
- `project.yml`：唯一工程定义；生成的 `YueJing.xcodeproj` 被忽略，不手工维护。
- `App/YueJingApp.swift`、`App/ContentView.swift`：最小 App 入口和首屏。
- `Sources/TXTCore/`：类型与映射、严格分块解码、整行分章、CoreText 分页、唯一公开 actor 入口 `TXTProcessor`。
- `Tests/TXTCoreTests/`：编码、坐标、分章、分页四组 Swift Testing 单元测试，调用实际生产内核。
- `.github/workflows/ios-build.yml`：只允许手动触发的一次云构建入口。
- `.github/workflows/txt-core-tests.yml`：独立手动 TXTCore 单元验证，不构建 App 或 IPA。
- `scripts/package_ipa.py`：验证真实 App 后打包未签名 IPA，不签名或安装。
- `.gitignore`：排除生成工程、构建产物与本地技能。

Task 1 根提交 `eb0165e9eba3ee5fc2bc5284ffb55e5897072435` 只包含原 9 个白名单文件。用户已另行批准本次 Task 2 配置修改、发布既有内核/测试/必要文档及一次原生云单元验证；不借此修改算法、断言或扩功能。用户自装的 `.agents/skills` 和 `skills-lock.json` 保持原样且不入库。

## TXT 内核合同

- 输入 Data 原字节保持不变；UTF8/UTF16 严格按标量解析，GB18030-2000 / GBK-95 使用公开 CoreFoundation 编码并要求无损往返。BOM 优先；无 BOM 多候选产生不同文本时抛出带预览的歧义错误，调用者可显式选择编码。自动可解码不等于已证明作者原始编码。
- 只移除正文开头的 BOM，并将 CRLF / 孤立 CR 规范化为 LF；不做 NFC、替换或文本修补。原文中的 U+FFFD 仍保留，解码器不插入恢复字符。
- RawByteOffset/Range 与 UTF16Offset/Range 不能隐式互换。转换须通过文档自有的 TXTOffsetMap；BOM、CRLF、多字节标量及代理对的内部位置拒绝映射。组合字符标量边界可映射，分页还要求完整字素。
- 文档原字节 SHA-256 提供稳定 ID；版本 ID 同时绑定编码、规范化策略与实际规范化内容。章节/页返回版本及两种范围，不发明正文或标题，前言/未分章文本的标题为 nil。
- TXTProcessor 为非 MainActor 的 actor；CoreText 对象只在同步分页调用内创建和使用，返回 Sendable 值，不以不安全包装跨隔离传递。每页必须前进并完整覆盖；框太小无法前进时抛错，不强塞字符。
- 分章是保守整行规则，副标题须有空白/冒号分隔，不保证所有小说标题均能命中。分块解析仍保留全文件、正文和完整映射在内存，未做大文件性能验收。NUL、CP936 单字节扩展和 GB18030 新标准差异不在本批已认证支持范围内；详情见需求基线。

## 固定工具链

| 项目 | 固定值与依据 |
| --- | --- |
| 标准 runner | `macos-15`；[官方镜像清单](https://github.com/actions/runner-images/blob/main/images/macos/macos-15-arm64-Readme.md)当前列出所选 Xcode。镜像会更新，job 运行时若不匹配即失败，不自动替换。 |
| Xcode | `/Applications/Xcode_16.4.app/Contents/Developer`，版本 16.4、build 16F6。Apple [系统要求表](https://developer.apple.com/xcode/system-requirements/)列出其 Swift 6 语言模式和覆盖 iOS 16.6 的部署范围。 |
| XcodeGen | [官方 release 2.46.0](https://github.com/yonaskolb/XcodeGen/releases/tag/2.46.0)，只在未来 job 的 `_tooling` 内使用，不全局安装。 |
| XcodeGen ZIP SHA-256 | `4d9e34b62172d645eed6457cac13fc222569974098ef4ee9c3368bedf0196806`，来自[官方 release API](https://api.github.com/repos/yonaskolb/XcodeGen/releases/tags/2.46.0)资产 digest。 |
| checkout | v7.0.1，固定 `3d3c42e5aac5ba805825da76410c181273ba90b1`；`persist-credentials: false`。 |
| upload-artifact | v7.0.2，固定 `cf430e030ddbb5b0abf93d22962f4752f3646cd9`；保留 3 天。 |

ZIP 中 `xcodegen/bin/xcodegen` 及相邻预设资源的布局由该版本的[官方 archive.sh](https://github.com/yonaskolb/XcodeGen/blob/2.46.0/scripts/archive.sh)确认；工作流先校验 SHA，再核对可执行文件和版本。没有使用移动的 `latest` 工具版本。

## 历史 Task 1 构建入口

Task 1 的唯一已批准构建 [run 40466969784](https://github.com/wan780839395-cyber/YueJing/actions/runs/40466969784) 已成功。现有 ios-build 工作流保持原样，只构建 YueJing 空 App scheme，不自动运行新 TXTCoreTests。以下步骤描述已有 Task 1 入口，不构成 Task 2 外部操作授权：

1. 核对 Xcode 版本与 build，记录源码 SHA 和工具链。
2. 下载并校验固定 XcodeGen，在 job 内生成工程。
3. 一次 `xcodebuild build`，输出未签名 iPhoneOS arm64 App；不使用证书、Apple 账号或用户 secrets。
4. 校验 App 的 Info.plist、bundle ID `dev.yuejing.app`、iPhoneOS 平台、arm64 架构、元数据与 Mach-O 的最低系统，以及实际未签名状态。
5. 用 `Payload/YueJing.app` 打包 IPA，检查 ZIP 完整性及包内可执行文件、Info.plist 的 SHA，随后生成 manifest 与 SHA256SUMS。

Task 1 成功产物为 `YueJing-unsigned.ipa`、`manifest.json`、`SHA256SUMS`，附原始构建日志和 xcresult。该 IPA 为 10,304 bytes，SHA-256 `67737af8168ad36853c4cf07335601f2b8d3242c259c3907106bd83626561b4b`。既有 job 超时 20 分钟，仓库权限仅 contents:read，产物保留 3 天；本批不改 ios-build.yml 或打包脚本，也不生成新 IPA。

用户已采用自己的方式安装 Task 1 并确认空首屏；这里不提供签名配置，也不把这个反馈延伸为 TXT 内核或阅读真机验收。

## 验证边界

Windows 本地只做本轮可运行的源码、文件和配置静检。本机没有 Swift/Xcode/CoreText 原生执行能力；本轮未安装解析依赖，也未用 Python 重写内核来假称 Swift 测试通过。

本地新增测试覆盖分块跨字节/GB18030 四字节、UTF16 BOM/代理、emoji/组合字符、换行、空文件、损坏与歧义、非法映射、章节边界、CoreText 页前进/无缺无重/全覆盖。它们是测试源码，尚未执行；不是已通过的测试结果。

## 本次已批准的单次原生验证

新 txt-core-tests 工作流仅 workflow_dispatch，单个标准 macos-15 job，15 分钟超时，contents:read，产物保留 3 天，无自动重试/matrix/push 触发。它沿用已验证的固定 Xcode、XcodeGen ZIP/SHA 和 Actions 完整 SHA，不新增 secrets 或账号配置。

工作流记录 Xcode/Swift、OS 和 runner 架构，从 simctl 实际可用 runtime/device 中选取受当前 SDK 支持的 iPhone 模拟器，使用对应 host 架构，并核对普通 unit-test 的有效 host / 语言 / 最低部署设置。它只调用一次下述 test；不安装 runtime、不跑 UI 或 IPA。UDID 由实际选择记录替换，而不是假设 iOS16.6 镜像存在：

```bash
export DEVELOPER_DIR=/Applications/Xcode_16.4.app/Contents/Developer
_tooling/xcodegen/bin/xcodegen generate --spec project.yml --project .
xcodebuild -project YueJing.xcodeproj -scheme TXTCore -configuration Debug \
  -sdk iphonesimulator -destination 'platform=iOS Simulator,id=<installed-UDID>' \
  -derivedDataPath build/Task2DerivedData -resultBundlePath artifacts/task2-tests.xcresult \
  -parallel-testing-enabled NO -only-testing:TXTCoreTests CODE_SIGNING_ALLOWED=NO test
```

原始 xcodebuild 输出实时 tee，实际退出码单独保留，失败也上传已有日志和 xcresult。成功路径另外记录 Swift Testing 原生日志的执行数，与源中 15 项声明分开核对；不能把 XCTest 外层的零用例摘要当作真实 Swift Testing 结果。

Task 2 原生结果以该次新源码 SHA/run/artifact 为准，本文不预先宣布成功。任一步失败立即报告并停止，不修补重推或重跑；成功也停在 Task 2，不进入 Task 3，不代表大文件性能或 iOS16.6.1 真机阅读通过。
