# 扩展把图片保存到本局图库

## 使用与授权

常驻插件页和手动任务页可以通过酒馆工具模块的 saveBase64AsFile 申请保存图片。阅境先核对 Base64、标注格式、系统识别出的图片类型和可读预览，再显示原生确认页。页面会说明格式、像素、文件大小与保存位置。多帧图片会标出帧数，只预览第一帧。每张图都要单独确认。关闭、取消、停用或更换角色使旧申请失效。

确认后本局图库会新增一张标有「插件图片 · 未关联消息」的独立副本。PNG、JPEG、WebP 和 GIF 仍需设备能够读取。保存的原图保留图片内的元数据，预览尺寸只影响确认页。图片没有原始场景提示词，不会按旧图提示词命中其他场景，不会成为下一幕绘制的自动参考图，也不会因分支回溯而附到别的消息。用户可以在图库中查看或自行填写提示词重绘。重复保存需要重新确认，文件和图库编号每次由本机重新分配。

此接口不会把脚本传入的目录和文件名交给原生存储。它不能枚举图片、读取任意文件、覆盖原卡或删除其他脚本的图片。只有图库文件和索引都成功写入才返回保存回执。脚本随后用自己提供的原图数据构造可直接显示的 data URL，拿不到图库编号和私人路径。这个 URL 包含完整原图，插件若自行持久化它，会另占存储空间。宿主的文字提示会省略内联图片数据。插件自己的页面仍可显示其原有文字和数据。

## 和酒馆服务器功能的差异

[SillyTavern 1.19.1 的工具函数](https://github.com/SillyTavern/SillyTavern/blob/1.19.1/public/scripts/utils.js#L1529-L1551) 调用[图片上传端点](https://github.com/SillyTavern/SillyTavern/blob/1.19.1/src/endpoints/images.js#L36-L69)，成功时返回服务器路径。阅境只保存本机副本，不实现服务器文件、目录列表、按日期建目录或服务端删除。依赖这些操作的功能可能在本地副本已保存后报告失败。插件提示中出现「服务器」不代表阅境传输了这次保存的图片。

固定版本的小白 X 存在真实调用。[绘图共享保存模块](https://github.com/RT15548/LittleWhiteBox/blob/4056b875d95cdeee4d1908295afe3a37ce00850c/modules/draw/shared/image-save-core.js) 在普通保存和部分回退路径上调用该工具。[画廊缓存](https://github.com/RT15548/LittleWhiteBox/blob/4056b875d95cdeee4d1908295afe3a37ce00850c/modules/draw/shared/gallery-cache.js) 能直接读取内联数据地址，并用保存结果显示预览。[ComfyUI](https://github.com/RT15548/LittleWhiteBox/blob/4056b875d95cdeee4d1908295afe3a37ce00850c/modules/draw/providers/comfyui/comfy-draw.js)、[NovelAI](https://github.com/RT15548/LittleWhiteBox/blob/4056b875d95cdeee4d1908295afe3a37ce00850c/modules/draw/providers/novelai/novel-draw.js) 和 [SD WebUI](https://github.com/RT15548/LittleWhiteBox/blob/4056b875d95cdeee4d1908295afe3a37ce00850c/modules/draw/providers/sd-webui/sd-draw.js) 的保存操作都会更新预览记录。这里仅核对了保存后地址的使用，未验证它们各自的出图服务、消息同步或完整 UI。

同版本的[消息附件](https://github.com/RT15548/LittleWhiteBox/blob/4056b875d95cdeee4d1908295afe3a37ce00850c/modules/xiaobai-os/apps/messages/host/image-attachments.ts)与[管理员附件](https://github.com/RT15548/LittleWhiteBox/blob/4056b875d95cdeee4d1908295afe3a37ce00850c/modules/xiaobai-os/apps/administrator/storage/images.ts)还会核对精确的服务器路径，并需要从该位置读取图片。这两条流程不兼容当前返回值。阅境不会伪造可访问的服务器路径，也不会根据插件名猜测调用者的权限。

## 验证

- node scripts/check_story_plugin_gallery.mjs 使用自制单像素 PNG 和阅境生产桥，检查确认中、取消、回执、格式、本地显示、重复请求、回溯、提示和两处原生接线。
- python -B scripts/check_story_image_gallery.py 校验图库已有索引与分支处理。
- StoryPluginGalleryImageTests 新增四项 Swift Testing 用例，覆盖预览和原图、损坏与类型错误、重复保存与分支、授权期间的会话变更。

公开参考代码仅做静态阅读。Windows 的合成检查没有执行第三方插件，没有运行 Swift、WebKit 或设备图库。后续需在设备上分别用手动页和常驻页确认图片预览、拒绝、保存、关局重开与切换角色后的表现。
