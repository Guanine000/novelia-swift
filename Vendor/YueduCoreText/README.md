## Novelia 本地兼容版本

来源为 [YueduCoreText 0.55.3](https://github.com/CHANG-JUI-LIN/YueduCoreText/tree/48b8e660e413ca83f8c89157899ef11c7882b2c4)，保留 MPL-2.0、LICENSE、NOTICE、ENGINE-NOTICE.md 及上游版权声明。两个模块保持独立，SwiftSoup 仍精确锁定为 2.13.7。下文为原版说明，原版最低系统与此变体不同。

本地共修改四处：
1. `Package.swift` 将引擎最低部署版本改为 iOS 15（保留 macOS 14）。
2. `BrowserPageLayoutOwner.swift` 用 `NSLock` 保护取消标记（替代 iOS 16+ 的 `OSAllocatedUnfairLock`），调用方可从排版 actor 外停止后续页面。
3. `LayoutStack.swift` 用 `NSLock` 封装队列锁（替代 `OSAllocatedUnfairLock`），显式实现 `UnownedJob` 与 `asUnownedSerialExecutor()`，并用 `#available(iOS 17.0, macOS 14.0, *)` 保护 `job.priority`（iOS 15/16 下保持默认 `QOS_CLASS_USER_INITIATED`）。
4. `BrowserPageLayoutOwnerTests.swift` 补充跨线程取消与新实例隔离验证。

上游测试需要随附的文档、示例和 CI 文件。独立执行测试时选用 YueduCoreText-Package scheme。

升级时先按已核验提交在独立目录导出上游源码、测试、测试引用的元数据和许可文件，比较这四个修改点，重新评估新系统 API，复跑双配置构建和排版测试。不得仅降低平台声明后分发。

---

# YueduCoreText

[English](README.md) · [繁體中文](README.zh-Hant.md) · [简体中文](README.zh-Hans.md)

**Native HTML/CSS layout and drawing for iOS and macOS, powered by Core Text.**

Turn HTML/XHTML, CSS and prepared resources into paginated pages or a continuous document. Draw the result into a `CGContext` and query text, link and selection geometry. You do not need Yuedu Reader source code or a WebView.

Use it to build a native document or reading interface when you need control over drawing and interaction. Your app supplies resources and hosts the result; the package owns parsing, styling, layout, pagination and painting.

[0.17.0 release](https://github.com/CHANG-JUI-LIN/YueduCoreText/releases/tag/0.17.0) · [Runnable example](Examples/StandaloneConsumer) · [Integration guide](docs/EngineIntegration.md) · [Changelog](CHANGELOG.md)

## Requirements and installation

- iOS 17+ or macOS 14+, Swift tools 6.0+, Xcode 16+. Requires Core Text and Core Graphics, with UIKit on iOS and AppKit on macOS. UIKit and AppKit types appear in the API as `PlatformColor`, `PlatformFont`, `PlatformImage` and their kin (from `YueduCoreTextTypography`): on iOS they are `UIColor`, `UIFont` and `UIImage`. The helpers that bridge the two, such as `PlatformGraphics` and `PlatformColor.platformRGBA()`, are public, so an app draws through the same ones.
- The HTML/CSS engine is available from **0.3.0**. Versions through 0.2.1 provide the earlier utilities only.
- The main product depends on `YueduCoreTextTypography` and **SwiftSoup 2.13.7**.

In Xcode, choose **File → Add Package Dependencies**, enter `https://github.com/CHANG-JUI-LIN/YueduCoreText`, and add the **YueduCoreText** product to your target. For 0.17.x, choose **Up to Next Minor Version** starting at **0.17.0**.

For a Swift package, add this to `Package.dependencies`:

```swift
.package(
    url: "https://github.com/CHANG-JUI-LIN/YueduCoreText",
    .upToNextMinor(from: "0.17.0")
)
```

Then add this to your target's `dependencies`:

```swift
.product(name: "YueduCoreText", package: "YueduCoreText")
```

0.x minor releases may change public APIs; the constraint above stays within 0.6.x. Select `YueduCoreTextTypography` instead if you only need the typography utilities.

## Render your first page

This complete function is compiled in [Example.swift](Examples/StandaloneConsumer/Sources/Consumer/Example.swift). Call `try await renderExample()` from a main-actor context. It returns a 320 × 480 bitmap, source text and link regions; wrap the image with `UIImage(cgImage:)` to display it in UIKit.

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

`layoutNextPage()` returns one page at a time and `nil` at the end. Keep the session for subsequent pages; `finish()` requests all remaining pages. A display list retains the prepared drawing results, so drawing it again does not repeat parsing or layout.

The example renders one pixel per logical point. A production host chooses its drawing scale. `renderWidth`/`renderHeight` describe the content area; nonzero `contentInsets` add space around it, which the host must include in its page canvas.

## Images and continuous scrolling

Pass an already prepared `UIImage` to this example. It is also compiled in Example.swift, using the imports above:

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

Use `contentSize` for your scroll container. For another viewport, pass its **document-space** rectangle to `items(in:)`; the returned display list is translated to that viewport's local origin. Clip drawing to the viewport. The continuous document is laid out as a continuous flow, not stitched page images.

Load resources before layout:

- The convenience initializer accepts ordered external CSS strings and an image dictionary. Inline styles and `<style>` elements are parsed from HTML. It does not fetch `<link>` stylesheets or expand remote `@import` URLs for you.
- Image lookup tries the literal `src` first. If `baseURL` is supplied, it also tries the absolute URL as a dictionary key. This convenience `baseURL` resolves image keys; it is not a general stylesheet or link rewriting service.
- Use `CSSFrontendInput` and `AuthorStylesheet` when you need stylesheet source identities, ordering and load-failure information, plus `imageLoader` for explicit resource lookup. Resolve imports and stylesheet-relative URLs before handing resources to the engine. An element's `background-image` is drawn from the same loader: `BrowserChapterEvaluation.backgroundImageSources` lists every source a chapter names, so load them before making its session.
- A reading app's own defaults for a document whose styling it leaves to the author go in `CSSFrontendInput.userStylesheet`, the CSS user origin: every author rule wins over them, even a `*` rule. It takes plain rules with normal declarations; `@media`, `::first-letter` and `!important` are left out and reported through `onDiagnostic`.
- Register custom or embedded fonts yourself, then supply `BrowserLayoutConfig.fontResolver` if CSS families need mapping. The engine does not download or register font files automatically.

## Text, links and selection

| Need | API / contract |
|---|---|
| Source text | `session.sourceText` or `continuous.sourceText` |
| Selection rectangles | `displayList.selectionRects(for: NSRange)` |
| Text at a point | `displayList.sourceRange(at:sourceText:)` |
| Link regions | `LinkInteractionRegionSet.build(from:spineIndex:anchors:)` |
| Anchor offsets | `session.anchorOffsets` or `continuous.anchorOffsets` |
| Page text ranges | `BrowserPageGeometry.buildPageRanges(_:sourceText:)` |
| Pages of host-added pictures | `BrowserPageGeometry.buildPageAddedStarts(_:sourceText:)` |

All text offsets address the engine's whitespace-collapsed **sourceText in UTF-16**, not raw HTML offsets or Swift `String.count`. Use `NSString`/`NSRange` when working with them. Each picture takes one U+FFFC of the source text (since 0.11; `pictureOffsets` lists them). A picture the host adds to a chapter with `data-added-content` (`BrowserAddedContent`, since 0.19: a comment badge, a card) takes none, so offsets mean the same place with it and without it. Text the host lays out with a unit of the chapter (`BrowserLayoutConfig.textSupplements`, since 0.47: a translation) takes none either. In the single-document example, `spineIndex: 0` is simply the host's document identifier; no EPUB container is required.

Page display lists use top-left, y-down **page coordinates**. Continuous display lists use **document coordinates**. Tile results use **tile-local coordinates**. Your host converts view/window coordinates; hit testing and drawing must use the same space. Ruby annotation geometry maps to the owning base-text range.

## Supported scope

Versions 0.53.0 and 0.55.0 can honour author page breaks: with `BrowserLayoutConfig.honorsPageBreaks`, a box with `break-before: page` (or `page-break-before: always`), or one that follows a box with `break-after: page` (or `page-break-after: always`), starts a new page when content is on the page before it, its own block-start margin kept above it while it still fits there. A break never ends a page with nothing on it, a box in a float, a flex container, a table or an inline-block breaks none, and scroll layout ignores it.

Version 0.18.0 can centre a title page: with `BrowserLayoutConfig.centersSinglePage`, a chapter that fits on one page sits in the middle of the page's block axis (Aozora Bunko's ページの左右中央). The page's fragments carry the moved geometry. Version 0.17.0 lays out a ruby whose base holds rubies beside its text, as Aozora Bunko writes a reading over a phrase with a note on one of its characters, and makes `VerticalAlignShift` public: how far WebKit moves `super` and `sub`. Version 0.16.0 lays out images in vertical writing, inline and as blocks: upright, and an inline one centred on its column, as WebKit sets them. Version 0.15.0 lays out ruby under its base (`ruby-position: under`) and nested ruby with readings on both sides, as Aozora Bunko writes them, and sets annotations and their lines as WebKit does. Version 0.14.0 draws `text-emphasis` marks (Aozora Bunko's 傍点 among them) in both writing modes, growing their lines to hold them. Version 0.13.0 draws list markers and follows WebKit's user-agent stylesheet for block margins, headings, `hr`, inline elements, text decorations and `q`; most chapters lay out differently (see the [changelog](CHANGELOG.md)). Version 0.12.0 adds `BrowserChapterDocument.principalWritingMode`, so a host can lay each document out in its own writing mode. Version 0.11.0 gives every picture one U+FFFC of the source text, so a page of pictures has a position of its own. Offsets after a picture move forward by one; map offsets saved against 0.10 once with `BrowserPictureOffsets.migrated(_:)` (see the [changelog](CHANGELOG.md)). It also lays out inline-blocks as atomic boxes and separated-borders tables, and reads viewport units, `letter-spacing`, `vertical-align: super/sub` and `rotate()`.

Version 0.10.0 moves a chapter's parse and evaluation between isolation domains: `BrowserChapterDocument.parse(input:)` and `BrowserChapterDocument.evaluate(_:configuration:writingMode:)` run off the caller's actor and return the document and the evaluation as `sending` values. Both types stay non-Sendable, because they hold the chapter's DOM and the host's configuration closures. As 0.10.1's documentation adds, the configuration given to `evaluate` must be disconnected: build it in a nonisolated function, not in an actor-isolated method.

Version 0.9.0 can bottom-justify pages: with `BrowserLayoutConfig.bottomJustify`, a horizontal page that ends because its next text line no longer fits spreads its leftover space over its line gaps, so its last line sits on the content bottom. The page's fragments carry the moved geometry.

Version 0.8.0 reads CSS logical properties (`margin-inline-start`, `padding-block-end`, `inline-size`, `max-inline-size`, …) and maps them to physical sides by `BrowserLayoutConfig.writingMode`, so one stylesheet is right in horizontal-tb and vertical-rl. The writing mode is therefore a cascade input: evaluate a chapter again when it changes.

Version 0.7.0 sets CJK text as W3C and the Chinese and Japanese layout requirements describe, in both writing modes. With a `cjkTypographyStyle` in `BrowserLayoutConfig`, inline layout draws CJK text in its language's font, places and squeezes punctuation as CLREQ and JLREQ do, and orients vertical text by UAX #50; authored `text-combine-upright` becomes one upright cell. `YueduCoreTextTypography` exposes the same passes (`CJKTypography`, `TextCombineUpright`, `CombinedUpright`, `GlyphBoundary`) for a host's own text engine.

Version 0.6.2 parses and styles a chapter once for both admission and layout: `BrowserChapterDocument(input:).evaluate(configuration:)` returns a `BrowserChapterEvaluation` carrying the verdict and the style tree, and `HTMLLayoutDocument(evaluation:)` / `BrowserLayoutSession(evaluation:)` lay out from it. A session may add geometry, a font resolver or a diagnostic sink to the configuration, never different cascade inputs.

Version 0.6.1 reports computed-style font face demand through `BrowserLayoutCapabilityResult.fontRequests`. Pass reader font/bold settings to `scan(input:writingMode:configuration:)`, prepare the requested faces after accepting the chapter, then capture the font resolver before layout. The original scanner signatures remain available.

Version 0.6.0 adds [demand-driven viewport layout and background painting contracts](docs/ViewportIntegration.md).

Version 0.5.0 adds [English publishing CSS](docs/EnglishTypography.md), including first-letter, indentation, line-height and language-aware hyphenation corrections.

| Area | 0.5.0 |
|---|---|
| Layout | Horizontal and basic vertical-rl block/inline flow, supported px/em/% dimensions, margins/padding, white-space and text-indent |
| Pagination | Incremental page sessions, page image fitting and continuous document layout |
| Rich content | Supported left/right float and clear, horizontal/vertical-rl ruby subset, raster images and raster-image SVG wrappers |
| Painting | Text, images, backgrounds, borders and supported inline decoration |
| Interaction and semantics | Source ranges, anchors, links/noterefs, selection geometry, supported footnote payloads, media placeholders and authored pronunciation descriptors |

These are implemented subsets, not a complete CSS compatibility matrix. **Grid, fixed and sticky positioning and advanced vertical HTML document layout (orthogonal flows, `vertical-lr`) are unsupported, laid out degraded since 0.45.0; scripts are never run.** Tables, flex/grid and positioned layout are subsets: `position: absolute` is laid out for a block pinned by `top` and `left` or `right`, or by `bottom` as the last box shown in its block, inside a positioned block of blocks, in document paint order (no `z-index`); tables have separated or collapsed borders, column and row spans, captions and column elements, a table in a cell (one deep) and inline tables with rows of their own (in vertical text a table's rows run from right to left), flex is rows and columns of items, on the transposed axes in vertical text (wrapping, `gap`, growing and shrinking, `justify-content`, `align-items`; no reversed directions, `order`, baseline alignment or `align-content`), and grid is laid out as blocks in source order. MathML and vector SVG are pictures the host draws (`BrowserLayoutConfig.supportedExternalEmbeds`). A picture's percentage height resolves against a parent whose height is a length, and `object-fit` paints the picture centred in its box (no `object-position`; horizontal text only). `direction` and the `dir` attribute make a block's lines right to left: they start at the right, and its logical margins and padding, list markers and narrower children take the right side (runs of a mixed-direction phrase are not reordered, tables keep their column order, and `dir=auto` keeps the inherited direction; horizontal writing only). `@media` is evaluated against the page. Supported float/ruby structures are also limited. Since 0.45.0 layout lays out every chapter that has a body: what admission reports (grid, fixed and sticky positioning, a positioned box layout cannot place, reversed or reordered flex, `min()`/`max()`/`clamp()`, `text-indent` keywords, a ruby outside the subset, a box of the other writing mode, a table past the limits) is laid out by the closest rule the engine has, every character of the source drawn and in order. The report is a diagnostic; the document API never switches to a Reader backend.

EPUB ZIP/OPF/spine management, network loading, reader controls, gestures, notes storage and media/TTS playback belong to your app. Version **0.4.0** adds basic `vertical-rl` text and shared ruby. See the [compiled vertical consumer](Examples/StandaloneConsumer/Sources/Consumer/VerticalExample.swift) and [scope/coordinate contract](docs/VerticalLayout.md). No full EPUB/CSS compliance or DTCoreText feature parity is claimed.

## Configuration, errors and lifetime

`BrowserLayoutConfig` carries content dimensions/insets, root font size/families, colors, spacing, default alignment, an optional font resolver and an optional text conversion (`BrowserTextConversion`, since 0.34: Traditional/Simplified Chinese, applied before layout and keeping every offset). Create a new document/session when the viewport, resources or configuration changes; these results do not observe app settings automatically.

- An incremental session is used on one serial executor; its async page API runs on the caller's actor and does not promise background execution. To lay out off the main thread, hand the evaluation to a `BrowserPageLayoutOwner`, which runs every step on its own actor and returns Sendable pages.
- Layout recurses once per level of nesting, up to tens of KB of stack a level in a release build. The parse bounds markup at 64 levels below `<body>` (a deeper subtree is rebuilt flat, keeping its text and pictures), and since 0.51.0 `BrowserChapterDocument.parse`/`evaluate` and both layout owners run on threads with an 8 MB stack. Call the synchronous entry points (`HTMLLayoutDocument`, `prepareContinuous`, `makeDocument`, creating a `BrowserViewportLayoutOwner`) inside `LayoutStack.run(_:_:)` or `perform(_:_:)`: on a 512 KB thread a chapter nested about a dozen levels deep overflows.
- Continuous preparation is synchronous on the caller's serial executor. Keep the document, Core Text artifacts and drawing on their owning executor; results are intentionally not `Sendable`.
- Image/font resolvers must return prepared resources, without waiting on asynchronous I/O. There is no automatic network loader or global document engine.
- `cancel()` prevents subsequent page emission and releases unfinished session state. Completed pages remain owned by their consumers. Discard obsolete results when your host's generation changes.
- `HTMLLayoutError` distinguishes `unsupported`, `resourceFailure`, `layoutFailure` and `cancelled`. Lower-level pipeline operations may also throw `BrowserLayoutFailure`; handle remaining errors as well. Required missing `<img>` resources and supplied failed stylesheets are reported; a missing paint-only background image may be omitted, so verify prepared assets yourself.

See the [integration guide](docs/EngineIntegration.md) for advanced input, ownership and adapter details.

## Other products and APIs

- **YueduCoreTextTypography:** CJK typography in both writing modes (fonts by language, CLREQ/JLREQ punctuation positions and spacing, UAX #50 orientation, 縦中横 composition, glyph boundaries), smart punctuation, vertical normalization/glyph helpers, Latin hyphenation language tagging and framesetter creation.
- **YueduCoreText:** also exposes `ReaderContentMetrics` / `ReaderContentUnitMap`, `TextSelectionManager` and `ReaderPerfTrace`. Names containing “Reader” do not require the Yuedu Reader app.

`TextSelectionManager` is mutable and must stay on one actor or serial queue. Performance tracing uses local Points of Interest signposts, not uploads; do not put document text, titles, URLs or personal data in trace metadata.

## Examples, tests and known limitations

Clone this repository, select an installed simulator with `xcrun simctl list devices available`, and substitute its UUID below. No Reader checkout is needed.

```sh
export YUEDU_TEST_DESTINATION='platform=iOS Simulator,id=<simulator-uuid>'
xcodebuild -scheme YueduCoreText-Package \
  -destination "$YUEDU_TEST_DESTINATION" -parallel-testing-enabled NO test
cd Examples/StandaloneConsumer
xcodebuild -scheme YueduCoreTextConsumer \
  -destination "$YUEDU_TEST_DESTINATION" -parallel-testing-enabled NO test
```

The example is a small library with tests, not a ready-made reader app. It uses the repository's local package; the same public APIs are available in the published 0.17.0 dependency.

CI runs both the package tests and the standalone public-API consumer on iOS Simulator, builds the package for macOS, and retains `.xcresult` artifacts. See [CI runs](https://github.com/CHANG-JUI-LIN/YueduCoreText/actions) for the tested revision, toolchain and outcome. No real-device performance claim is made.

For a bug report, [open an issue](https://github.com/CHANG-JUI-LIN/YueduCoreText/issues) with a minimal HTML/CSS sample, configuration, package/Xcode/iOS versions, expected result and screenshot. Supply only resources you have permission to share.

## License

[MPL-2.0](LICENSE). See [source provenance and dependency notice](ENGINE-NOTICE.md). Yuedu name and branding rights are not granted by the source license.
