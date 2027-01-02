# EPUB 阅读器依赖与许可清单

本文件登记 `iOSApp/Features/Reader/EPUBReader/`（Yuedu 原生分页与 Readium 阅读器）引入的第三方依赖：版本、许可证、来源与代码分类。更换版本时请同步更新此处、Xcode 工程与 `Package.swift`（测试目标 `NoveliaEPUB` 直接编译本目录的容器与分页源码）的固定版本。

## 第三方 Swift Package

| 包 | 锁定版本 | 许可证 | 来源 | 用途 |
| --- | --- | --- | --- | --- |
| YueduCoreText | **基于 0.55.3 的本地兼容修改版（[`Vendor/YueduCoreText/`](../../../../Vendor/YueduCoreText/README.md)，上游提交 `48b8e66`）** | MPL-2.0 | https://github.com/CHANG-JUI-LIN/YueduCoreText | HTML/CSS 排版、分页（`BrowserLayoutSession`）、页面绘制（`DisplayListBuilder`）、CJK 排版 |
| ReadiumZIPFoundation | 3.0.1（解析版本以锁定文件为准） | MIT | https://github.com/readium/ZIPFoundation | 自写 EPUB 容器解析所用的 ZIP 读取（该 fork 由 readium/ZIPFoundation 仓库发布，模块名 `ReadiumZIPFoundation`） |
| SwiftSoup | 2.13.7（由本地 `Vendor/YueduCoreText` 精确依赖；书库的 Kindle 导入也直接使用同一版本） | MIT | https://github.com/scinfu/SwiftSoup | YueduCoreText 的 HTML 解析后端；Kindle 导入用于整理旧版 MOBI 的 HTML |
| Readium swift-toolkit | 3.11.0 | BSD-3-Clause | https://github.com/readium/swift-toolkit | EPUB／TXT／在线分页阅读器（`ReadiumEPUBReaderModel/View.swift`、`ReadiumTextPublication.swift`，WKWebView + ReadiumCSS）；传递依赖 CryptoSwift、DifferenceKit、Fuzi、GCDWebServer、SQLite.swift、Zip，许可见 `iOSApp/Resources/ThirdPartyLicenses/INDEX.md` |

## 本项目代码与上游依赖

- **本项目实现（位于 `iOSApp/Features/Reader/EPUBReader/`）**：
  - `EPUBContainer.swift`、`EPUBContentSupport.swift` — 最小 EPUB 容器解析（ZIP/container.xml/OPF/spine/nav、CSS 与图片装载、底色清理与 NCX 解析）。
  - `EPUBPageBook.swift` — 页面标识（generation × spineIndex × pageIndex）、排版缓存、页面位图渲染。
  - `EPUBPagerView.swift` — 左右相接、跟手平移的翻页视图（预览页与落页共用同一份位图）。
  - `EPUBReaderModel.swift`、`EPUBReaderNavigationSupport.swift` — 阅读状态、代次失效、跨章节、导航与预取。
  - `EPUBReaderView.swift`、`EPUBSharedTypes.swift` — 阅读界面（目录、字号、翻页入口與共享字体/样式组件）。
  - `EPUBChapterSource.swift` — EPUB、TXT 与在线内容的章节接口及文本适配。
  - `EPUBLayoutCoordinator.swift` — 排版请求合并和结果缓存。
  - `ReadiumEPUBReaderModel.swift`、`ReadiumEPUBReaderSupport.swift`、`ReadiumEPUBReaderView.swift` — Readium 导航、界面和阅读进度连接。
  - `ReadiumTextPublication.swift` — 惰性文本 Publication 与导航索引。
  - `EPUBSampleBook.swift` — 可复现样例 EPUB 生成器，仅在 Debug 构建中编译。
- **上游依赖与本地兼容版**：远程包（Readium swift-toolkit、ReadiumZIPFoundation、SwiftSoup 等）通过 Swift Package Manager 引入，未修改上游源码；YueduCoreText 以本地 Swift Package 形式收录于 `Vendor/YueduCoreText/`（基于上游 0.55.3 提交 `48b8e660e413ca83f8c89157899ef11c7882b2c4`），未复制或嵌入 Yuedu-reader 应用源码。
- **修改的上游文件**：`Vendor/YueduCoreText/` 相对上游 0.55.3 修改了四处——`Package.swift`（最低部署版本改为 iOS 15）、`BrowserPageLayoutOwner`（以 `NSLock` 保护取消标记，替代 `OSAllocatedUnfairLock`，允许从排版 actor 外停止后续页面）、`LayoutStack`（以 `NSLock` 封装替代 `OSAllocatedUnfairLock`，显式实现 `UnownedJob` 与 `asUnownedSerialExecutor()` 并用 `#available(iOS 17.0, macOS 14.0, *)` 保护 `job.priority`）以及 `BrowserPageLayoutOwnerTests`（补充跨线程取消与新实例隔离测试），详见 [`Vendor/YueduCoreText/README.md`](../../../../Vendor/YueduCoreText/README.md)。其余上游依赖无修改。
- **iOS 15 对照目标**：`NoveliaLegacy` 不链接 YueduCoreText，也不编译 `EPUBLayoutCoordinator.swift`、`EPUBPageBook.swift`、`EPUBPagerView.swift`、`EPUBReaderModel.swift`、`EPUBReaderNavigationSupport.swift`，分页固定使用 Readium。`EPUBSharedTypes.swift` 里的字体与阅读样式两个目标都编译；`Novelia` 与 `NoveliaLegacy` 均链接本地 `CLibMobi` 以支持 AZW3／MOBI 导入。

## 许可合规说明（分发 IPA 时）

1. **MPL-2.0（YueduCoreText）**：以库形式链接不要求整个 App 开源，但需：
   - 在 App 内或随附文档中保留 MPL-2.0 许可声明、NOTICE（含 Unicode License v3）并注明 YueduCoreText 来源；
   - 若修改其源码再分发，修改的文件须以 MPL-2.0 提供。本项目的本地修改版完整源码保存在 `Vendor/YueduCoreText/`，并随项目对应源码归档以 MPL-2.0 一并提供；
   - 分发可执行文件时，须让接收者以合理方式取得对应 MPL 覆盖源码；上游基线提交与本地修改版取得方式见应用随附的[许可索引](../../../Resources/ThirdPartyLicenses/INDEX.md#yueducoretext-对应源码)。
2. **MIT（ReadiumZIPFoundation、SwiftSoup）**：保留版权与许可声明即可。
3. 许可不授予 Yuedu / Yuedu-reader 的商标、Logo 或其他品牌素材使用权；清单中为说明软件来源而列出项目名称。本阅读器未使用其图标或 Logo。
4. 书库导入时的 EPUB 元数据与封面提取由 `EPUBContainer` 完成；Readium swift-toolkit 3.11.0 用于 EPUB、TXT 与在线小说分页阅读器。TXT／在线适配器为本项目原创，通过公开 Publication／Container API 接入，没有复制或修改上游文件。Zip 内嵌 MiniZip / Info-ZIP 的独立许可与来源声明一并随包提供。

## 依赖维护

项目锁定文件为 `NoveliaIOS.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`。本表仅列阅读器主要依赖，完整解析版本与传递依赖以该文件和许可索引为准。

升级、替换或修改依赖时核对 API、资源、最低系统版本、许可、NOTICE 和对应源码要求；同步工程与测试目标的版本配置、许可清单和发布检查。运行相关阅读器/排版回归后，使用 `scripts/verify_third_party_notices.py` 核对实际 checkout 与包内许可资源。不能通过删除许可声明来解决检查失败。

## 应用级许可分发

整个 App 的锁定 Swift Package、版本、许可证、源码地址及完整原始许可文件见[第三方许可索引](../../../Resources/ThirdPartyLicenses/INDEX.md)。这些文本作为 Xcode 文件夹资源打入 IPA，并在“我的 → 开源许可”中展示。YueduCoreText 的 NOTICE（含 Unicode License v3）、Readium 随附字体/脚本，以及 Zip 内嵌 MiniZip / Info-ZIP 的声明一并保留。

项目代码与文档采用 GPL-3.0-only，第三方组件各自适用其许可证。IPA 分发提供对应项目源码、锁定依赖源码及许可材料；Readium 脚本的 npm 源码与补充构建材料由本地发布流程配套提供。发布流程见[本机构建与分发](../../../../docs/BUILD.md)，实现与维护边界见[开发文档](../../../../DEVELOPMENT.md#阅读器实现)。
