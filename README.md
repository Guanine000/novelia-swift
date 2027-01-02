<div align="center">

<img src="Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="112" alt="Novelia iOS 图标">

# Novelia iOS

[轻小说机翻机器人](https://n.novelia.cc/)的第三方 iPhone / iPad 客户端

在 iPhone 和 iPad 上浏览、下载和阅读 Novelia 网络小说与文库

[![iOS 17+](https://img.shields.io/badge/iOS-17%2B-000000?logo=apple&logoColor=white)](#下载与安装)
[![iOS 15 Readium](https://img.shields.io/badge/iOS%2015-Readium-555555?logo=apple&logoColor=white)](#下载与安装)
[![SwiftUI](https://img.shields.io/badge/SwiftUI-F05138?logo=swift&logoColor=white)](DEVELOPMENT.md)
[![License: GPL-3.0-only](https://img.shields.io/badge/license-GPL--3.0--only-blue)](LICENSE)
[![Latest release](https://img.shields.io/github/v/release/Guanine000/novelia-swift?label=release)](https://github.com/Guanine000/novelia-swift/releases/latest)

[下载最新版](https://github.com/Guanine000/novelia-swift/releases/latest) · [安装方法](#下载与安装) · [功能说明](docs/FEATURES.md) · [WebDAV 同步](docs/WEBDAV.md) · [本机构建](docs/BUILD.md) · [开发文档](DEVELOPMENT.md)

</div>

---

本项目是第三方客户端，不是 Novelia 网站的官方应用。

## 亮点

点功能名称可查看对应的详细说明。

| 功能 | 说明 |
| --- | --- |
| 🔍 **[发现与社区](docs/FEATURES.md#发现与作品)** | 搜索网络小说与文库（含搜索历史），按文库分级找书，浏览热度榜，按标签筛选或屏蔽；论坛、评论与收藏共用一个账号 |
| 🌐 **[在线章节](docs/FEATURES.md#在线章节)** | 原文、译文或逐段双语阅读，支持自动滚动和定时翻页；支持智能预缓存和离线章节检查、补全、修复 |
| 📚 **[书库与书架](docs/FEATURES.md#书库)** | 下载的书与导入的 TXT／EPUB 集中管理（AZW3／MOBI 转换为 EPUB 后导入），支持系列、五态阅读状态、搜索排序、批量操作、更新检查与可重启恢复的下载队列；网络小说书架集中查看收藏、历史与已缓存作品，支持本机分组、置顶与自定义封面，续读卡片回到本机章内位置 |
| 🧰 **[EPUB 工具箱](docs/FEATURES.md#epub-工具箱)** | 导入与首次下载时可在入库前轻量体检和修复；支持批量处理、浏览内部资源及预览图片或源码 |
| ✂️ **[TXT 分章调整](docs/FEATURES.md#txt-导入与阅读)** | 在阅读菜单中选字新建章节、删除章节并入上一章，支持撤销与同步，原文件保留 |
| 🎛️ **[阅读工具栏](docs/FEATURES.md#自定义阅读工具栏)** | 点书名查看书籍信息，右上角直达书内搜索，底栏自选 3～4 个常用操作 |
| 📖 **[原生分页阅读](docs/FEATURES.md#epub-阅读)** | YueduCoreText 提供单页／双页、横排／竖排、跟手平移或仿真翻页，支持原生注音、着重号及有限表格；也可切换到 Readium 引擎。iOS 15 安装包固定使用 Readium |
| 🔖 **[书签、标注与笔记](docs/FEATURES.md#摘录与笔记)** | 在线段落书签、TXT 滚动标注、多样式标注（可自定义并收藏颜色）、章节与整书笔记、[笔记中心](docs/FEATURES.md#跨书笔记中心)跨书搜索、标签整理、随机回顾、[回收站与批量恢复](docs/FEATURES.md#笔记回收站)与 Markdown 批量导出，笔记自动草稿、书内搜索与阅读位置前进 / 后退 |
| 🔊 **[朗读](docs/FEATURES.md#朗读)** | 本地系统／Readium TTS 与可选的 Edge 在线语音；支持选句起播与高亮、音色试听、听书条、定时停止和锁屏控制 |
| ✨ **[AI 阅读辅助](docs/FEATURES.md#ai-阅读辅助)** | [书内问答与原文引用](docs/FEATURES.md#书内问答与原文引用)、[章节摘要与故事时间线](docs/FEATURES.md#章节摘要与故事时间线)、[AI 前情回顾](docs/FEATURES.md#ai-前情回顾)（含故事梗概与多卷回顾上一卷）、[跨卷人物词条](docs/FEATURES.md#跨卷人物词条)、[人物关系图谱](docs/FEATURES.md#人物关系图谱)、[世界观词条](docs/FEATURES.md#世界观词条)与[选字 AI 解析](docs/FEATURES.md#选字-ai-解析)；严格按已读进度防剧透，自配 OpenAI 兼容或 Anthropic 接口，密钥默认保存在本机 |
| ⏳ **[剩余阅读时间](docs/FEATURES.md#本地剩余阅读时间)** | 本地 EPUB／TXT 可按学习到的默读速度或手动速度估算本章、本卷剩余时间；计算和速度数据留在本机 |
| ☁️ **[同步与备份](docs/WEBDAV.md)** | 通过 WebDAV 手动或自动同步书籍、阅读进度、书签、摘录、标签、阅读背景、字体和阅读时长，其他设备的书按需下载；[本地整库备份与恢复](docs/FEATURES.md#本地整库迁移)可携带未到期的回收站快照，也可在独立文件夹按项备份、保留历史版本和选择恢复内容，另可加密备份 WebDAV 与 AI 配置 |
| 🎨 **[个性化](docs/FEATURES.md#阅读样式与阅读背景)** | 阅读外观可选浅色、深色或跟随系统，支持单书样式、文字替换、自定义背景与自定义热区；目录可折叠、筛选和定位当前章 |
| 📊 **[阅读统计](docs/FEATURES.md#阅读时长统计)** | 今日／本周／累计时长、阅读热力图、年度已读书单与 7／30 天趋势，可按书和设备查看；默认关闭 |
| 📱 **[iPad 适配](docs/FEATURES.md#ipad-与窗口布局)** | 书库与发现页支持双栏浏览，窄窗口收为单列；外接键盘可搜索、选书和翻页，指针悬停有操作反馈 |

全部功能见[功能说明](docs/FEATURES.md)。

## 下载与安装

### 选择版本

正式版提供两个安装包，按设备系统选择：

| 版本 | 适用系统 | Release 中的文件名 | 分页引擎 |
| --- | --- | --- | --- |
| **Novelia** | iOS 17 及以上 | `novelia-<版本>-build<构建号>-unsigned.ipa` | 默认 YueduCoreText 原生分页，可选 Readium |
| **Novelia 15** | iOS 15、16 | `novelia-<版本>-build<构建号>-ios15-unsigned.ipa` | 固定 Readium，不能切回原生分页 |

两个版本都支持 AZW3／MOBI 导入。它们的应用标识不同（`cc.novelia.ios.port` 与 `cc.novelia.ios.port.ios15`），数据各自独立；换用另一个版本时，可用[本地整库备份与恢复](docs/FEATURES.md#本地整库迁移)迁移书籍和阅读数据。Novelia 15 与标准版的差异见[功能说明 → iOS 15 版本](docs/FEATURES.md#ios-15-版本)。

> [!WARNING]
> **Novelia 15 还没有在真实 iOS 15／16 上运行验证。** 已通过编译与自动化检查，但旧系统实际运行和真实书籍完整回归仍待验证。

### 方式一：通过软件源安装与更新

适用于 SideStore、AltStore 及其他兼容 AltStore v2 软件源格式的工具。

1. 在 SideStore、AltStore 等工具中手动添加下面的软件源地址：

   ```text
   https://raw.githubusercontent.com/Guanine000/novelia-swift/main/sidestore-source.json
   ```

2. 在源中按系统选择 `Novelia` 或 `Novelia 15` 安装。

软件源只包含正式版。添加一次后，后续正式版发布时可直接在工具中检查更新并覆盖安装；签名方式与续签机制（如免费 Apple ID 的 7 天刷新）由所用工具自行处理。

### 方式二：手动下载 IPA

1. 打开[最新正式版](https://github.com/Guanine000/novelia-swift/releases/latest)，按上表下载对应的 IPA。其余附件是对应源码、依赖源码与校验文件，安装时不需要。
2. 用自己的签名工具签名后安装到设备。

> [!IMPORTANT]
> Release 附件是**未签名 IPA**，安装到常规真机前需要自行签名。

预发布测试版与历史版本见[发行记录](https://github.com/Guanine000/novelia-swift/releases)。

### 更新

App 启动时可自动检查新的正式版并给出提示，也可在“我的 → 版本”手动检查或关闭自动检查，见[版本检查](docs/FEATURES.md#版本检查)。

### 开始使用

- **认识界面**：底部为“书库 · 发现 · 社区 · 我的”四项，见[导航](docs/FEATURES.md#导航)。
- **找书**：在“发现”顶部切换网络小说与文库，见[发现与作品](docs/FEATURES.md#发现与作品)。
- **导入本地书籍**：在书库右上角从“文件”导入 EPUB、TXT、AZW3 和 MOBI，也可从其他 App 的分享面板或“打开方式”送入，见[本地书籍导入](docs/FEATURES.md#本地书籍导入)。
- **登录账号**：支持原生表单和官网网页登录，登录成功后分别建立小说与论坛会话，退出时一并清除，见[账号与收藏](docs/FEATURES.md#账号与收藏)。
- **多设备同步**：在“我的 → WebDAV 同步”填写服务器信息，见 [WebDAV 同步](docs/WEBDAV.md)。

### 从源码运行

用 Xcode 打开 `NoveliaIOS.xcodeproj`，选择 `Novelia` scheme；仅需 Readium 的对照构建选择 `NoveliaLegacy`。当前源码的 `Novelia` 主目标已支持 iOS 15 起的系统（iOS 15、16 使用 Readium 分页，iOS 17 起支持选择分页引擎），上面的安装说明和下载链接仍对应已发布的双版本。

测试、手动 Actions 验证和本地分发流程见[本机构建与分发](docs/BUILD.md)。参与开发前请阅读[开发文档](DEVELOPMENT.md)，了解模块职责、服务与本地状态的依赖注入、文件读写及数据兼容约定；发布流程包含架构依赖与[书库文件事务](DEVELOPMENT.md#书库文件与统计实现)故障检查，性能测量方法见[性能基线与故障验收](docs/PERFORMANCE.md)。

## 已知限制

- iOS 17 安装包默认使用原生分页，Readium 作为可选 WebKit 引擎（默认关闭，不支持竖排分页）。iOS 15 安装包固定使用 Readium。
- EPUB 排版、翻页、注脚等交互仍需在更多真机和真实书籍上验证。
- 网络小说整本下载提供 EPUB／TXT，文库分卷下载提供 EPUB。
- WebDAV 要求 HTTPS；自动同步默认关闭且受 iOS 后台运行时间限制，建议以手动同步为主；只删除本机时保留云端副本。
- 从云端删除书籍时一并删除不再被引用的云端文件；若另一台设备恰在同时同步同一内容，该文件可能缺失，在仍有副本的设备上手动同步即可补传，见 [WebDAV 说明](docs/WEBDAV.md#从云端删除)。
- iPad 的真实分屏拖拽、外接键盘与指针，以及旧系统上的表现尚未完成真机完整验收。

完整列表见[功能说明 → 已知限制](docs/FEATURES.md#已知限制)与 [WebDAV → 已知限制](docs/WEBDAV.md#已知限制)；多台设备版本不同时见 [WebDAV → 与旧版本混用](docs/WEBDAV.md#与旧版本混用)。

## 致谢

- 产品功能参考 [nobYoQ/novelia](https://github.com/nobYoQ/novelia)（GPL-3.0-only 安卓客户端）。[NoveliaECH 原生传输库](Vendor/NoveliaECH/README.md)移植自该项目的 `native/ech`。
- Novelia 网站与 API 来自 [AutoNovel](https://github.com/auto-novel/auto-novel)。
- 阅读引擎：[YueduCoreText](https://github.com/CHANG-JUI-LIN/YueduCoreText)（MPL-2.0，[本地兼容修改版](Vendor/YueduCoreText/README.md)）、[Readium swift-toolkit](https://github.com/readium/swift-toolkit)（BSD-3-Clause）。
- TXT 分章设计参考 [Qingdu Reader](https://github.com/zengchen666/qingdu-reader)（Apache-2.0），本项目为独立 Swift 实现。

这些项目及网站内容分别适用各自的权利与许可条件。

## 许可

本仓库中由项目维护者拥有授权权利的 App 源代码和项目文档采用 **GNU GPL-3.0-only**（SPDX：`GPL-3.0-only`），完整条款见根目录 [LICENSE](LICENSE)。上游版权声明 `Copyright (C) 2026 Novelia Android contributors.` 予以保留；本 iOS 移植及新增部分版权声明为 `Copyright (C) 2026 Novelia iOS contributors.`。

第三方组件、YueduCoreText、用户导入字体、Novelia 网站内容、小说与用户内容仍分别适用其自身许可证或权利声明，不被本仓库的 GPL 声明替代或重新授权。分发 IPA 时应同时提供同一版本的完整对应源码与第三方许可材料。完整说明见[许可与第三方软件](docs/LICENSES.md)。

## 反馈

- **普通问题**：通过 [Issues](https://github.com/Guanine000/novelia-swift/issues) 提交，可附上 App 重开后导出的[诊断日志](docs/FEATURES.md#诊断)。公开反馈前请移除账号、令牌、WebDAV 凭据、私人书籍和个人信息。
- **安全漏洞**：通过[私密安全报告](https://github.com/Guanine000/novelia-swift/security/advisories/new)提交。
