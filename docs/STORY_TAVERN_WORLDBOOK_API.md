# 扩展中的世界书

常驻页和单独任务页共用世界书接口。可见范围沿用当前分支、说话人、玩家身份及知情投影。预览和重抽在本次请求的工作区读写，随事务提交或放弃。全局书维持只读，缺项不会被当成删除授权。

## 读写与绑定

脚本可用 /getcharbook 读取本角色主书，type=all 或 additional 返回数组。/getchatbook create=false 只查当前聊天，create=true 可用 name 指定新书名。已绑定的书优先。新建空聊天书只把绑定写入本局脚本快照的独立键，第一条真实条目创建时才有记录。绑定不会占用脚本变量，也不会把全局、角色或玩家书转成当前聊天的书。

/createentry 可先建空正文，返回书内 UID，0 也是有效值。/setentryfield 可接收明确的空字符串、/getvar 的管道结果及 JSON 数组。管道中的换行和竖线保留为内容。/getentryfield 读取相同 UID，/findentry 提供忽略大小写的精确查找。角色与玩家书的归属变更和删除仍在工坊进行。

getContext() 和 world-info.js 模块都提供 loadWorldInfo、saveWorldInfo、updateWorldInfoList、createWorldInfoEntry 和 getWorldInfoSettings。模块还提供模板、世界书名列表、METADATA_KEY、页面内缓存和对扩展自己提供的 originalData 的字段辅助方法。读取以原生记录为准。接口只返回可见的标准字段和版本核对信息，不返回作者额外字段、原书、身份绑定标识或其他候选内容。读取设置只反映可映射的本地默认值，没有远端设置写入或向量检索。

## 新建与转换

createNewWorldInfo(name) 在分支的脚本快照里登记一个空书名。空书可以立刻加载，不会抢占现有聊天绑定，也不会生成空白条目。若要绑定到尚无世界书的聊天，可设置 chatMetadata.world_info 后调用 saveMetadata。已有同名书不会被覆盖。旧导入中名称相同而归属不同的书会分开显示，例如“笔记 [全局]”和“笔记 [本局]”。这类名称仅供网页查阅，原始重名不再合并读写。要编辑请先在工坊区分书名。

convertCharacterBook 只转换调用者提供的角色书，保留原对象、条目编号和扩展字段，补齐缺失的编号，拒绝冲突编号。saveWorldInfo 可将转换结果存入新的本局书，不会覆盖有条目的书或改写角色卡。本地数据库只保存支持的字段，转换时保留在 originalData 的自定义信息不会通过后续读取返回。向量检索条目不能保存。

## 删除条目

在明确打开的交互面板、单独任务页或已确认执行的命令中，deleteWorldInfoEntry(data, uid) 可以申请删除普通本局书的一条记录。每条已保存的记录都要在原生窗口核对分支、书名、UID、版本及原文。silent 不能绕过确认。取消会保留原条目。尚未保存的新条目可以直接从编辑对象中撤掉。

同意只会先从 loadWorldInfo 返回的编辑对象中移除该条目。随后对同一对象和同一本书调用 saveWorldInfo，才会在事务里一并提交获准的删除和其余修改。省略条目、复制编辑对象、改变目标或用过期版本保存都不能删除。退出页面、结束本次命令或开始生成会撤销尚未使用的许可。预览、重抽、后台自动脚本不能申请删除，全局、角色、玩家和同名冲突书也不能通过这个接口删除条目。

## 当前讲者的主书

在剧场的扩展面板中，select_selected_character(id, {switchMenu:false}) 可为当前讲者同步隐藏的只读角色表单，提供 #form_create 的编辑状态、#set_character_world 和 .open_alternate_greetings 两处讲者编号，以及现有书名、头像标识和角色名。打开完整酒馆编辑器、查看其他成员的表单或提交表单均不支持。表单不包含原始角色卡。

charUpdatePrimaryWorld(name) 先核对当前主书。已经生效的设置只需刷新。变更必须在前台扩展面板逐次核对出场成员、原主书、目标书和全部条目。普通本局书转为当前讲者专属后，其他成员不能再匹配这些条目，原有计时重置。原来自动识别为聊天书的分组发生变化时，确认页会列出新默认值。若目标书本就属于当前讲者，只调整扩展读取的主书顺序。原主书保留为附加书。

仅支持已有条目的本局书和当前成员专属书。明确绑定到聊天的书、全局书、依角色卡来源共享的书、其他成员或玩家专属书、同名冲突、尚有分析历史的条目均不接受这项转属。单独任务页、后台、预览、生成和重抽不能变更绑定。提交时会在同一事务中核对整本书的成员、原值、归属和讲者。签名变化、取消及切页时需重新核对。转属后旧生成预览必须重建。

写入只作用于本分支的世界书记录，保留条目 ID 和启用状态。扩展必须从保存后的名录重新读到这本书及目标讲者主书才会收到成功结果。随后 characters[id].data.extensions.world、getCharWorldbookNames() 和只读表单同步刷新。不会编辑原卡、写入其他分支或连接酒馆服务器。导出文件不带本局主书偏好或成员编号。

## 只读试扫与刷新

checkWorldInfo 接收最新一条在前的字符串数组、上下文长度和可选的角色资料。它使用原生世界书匹配器，按上下文的四分之一估算预算，从可见且已选的书中试扫。结果包含 allActivatedEntries 集合、世界书前后文、作者注释、指定深度、示例和命名出口。yjReadOnly 为 true。即使调用者传入 isDryRun=false，也不会提交触发记录、递增计时或另行读取聊天。试扫不会复原其他酒馆实例的计时历史或完整扫描设置，实际生成仍以当轮预览为准。

reloadEditor 可刷新宿主页缓存，发现已缓存的内容变化时发送 WORLDINFO_UPDATED。强制打开酒馆编辑器会返回 false。onWorldInfoChange 只核对当前生效的全局选择，改变全局开关会明确报错。getWorldInfoSettings 的 yjLocalSpeakerBinding 表示该讲者具备申请本局绑定的入口，最终权限由原生面板核对。yjReadOnlyGlobalBindings 和 yjReadOnlyScan 标明全局选择与试扫只读。

## 本地请求

同一宿主页的 /api/worldinfo/edit 和 /api/worldinfo/get 经同一条本机访问路径。先经 createWorldInfoEntry 建条目、后保存聊天绑定的流程，会在 saveMetadata 成功后允许一次局部复读。/api/chats/get 必须匹配本聊天和角色头像，群聊用 /api/chats/group/get 匹配本聊天。复读还会再次检查已保存绑定，仅以 206 及明确的范围标识返回 chat_metadata.world_info，不返回对话。普通聊天读取、其他分支和重复复读均拒绝。

## 证据边界

表单与选择流程参照 [SillyTavern 1.19.1 的 select_selected_character](https://github.com/SillyTavern/SillyTavern/blob/1.19.1/public/script.js#L8762-L8842) 和 [charUpdatePrimaryWorld](https://github.com/SillyTavern/SillyTavern/blob/1.19.1/public/scripts/world-info.js#L6097-L6127)。scripts/check_story_extension_dom.mjs 以合成页面、模拟授权和回读验证实际宿主脚本。原生用例另覆盖同名讲者、旧字段解码、范围转移、过期生成预览和并发条目变更。

字段和调用次序依据 [SillyTavern 1.19.1 的世界书实现](https://github.com/SillyTavern/SillyTavern/blob/1.19.1/public/scripts/world-info.js)、[RUBY 的公开调用](https://github.com/xm212617-code/RUBY/blob/b597a627415453109ed1edee9113f3eba4cf1205/src/worldbook.js)、[小白 X 的条目操作](https://github.com/RT15548/LittleWhiteBox/blob/4056b875d95cdeee4d1908295afe3a37ce00850c/dist/runtime/worldbook-DYn1fTvh.js)及[转换与试扫调用](https://github.com/RT15548/LittleWhiteBox/blob/4056b875d95cdeee4d1908295afe3a37ce00850c/dist/shared/tavern-DH8ZQI1U.js)静态核对。没有在开发机运行外部脚本。scripts/check_story_web_host.mjs 在两个生产页面脚本上接入合成传输。StoryTavernWorldbookAPITests 新增空书、同名归属、删除事务和原生试扫用例。Windows 上未运行 Swift、WebKit 及真机测试。
