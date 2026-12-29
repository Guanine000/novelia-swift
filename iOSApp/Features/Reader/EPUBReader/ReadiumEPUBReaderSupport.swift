import Combine
import OSLog
import ReadiumNavigator
import ReadiumShared
import ReadiumStreamer
import SwiftUI
import UIKit
import WebKit

extension ReadiumEPUBReaderModel {
    // MARK: 书签与书内搜索

    /// 书签与搜索使用的书籍身份：EPUB 为 `epub:<文件哈希>`，本地 TXT 为 `txt:<文件哈希>`；在线小说为 online:<小说 ID>。
    var bookmarkKey: String? { webContext?.bookKey ?? bookHash.map { "epub:\($0)" } ?? textBook?.bookmarkKey }
    var webChapterPaths: [String] {
        publication?.readingOrder.map { link in
            let path = EPUBContainer.normalizePath(EPUBContainer.stripFragment(link.href.removingPercentEncoding ?? link.href))
            return imageContainer?.spine.first(where: { $0.href == path || $0.href.hasSuffix("/" + path) || path.hasSuffix("/" + $0.href) })?.href ?? path
        } ?? []
    }
    var legacyBookmarkKey: String? { webContext == nil ? nil : bookHash.map { "epub:\($0)" } }
    var currentBookmarkKey: String? { currentPageRange.flatMap { webChapterID($0.chapter) } == nil ? (legacyBookmarkKey ?? bookmarkKey) : bookmarkKey }
    func webChapterID(_ index: Int) -> String? { textBook?.onlineNovel?.passageChapter(index) ?? webContext?.chapterID(index: index, paths: webChapterPaths) }
    func bookmarkIndex(_ bookmark: ReaderBookmark) -> Int? {
        if let novel = textBook?.onlineNovel { return novel.chapters.firstIndex { $0.id == bookmark.chapterID } }
        if let id = bookmark.chapterID { return webContext?.index(chapterID: id, paths: webChapterPaths) }
        return bookmark.chapterIndex
    }
    var isAtWebNovelEnd: Bool {
        guard onReachedEnd != nil, status == .ready,
              let locator, navigationIndex?.resourceIndex(for: locator.href) == chapterCount - 1,
              let page = chapterPageSelection().page else { return false }
        let scroll = page.scrollView
        // 横排到最右、或滚动/竖排到最底，都视为已到该资源末尾；只看横向会在滚动模式下误判为整章已读完。
        let atHorizontalEnd = scroll.bounds.width > 0
            && scroll.contentOffset.x.isFinite && scroll.contentSize.width.isFinite
            && scroll.contentOffset.x + scroll.bounds.width >= scroll.contentSize.width - 1
        let atVerticalEnd = scroll.bounds.height > 0
            && scroll.contentOffset.y.isFinite && scroll.contentSize.height.isFinite
            && scroll.contentOffset.y + scroll.bounds.height >= scroll.contentSize.height - 1
        return !page.isLoading && !scroll.isDecelerating && atHorizontalEnd && atVerticalEnd
    }


    var localRecapSource: LocalRecapSource? {
        guard status == .ready, let publication, publication.readingOrder.indices.contains(readingTimePoint.resource) else { return nil }
        let pageUpper = min(1, max(0, currentPageRange?.range.upperBound ?? readingTimePoint.fraction))
        if let book = textBook?.localRecapBook, let source = textBook?.source as? TextChapterSource {
            let unit = readingTimePoint.resource
            let chapter = source.tocEntry(containingUnit: unit) ?? 0
            let firstUnit = source.firstUnit(ofTOCEntry: chapter) ?? unit
            return .txt(book, title: source.bookTitle, chapter: chapter,
                        currentUnitInChapter: max(0, unit - firstUnit),
                        currentUnitFraction: pageUpper, pagedUnits: true,
                        projection: settings.projection)
        }
        guard let container = imageContainer, let hash = bookHash else { return nil }
        let href = publication.readingOrder[readingTimePoint.resource].href
        let path = EPUBContainer.normalizePath(EPUBContainer.stripFragment(href.removingPercentEncoding ?? href))
        let candidates = container.spine.indices.filter {
            container.spine[$0].href == path || container.spine[$0].href.hasSuffix("/" + path) || path.hasSuffix("/" + container.spine[$0].href)
        }
        guard candidates.count == 1 else { return nil }
        return .epub(container, hash: hash, currentSpine: candidates[0],
                     currentSpineProgression: pageUpper, projection: settings.projection)
    }
    var localTimeSource: LocalReadingTimeSource? {
        guard status == .ready else { return nil }
        let projection = settings.projection
        if let textBook, let metrics = textBook.localTimeMetrics,
           textBook.bookmarkKey?.hasPrefix("txt:") == true {
            return .init(id: (textBook.readiumIdentity ?? textBook.bookmarkKey!) + "|" + projection.identity,
                         load: { try await metrics(projection) })
        }
        guard let publication, let container = imageContainer, let hash = bookHash else { return nil }
        var spines = [Int](), starts = [Int](), previousGroup: Int?
        for (index, link) in publication.readingOrder.enumerated() {
            let path = EPUBContainer.normalizePath(EPUBContainer.stripFragment(link.href.removingPercentEncoding ?? link.href))
            let candidates = container.spine.indices.filter {
                container.spine[$0].href == path || container.spine[$0].href.hasSuffix("/" + path) || path.hasSuffix("/" + container.spine[$0].href)
            }
            // 无法唯一映射至本地 ZIP 资源就不估计，不通过 Publication 请求外部资源。
            guard candidates.count == 1 else { return nil }
            spines.append(candidates[0])
            let group = navigationIndex?.tocIndex(for: link.url())
            if index == 0 || group == nil || group != previousGroup { starts.append(index) }
            previousGroup = group
        }
        return .epub(url: container.fileURL, hash: hash, spines: spines, starts: starts, projection: projection)
    }

    var chapterCount: Int { publication?.readingOrder.count ?? 0 }

    /// 当前页在本章内的比例范围。Readium 不提供页尾位置，按该章位置数（约每 1024 字一个）估计页宽。
    var currentPageRange: (chapter: Int, range: Range<Double>)? {
        guard let locator else { return nil }
        return pageRange(for: locator)
    }

    /// 从真实 WebView 视口与内容总尺寸计算本章单屏页宽比例（与 Readium `utils.js` 进度口径一致）。
    func recordRealPageWidth(for locator: Locator, webView: WKWebView? = nil) {
        guard let index = navigationIndex?.resourceIndex(for: locator.href),
              let page = webView ?? chapterPageSelection().page else { return }
        let scroll = page.scrollView
        let isVerticalScroll = navigator?.settings.scroll == true && navigator?.settings.verticalText != true
        let viewport = isVerticalScroll ? scroll.bounds.height : scroll.bounds.width
        let total = isVerticalScroll ? scroll.contentSize.height : scroll.contentSize.width
        guard viewport > 1, total >= viewport - 1, viewport.isFinite, total.isFinite else { return }
        let ratio = min(1, max(0.0001, Double(viewport / max(total, viewport))))
        realPageWidthPerResource[index] = ratio
    }

    /// 按章节序号与章内起点比例计算这一页的比例范围。Readium 不提供页尾位置，
    /// 页宽优先取真实 WebView 视口比例，否则按该章位置数（约每 1024 字一个）估计。
    func pageRange(chapter index: Int, progression: Double) -> (chapter: Int, range: Range<Double>) {
        let lower = min(1, max(0, progression))
        let width = realPageWidthPerResource[index] ?? (1 / Double(max(positionsPerResource[index] ?? 1, 1)))
        // 非末页上界收窄微小余量，避免浮点误差把下一页起点的书签吞进上一页。
        let upper = (lower + width >= 0.999)
            ? 1.000_001
            : max(lower + 1e-6, lower + width - min(width * 0.01, 1e-4))
        return (index, lower..<upper)
    }

    func pageRange(for locator: Locator) -> (chapter: Int, range: Range<Double>)? {
        guard let index = navigationIndex?.resourceIndex(for: locator.href) else { return nil }
        return pageRange(chapter: index, progression: locator.locations.progression ?? 0)
    }

    /// 屏幕实际显示页在本章内的比例范围，与 Readium `utils.js` 的进度口径一致
    /// （横排分页为 `scrollX / scrollWidth`，竖向滚动为 `scrollY / scrollHeight`，RTL 取 `scrollX` 绝对值）。
    /// Readium 的 `locator` 位置回报在滚动动画结束后才到达（JS 进度、0.3 秒去抖与 0.1 秒轮询），
    /// 用户翻页后立即下拉书签会拿到上一页的旧进度，写入旧页、随后查询永远匹配不上；
    /// 因此书签丝带与下拉增删直接读可见 WebView 的实时滚动位置，不等待滞后的 `locator`。
    /// 可见页尚未就绪时退回 `currentPageRange`（与旧行为一致）。
    func livePageRange() -> (chapter: Int, range: Range<Double>)? {
        guard status == .ready, let page = chapterPageSelection().page,
              let index = page.url.flatMap({ navigationIndex?.resourceIndex(forDocumentURL: $0) })
                ?? locator.flatMap({ navigationIndex?.resourceIndex(for: $0.href) }) else { return currentPageRange }
        let webScroll = page.scrollView
        let isVerticalScroll = navigator?.settings.scroll == true && navigator?.settings.verticalText != true
        // 布局方向由 Readium 设置决定；触屏滚动偏移在 RTL 为负值，取绝对值与 utils.js 一致。
        let viewport = Double(isVerticalScroll ? webScroll.bounds.height : webScroll.bounds.width)
        let total = Double(isVerticalScroll ? webScroll.contentSize.height : webScroll.contentSize.width)
        let rawOffset = Double(abs(isVerticalScroll ? webScroll.contentOffset.y : webScroll.contentOffset.x))
        guard let progression = ReadiumLivePage.progression(offset: rawOffset, viewport: viewport, total: total,
                                                            scroll: navigator?.settings.scroll == true) else { return currentPageRange }
        // 同时刷新真实页宽缓存，保证范围上界与当前排版一致。
        realPageWidthPerResource[index] = min(1, max(0.0001, viewport / max(total, viewport)))
        return pageRange(chapter: index, progression: progression)
    }

    /// 指定 Locator 所在页是否已添加书签（与 `ReaderPullBookmark` 判定口径一致）。
    func isLocationBookmarked(_ locator: Locator) -> Bool {
        guard let page = pageRange(for: locator) else { return false }
        let chapterID = webChapterID(page.chapter)
        let key = chapterID == nil ? (legacyBookmarkKey ?? bookmarkKey) : bookmarkKey
        guard let key else { return false }
        return settings.bookmarks.hasBookmark(for: key, chapter: page.chapter, chapterID: chapterID, in: page.range)
    }

    /// 当前页开头附近的正文，作为书签摘要。Readium 没有页内文本接口：按章内比例从章节纯文本中截取，
    /// 读取失败时退回 Locator 自带的文本片段。
    /// 以实时页范围为准，避免翻页动画结束前 locator 尚未更新时摘到上一页的正文。
    func currentPageSnippet() async -> String {
        if let range = livePageRange(), let text = try? await chapterPlainText(range.chapter), !text.isEmpty {
            let utf16 = text.utf16
            let offset = EPUBChapterProgress.offset(progression: range.range.lowerBound, length: utf16.count)
            if let from = utf16.index(utf16.startIndex, offsetBy: offset, limitedBy: utf16.endIndex),
               let start = from.samePosition(in: text) {
                return String(text[start...].prefix(ReaderBookmark.maxSnippetLength))
            }
        }
        return String((locator?.text.highlight ?? locator?.text.after ?? "").prefix(ReaderBookmark.maxSnippetLength))
    }

    /// 目录显示的字数：EPUB 按原生容器的 spine 统计并缓存（目录项按文件路径换算 spine 序号），
    /// 再按展平目录的层级把父项展示为范围内的合计。TXT 由打开方提供；在线小说为 online:<小说 ID>。
    func tocWordCounts() async -> ReaderTOCWordCounts? {
        if let textBook { return await textBook.tocWordCounts?() }
        guard let container = imageContainer, let hash = bookHash else { return nil }
        let spines = toc.map { item -> Int? in
            let string = item.link.url().string
            let path = EPUBContainer.stripFragment(string.removingPercentEncoding ?? string)
            return container.spine.firstIndex { EPUBContainer.normalizePath(path) == $0.href || path.hasSuffix("/" + $0.href) }
        }
        return await BookWordCounter.epubTOCCounts(fileURL: container.fileURL, hash: hash,
                                                   entrySpines: spines, levels: toc.map(\.level))
    }

    /// 图片列表记录的是原生容器的 spine 序号；Readium 的 readingOrder 可能不含非线性条目，按文件路径换算。
    private func readingOrderIndex(forSpine spine: Int) -> Int? {
        guard let container = imageContainer, let publication, container.spine.indices.contains(spine) else { return nil }
        let href = container.spine[spine].href
        return publication.readingOrder.firstIndex { link in
            let string = link.url().string
            let path = string.removingPercentEncoding ?? string
            return EPUBContainer.normalizePath(path) == href || path.hasSuffix("/" + href)
        }
    }

    /// 图片所在章节的标题（spine 序号）。
    func imageChapterTitle(_ spine: Int) -> String? {
        readingOrderIndex(forSpine: spine).flatMap(chapterTitle)
    }

    /// 跳到图片所在页：先打开所在章节，再在页面中找到该图片并用 Readium 的定位脚本翻到它所在的页；
    /// 章节内容可能尚未就绪，找不到时稍后重试，仍找不到则停在章首。
    func jump(toImage entry: EPUBImageEntry) {
        if afterCurlRestores({ [weak self] in self?.jump(toImage: entry) }) { return }
        guard let spine = entry.spineIndex, let index = readingOrderIndex(forSpine: spine),
              let publication, let navigator else { return }
        markNavigation("navigate")
        Task { [weak self] in
            guard let base = await publication.locate(publication.readingOrder[index]) else { return }
            guard await self?.performJump(navigator, to: base.copy(locations: { $0.progression = 0 })) == true else { return }
            for _ in 0..<10 {
                guard let self else { return }
                if await scrollToImage(path: entry.path) { return }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
    }

    /// 在当前章节页面中查找包内路径为 `path` 的图片，并翻到它所在的页；找到返回 true。
    private func scrollToImage(path: String) async -> Bool {
        guard let navigator, let pathLiteral = Self.javaScriptStringLiteral(path) else { return false }
        let script = """
        (function(path) {
          path = path.toLowerCase();
          var elements = document.querySelectorAll('img, image');
          for (var i = 0; i < elements.length; i++) {
            var el = elements[i];
            var src = el.tagName.toLowerCase() === 'img'
              ? (el.currentSrc || el.src)
              : (el.getAttribute('xlink:href') || el.getAttributeNS('http://www.w3.org/1999/xlink', 'href') || el.getAttribute('href') || '');
            var resolved;
            try { resolved = decodeURIComponent(new URL(src, document.baseURI).pathname).toLowerCase(); } catch (e) { continue; }
            if (resolved === '/' + path || resolved.endsWith('/' + path)) {
              el.setAttribute('data-novelia-image-target', '1');
              var done = readium.scrollToLocator({ href: '#', locations: { cssSelector: '[data-novelia-image-target="1"]' } }, false);
              el.removeAttribute('data-novelia-image-target');
              return done === true;
            }
          }
          return false;
        })(\(pathLiteral))
        """
        if case .success(let value) = await navigator.evaluateJavaScript(script) { return (value as? Bool) == true }
        return false
    }

    /// 把字符串编码为 JavaScript 字符串字面量（经 JSON 转义）。
    private static func javaScriptStringLiteral(_ string: String) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: [string]),
              let array = String(data: data, encoding: .utf8) else { return nil }
        return String(array.dropFirst().dropLast())
    }

    func chapterTitle(_ index: Int) -> String? {
        guard let publication, publication.readingOrder.indices.contains(index) else { return nil }
        if let locator, navigationIndex?.resourceIndex(for: locator.href) == index,
           let current = currentTOCIndex, toc.indices.contains(current) {
            return toc[current].title
        }
        if let selected = navigationIndex?.tocIndex(atStartOfResource: index), toc.indices.contains(selected) {
            return toc[selected].title
        }
        return publication.readingOrder[index].title
    }

    /// 一章的纯文本：TXT 取生成的章节，EPUB 读取资源 HTML。
    func questionSource(cached: ((Int) async throws -> String)?) -> BookQuestionSource? {
        guard status == .ready, let index = currentPageRange?.chapter else { return nil }
        let load: @MainActor (Int) async throws -> RecapChapter = { [weak self] chapter in
            guard let self, chapter >= 0, chapter <= index else { throw CancellationError() }
            let text: String
            // 在线章节只走缓存闭包，缺失时不得回落到会请求服务器的章节加载器。
            if let cached { text = try await cached(chapter) }
            else { text = try await self.chapterPlainText(chapter) }
            return RecapChapter(index: chapter, title: self.chapterTitle(chapter) ?? "第 \(chapter + 1) 节", text: text)
        }
        let original = navigator
        return BookQuestionSource(chapter: index, prefix: { [weak self] in
            guard let self, let original, self.navigator === original,
                  let visible = await original.firstVisibleElementLocator(),
                  self.navigationIndex?.resourceIndex(for: visible.href) == index,
                  let item = try? await load(index) else { return 0 }
            return await self.visibleSourceOffset(in: item.text, navigator: original) ?? 0
        }, load: load, jump: { [weak self] hit in self?.showSearchHit(hit) })
    }

    func chapterPlainText(_ index: Int) async throws -> String {
        BookTextSearch.plainText(html: try await chapterMarkup(index))
    }

    private func chapterMarkup(_ index: Int) async throws -> String {
        if let source = textBook?.source { return try await source.chapterHTML(at: index) }
        guard let publication, publication.readingOrder.indices.contains(index),
              let resource = publication.get(publication.readingOrder[index]),
              case .success(let html) = await resource.read().asString() else { throw CancellationError() }
        return html
    }

    /// Readium 的位置回调还包含翻页、重排和卷页预览。只在主动定位成功后写入历史。
    @discardableResult
    func performJump(_ navigator: EPUBNavigatorViewController, to target: Locator) async -> Bool {
        guard self.navigator === navigator, !Task.isCancelled else { return false }
        let origin = navigator.currentLocation ?? locator
        guard await navigator.go(to: target), self.navigator === navigator, !Task.isCancelled else { return false }
        if let origin, origin != target { jumpHistory.record(origin) }
        return true
    }

    func followInternalLink(_ link: ReadiumShared.Link, onJump: @escaping () -> Void = {}) {
        guard let publication, let navigator else { return }
        markNavigation("navigate")
        Task {
            guard let target = await publication.locate(link),
                  await performJump(navigator, to: target) else { return }
            onJump()
        }
    }

    func returnToReading(_ direction: ReadingJumpDirection = .back) {
        if afterCurlRestores({ [weak self] in self?.returnToReading(direction) }) { return }
        var next = jumpHistory
        guard let navigator, let current = navigator.currentLocation ?? locator,
              let point = next.travel(direction, from: current) else { return }
        markNavigation("navigate")
        Task {
            guard await navigator.go(to: point), self.navigator === navigator, !Task.isCancelled else { return }
            jumpHistory = next
            navigator.apply(decorations: [], in: "book-search")
        }
    }

    func showSearchHit(_ hit: BookTextSearch.Hit) {
        if afterCurlRestores({ [weak self] in self?.showSearchHit(hit) }) { return }
        guard let publication, let navigator, publication.readingOrder.indices.contains(hit.chapterIndex) else { return }
        markNavigation("navigate")
        Task {
            guard let text = try? await chapterPlainText(hit.chapterIndex),
                  let base = await publication.locate(publication.readingOrder[hit.chapterIndex]) else { return }
            let source = text as NSString, length = hit.match.utf16.count
            guard hit.utf16Offset >= 0, hit.utf16Offset + length <= source.length,
                  source.substring(with: NSRange(location: hit.utf16Offset, length: length)) == hit.match else { return }
            let start = max(0, hit.utf16Offset - 80), end = min(source.length, hit.utf16Offset + length + 80)
            let target = base.copy(locations: { $0.progression = hit.progression }, text: {
                $0.before = source.substring(with: NSRange(location: start, length: hit.utf16Offset - start))
                $0.highlight = hit.match
                $0.after = source.substring(with: NSRange(location: hit.utf16Offset + length, length: end - hit.utf16Offset - length))
            })
            if await performJump(navigator, to: target) {
                navigator.apply(decorations: [Decoration(id: "search-hit", locator: target, style: .init(id: "novelia-search"))], in: "book-search")
            }
        }
    }

    // MARK: 标注

    /// 选中引文在章纯文本中的 UTF-16 范围。
    /// WebKit 跨段落选择会在块之间带换行，而纯文本提取直接拼接标签；统一交由 Core 的去空白偏移映射处理。
    private static func annotationRange(quote: String, in text: String, near progression: Double) -> NSRange? {
        ReaderAnnotationResolver.locateSelection(quote: quote, in: text, near: progression)
    }

    /// 保存当前选中文字。位置以章内纯文本 UTF-16 偏移与引文持久化，渲染时按引文重新定位。
    func addAnnotation(selection: Selection, editAfter: Bool = false, quick: Bool = false, bookmark: Bool = false) {
        guard let bookKey = bookmarkKey, let publication else { return }
        let selected = selection.locator
        let index = navigationIndex?.resourceIndex(for: selected.href) ?? currentPageRange?.chapter ?? 0
        var quote = (selected.text.highlight ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
#if DEBUG
        // 独立验证 App 固定跨段选区，避免模拟器拖动系统选柄时受字号和屏幕尺寸干扰。
        if Bundle.main.bundleIdentifier == "cc.novelia.ios.architecture-validation",
           ProcessInfo.processInfo.arguments.contains("-architectureParagraphMark") {
            quote = "远处的灯塔刚刚熄灭，潮水沿着石阶慢慢退去。邮差推着自行车穿过老街，在第一家开门的面包店前停下。他把信放在窗台上。收信人是个从来没有来过这里的旅客。那封信的背面画了一张地图"
        }
#endif
        guard !quote.isEmpty, publication.readingOrder.indices.contains(index) else { return }
        let progression = selected.locations.progression ?? 0
        let href = selected.href.string
        navigator?.clearSelection()
        Task { [weak self] in
            guard let self else { return }
            guard let text = try? await self.chapterPlainText(index),
                  let range = Self.annotationRange(quote: quote, in: text, near: progression) else {
                self.annotationError = "无法定位所选文字，请重新选择。"
                return
            }
            do {
                if bookmark {
                    guard let novel = self.textBook?.onlineNovel, let id = novel.passageChapter(index) else { return }
                    try self.settings.bookmarks.add(bookKey: bookKey, chapterIndex: index,
                        progression: Double(range.location) / Double(max(1, text.utf16.count)),
                        chapterTitle: novel.chapters[index].title, snippet: quote, chapterID: id)
                    return
                }
                let draft = try self.settings.annotations.prepare(
                    bookKey: bookKey, chapterIndex: index, chapterID: self.webChapterID(index),
                    resourceHref: href, progression: Double(range.location) / Double(max(1, text.utf16.count)),
                    range: range, quote: (text as NSString).substring(with: range), chapterText: text,
                    projectionIdentity: self.settings.projection.identity)
                self.activeAnnotation = try annotationEditorTarget(draft, store: self.settings.annotations, edit: editAfter, quick: quick)
            } catch {
                self.annotationError = error.localizedDescription
            }
        }
    }

    /// 跳到标注所在章节与位置；引文能解析时同时带上前后文，让 Readium 精确对齐。
    func jump(to annotation: ReaderAnnotation) {
        if afterCurlRestores({ [weak self] in self?.jump(to: annotation) }) { return }
        var index = annotation.chapterIndex
        if let online = textBook?.onlineNovel {
            guard let resolved = online.chapters.firstIndex(where: { $0.id == annotation.chapterID }) else {
                annotationError = "原章节已不在目录中，摘录快照仍然保留。"
                return
            }
            index = resolved
        }
        jump(toPassage: ReaderPassage(chapter: index, annotation: annotation))
    }

    func jump(toPassage passage: ReaderPassage) {
        if afterCurlRestores({ [weak self] in self?.jump(toPassage: passage) }) { return }
        guard let publication, let navigator, publication.readingOrder.indices.contains(passage.chapter) else { return }
        markNavigation("navigate")
        Task { [weak self] in
            guard let self else { return }
            guard let text = try? await self.chapterPlainText(passage.chapter),
                  let base = await publication.locate(publication.readingOrder[passage.chapter]) else { return }
            let source = text as NSString
            let before: String, highlight: String, after: String
            if let range = passage.match(in: text),
               NSMaxRange(range) <= source.length {
                let start = max(0, range.location - 80)
                let end = min(source.length, NSMaxRange(range) + 80)
                before = source.substring(with: NSRange(location: start, length: range.location - start))
                highlight = source.substring(with: range)
                after = source.substring(with: NSRange(location: NSMaxRange(range),
                                                       length: end - NSMaxRange(range)))
            } else {
                before = ""; highlight = ""; after = ""
            }
            let target = base.copy(locations: { $0.progression = passage.progression }, text: {
                guard !highlight.isEmpty else { return }
                $0.before = before
                $0.highlight = highlight
                $0.after = after
            })
            if passage.fromNoteCenter, highlight.isEmpty {
                self.annotationError = "未能精确匹配摘录，将按原章节位置定位。"
            }
            await self.performJump(navigator, to: target)
        }
    }

    /// 当前章的标注装饰。主阅读器与卷页预取导航器共用，保证快照里也带高亮。
    func annotationDecorations(chapter index: Int) async -> [Decoration] {
        guard let bookKey = bookmarkKey, let publication, publication.readingOrder.indices.contains(index) else { return [] }
        let annotations = settings.annotations.annotations(for: bookKey, chapter: index, chapterID: webChapterID(index))
        guard !annotations.isEmpty, let html = try? await chapterMarkup(index),
              let base = await publication.locate(publication.readingOrder[index]) else { return [] }
        let projection = BookTextSearch.AnnotationText(html: html)
        let source = projection.text as NSString
        var decorations: [Decoration] = []
        for annotation in annotations {
            guard let selection = ReaderAnnotationResolver.resolve(annotation, in: projection.text) else { continue }
            let style: Decoration.Style
            switch annotation.style {
            case .noteOnly: continue
            case .highlight: style = .highlight(tint: annotation.markUIColor)
            case .underline, .wavy:
                let css = ReaderAnnotation.normalizedHex(annotation.customColorHex).map { "#" + $0 } ?? annotation.color.lineCSS
                style = .init(id: .init(rawValue: "novelia-\(annotation.style.rawValue)"), config: css)
            }
            // 每段独立定位，before/after 限制在所属段落内，避免跨越 </p><p> 导致 DOM Locator.Text 匹配失败。
            for context in projection.segmentContexts(in: selection) {
                let range = context.range
                let start = max(context.paragraph.location, range.location - 80)
                let end = min(NSMaxRange(context.paragraph), NSMaxRange(range) + 80)
                let target = base.copy(locations: { $0.progression = Double(range.location) / Double(max(1, source.length)) }, text: {
                    $0.before = source.substring(with: NSRange(location: start, length: range.location - start))
                    $0.highlight = source.substring(with: range)
                    $0.after = source.substring(with: NSRange(location: NSMaxRange(range), length: end - NSMaxRange(range)))
                })
                decorations.append(Decoration(id: "\(annotation.id.uuidString):\(range.location)", locator: target, style: style))
            }
        }
        return decorations
    }

    func observeAnnotationInteractions(in group: String, of navigator: EPUBNavigatorViewController) {
        navigator.observeDecorationInteractions(inGroup: group) { [weak self] event in
            guard let self, let id = UUID(uuidString: String(event.decoration.id.prefix(36))) else { return }
            self.lastAnnotationDecorationTap = Date()
            self.activeAnnotation = self.settings.annotations.annotation(id: id).map { .init(draft: .init(editing: $0), quick: true) }
        }
    }

    /// 通过同 WebView JS 队列串行等待前面的 apply(decorations:in:) 完成注入后再通知卷页失效。
    private func notifyAnnotationDecorationsApplied(on navigator: EPUBNavigatorViewController, generation: UUID) {
        Task { [weak self, weak navigator] in
            guard let navigator else { return }
            _ = await navigator.evaluateJavaScript("void 0")
            guard let self, self.annotationRefreshGeneration == generation, self.navigator === navigator else { return }
            self.bumpAnnotationDecorationRevision()
        }
    }

    /// 只在当前章节套用高亮；换章或标注变化时重算。章节定位不到时清空，避免旧高亮留在新页面。
    func refreshAnnotationDecorations(force: Bool = false) {
        guard let navigator, let bookKey = bookmarkKey, let publication, let locator,
              let index = navigationIndex?.resourceIndex(for: locator.href),
              publication.readingOrder.indices.contains(index) else {
            annotationDecorationChapter = nil
            navigator?.apply(decorations: [], in: annotationDecorationGroup)
#if DEBUG
            appliedAnnotationDecorationCount = 0
#endif
            return
        }
        if !force, annotationDecorationChapter == index { return }
        if force { cachedChapterAnnotationDecorations.removeAll() }
        let previousChapter = annotationDecorationChapter
        annotationDecorationChapter = index
        let generation = UUID()
        annotationRefreshGeneration = generation
        guard !settings.annotations.annotations(for: bookKey, chapter: index, chapterID: webChapterID(index)).isEmpty else {
            // 文本相邻章均无装饰时，换章不改变已有纸面。保留已预热的后续页和回翻页。
            // 强制刷新（含编辑或删除标注）以及从有装饰的章节离开仍需清空并通知。
            let unchanged = textBook != nil && !force && cachedAnnotationDecorations == nil
                && previousChapter.flatMap { cachedChapterAnnotationDecorations[$0]?.isEmpty } == true
            cachedAnnotationDecorations = nil
            cachedChapterAnnotationDecorations[index] = []
            if unchanged { return }
            navigator.apply(decorations: [], in: annotationDecorationGroup)
#if DEBUG
            appliedAnnotationDecorationCount = 0
#endif
            notifyAnnotationDecorationsApplied(on: navigator, generation: generation)
            return
        }
        Task { [weak self, weak navigator] in
            guard let self, let navigator else { return }
            let decorations = await self.annotationDecorations(chapter: index)
            guard self.annotationRefreshGeneration == generation, self.navigator === navigator else { return }
            self.cachedAnnotationDecorations = (index, decorations)
            self.cachedChapterAnnotationDecorations[index] = decorations

            // Readium 只注入与同组旧状态有差异的装饰；重开书时首次注入可能早于正文装载而被丢弃。
            // 每次换一个新组名可强制重新注入，再清空旧组，避免重复高亮。
            let group = "user-annotations-\(generation.uuidString)"
            let previous = self.annotationDecorationGroup
            self.annotationDecorationGroup = group
            self.observeAnnotationInteractions(in: group, of: navigator)
            navigator.apply(decorations: decorations, in: group)
            if previous != group { navigator.apply(decorations: [], in: previous) }
#if DEBUG
            self.appliedAnnotationDecorationCount = decorations.count
#endif
            self.notifyAnnotationDecorationsApplied(on: navigator, generation: generation)
        }
    }

    func jump(toChapter index: Int, progression: Double) {
        if afterCurlRestores({ [weak self] in self?.jump(toChapter: index, progression: progression) }) { return }
        guard let publication, let navigator, publication.readingOrder.indices.contains(index) else { return }
        markNavigation("navigate")
        Task {
            guard let base = await publication.locate(publication.readingOrder[index]) else { return }
            await performJump(navigator, to: base.copy(locations: { $0.progression = min(1, max(0, progression)) }))
        }
    }

    func seek(to progression: Double) {
        if afterCurlRestores({ [weak self] in self?.seek(to: progression) }) { return }
        guard let publication, let navigator else { return }
        markNavigation("seek")
        Task {
            if let target = await publication.locate(progression: min(max(progression, 0), 1)) {
                await performJump(navigator, to: target)
            }
        }
    }

    var overallProgress: Double { locator?.locations.totalProgression ?? 0 }

    var locationDescription: String {
        // 生成书籍的位置列表按单元提供，不把它冒充为实际分页数。
        if textBook != nil { return "\(Int((overallProgress * 100).rounded()))%" }
        guard let position = locator?.locations.position, positionCount > 0 else {
            return "\(Int((overallProgress * 100).rounded()))%"
        }
        return "\(position) / \(positionCount)"
    }

    /// 当前章内进度（Locator progression），供底栏切换「本章进度」。
    var chapterProgressDescription: String {
        guard let progression = locator?.locations.progression else { return "本章 —" }
        return "本章 \(Int((progression * 100).rounded()))%"
    }

    /// 全书进度百分比，供底栏切换「全书进度」。
    var bookProgressDescription: String {
        "全书 \(Int((overallProgress * 100).rounded()))%"
    }

    var currentChapterTitle: String {
        if let index = currentTOCIndex, toc.indices.contains(index) { return toc[index].title }
        return locator?.title ?? bookTitle
    }

    // MARK: 进度

    var locatorKey: String? { bookHash.map(ReadiumLocatorKeys.bookLocator(hash:)) }
    var locatorTimeKey: String? { bookHash.map(ReadiumLocatorKeys.bookTime(hash:)) }

    func save(_ locator: Locator) {
        guard !readingSession.isClosedForExit,
              let hash = bookHash,
              let key = locatorKey, let timeKey = locatorTimeKey,
              let json = try? locator.jsonString() else { return }
        guard webContext == nil || pendingWebPositionWrite else { return }
        let spine = navigationIndex?.resourceIndex(for: locator.href) ?? 0
        readingSession.commitPosition(
            chapter: ReadingChapterIdentity(index: spine),
            expectedFileHash: hash,
            cause: .turn
        ) {
            pendingWebPositionWrite = false
            UserDefaults.standard.set(json, forKey: key)
            UserDefaults.standard.set(Date(), forKey: timeKey)
            settings.recordEPUBPosition(
                hash: hash, fraction: locator.locations.totalProgression ?? 0,
                spineIndex: spine, chapterOffset: nil, chapterProgression: locator.locations.progression, context: webContext, paths: webChapterPaths)
        }
    }

    /// 本机 Locator 优先；若 WebDAV 合并来的位置更新（例如来自旧引擎或其他设备），改按其恢复。
    func savedLocator(publication: Publication, hash: String) async -> Locator? {
        let defaults = UserDefaults.standard
        let synced = settings.epubPosition(hash: hash, context: webContext, paths: webChapterPaths)
        if !settings.missingWebEPUBChapter(context: webContext, paths: webChapterPaths), let key = locatorKey, let json = defaults.string(forKey: key),
           let value = try? JSONValue(jsonString: json),
           let saved = try? Locator(json: value, warnings: nil) {
            let savedAt = locatorTimeKey.flatMap { defaults.object(forKey: $0) as? Date } ?? .distantPast
            if synced.map({ $0.updatedAt <= savedAt.addingTimeInterval(1) }) ?? true {
                return saved
            }
        }
        guard let synced else { return nil }
        // 同一章内的比例：两个引擎都会写 chapterProgression；只有旧引擎的 UTF-16 偏移时，
        // 按去掉标签后的正文长度换算（偏移量度的是排版文本，不含 HTML 标签）。
        if let chapter = synced.chapterIndex, publication.readingOrder.indices.contains(chapter) {
            let link = publication.readingOrder[chapter]
            var progression = synced.chapterProgression
            if progression == nil, let offset = synced.chapterOffset,
               let resource = publication.get(link),
               case .success(let html) = await resource.read().asString() {
                progression = EPUBChapterProgress.progression(offset: offset, length: EPUBChapterProgress.textLength(html: html))
            }
            if let progression, let base = await publication.locate(link) {
                return base.copy(locations: { $0.progression = progression })
            }
            // 两者都没有时（例如 0.12.0（54）保存的位置），下方全书比例比章节开头更接近原位置。
            if (synced.fraction ?? 0) <= 0, let base = await publication.locate(link) {
                return base
            }
        }
        if let fraction = synced.fraction, fraction > 0 {
            return await publication.locate(progression: fraction)
        }
        return nil
    }

    // MARK: 错误

    enum ReadiumOpenError: LocalizedError {
        case invalidURL
        case asset(String)
        case parse(String)

        var errorDescription: String? {
            switch self {
            case .invalidURL: "文件路径无效。"
            case .asset(let detail): "无法读取 EPUB 文件：\(detail)"
            case .parse(let detail): "无法解析 EPUB：\(detail)"
            }
        }
    }

    static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
