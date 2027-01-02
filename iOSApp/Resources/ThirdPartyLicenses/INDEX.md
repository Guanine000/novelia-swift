# 第三方软件许可

本应用使用以下 Swift Package。远程依赖版本以项目 Package.resolved 为准。YueduCoreText 使用本地修改版，版本栏标示上游基线。下列文件保留各包原始许可声明；YueduCoreText 的 NOTICE 同时包含 Unicode License v3。

| 软件包 | 版本 | 许可证 | 源码 | 许可文件 |
| --- | --- | --- | --- | --- |
| SwiftSoup | 2.13.7 | MIT | https://github.com/scinfu/SwiftSoup | [SwiftSoup-LICENSE.txt](SwiftSoup-LICENSE.txt) |
| YueduCoreText | 0.55.3 | MPL-2.0 | https://github.com/CHANG-JUI-LIN/YueduCoreText | [YueduCoreText-LICENSE.txt](YueduCoreText-LICENSE.txt) |
| ZIPFoundation | 3.0.1 | MIT | https://github.com/readium/ZIPFoundation | [ZIPFoundation-LICENSE.txt](ZIPFoundation-LICENSE.txt) |
| swift-toolkit | 3.11.0 | BSD-3-Clause | https://github.com/readium/swift-toolkit | [swift-toolkit-LICENSE.txt](swift-toolkit-LICENSE.txt) |
| CryptoSwift | 1.10.0 | CryptoSwift License (zlib-style, attribution) | https://github.com/krzyzanowskim/CryptoSwift | [CryptoSwift-LICENSE.txt](CryptoSwift-LICENSE.txt) |
| DifferenceKit | 1.3.0 | Apache-2.0 | https://github.com/ra1028/DifferenceKit | [DifferenceKit-LICENSE.txt](DifferenceKit-LICENSE.txt) |
| Fuzi | 4.0.1 | MIT | https://github.com/readium/Fuzi | [Fuzi-LICENSE.txt](Fuzi-LICENSE.txt) |
| GCDWebServer | 4.0.1 | BSD-3-Clause | https://github.com/readium/GCDWebServer | [GCDWebServer-LICENSE.txt](GCDWebServer-LICENSE.txt) |
| SQLite.swift | 0.16.0 | MIT | https://github.com/stephencelis/SQLite.swift | [SQLite.swift-LICENSE.txt](SQLite.swift-LICENSE.txt) |
| Zip | 2.1.2 | MIT | https://github.com/marmelroy/Zip | [Zip-LICENSE.txt](Zip-LICENSE.txt) |

Zip 内嵌 MiniZip（zlib）与 Info-ZIP 衍生加密代码，独立版权与完整许可见 [Zip-MiniZip-NOTICE.txt](Zip-MiniZip-NOTICE.txt)；Zip 根目录 MIT 不替代这些子组件的许可。

YueduCoreText 另附 [NOTICE](YueduCoreText-NOTICE.txt)。swift-toolkit（Readium）及其后六项为 Readium EPUB 阅读器引入的依赖，均未修改上游源码。

This product includes software developed by the "Marcin Krzyzanowski" (http://krzyzanowskim.com/).（CryptoSwift 许可要求的致谢）

## 简繁转换词表

| 数据 | 版本 | 许可证 | 来源 | 许可文件 |
| --- | --- | --- | --- | --- |
| OpenCC 繁体词组表（派生） | ver.1.4.2 | Apache-2.0 | https://github.com/BYVoid/OpenCC | [OpenCC-LICENSE.txt](OpenCC-LICENSE.txt) |

`Sources/NoveliaIOSCore/Resources/ChineseConversionTable.txt` 由 `scripts/update_chinese_conversion_table.swift` 从上游 `data/dictionary/STPhrases.txt` 与 `TWPhrases.txt` 派生，这是上游词典的修改版本：只保留系统 ICU 需要修正的“一简对多繁”词组和白名单内的台湾常用词，并统一异体字；未修改上游仓库源码，也不包含 OpenCC 的代码或二进制。随包许可文件为 Apache-2.0 官方全文（上游 `LICENSE` 省略了其中的说明性附录）。

## C 库

| 软件 | 版本 | 许可证 | 源码 | 许可文件 |
| --- | --- | --- | --- | --- |
| Argon2 | 20190702 | CC0-1.0 | https://github.com/P-H-C/phc-winner-argon2 | [Argon2-LICENSE.txt](Argon2-LICENSE.txt) |
| libmobi | 0.12 | LGPL-3.0-or-later | https://github.com/bfabiszewski/libmobi | [libmobi-LICENSE.txt](libmobi-LICENSE.txt) |

libmobi 用于导入 AZW3／MOBI 时解析并转换为 EPUB，以源码形式随本项目提供（仓库 `Vendor/CLibMobi/`，对应上游提交 `85dcfe803fc2a21020ddcf15c3eb66b93d388add`），未修改上游源码，未收录其 DRM 处理代码。libmobi 静态链接进 App；本项目完整对应源码随分发提供，可据此替换 libmobi 后重新构建。LGPL-3.0 以 GPL-3.0 为基础，GPL 全文见 [GPL-3.0-only.txt](GPL-3.0-only.txt)。

## Readium 随附的字体与脚本

swift-toolkit 3.11.0 的资源包随 App 分发以下第三方内容：

| 内容 | 许可证 | 许可文件 |
| --- | --- | --- |
| ReadiumCSS 字体 AccessibleDfA | SIL OFL 1.1 | [ReadiumCSS-AccessibleDfA-LICENSE.txt](ReadiumCSS-AccessibleDfA-LICENSE.txt) |
| ReadiumCSS 字体 iA Writer Duospace（IBM Plex） | SIL OFL 1.1 | [ReadiumCSS-iAWriterDuospace-LICENSE.txt](ReadiumCSS-iAWriterDuospace-LICENSE.txt) |
| OpenDyslexic 2.001 | Bitstream Vera License；改动部分 CC BY 3.0 | [OpenDyslexic-LICENSE.txt](OpenDyslexic-LICENSE.txt) |
| 阅读器脚本中打包的 Hypothesis 代码与 92 个 npm 包 | BSD-2-Clause、MIT、Apache-2.0 | [Readium-JavaScript-NOTICES.txt](Readium-JavaScript-NOTICES.txt) |

阅读器脚本是压缩后的打包文件。Release 的依赖源码包包含 swift-toolkit 的脚本源码与 pnpm 锁定文件，以及打包所用全部 npm 包的原始发布包（`swift-toolkit-npm-sources/`，按锁定文件中的 SHA-512 完整性校验）。
依赖源码附件另包含 `npm-preferred-sources/`，提供 @juggle/resize-observer 3.4.0 和 approx-string-match 1.1.0 在 npm 发布包中缺少的 TypeScript 实现、构建配置及精确来源/校验清单。
本应用的 EPUB 原型代码为本项目新写，通过 Swift Package Manager 使用 YueduCoreText 公开 API；本地兼容版更改最低平台、排版取消锁、`LayoutStack` iOS 15 并发队列兼容与测试，详见 Vendor/YueduCoreText/README.md。主目标 Novelia 链接上表中的 YueduCoreText 与 libmobi；iOS 15 的 NoveliaLegacy 不链接 YueduCoreText（其开源许可页不列出 YueduCoreText），同样链接 libmobi 与 NoveliaECH；本目录的许可文本仍随资源复制，供安装包使用。

## YueduCoreText 对应源码

本地修改版基于 YueduCoreText 0.55.3 上游提交 `48b8e660e413ca83f8c89157899ef11c7882b2c4`。本地修改版的 MPL-2.0 源码保存在 Vendor/YueduCoreText/，原版可从 [上游对应提交](https://github.com/CHANG-JUI-LIN/YueduCoreText/tree/48b8e660e413ca83f8c89157899ef11c7882b2c4) 获取；若该链接不可用，请联系本项目维护者取得本次分发对应的源码。许可正文见上方 `YueduCoreText-LICENSE.txt`。

## Novelia 安卓参考实现

WebDAV 强版本读取与坚果云首次创建流程参考并适配自 Novelia 安卓端 `WebDavClient.kt`（提交 `44be26d51e2a38e98aea74dc31aca1bb0a0261fe`，GPL-3.0-only）。Copyright (C) 2026 Novelia Android contributors. Swift 平台适配与修改日期：2026-10-17。源码来源与修改范围见项目 `docs/LICENSES.md`；完整许可见 [GPL-3.0-only.txt](GPL-3.0-only.txt)。

原生 ECH 传输库 `NoveliaECH` 来源于 Novelia 安卓端 `native/ech`（提交 `fa93eef2508cfc9830db76842c8db82af6908e68`，GPL-3.0-only），内部使用 Go 1.27 运行时与标准库（BSD-3-Clause）、`github.com/inqadh/jissr-bypass` v0.1.1（Apache-2.0）修改版及 `golang.org/x/*`（BSD-3-Clause）。完整 Go 源码位于 `Vendor/NoveliaECH/ech/`，可使用 `scripts/build_ech_xcframework.sh` 重建 `NoveliaECH.xcframework`；第三方许可全文见 [ECH-native.txt](ECH-native.txt)。

## 协议移植源码

- **edge-tts（LGPL-3.0-only）**：用于 Edge 消费端 TTS WebSocket 与 v2 时间令牌的 Swift 适配；固定提交 [bd44c1d](https://github.com/rany2/edge-tts/tree/bd44c1d1aaebdc1db7f47456ee12431b42ec7cac)，Copyright (c) 2025- rany <rany@riseup.net>；Swift 修改 Copyright (C) 2026 Novelia iOS contributors，2026-11-04。保留原始 [完整许可证](edge-tts-LICENSE.txt)。非 Swift Package，无 Python 运行时；对应改编源码在 Core Infrastructure/API 的 EdgeSpeechToken.swift 与 EdgeSpeechClient.swift，随完整 App 源码提供。
