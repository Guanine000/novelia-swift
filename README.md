<div align="center">

<img src="Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="112" alt="Novelia iOS 图标">

# Novelia iOS

> 当前源码的主目标支持 iOS 15 起的系统。iOS 15、16 使用 Readium 分页，iOS 17 起支持选择分页引擎。安装说明和下载链接仍对应正式双版本。

[轻小说机翻机器人](https://n.novelia.cc/)的第三方 iPhone / iPad 客户端

在 iPhone 和 iPad 上浏览、下载和阅读 Novelia 网络小说与文库

[![iOS 17+](https://img.shields.io/badge/iOS-17%2B-000000?logo=apple&logoColor=white)](#下载与安装)
[![iOS 15 Readium](https://img.shields.io/badge/iOS%2015-Readium-555555?logo=apple&logoColor=white)](#下载与安装)
[![SwiftUI](https://img.shields.io/badge/SwiftUI-F05138?logo=swift&logoColor=white)](DEVELOPMENT.md)
[![License: GPL-3.0-only](https://img.shields.io/badge/license-GPL--3.0--only-blue)](LICENSE)
[![Latest release](https://img.shields.io/github/v/release/Guanine000/novelia-swift?label=release)](https://github.com/Guanine000/novelia-swift/releases/latest)

[下载最新版](https://github.com/Guanine000/novelia-swift/releases/latest) · [功能说明](docs/FEATURES.md) · [WebDAV 同步](docs/WEBDAV.md) · [本机构建](docs/BUILD.md) · [开发文档](DEVELOPMENT.md)

</div>

---

## 亮点

| 功能 | 说明 |
| --- | --- |
| 📚 **统一书库** | 支持 iPad 分屏拖入，按批处理；导入的 TXT／EPUB（AZW3／MOBI 转换为 EPUB 后导入）与下载的书籍集中管理，下载队列支持调整顺序、暂停调度、重启恢复、批量重试与文库 EPUB 暂存和批量入库，支持全部／未分组／系列浏览、五态阅读状态（可选按进度自动识别与存量整理）、来源筛选、搜索排序、书架更新检查、网络小说 EPUB／TXT 更新后续读、批量操作（含压缩后分享）与继续阅读；文库和导入书籍可编辑书名、作者、简介与封面，阅读时可生成完读卡 |
| 🧰 **EPUB 工具箱** | 导入与首次下载可在入库前轻量体检和修复；支持批量处理、浏览内部资源及预览图片或源码 |
| ✂️ **TXT 分章调整** | 在 TXT 阅读菜单中选字新建章节、删除章节并入上一章，支持撤销与同步，原文件保留 |
| 📖 **原生分页阅读** | YueduCoreText 单页／双页、横排／竖排（含可选竖排排版优化）、跟手平移／仿真翻页与多字选取，支持原生注音、着重号及有限表格，提供书签、多样式标注与自定义颜色收藏、摘录笔记、自动草稿与重叠保护、自定义热区与书内搜索；可选 Readium 引擎，两种引擎均可选仿真翻页，Readium 优先呈现正文并准备翻页方向，再补齐相邻页，准备期间保留正文交互和翻页请求。iOS 15 安装包没有原生分页，固定使用 Readium |
| 👤 **跨卷人物词条** | 确认卷序后按当前章过滤人物和别名；选择本书或系列，按阅读进度自动建档与增量更新，支持对话式进度、分章保存、离页继续、可暂停按需细节补充、角色图片、跨设备续扫、待核实资料与可跳转出处 |
| ✨ **AI 前情回顾** | 本地书籍久未阅读后询问，按当前章之前的正文生成回顾并核对出处，支持选词上下文解释与连续追问；自配 Chat Completions、Responses 或 Anthropic Messages，密钥安全保存在本机 |
| ⏳ **剩余阅读时间** | 本地 EPUB／TXT 可按学习到的默读速度或手动速度估算本章、本卷剩余时间；计算和速度数据留在本机 |
| 🔊 **朗读** | 本地系统／Readium TTS、可选 Edge 在线语音，书内切换引擎、选句起播与高亮、独立音量音高、动态音色与试听、底部听书条与跨页迷你条、可选预合成及锁屏定时 |
| 📗 **网络小说书架** | [本机分组、置顶与自定义封面](docs/FEATURES.md#书库)，组合筛选收藏、历史与缓存，左右滑动最近阅读卡片回到本机章内位置；[作品主页](docs/FEATURES.md#发现与作品)可直接续读、查看译源或选择文库分卷 |
| 🌐 **在线章节** | 原文、译文或逐段双语阅读，滚动与分页模式随时切换，支持智能预缓存、离线章节检查、补全、修复和按需更新 |
| 🔍 **发现与社区** | [网络小说与文库搜索](docs/FEATURES.md#发现与作品)（含搜索历史）、热度榜、标签筛选与屏蔽；云端阅读历史可暂停上报，论坛、评论与收藏共用一个账号，可选官网网页登录或原生登录 |
| ☁️ **同步与备份** | 手动或自动 WebDAV 同步书籍、书签、摘录、书库信息、增量阅读进度、TXT 调整、标签、阅读背景、字体和阅读时长，支持[本地整库备份与恢复](docs/FEATURES.md#本地整库迁移)；其他设备的书按需下载；网络小说更新时沿用已确认的下载设置（旧记录缺失时先选择），本地承接已确认章节，在书库更多菜单核对后可跨 EPUB 版本同步进度与书签，多设备按时间合并 |
| 🎨 **个性化** | 底栏直达目录、书签、朗读和设置。目录可折叠、筛选和定位当前章，选错章节可一键回到原位。阅读外观可选浅色、深色或跟随系统，支持单书样式、文字替换与自定义背景 |
| 📊 **阅读统计** | 今日／本周／累计时长、阅读热力图、年度已读书单、7／30 天趋势、逐书与分设备记录，默认关闭 |

逐项说明见[功能说明](docs/FEATURES.md)。

书签添加或删除会先保存到本机，保存失败时提示重试；开启自动同步后，书签改动也会触发延迟同步。同步期间的新修改会保留为待同步内容，详细行为见 [WebDAV 同步](docs/WEBDAV.md#自动同步)。

## 下载与安装

[下载最新正式版](https://github.com/Guanine000/novelia-swift/releases/latest) · [查看预发布测试版与发行记录](https://github.com/Guanine000/novelia-swift/releases)

### 通过软件源安装与更新正式版（SideStore / AltStore 等）

[一键添加到 SideStore](sidestore://source?url=https://raw.githubusercontent.com/Guanine000/novelia-swift/main/sidestore-source.json)，或在 SideStore、AltStore 及其他兼容 AltStore v2 软件源格式的工具中手动添加：

```text
https://raw.githubusercontent.com/Guanine000/novelia-swift/main/sidestore-source.json
```

源内包含 `Novelia`（iOS 17+，`cc.novelia.ios.port`）与 `Novelia 15`（iOS 15／16，`cc.novelia.ios.port.ios15`）两个正式版条目。添加一次后，后续正式版发布时可直接在对应工具中检查更新并覆盖安装；签名方式与续签机制（如免费 Apple ID 的 7 天刷新）仍由所用工具自行处理。

> [!IMPORTANT]
> Release 附件是**未签名 IPA**，安装到常规真机前需要自行签名。双安装包分别为：`Novelia` 面向 **iOS 17**，默认使用 YueduCoreText 原生分页；文件名含 `ios15` 的 `NoveliaLegacy`（bundle id `cc.novelia.ios.port.ios15`，主屏幕名称为 Novelia 15）面向 **iOS 15**，分页固定为 Readium，不能切回原生分页，同样支持 AZW3／MOBI 导入。
>
> **iOS 15 Legacy 版还没有在真实 iOS 15／16 上运行验证。** 已通过编译与自动化检查，但旧系统实际运行和真实书籍完整回归仍待验证。

想从源码运行，请用 Xcode 打开 `NoveliaIOS.xcodeproj`。iOS 15 及以上选择 `Novelia` scheme。仅需 Readium 的对照构建选择 `NoveliaLegacy`。测试、手动 Actions 验证和本地分发流程见[本机构建与分发](docs/BUILD.md)。

参与开发前请阅读[开发文档](DEVELOPMENT.md)，了解模块职责、服务与本地状态的依赖注入、文件读写及数据兼容约定；发布流程包含架构依赖与[书库文件事务](DEVELOPMENT.md#书库文件与统计实现)故障检查；性能测量方法见[性能基线与故障验收](docs/PERFORMANCE.md)。

iPad 书库与发现页支持系统双栏浏览，窄窗口收为单列；进入阅读时覆盖整个窗口，返回后保留浏览选择和筛选。发现卡片、详情与阅读面板按可用宽度布局，窄侧栏批量操作采用两列。真实分屏拖拽、旧系统与真机完整验收仍在进行。 iPad 外接键盘支持页面搜索、选书、阅读翻页、目录和设置，指针悬停提供操作反馈。

## 已知限制

- iOS 17 安装包默认使用原生分页，Readium 作为可选 WebKit 引擎（默认关闭，不支持竖排分页）。iOS 15 安装包固定使用 Readium。
- EPUB 排版、翻页、注脚等交互仍需在更多真机和真实书籍上验证。
- 网络小说整本下载提供 EPUB／TXT，文库分卷下载提供 EPUB。
- WebDAV 要求 HTTPS；自动同步默认关闭且受 iOS 后台运行时间限制，建议以手动同步为主；只删除本机时保留云端副本。
- 从云端删除书籍时一并删除不再被引用的云端文件；若另一台设备恰在同时同步同一内容，该文件可能缺失，在仍有副本的设备上手动同步即可补传，见 [WebDAV 说明](docs/WEBDAV.md#从云端删除)。

完整列表见[功能说明 → 已知限制](docs/FEATURES.md#已知限制)与 [WebDAV → 已知限制](docs/WEBDAV.md#已知限制)；多台设备版本不同时见 [WebDAV → 与旧版本混用](docs/WEBDAV.md#与旧版本混用)。

[账号登录](docs/FEATURES.md#账号与收藏)支持原生表单和官网网页登录，登录成功后分别建立小说与论坛会话，退出时一并清除。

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

普通问题请通过 [Issues](https://github.com/Guanine000/novelia-swift/issues) 提交，可附上 App 重开后导出的[诊断日志](docs/FEATURES.md#诊断)。公开反馈前请移除账号、令牌、WebDAV 凭据、私人书籍和个人信息。安全漏洞请通过[私密安全报告](https://github.com/Guanine000/novelia-swift/security/advisories/new)提交。
