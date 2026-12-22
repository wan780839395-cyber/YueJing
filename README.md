# 阅境（YueJing）

> **iPhone 原生离线电子书阅读器 × AI 原著沙盒互动剧场**
>
> 最低系统要求：**iOS 16.6+** · 技术栈：**Swift 6.0 / SwiftUI / UIKit / CoreText / GRDB** · 协议：**MIT**

**阅境** 是一款完全端侧运行、自带模型密钥（BYOK）的 iPhone 原生阅读与互动叙事应用。你可以把它当作一款干净省电的本地 **TXT / EPUB 精排阅读器** 独立使用，也可以随时推开书页，带着原著世界观、角色卡或自由设定进入 **AI 故事剧场**，亲身改写剧情走向。

---

## 核心特性

### 1. 本地离线精排阅读（TXT & EPUB）
- **大文件原生解码与分页**：支持 UTF-8 / UTF-16 / GB18030 / GBK 自动编码识别、按需分块派生存储与 CoreText 原生分页，长篇大部头流畅打开。
- **EPUB 2/3 兼容**：支持保留作者样式或阅读器精排模式、内置有界 WOFF2/Brotli 字体解码、按书导入自定义正文字体。
- **完整阅读工具**：目录跳转、书内全文搜索、精准文字锚点书签、自动阅读（滚屏/翻页）与系统听书（支持锁屏续读）。

### 2. AI 原著沙盒剧场（通用世界观自适应）
- **原著沙盒引擎**：从你本地导入的 TXT / EPUB 实时按需召回原著片段（支持两跳关联实体检索与动态原著风向窗），让原著人物与暗线自然参与你的平行故事，拒绝机械照搬或无脑剧透。
- **立体人物与动态世界**：自动维护在场人物档案、六维属性/特质/随身物、好感与记忆补记；支持单幕重抽、多候选版本切换、历史幕分叉与时间线图谱。
- **理性命运因果**：可选开启命运因果推演，结合当前局势、角色属性与特质，打破单调直线爽文，带来合乎逻辑的转折与奇遇。
- **电影分镜导演与生图**：支持自带兼容生图接口（OpenAI `/v1/images/edits` 与 `/v1/images/generations`），自动生成角色定妆照并保持跨幕视觉一致性；支持多画风与备用模型路由自动切换。

### 3. 开放兼容的酒馆生态（BYOK）
- **本地兼容导入**：支持导入常见 JSON / PNG 角色卡、世界书（Lorebook）、对话预设、正则脚本、快捷动作与前端交互卡片。
- **模式严格隔离**：纯酒馆模式完整尊重原版预设顺序与参数；阅境增强功能（原著沙盒、命运因果、人物档案、导演生图）均可按需独立开关。
- **完全自带密钥（BYOK）**：支持 OpenAI 兼容接口、Google Gemini 原生协议及局域网本地反代；支持主对话、摘要任务、生图模型分路配置与多级备用路由。

---

## 安装指南（iPhone · iOS 16.6+）

阅境不依赖任何商业付费后端，当前通过开源自构建或未签名 `arm64` IPA 分发，你可以按自己的设备环境任选以下任一方式安装：

### 方式一：TrollStore（巨魔商店，永久免签）
1. 获取最新版的 `YueJing-x.y.z.ipa`（自行通过 Xcode / GitHub Actions 编译或从发布页下载）。
2. 在 iPhone 上用 **TrollStore** 打开该 `.ipa` 文件即可永久安装，无需 7 天续签。

### 方式二：SideStore / AltStore（免费 Apple ID，推荐普通 iPhone 用户）
1. 在电脑上首次为 iPhone 安装免费开源的 [SideStore](https://sidestore.io/) 或 [AltStore](https://altstore.io/)。
2. 将 `YueJing-x.y.z.ipa` 传到 iPhone「文件」App 中。
3. 打开 SideStore / AltStore → 点击左上角 `+` 选择该 `.ipa` 即可使用免费 Apple ID 签名安装（SideStore 后续可在手机 Wi-Fi 环境下自动续签，无需再连电脑）。

### 方式三：Sideloadly / 个人证书工具
- 使用 **Sideloadly**（Mac/Windows）或个人签名工具导入未签名 `YueJing-x.y.z.ipa` 签名安装即可。

### 方式四：Xcode 源码自行编译
本仓库使用 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 管理工程，[`project.yml`](project.yml) 为唯一工程定义（推荐 Xcode 16.4 / Swift 6.0）：

```bash
xcodegen generate
open YueJing.xcodeproj
```

在 Xcode 中选择你自己的 Signing Team 后即可真机编译运行。

---

## 隐私与安全声明

- **100% 本地优先**：你的本地电子书、阅读进度、故事存档、角色档案、世界书、生成图片与 API Key 均仅保存在你自己的设备本地，本软件**无任何自有服务器、无账号体系、无行为统计与遥测上报**。
- **网络请求完全透明**：仅当你主动配置并触发远程模型、生图接口或手动导入远端扩展链接时，应用才会直接向你填写的目标地址发起请求。

---

## 免责声明与开源许可

- **独立项目声明**：阅境（YueJing）为独立开源项目，与 **SillyTavern** 及任何第三方预设、角色卡、插件作者均无从属、合作或官方背书关系。
- **内容自负原则**：本软件不内置任何受版权保护的电子书、第三方预设或模型接口服务；所有导入的书源、角色卡、提示词及第三方 API 生成内容均由使用者自行提供并承担相应合规责任。
- **开源许可**：本项目主代码采用 **[MIT License](LICENSE)** 开源；内置的第三方开源组件（GRDB.swift、ZIPFoundation、Google WOFF2、Google Brotli 及离线网页运行库，含 SIL OFL 1.1 协议字体）保留其原有开源协议，详见 **[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)**。

---

## 文档导航

- [产品宪章](docs/PRODUCT_CHARTER.md)
- [产品决策记录](docs/PRODUCT_DECISIONS.md)
- [开发与验证规范](docs/DEVELOPMENT.md)
- [当前版本与路线图](docs/CURRENT_STATUS.md)
