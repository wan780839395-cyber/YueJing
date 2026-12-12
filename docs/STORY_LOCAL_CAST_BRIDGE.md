# 常驻页的临时选角与群聊生成状态

插件可以临时查看另一位在场成员，再恢复之前的角色。操作只影响当前插件页，不会改写存档、当前聊天、玩家身份或下一轮发言人。要让某位成员实际回复，请在剧场选择发言人并按原有流程发送。

## 支持的调用

- `setCharacterId` 接受在场成员的非负整数下标、规范十进制下标字符串、原成员对象或 `undefined`。最后一种用法清空临时选择。重名时按下标或原对象区分。插件添加的数组项、复制的对象、错位的成员和名字字符串都不能作为 ID。为兼容已按数字保存快照的调用方，恢复原讲者时保留本页初始 ID 的类型。
- `setCharacterName` 接受所选成员的已知名称，也允许清空显示名。名字与成员不符时抛错并恢复原讲者。再次调用 `getContext()` 可读到新值。脚本模块的 `this_chid`、`name2`、当前成员查询、文件名、同名角色查找和常用角色宏也跟随临时选择。
- `is_group_generating` 表示当前页正在处理有多位在场成员的剧场主轮，或正在派发对应讲者已落盘的回复事件。它在主轮准备阶段即可为真，不能据此认定有网络请求或产生了费用。独立任务、静默提示、玩家代写和单人页不会据此开启群聊。回复事件结束后恢复空闲，旧轮收尾按请求标识匹配，不能清除新一轮状态。

临时选角仅切换已有信息的读取视角。页面仍由原讲者授权，其他成员只有已投影的名称与头像标识。不会加载其他人的私有卡字段、历史、模型档案或角色脚本。检查其他成员时不把原讲者的角色世界书或角色专属正则用作该成员的默认项，卡字段和角色正则写入也会被拒绝。主轮生成权限仍以原生会话为准。已经分享给插件页的原始信息不会被临时选角撤回，同一页内的不同插件也不构成隐私隔离。

## 导入与现有安装

对内联脚本及新导入的扩展包，宿主会刷新直接命名导入的 `this_chid`、`name1`、`name2`、`user_avatar`、`is_group_generating`、`online_status`、`streamingProcessor`、`is_send_press` 和 `isChatSaving`，包括导入别名。更新只作用于导入声明生成的局部变量，保留闭包、同名参数及字符串原义。命名空间和动态导入可直接读取模块属性。脚本自己再解构得到的普通变量，以及转导出语句生成的常量，仍是取得时的快照。

同一作用域的定时任务再次运行时，仅更新最新一次执行的命名导入。子页卸载会移除该页的订阅。此前已安装的扩展包若在安装时就把相关导入保存为常量，需用户主动重新导入，才能更新这些导入声明。不会自动下载、替换扩展或更改原有授权。

## 核对依据和范围

对照 [SillyTavern 1.19.1 的角色页](https://github.com/SillyTavern/SillyTavern/blob/1.19.1/public/script.js#L7122)、[群聊轮次](https://github.com/SillyTavern/SillyTavern/blob/1.19.1/public/scripts/group-chats.js#L945)、[玩家头像切换](https://github.com/SillyTavern/SillyTavern/blob/1.19.1/public/scripts/personas.js#L154)，以及小白 X 固定提交中的[临时选角与恢复](https://github.com/RT15548/LittleWhiteBox/blob/4056b875d95cdeee4d1908295afe3a37ce00850c/dist/shared/tavern-DH8ZQI1U.js#L15)和[群聊队列](https://github.com/RT15548/LittleWhiteBox/blob/4056b875d95cdeee4d1908295afe3a37ce00850c/dist/host/plugin.js#L377)。

| 相关接口 | 当前边界 |
| --- | --- |
| `select_selected_character` | 支持当前讲者的主书表单同步，要求 `switchMenu:false`，不打开完整角色编辑器。 |
| `editGroup` | 本局群组名称和扩展数据可随聊天元数据保存。成员增删、在场状态和分支管理使用剧场人物界面。 |
| `setUserAvatar` | 支持面板中明确分享的本局身份，每次切换都需要原生确认。见[身份分享说明](STORY_PERSONA_SHARE_LOCAL.md)。 |
| `generateGroupWrapper` | 不自动安排多人轮流回复或提交其他人的发言。 |

## 本地验证

`node scripts/check_story_local_cast.mjs` 使用合成成员和聊天，在本机执行项目内的浏览器实现、主轮事件派发片段及命名导入模板，覆盖重名、切换和还原、伪造成员、跨角色写入、群聊状态、迟到收尾、流式状态与排队保存。`StoryTavernLiveImportTests.swift` 提供独立的 Swift 导入改写用例。Node 检查不执行第三方代码，不验证 Swift 编译、WKWebView、原扩展整包或实际模型请求。
