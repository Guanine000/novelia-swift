# YueduCoreText

[English](README.md) · [繁體中文](README.zh-Hant.md) · [简体中文](README.zh-Hans.md)

**以 Core Text 为核心的 iOS 与 macOS 原生 HTML/CSS 排版与绘制引擎。**

将 HTML/XHTML、CSS 与准备好的资源转换成分页结果或连续文档，绘制到 `CGContext`，并查询文字、链接和选区的几何信息。集成时不需要 Yuedu Reader 源代码，也不需要 WebView。

适合需要自行控制绘制和交互的原生文档或阅读界面。你的 App 提供资源、承载界面；包负责解析、计算样式、排版、分页与绘制。

[0.17.0 版本](https://github.com/CHANG-JUI-LIN/YueduCoreText/releases/tag/0.17.0) · [可运行示例](Examples/StandaloneConsumer) · [进阶集成指南（英文）](docs/EngineIntegration.md) · [更新记录](CHANGELOG.md)

## 环境要求与安装

- iOS 17+ 或 macOS 14+、Swift tools 6.0+、Xcode 16+。需要 Core Text 与 Core Graphics，iOS 上用 UIKit、macOS 上用 AppKit。API 中的 UIKit／AppKit 类型写作 `PlatformColor`、`PlatformFont`、`PlatformImage` 等（来自 `YueduCoreTextTypography`）：在 iOS 上就是 `UIColor`、`UIFont`、`UIImage`。两边之间的转接（如 `PlatformGraphics`、`PlatformColor.platformRGBA()`）也是公开的，App 可以用同一套。
- HTML/CSS 引擎从 **0.3.0** 开始提供。0.2.1 及更早版本只有原有工具 API。
- 主产品依赖 `YueduCoreTextTypography` 与 **SwiftSoup 2.13.7**。

在 Xcode 中选择 **File → Add Package Dependencies**，输入 `https://github.com/CHANG-JUI-LIN/YueduCoreText`，将 **YueduCoreText** 产品添加到你的 target。使用 0.17.x 时，选择 **Up to Next Minor Version**，起始版本填 **0.17.0**。

如果使用 Swift Package，将以下内容加入 `Package.dependencies`：

```swift
.package(
    url: "https://github.com/CHANG-JUI-LIN/YueduCoreText",
    .upToNextMinor(from: "0.17.0")
)
```

再加入 target 的 `dependencies`：

```swift
.product(name: "YueduCoreText", package: "YueduCoreText")
```

0.x 的 minor 版本可能调整 public API；上述约束会保持在 0.6.x。只需要文字排印工具时，可改选 `YueduCoreTextTypography` 产品。

## 绘制第一页

以下完整函数参与 [Example.swift](Examples/StandaloneConsumer/Sources/Consumer/Example.swift) 的编译。在 main actor 中调用 `try await renderExample()`，即可取得 320 × 480 位图、源文本和链接区域；使用 `UIImage(cgImage:)` 可将图片交给 UIKit 显示。

```swift
import CoreGraphics
import UIKit
import YueduCoreText

@MainActor
public func renderExample() async throws -> (
    image: CGImage, text: String, links: [LinkInteractionRegion]
) {
    let size = CGSize(width: 320, height: 480)
    let document = HTMLLayoutDocument(
        html: "<p id='intro'>Hello <a href='#intro'>世界 🌕</a></p>",
        css: ["body { margin: 0; } p { margin: 0; padding: 8px; border: 2px solid blue; }"],
        configuration: BrowserLayoutConfig(
            renderWidth: size.width, renderHeight: size.height, rootFontSize: 17
        )
    )
    let session = try document.makePageSession()
    guard let page = try await session.layoutNextPage() else {
        throw HTMLLayoutError.layoutFailure("No first page")
    }
    let list = DisplayListBuilder.build(for: page, sourceText: session.sourceText)
    guard let context = CGContext(
        data: nil, width: Int(size.width), height: Int(size.height),
        bitsPerComponent: 8, bytesPerRow: Int(size.width) * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw HTMLLayoutError.layoutFailure("Bitmap allocation")
    }
    // A raw bitmap context needs top-left, y-down coordinates.
    // UIKit drawing contexts already use that orientation; do not flip them again.
    context.translateBy(x: 0, y: size.height)
    context.scaleBy(x: 1, y: -1)
    context.setFillColor(UIColor.white.cgColor)
    context.fill(CGRect(origin: .zero, size: size))
    list.draw(in: context)
    guard let image = context.makeImage() else {
        throw HTMLLayoutError.layoutFailure("Bitmap snapshot")
    }
    let links = LinkInteractionRegionSet.build(
        from: list, spineIndex: 0, anchors: session.pipelineLinkAnchors
    )
    return (image, session.sourceText, links.regions)
}
```

`layoutNextPage()` 每次返回一页，文档结束时返回 `nil`。保留 session 即可继续取页；`finish()` 会排完剩余页面。Display list 保留已生成的绘制结果，重绘时不会重新解析或排版。

示例采用一个 logical point 对应一个 pixel，正式界面可自行设置绘图倍率。`renderWidth`／`renderHeight` 是内容区大小；非零 `contentInsets` 会在外围增加留白，宿主的页面画布也要包含这些留白。

## 图片与连续滚动

将准备好的 `UIImage` 传给下面的示例。这些函数同样在 Example.swift 中编译，使用上方的 imports：

```swift
@MainActor
public func makeContinuousExample(image: UIImage) throws -> BrowserScrollDocument {
    let document = HTMLLayoutDocument(
        html: "<p id='start'>Hello 世界</p><img src='illustration.png' alt='Illustration'/>",
        css: ["body { margin: 0; } img { width: 120px; height: auto; }"],
        configuration: BrowserLayoutConfig(renderWidth: 320, renderHeight: 480),
        images: ["illustration.png": image]
    )
    return try document.prepareContinuous().makeDocument()
}

@MainActor
public func drawFirstViewport(of document: BrowserScrollDocument, in context: CGContext) {
    let viewport = CGRect(x: 0, y: 0, width: document.contentSize.width, height: 480)
    context.saveGState()
    defer { context.restoreGState() }
    context.clip(to: CGRect(origin: .zero, size: viewport.size))
    // The caller supplies a top-left, y-down context, as in renderExample().
    document.items(in: viewport).draw(in: context)
}
```

使用 `contentSize` 设置滚动容器。要绘制其他可见区域时，将它在**文档坐标**中的矩形传给 `items(in:)`；返回的 display list 已平移到该区域的局部原点，绘制时需要裁剪到 viewport。连续文档使用真正的连续排版，而不是拼接分页图片。

请在排版前准备资源：

- 便捷 initializer 接受有序的外部 CSS 字符串与图片字典；HTML 中的 inline style 与 `<style>` 由包解析。它不会替你下载 `<link>` 样式表或展开远程 `@import`。
- 图片先按原始 `src` 查找。如果提供 `baseURL`，也会使用解析后的绝对 URL 查找字典。这个便捷参数只用于图片 key，不是通用的样式表或链接重写服务。
- 需要样式表来源、顺序与加载失败信息时，使用 `CSSFrontendInput`、`AuthorStylesheet`，并通过 `imageLoader` 提供明确的资源查找。导入样式表及相对于 CSS 的资源 URL 应先由宿主处理。元素的 `background-image` 也从同一个 `imageLoader` 取图：`BrowserChapterEvaluation.backgroundImageSources` 列出章节用到的每个来源，创建排版会话前先加载。
- 阅读 App 对“样式交给作者”的文档的默认样式，放进 `CSSFrontendInput.userStylesheet`，即 CSS 的用户层：作者的任何规则都优先于它，连 `*` 规则也是。只收普通声明的普通规则；`@media`、`::first-letter` 与 `!important` 会被略过，并通过 `onDiagnostic` 报告。
- 自定义或内嵌字体由宿主注册；CSS family 需要映射时，提供 `BrowserLayoutConfig.fontResolver`。引擎不会自动下载或注册字体文件。

## 文字、链接与选区

| 需求 | API／约定 |
|---|---|
| 源文本 | `session.sourceText` 或 `continuous.sourceText` |
| 选区矩形 | `displayList.selectionRects(for: NSRange)` |
| 点击位置对应的文字 | `displayList.sourceRange(at:sourceText:)` |
| 链接区域 | `LinkInteractionRegionSet.build(from:spineIndex:anchors:)` |
| 锚点偏移 | `session.anchorOffsets` 或 `continuous.anchorOffsets` |
| 每页文字范围 | `BrowserPageGeometry.buildPageRanges(_:sourceText:)` |
| 外加图片的页 | `BrowserPageGeometry.buildPageAddedStarts(_:sourceText:)` |

所有文字偏移都指向经过空白折叠的 **sourceText，单位为 UTF-16**，不是 HTML 源代码偏移，也不是 Swift `String.count`。请使用 `NSString`／`NSRange` 处理。每张图片在 sourceText 里占一个 U+FFFC（0.11 起；`pictureOffsets` 列出它们）。宿主用 `data-added-content` 加进章节的图片（`BrowserAddedContent`，0.19 起：评论数气泡、卡片）不占字符，有没有它，偏移指的都是同一处。宿主跟着章节文字单位排的文字（`BrowserLayoutConfig.textSupplements`，0.47 起：译文）也不占字符。单文档示例的 `spineIndex: 0` 只是宿主提供的文档编号，不要求建立 EPUB 容器。

分页 display list 使用左上原点、y 轴向下的**页面坐标**；连续 display list 使用**文档坐标**；tile 查询结果使用 **tile 局部坐标**。宿主负责 view/window 坐标转换，命中测试与绘制必须使用相同坐标空间。Ruby 注音的几何信息映射到所属的正文范围。

## 支持范围

0.53.0 和 0.55.0 能按作者的换页分页：开启 `BrowserLayoutConfig.honorsPageBreaks` 后，写了 `break-before: page`（或 `page-break-before: always`）的盒子，以及接在 `break-after: page`（或 `page-break-after: always`）的盒子后面的盒子，在前面那页已经有内容时从新的一页开始，自己的上边距放得下就留在上面。换页不会结束一张没有内容的页；浮动、flex 容器、表格和 inline-block 里的盒子不换页；滚动排版不理会。

0.17.0 会排基字里除了文字还有 ruby 的 ruby（青空文库在一段词上标读音、其中一字另有注记时就这样写），并公开 `VerticalAlignShift`：WebKit 把 `super` 与 `sub` 移多远。0.16.0 会排竖排里的图片，行内与区块都行：图片直立，行内图片照 WebKit 的位置居中在它那一栏。0.15.0 会排在基字下方的注音（`ruby-position: under`）与两侧都有读音的嵌套 ruby（青空文库就这样写），注音与行高都照 WebKit 的位置。0.14.0 会画 `text-emphasis` 着重号（青空文库的傍点就是），横排竖排都画，行会长高容纳它们。0.13.0 会画列表符号，区块边距、标题、`hr`、行内元素、文字装饰线和 `q` 都按 WebKit 的默认样式表，大部分章节的版面会变（见 [changelog](CHANGELOG.md)）。0.12.0 新增 `BrowserChapterDocument.principalWritingMode`，宿主可以让每份文档用它自己的书写方向排版。0.11.0 让每张图片在 sourceText 里占一个 U+FFFC，整页图片的页面因此有自己的位置。图片之后的偏移各往后移一；对照 0.10 存下的偏移请用 `BrowserPictureOffsets.migrated(_:)` 换算一次（见[更新记录](CHANGELOG.md)）。这一版也把 inline-block 排成单一方块、支持分隔边框表格，并读取 viewport 单位、`letter-spacing`、`vertical-align: super/sub` 与 `rotate()`。

0.10.0 让章节的解析与评估结果跨隔离域移交：`BrowserChapterDocument.parse(input:)` 与 `BrowserChapterDocument.evaluate(_:configuration:writingMode:)` 不在调用方的 actor 上执行，并以 `sending` 交回 document 与 evaluation。两个类型仍不是 Sendable，因为它们持有章节的 DOM 与宿主配置里的闭包。0.10.1 的文档补充：交给 `evaluate` 的配置必须是 disconnected 的值，请在 nonisolated 函数里创建，不要在 actor 隔离的方法里创建。

0.9.0 支持底部对齐：开启 `BrowserLayoutConfig.bottomJustify` 后，横排页面若因下一行文字放不下而结束，剩余空间会平均分给各行间距，让最后一行贴齐内容区底边。页面的 fragments 直接带着移动后的几何。

0.8.0 支持 CSS 逻辑属性（`margin-inline-start`、`padding-block-end`、`inline-size`、`max-inline-size` 等），按 `BrowserLayoutConfig.writingMode` 对应到物理边，同一份样式表在横排与竖排都正确。因此书写方向成为 cascade 的输入：方向改变时要重新评估章节。

0.7.0 依 W3C 与中日文排版需求排 CJK 文字，横排竖排皆然。在 `BrowserLayoutConfig` 带入 `cjkTypographyStyle`，行内排版就会用文字所属语言的字体、按 CLREQ／JLREQ 摆放并挤压标点，竖排依 UAX #50 决定每个字的方向；作者标记的 `text-combine-upright` 排成一个直立方格。`YueduCoreTextTypography` 公开同一套处理（`CJKTypography`、`TextCombineUpright`、`CombinedUpright`、`GlyphBoundary`），供宿主自己的文字引擎使用。

0.6.2 让能力判断与排版共用同一次解析：`BrowserChapterDocument(input:).evaluate(configuration:)` 返回同时带判断结果与 style tree 的 `BrowserChapterEvaluation`，`HTMLLayoutDocument(evaluation:)`／`BrowserLayoutSession(evaluation:)` 直接由它排版。排版配置可以在判断后加上几何、字体 resolver 或诊断 sink，但不能改变 cascade 的输入。

0.6.1 通过 `BrowserLayoutCapabilityResult.fontRequests` 回报 computed-style 字体需求。将读者字体／粗体设置传入 `scan(input:writingMode:configuration:)`，接受章节后准备需求中的 face，再于排版前取得字体 resolver 快照。原有 scanner 签名仍可使用。

0.6.0 加入[按需 viewport 排版与背景绘制契约](docs/ViewportIntegration.md)。

0.5.0 加入[英文出版 CSS 修正](docs/EnglishTypography.md)，包括首字样式、缩进、行高与按内容语言断字。

| 项目 | 0.5.0 |
|---|---|
| 排版 | 横排与基础 vertical-rl block／inline flow、已支持的 px／em／% 尺寸、margin／padding、white-space 与 text-indent |
| 分页 | 增量分页 session、分页图片适配与连续文档排版 |
| 富内容 | 已支持的左右 float／clear、横排／vertical-rl 共用 ruby 子集、位图及包装位图的 SVG |
| 绘制 | 文字、图片、背景、边框与已支持的行内装饰 |
| 交互与语义 | 来源范围、锚点、链接／noteref、选区几何、已支持的脚注内容、媒体占位画面与作者标记的发音描述 |

以上是已实现的子集，不代表完整 CSS 兼容性。**目前不支持 grid、fixed 与 sticky 定位、高级竖排 HTML 文档、通用矢量 SVG 与 MathML；脚本一律不执行。** 表格是子集（分离与合并边框、跨列与跨行合并、caption 与 col、单元格里再放一层表格、有自己的行的行内表格；竖排时表格的行从右到左），flex 支持横排里的横行与纵列（换行、`gap`、伸缩、`justify-content`、`align-items`；不含反向、`order`、基线对齐与 `align-content`），`position: absolute` 只支持以 `top` 加 `left` 或 `right` 钉在已定位区块内的区块（依文档顺序绘制，不处理 `z-index`），图片的百分比高度按“高度写成长度”的外层计算，`object-fit` 把图画在框的正中（不支持 `object-position`；只支持横排），`direction` 与 `dir` 属性让区块的行从右到左：行从右边开始，逻辑方向的外边距与内边距、列表符号和较窄的子区块都靠右（同一句里方向混排时不重排各段、表格列顺序不变、`dir=auto` 沿用上层方向；只支持横排），`@media` 会依页面求值。Float／ruby 可接受的结构也有限制。高层文档 API 会检查能力并报告不支持的输入，不会暗中切换到 Reader 的其他后端。

EPUB ZIP／OPF／spine 管理、网络加载、阅读控件、手势、笔记存储与媒体／TTS 播放由你的 App 负责。**0.4.0** 加入基础 `vertical-rl` 文字排版与共用 ruby。请参考[参与编译的竖排示例](Examples/StandaloneConsumer/Sources/Consumer/VerticalExample.swift)与[支持范围及坐标契约](docs/VerticalLayout.md)。这个包不宣称完整 EPUB／CSS 兼容或与 DTCoreText 功能对等。

## 配置、错误与生命周期

`BrowserLayoutConfig` 提供内容尺寸／留白、基本字号／字体、颜色、间距、默认对齐、可选的字体 resolver 及可选的文字转换（`BrowserTextConversion`，0.34 起：繁简转换，排版前应用，所有偏移不变）。Viewport、资源或配置改变后，请建立新的 document／session；结果不会自动观察 App 设置。

- 增量 session 只能在单一串行执行器上使用；异步取页 API 在调用者的 actor 上执行，不代表会在后台执行。要离开主线程排版，把 evaluation 交给 `BrowserPageLayoutOwner`：它在自己的 actor 上执行每一步，返回 Sendable 的页面。
- 排版每层嵌套递归一次，正式版一层最多要几十 KB 栈。解析时把 `<body>` 以下的标记限制在 64 层（更深的子树展平重建，文字和图片都保留）；从 0.51.0 起 `BrowserChapterDocument.parse`／`evaluate` 和两个排版所有者都在 8 MB 栈的线程上执行。同步入口（`HTMLLayoutDocument`、`prepareContinuous`、`makeDocument`、创建 `BrowserViewportLayoutOwner`）要放进 `LayoutStack.run(_:_:)` 或 `perform(_:_:)` 里调用：在 512 KB 的线程上，嵌套十几层的章节就会溢出。
- 连续排版在调用方的 serial executor 同步执行。Document、Core Text 对象与绘制应留在其所属 executor；结果有意不声明为 `Sendable`。
- 图片／字体 resolver 必须返回准备好的资源，不得阻塞等待异步 I/O。包没有自动网络加载器或全局文档引擎。
- `cancel()` 会阻止后续取页并释放尚未完成的 session 状态；已生成页面仍由使用方持有。宿主 generation 改变后，要丢弃过时结果。
- `HTMLLayoutError` 区分 `unsupported`、`resourceFailure`、`layoutFailure` 与 `cancelled`。底层 pipeline 也可能抛出 `BrowserLayoutFailure`，请一并处理其他错误。必需的 `<img>` 资源缺失或传入的样式表加载失败会报告错误；仅用于绘制的背景图缺失则可能被略过，请自行确认资源齐全。

进阶输入、所有权和 adapter 边界请见[集成指南（英文）](docs/EngineIntegration.md)。

## 其他产品与 API

- **YueduCoreTextTypography：** 横竖排共用的 CJK 排版（依语言选字体、CLREQ／JLREQ 标点位置与挤压、UAX #50 字向、纵中横组合、字符边界）、智能标点、竖排规范化／字形工具、拉丁文断字语言标记与 framesetter 创建。
- **YueduCoreText：** 另外提供 `ReaderContentMetrics`／`ReaderContentUnitMap`、`TextSelectionManager` 与 `ReaderPerfTrace`。名称含“Reader”不代表依赖 Yuedu Reader App。

`TextSelectionManager` 是可变状态，请限制在同一 actor 或 serial queue。性能跟踪只写入本机 Points of Interest signpost，不会上传；跟踪 metadata 不得包含文档文字、标题、URL 或个人数据。

## 示例、测试与已知限制

Clone 本 repo，使用 `xcrun simctl list devices available` 找到已安装的模拟器，将其 UUID 填入下方。不需要 Reader checkout。

```sh
export YUEDU_TEST_DESTINATION='platform=iOS Simulator,id=<simulator-uuid>'
xcodebuild -scheme YueduCoreText-Package \
  -destination "$YUEDU_TEST_DESTINATION" -parallel-testing-enabled NO test
cd Examples/StandaloneConsumer
xcodebuild -scheme YueduCoreTextConsumer \
  -destination "$YUEDU_TEST_DESTINATION" -parallel-testing-enabled NO test
```

示例是一个附带测试的小型 library，不是现成阅读器 App。它使用 repo 内的本地包；相同 public API 也可通过已发布的 0.17.0 获取。

CI 在 iOS Simulator 运行包与只使用 public API 的独立 consumer 测试、为 macOS 构建包，并保留 `.xcresult` 产物；已验证的版本、工具链与结果请见 [CI 运行记录](https://github.com/CHANG-JUI-LIN/YueduCoreText/actions)。本文档不宣称真机性能。

报告问题时，请[创建 issue](https://github.com/CHANG-JUI-LIN/YueduCoreText/issues)，提供最小 HTML／CSS、配置、包／Xcode／iOS 版本、预期结果与截图。只附上你有权分享的资源。

## 许可

[MPL-2.0](LICENSE)。源代码来源与依赖声明见 [ENGINE-NOTICE.md](ENGINE-NOTICE.md)。源代码许可不包含 Yuedu 名称及品牌使用权。
