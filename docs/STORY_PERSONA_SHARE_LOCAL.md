# 在扩展面板分享本局玩家身份

1. 在剧场的人物管理中保存本局身份。旧存档若尚未保存身份，先在这里补齐。
2. 打开通用扩展宿主，点左上角「身份」。核对当前身份和所选其他身份的名称、简介，点「分享所选身份」。
3. 重新打开插件自己的身份列表。选择另一身份后，阅境会显示原身份、目标身份在本局的序号、名称和简介。点「切换本局身份」才会保存。拒绝或取消不改变身份。
4. 保存成功后面板重新载入。再次分享需要重新选择。也可在「身份」中提前停止共享。

分享面向本页所有已启用的脚本。若另行允许脚本联网，脚本可能将读取的内容发往外部。停止分享不会收回已经读到或保存的内容。此次操作不授予联网、模型或文件权限。

## 可见内容和调用范围

- 默认身份列表为空。剧场原先提供给当前页的玩家名称和扮演设定仍按本局规则生效。分享只读取当前分支现有的身份，包含当前项与手选项，不列出全局身份库或其他故事。
- 每个分享项只携带临时头像代号、名称和该项自己的简介。代号与真实头像文件、持久身份 ID 分离，重新分享会生成新代号。头像沿用本机通用图标。
- 支持 `getUserAvatars(false)`、`user_avatar`、`power_user.personas`、`power_user.persona_descriptions` 和 `setUserAvatar` 的上述范围。代号用于区分重名身份。未实现头像服务器、酒馆原生分页列表、滚动定位和自动重建首条消息。
- 切换使用剧场人物编辑的存储事务。只改变本局身份选择，保留现有发言人、开场和聊天。其他分支及全局默认不变。后续生成适用所选身份的设定和世界书。
- 保存确认前复核页面、会话、身份、脚本及活动请求。写入时停止旧页发起新的原生操作。成功回执仅含已分享的代号，原页更新 `name1`、当前简介和 `user_avatar` 后派发 `PERSONA_CHANGED`，随后以真实新身份重载。旧页异步监听器不保证在卸载前完成，不能继续访问新身份的专属资料。
- 更换页面、开始生成、离开前台或关闭面板会取消待确认请求并作废分享。过期回执不能修改新一轮授权。已安装的扩展若使用了此前写入文件的常量导入，需用户重新导入才能获得[实时命名绑定](STORY_LOCAL_CAST_BRIDGE.md)。

## 核对与测试

对照 [SillyTavern 1.19.1 切换身份](https://github.com/SillyTavern/SillyTavern/blob/1.19.1/public/scripts/personas.js#L154)、[身份列表](https://github.com/SillyTavern/SillyTavern/blob/1.19.1/public/scripts/personas.js#L275)、[事件名称](https://github.com/SillyTavern/SillyTavern/blob/1.19.1/public/scripts/events.js#L100) 及 [LittleWhiteBox 固定提交的身份面板](https://github.com/RT15548/LittleWhiteBox/blob/4056b875d95cdeee4d1908295afe3a37ce00850c/dist/shared/tavern-DH8ZQI1U.js#L21)。只读核对了调用方式。

`node scripts/check_story_persona_share.mjs` 在本地执行项目自有的浏览器桥和合成回执。Swift 用例见 `StoryPluginPersonaGrantTests.swift`。还需原生验证弹窗、切到后台时取消、在同一局与不同分支间往返、同名身份复核、旧页事件和重载后的身份。合成检查不能证明原扩展整包或真机已通过。
