# 插件构建清单与本地资源

从扩展地址或 ZIP 预览时，安装器只读入口及其静态依赖。遇到字面量的构建清单请求后，会将清单和声明的文件一起装入待确认的资源包。预览不执行脚本，也不提前替换已装版本。

## 可识别的声明

- 支持普通 fetch、相对 import.meta.url 的 new URL，以及 fetch 内由插件路径函数包裹的字面量。函数名可以被构建工具缩写，安装器不会调用它。路径函数按扩展根目录解释，其余形式相对于当前模块。支持三种 JavaScript 引号，跳过插值、运行时拼接、注释和字符串里的示例。
- 构建清单含 entries 和 resources 两张映射表。入口的 file、资源键、imports、dynamicImports 和 css 按构建清单目录解析，pages 中的 HTML 按扩展根目录解析。会保留未静态引用的分片。脚本进入模块解析与宿主导入改写，页面及样式再按已有规则收集本地样式、图片和字体。
- Worker 和 SharedWorker 支持字面量入口、相对模块的 URL 及构建工具常见的双层 URL。Worker 入口与其专用依赖保留原生模块导入，避免引入页面里的 window。页面把已收取的包内 Worker 和可解析的专用依赖连接成 Blob 地址，保留模块与经典脚本的原有选项。缺件、循环依赖或跨包引用不能靠模块替身绕过。退出页面时释放地址。动态计算的路径、Worker 内依赖原始 URL 的逻辑、SharedWorker 支持和实际来源策略仍需单独验证。参见 [Worker 的来源规则](https://developer.mozilla.org/en-US/docs/Web/API/Worker/Worker)。
- 主扩展清单提供给脚本的仍是公开字段。版本回退使用的原始清单留在本机。普通图标清单不会当成构建图，缺失的普通可选文件计入预览提示。

## 安装后的相对路径

模块入口保留自己的包标识和路径。浏览器按 import.meta.url 解析原生相对导入。插件用 fetch 或 XHR 读取资源时，可以传完整挂载地址、从该地址提取的 pathname，或从常驻页根目录出发的 scripts/extensions/third-party/目录名/文件。最后一种也支持开头的 / 和 ./。先查实际目录，找不到再查唯一别名。未安装、重名无法区分或越界的扩展路径不会转交外部网络。单独的 ./文件 只查各扩展清单根部，多个扩展有同名文件时无法确定归属，应由插件使用完整挂载地址。

资源按文件路径收取，缓存查询和片段不参与安装请求。运行时 Response.url、克隆响应和 XHR 的 responseURL 都指向命中的本地挂载地址和查询串，方便根据清单位置解析下一份资源。GET 和 HEAD 以外的方法不能改写文件。

Worker 的路径另有区别。new Worker(new URL(..., import.meta.url)) 会直接携带模块地址。若代码直接写 new Worker("./task.js")，安装器记录这条字面量和它在声明模块旁的实际文件。多个目录或扩展用同一字面量指向不同文件时拒绝启动。旧包仍可解码，重新预览并安装后才能补齐这份对应关系。

## 获取与失败

应用从 prepareForURLInstallation 获取预览，用户核对后才走 StoryDeclarativePluginStorage.install 保存和版本回退。旧 installForOpenHost 入口仍可返回预览数据，默认不再单独覆盖正在使用的模块。调用方指定临时目录的独立子目录时仍可写一份测试副本，目录或目标文件是符号链接时拒绝。

按扩展内路径复用入口、样式、显式附加资源及已获取分片。并发宽度取系统每主机默认连接数，使用同一个获取接口，ZIP 读操作仍由归档 actor 串行处理。构建清单、分片、网页、Worker、样式以及后续引用共用现有 64 MiB 资源预算。单次获取尚未交回的网络缓冲不等于已纳入包的字节数。

声明只接受扩展范围内的前端文件。拒绝外站、越界、路径编码绕行、服务端目录和不支持的类型。明确的路径函数请求、已识别的构建图和 Worker 声明缺件时停止准备，并提示相对路径。取消或超预算同样不会发布半包。未声明且只能在运行时算出的文件可在 ZIP 预览时手选。

## 验证范围

公开示例使用[固定版本的构建清单](https://github.com/RT15548/LittleWhiteBox/blob/4056b875d95cdeee4d1908295afe3a37ce00850c/dist/manifest.json)和[资源解析模块](https://github.com/RT15548/LittleWhiteBox/blob/4056b875d95cdeee4d1908295afe3a37ce00850c/dist/shared/build-assets-CzCSC94G.js)。只读比对发现 21 个入口、323 个脚本、23 份不同样式和 20 个页面，另有 3 个 Worker 由模块中的 URL 声明。没有保存或运行示例插件。

本机可用 node scripts/check_story_build_manifest.mjs 核对发现正则的合成输入。node --experimental-vm-modules scripts/check_story_web_host.mjs 会在合成模块中验证入口重新导出、命名激活、读取清单及相对资源。该脚本仅检查传给 Worker 的 Blob 和参数。

StoryTavernBuildManifestTests 提供本地合成获取、ZIP、旧包解码、错误与取消的 Swift 用例。StoryTavernBrowserTests 增加了独立的 WebKit 用例，使用内存中的合成文件经过安装器准备、原生 scheme 取回、相对模块导出和激活，再由真实 Blob Worker 回传计算结果。Windows 本地检查没有运行这些原生用例，仍须验证目标 WebKit 的模块来源限制、Worker 行为和原版插件效果。
