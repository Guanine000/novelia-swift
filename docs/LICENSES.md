# 许可与第三方软件

[← 返回 README](../README.md) · [功能说明](FEATURES.md) · [WebDAV 同步](WEBDAV.md) · [本机构建与分发](BUILD.md)

## 本项目许可

本仓库中由项目维护者拥有授权权利的 App 源代码和项目文档采用 **GNU GPL-3.0-only**（SPDX：`GPL-3.0-only`），完整条款见根目录 [LICENSE](../LICENSE)。本 iOS 项目是参考 [GPL-3.0-only 安卓客户端](https://github.com/nobYoQ/novelia) 制作的 Swift 移植版本，包含平台适配和后续修改；上游版权声明 `Copyright (C) 2026 Novelia Android contributors.` 予以保留。本 iOS 移植及新增部分版权声明为 `Copyright (C) 2026 Novelia iOS contributors.`，修改版本日期为 2026-12-20。

WebDAV 强版本读取、坚果云条件头兼容和首次创建流程参考并以 Swift 适配自安卓端 `WebDavClient.kt`，固定来源提交为 [44be26d](https://github.com/nobYoQ/novelia/blob/44be26d51e2a38e98aea74dc31aca1bb0a0261fe/app/src/main/java/cc/novelia/app/data/webdav/WebDavClient.kt)。保留上述安卓贡献者版权和 GPL-3.0-only 许可；适配部分见本仓库 `WebDAVRemote.swift`。未引入 Anx Reader、Joplin 或 restic 的代码与依赖。

第三方组件、YueduCoreText、用户导入字体、Novelia 网站内容、小说与用户内容仍分别适用其自身许可证或权利声明，不被本仓库的 GPL 声明替代或重新授权。完整第三方清单、许可文本和 YueduCoreText 对应源码见下方清单及最新 Release 附件。主目标 `Novelia` 链接 YueduCoreText（MPL-2.0）与 libmobi（LGPL-3.0-or-later）；iOS 15 的 `NoveliaLegacy` 不链接 YueduCoreText（开源许可页不将其列为本二进制组件），同样链接 libmobi 与 NoveliaECH；Readium 仍为 BSD-3-Clause。默认书本图标由维护者使用 GPT 生成并提供，随本项目源码和 IPA 分发；其他非代码资源仍以其各自权利状态为准。

## 第三方软件

App 在“我的 → 开源许可”提供第三方许可原文；仓库的[完整依赖清单](../iOSApp/Resources/ThirdPartyLicenses/INDEX.md)列出 9 个远程 Swift Package 和本地修改版 YueduCoreText 的版本、来源及许可文件，以及 Readium EPUB 阅读器随附的字体与脚本声明。繁体转换使用随包派生的 OpenCC 词组修正表（Apache-2.0，`ver.1.4.2`），只包含需要修正的词条并统一异体字，属于 OpenCC 词典的修改版本，未包含 OpenCC 代码；许可原文见清单中的 `OpenCC-LICENSE.txt`。IPA 随附 Zip 内嵌 MiniZip / Info-ZIP 的独立版权与完整许可，以及这些原始许可文本、YueduCoreText 的 MPL-2.0 许可和包含 Unicode License v3 的 NOTICE。YueduCoreText 基于上游 0.55.3 [精确锁定的提交](https://github.com/CHANG-JUI-LIN/YueduCoreText/tree/48b8e660e413ca83f8c89157899ef11c7882b2c4)做了 iOS 15 兼容与排版取消锁修改（详见 [`Vendor/YueduCoreText/README.md`](../Vendor/YueduCoreText/README.md)），修改后的 MPL-2.0 源码保存在 [`Vendor/YueduCoreText/`](../Vendor/YueduCoreText/) 并随项目对应源码归档提供。ruby注音转换在宿主阅读器中使用现有SwiftSoup（MIT）解析并改写为「底文（读音）」文本，不修改原书或Yuedu依赖。用户自行导入的字体保存在本机 App 文档目录，不随本项目 IPA 分发；字体文件仍受其自身许可约束。

阅读器依赖的版本、用途与代码分类见[阅读器依赖](../iOSApp/Features/Reader/EPUBReader/DEPENDENCIES.md)。

两目标的服务配置备份使用 [Argon2 官方参考实现 20190702](https://github.com/P-H-C/phc-winner-argon2/releases/tag/20190702) 派生密钥。按 CC0-1.0 使用，见[源码说明](../Vendor/BackupCrypto/README.md)和[许可原文](../iOSApp/Resources/ThirdPartyLicenses/Argon2-LICENSE.txt)。

**libmobi：** AZW3／MOBI 导入使用 [libmobi](https://github.com/bfabiszewski/libmobi) 0.12（LGPL-3.0-or-later）。其 C 源码位于 [`Vendor/CLibMobi/`](../Vendor/CLibMobi/README.md)，作为本地 Swift 包编译并静态链接，未修改上游源码，未收录 DRM 处理代码；许可原文随 App 提供（[libmobi-LICENSE.txt](../iOSApp/Resources/ThirdPartyLicenses/libmobi-LICENSE.txt)）。Kindle 导入测试样本取自 libmobi 自带的自生成样本，来源见 [`Tests/NoveliaKindleTests/Fixtures/README.md`](../Tests/NoveliaKindleTests/Fixtures/README.md)。

**NoveliaECH：** App 内的「关于、许可与诊断 → 开源许可 → 附加声明」直接显示安卓移植来源，并提供上游对应提交的源码链接。原站 ECH（Encrypted Client Hello）与 DoH 传输库复用自 Novelia 安卓端 `native/ech`（提交 `fa93eef2508cfc9830db76842c8db82af6908e68`，GPL-3.0-only），内部使用 Go 运行时与标准库（BSD-3-Clause）、`github.com/inqadh/jissr-bypass` v0.1.1（Apache-2.0）修改版与 `golang.org/x/*`（BSD-3-Clause）。完整 Go 源码位于 [`Vendor/NoveliaECH/`](../Vendor/NoveliaECH/README.md)，通过 `scripts/build_ech_xcframework.sh` 编译为本地 Swift 包 `NoveliaECH.xcframework`，同时链接进 `Novelia` 与 `NoveliaLegacy`；许可全文随 App 提供（[ECH-native.txt](../iOSApp/Resources/ThirdPartyLicenses/ECH-native.txt)）。

**TXT 分章参考：** [Qingdu Reader](https://github.com/zengchen666/qingdu-reader) 使用 Apache License 2.0。本项目仅参考其公开说明中的设计思路，分章识别器为独立 Swift 实现；没有复制、修改或随包分发 Qingdu Reader 的源代码、二进制或资源。Apache-2.0 原文见 [Qingdu Reader LICENSE](https://github.com/zengchen666/qingdu-reader/blob/main/LICENSE)。

## 对应源码与发布核对

当前构建的项目源码归档包含 `Vendor/YueduCoreText` 修改版、上游版本说明、测试及许可材料。历史版本请查阅对应 Release 的源码和依赖归档。分发 IPA 时应同时提供同一版本的完整对应源码与第三方许可材料。构建流程使用 [`scripts/verify_third_party_notices.py`](../scripts/verify_third_party_notices.py) 核对锁定依赖、许可清单和原始文件，并检查许可资源是否进入 IPA。发布前还需运行 `python3 scripts/verify_release_privacy.py <IPA路径>`，检查包内是否包含开发者主目录路径或常见凭据特征。

登录网页适配依据官网 [auto-novel/auto-novel](https://github.com/auto-novel/auto-novel/tree/52d84e55ed5d66982a282f1f18d28ff2261d9b76) 与认证组件 [auto-novel/web-kit](https://github.com/auto-novel/web-kit/tree/9c479ae742335830fc4383f1fdb451809a4d56d0) 的公开行为和接口核对（2026-10-27，GNU GPL v3）；未复制其实现或引入运行时依赖。

## Edge TTS 协议适配

`Sources/NoveliaIOSCore/Infrastructure/API/EdgeSpeechToken.swift` 与 `EdgeSpeechClient.swift` 参考并移植 [rany2/edge-tts](https://github.com/rany2/edge-tts/tree/bd44c1d1aaebdc1db7f47456ee12431b42ec7cac) 的时间令牌与消费端 WebSocket 协议；上游相关部分为 **LGPL-3.0-only**（MIT 仅适用于未采用的 srt_composer.py）。保留 rany 的版权、固定提交与 Swift 修改日期见文件头（客户端更新至 2026-11-05），完整上游许可见 [edge-tts-LICENSE.txt](../iOSApp/Resources/ThirdPartyLicenses/edge-tts-LICENSE.txt)。这两个改编文件保留 LGPL-3.0-only 标识，与其余 GPL-3.0-only App 组合使用；没有引入 Python 运行时或新 Swift Package，也没有修改远端上游。分发时须提供本仓库完整对应源码和构建材料，使修改后的协议组件与 App 可重新构建；不得遗漏这两个文件与许可材料。本次协议支持不代表获得微软服务或小说内容的额外授权。 音色目录请求与地区音色名称转换同样参考该提交的 `voices.py`、`data_classes.py`，保留既有 LGPL-3.0-only 归属与源码声明。
