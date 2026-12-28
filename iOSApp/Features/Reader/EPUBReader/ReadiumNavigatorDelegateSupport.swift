import Combine
import OSLog
import ReadiumNavigator
import ReadiumShared
import ReadiumStreamer
import SwiftUI
import UIKit
import WebKit

#if targetEnvironment(macCatalyst)
/// Readium 的滚动视图开始拖动时会清空选区。Mac 把按住主键的拖动交给正文，
/// 双指滚动、单击、右键和选区转标注仍由原有导航器处理。
@MainActor
final class ReadiumMouseSelection: NSObject, UIGestureRecognizerDelegate {
    private weak var model: ReadiumEPUBReaderModel?
    private weak var navigator: EPUBNavigatorViewController?
    private weak var page: WKWebView?
    private let pan = UIPanGestureRecognizer()
    private let bound = NSHashTable<UIPanGestureRecognizer>.weakObjects()
    private var start = CGPoint.zero
    private(set) var dragging = false

    init(model: ReadiumEPUBReaderModel, navigator: EPUBNavigatorViewController) {
        self.model = model
        self.navigator = navigator
        super.init()
        pan.allowedScrollTypesMask = []
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        pan.addTarget(self, action: #selector(move(_:)))
        navigator.view.addGestureRecognizer(pan)
    }

    func deferPaging(_ other: UIPanGestureRecognizer) {
        guard other !== pan, !bound.contains(other) else { return }
        bound.add(other)
        other.require(toFail: pan)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let root = pan.view, model?.curlBusy == false else { return false }
        let point = pan.location(in: root)
        let delta = pan.translation(in: root)
        let origin = CGPoint(x: point.x - delta.x, y: point.y - delta.y)
        var target = root.hitTest(origin, with: nil)
        while let view = target, view !== root {
            if let web = view as? WKWebView {
                page = web
                start = web.convert(origin, from: root)
                return !web.isLoading
            }
            target = view.superview
        }
        return false
    }

    func cancel() {
        dragging = false
        page = nil
    }

    @objc private func move(_ recognizer: UIPanGestureRecognizer) {
        if recognizer.state == .cancelled || recognizer.state == .failed {
            cancel()
            navigator?.clearSelection()
            return
        }
        guard let page, page.bounds.width > 0, page.bounds.height > 0 else { cancel(); return }
        dragging = recognizer.state != .ended
        let end = recognizer.location(in: page)
        // 用可视区比例换算 CSS 像素，避免窗口缩放、双栏和水平滚动后重复叠加偏移。
        let arguments: [String: Any] = [
            "ax": (start.x - page.bounds.minX) / page.bounds.width,
            "ay": (start.y - page.bounds.minY) / page.bounds.height,
            "bx": (end.x - page.bounds.minX) / page.bounds.width,
            "by": (end.y - page.bounds.minY) / page.bounds.height,
        ]
        page.callAsyncJavaScript(Self.selectText, arguments: arguments, in: nil, in: .defaultClient, completionHandler: nil)
    }

    // 只设置真实 DOM 选区，不修改书籍内容；反向拖动也保留按下时的锚点。
    private static let selectText = """
    // WebKit 可能在按下右键到展示菜单之间改选光标下的词。只保护选区内部的右键，
    // 其他位置仍允许系统选词。监听器仅在本章独立脚本环境中安装一次。
    if (!window.noveliaSelectionGuard) {
        window.noveliaSelectionGuard = true;
        let saved = null;
        document.addEventListener('pointerdown', e => {
            saved = null;
            if (e.button !== 2 && !(e.button === 0 && e.ctrlKey)) return;
            const selection = getSelection();
            if (!selection || selection.isCollapsed || !selection.rangeCount) return;
            const range = selection.getRangeAt(0);
            if (Array.from(range.getClientRects()).some(r =>
                e.clientX >= r.left && e.clientX <= r.right && e.clientY >= r.top && e.clientY <= r.bottom)) {
                saved = range.cloneRange();
            }
        }, true);
        document.addEventListener('contextmenu', () => {
            const range = saved;
            saved = null;
            if (!range || !range.commonAncestorContainer.isConnected) return;
            const selection = getSelection();
            const current = selection?.rangeCount ? selection.getRangeAt(0) : null;
            if (selection && (!current || current.compareBoundaryPoints(Range.START_TO_START, range) !== 0
                || current.compareBoundaryPoints(Range.END_TO_END, range) !== 0)) {
                selection.setBaseAndExtent(range.startContainer, range.startOffset, range.endContainer, range.endOffset);
            }
        }, true);
    }
    const caret = (x, y) => document.caretRangeFromPoint(
        Math.max(0, Math.min(innerWidth - 1, x * innerWidth)),
        Math.max(0, Math.min(innerHeight - 1, y * innerHeight)));
    const a = caret(ax, ay), b = caret(bx, by), s = getSelection();
    if (!a || !b || !s || a.startContainer.parentElement?.closest('input,textarea,button,select,[contenteditable=true]')) return '';
    s.setBaseAndExtent(a.startContainer, a.startOffset, b.startContainer, b.startOffset);
    """
}
#endif

// MARK: - 导航器回调

extension ReadiumEPUBReaderModel: EPUBNavigatorDelegate {
    func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
        guard (navigator as AnyObject) === self.navigator else { return }
        if viewportRestoration != nil {
            makeWebViewsTransparent()
            reapplyPageBackgrounds()
            return
        }
        if let preview = curlPreview, preview.snapshot === preview.navigator, !preview.committing {
            makeWebViewsTransparent()
            reapplyPageBackgrounds()
            return
        }
        let previous = self.locator
#if targetEnvironment(macCatalyst)
        if previous != locator { mouseSelection?.cancel() }
#endif
        logLocationChange(from: previous, to: locator)
        recordRealPageWidth(for: locator)
        self.locator = locator
        refreshReadiumTOCHighlight(for: locator, measure: true)
        if let chapter = navigationIndex?.resourceIndex(for: locator.href), chapter != annotationDecorationChapter {
            refreshAnnotationDecorations()
        }
        warmAdjacentChapterAnnotations(around: locator)
        if textBook != nil {
            if previous != locator { saveTextPosition(locator) }
        } else if !receivedBookLocation {
            // 打开或恢复时不写入：同步前打开书若写入当前时间，会让本机旧进度盖过其他设备较新的进度。
            receivedBookLocation = true
            let spine = navigationIndex?.resourceIndex(for: locator.href) ?? 0
            readingSession.finishRestoration(chapter: ReadingChapterIdentity(index: spine))
        } else if previous != locator {
            save(locator)
        }
        makeWebViewsTransparent()
        // 旋转会改变横竖屏背景图片的取用，位置回报时顺带重新套用规则。
        reapplyPageBackgrounds()
#if DEBUG
        refreshPaginationValidation()
#endif
    }

    /// 丢掉上一轮排版的锚点几何，并让还在飞的脚本结果失效。
    func invalidateTOCGeometry() {
        tocMeasuredResource = nil
        tocMeasuredAnchors = [:]
        tocMeasureGeneration += 1
    }

    func resetTOCGeometry() {
        invalidateTOCGeometry()
        currentTOCIndex = nil
    }

    /// 页首语义：用当前资源已测到的锚点前缘，和这次位置回报的视口起点比较。
    /// 几何尚未返回时回退到该文件第一项。同一资源只有一项时不读 DOM。
    func refreshReadiumTOCHighlight(for locator: Locator, measure: Bool) {
        guard let index = navigationIndex, let resource = index.resourceIndex(for: locator.href) else {
            currentTOCIndex = navigationIndex?.tocIndex(for: locator.href)
            return
        }
        let needsMeasure = index.needsLayoutMeasurement(resource: resource)
        let measurements: [String: Double]? = needsMeasure
            ? (tocMeasuredResource == resource ? tocMeasuredAnchors : nil)
            : [:]
        let viewport: Double? = needsMeasure
            ? (measurements == nil ? nil : (locator.locations.progression ?? 0))
            : (locator.locations.progression ?? 0)
        let current = index.highlightIndex(resource: resource, viewportProgression: viewport, measurements: measurements)
        if currentTOCIndex != current {
            currentTOCIndex = current
        }
        guard measure, needsMeasure else { return }
        scheduleTOCGeometryMeasure(resource: resource)
    }

    /// 只查询真实导航器当前已加载的 spread。仿真翻页快照、视口恢复和过期代次的结果不写回。
    func scheduleTOCGeometryMeasure(resource: Int) {
        guard let index = navigationIndex else { return }
        let ids = index.fragmentIDs(inResource: resource)
        guard !ids.isEmpty, let script = ReadiumTOCGeometryScript.source(fragmentIDs: ids) else { return }
        tocMeasureGeneration += 1
        let token = ReadiumTOCMeasureToken(generation: tocMeasureGeneration, resource: resource)
        Task { @MainActor [weak self] in
            guard let self, self.acceptsTOCMeasure(token), let navigator = self.navigator else { return }
            let result = await navigator.evaluateJavaScript(script)
            guard self.acceptsTOCMeasure(token) else { return }
            let json: String?
            if case .success(let value) = result {
                json = value as? String ?? (value as? NSString).map { $0 as String }
            } else {
                json = nil
            }
            guard let json, let snapshot = ReadiumTOCGeometryScript.parse(jsonString: json),
                  self.acceptsTOCMeasure(token),
                  let href = AnyURL(string: snapshot.href),
                  self.navigationIndex?.resourceIndex(for: href) == token.resource else { return }
            self.tocMeasuredResource = token.resource
            self.tocMeasuredAnchors = snapshot.found
            guard let index = self.navigationIndex else { return }
            let current = index.highlightIndex(resource: token.resource,
                                               viewportProgression: snapshot.viewportProgression,
                                               measurements: snapshot.found)
            if self.currentTOCIndex != current {
                self.currentTOCIndex = current
            }
        }
    }

    func acceptsTOCMeasure(_ token: ReadiumTOCMeasureToken) -> Bool {
        guard let locator, let resource = navigationIndex?.resourceIndex(for: locator.href) else { return false }
        let reusingNavigatorForPreview = curlPreview.map { $0.snapshot === $0.navigator && !$0.committing } ?? false
        let realNavigator = !reusingNavigatorForPreview && viewportRestoration == nil
        return ReadiumTOCMeasureGate.shouldApply(
            requested: token,
            latest: ReadiumTOCMeasureToken(generation: tocMeasureGeneration, resource: resource),
            queriedRealNavigator: realNavigator
        )
    }

    /// 上下边距从安全区边缘起算，与 YueduCoreText 阅读器一致，章节名与正文不再重叠。
    /// Readium 默认取安全区与配置边距的较大值，会让正文顶到章节名所在位置。
    func navigatorContentInset(_ navigator: VisualNavigator) -> UIEdgeInsets? {
        let safeArea = (navigator as? UIViewController)?.view.window?.safeAreaInsets
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)?.safeAreaInsets
            ?? .zero
        let topSafeArea = EPUBReaderStyle.effectiveTopSafeArea(safeArea.top)
        return UIEdgeInsets(top: topSafeArea + style.topMargin, left: 0,
                            bottom: safeArea.bottom + style.bottomMargin, right: 0)
    }

    /// Readium 每次应用设置都会把根视图涂成背景色；清空以露出宿主绘制的阅读背景。
    func navigator(_ navigator: VisualNavigator, presentationDidChange presentation: VisualNavigatorPresentation) {
        guard (navigator as AnyObject) === self.navigator else { return }
        (navigator as? UIViewController)?.view.backgroundColor = .clear
        // 字号、边距或滚动/分页切换会改变栏宽，旧的锚点前缘进度与单屏页宽不能再沿用。
        invalidateTOCGeometry()
        realPageWidthPerResource.removeAll()
        if let locator {
            recordRealPageWidth(for: locator)
            refreshReadiumTOCHighlight(for: locator, measure: true)
        }
        // 重开书时首次位置回报可能早于 WebView 完成排版，装饰会被随后加载的页面覆盖；排版变化后重套一次。
        refreshAnnotationDecorations(force: true)
    }

    func navigator(_ navigator: Navigator, presentError error: NavigatorError) {
        Self.logger.error("Readium navigator error: \(String(describing: error), privacy: .public)")
    }

    func navigator(_ navigator: Navigator, didFailToLoadResourceAt href: RelativeURL, withError error: ReadError) {
        guard (navigator as AnyObject) === self.navigator else { return }
        if textBook != nil {
            failedTextHref = href
            textLoadFailure = "章节加载失败：\(String(describing: error))"
        } else if status == .ready,
                  publication?.readingOrder.contains(where: { $0.url().string.hasSuffix(href.string) }) == true {
            // 预检之后仍可能遇到读取失败，不能让导航器停在加载态：
            // 转成失败页，提供重新打开／复制错误说明／关闭阅读器。
            status = .failed("章节加载失败：\(href.string)。\(Self.diagnosticReason(error))")
        }
        Self.logger.error("Readium failed to load \(href.string, privacy: .private): \(String(describing: error), privacy: .public)")
        let resource = publication?.readingOrder.firstIndex { $0.url().string.hasSuffix(href.string) } ?? -1
        Self.shareable.error(ReaderDiagnosticMessage.readiumResourceLoadFailed(resource: resource))
    }

    /// 注脚不跳转，改为在注释标记旁弹出气泡显示纯文本。
    func navigator(_ navigator: Navigator, shouldNavigateToNoteAt link: ReadiumShared.Link, content: String, referrer: String?) -> Bool {
        let text = Self.plainText(fromHTML: content)
        activeNote = EPUBNote(text: text.isEmpty ? "（注释内容为空）" : text, anchor: lastTapWindowRect)
        return false
    }

    /// 未标 `epub:type="noteref"` 的注释链接（多看、Sigil 注释插件等）：目标是注释正文时
    /// 同样以气泡浮层显示；在线分页折叠插图链接则直接弹出远程图片查看器。
    func navigator(_ navigator: VisualNavigator, shouldNavigateToLink link: ReadiumShared.Link) -> Bool {
        if let textSource = textBook?.source as? TextChapterSource,
           let remoteURL = textSource.illustrationURL(forActionHref: link.href) {
            let chapter = locator.flatMap { navigationIndex?.resourceIndex(for: $0.href) } ?? 0
            remoteIllustration = IllustrationViewerPresentation(
                urls: textSource.chapterIllustrationURLs(forChapter: chapter),
                start: remoteURL
            )
            return false
        }
        guard textBook == nil, let publication,
              let url = AnyURL(string: link.href), let id = url.fragment, !id.isEmpty else {
            followInternalLink(link)
            return false
        }
        let anchor = lastTapWindowRect
        Task { [weak self] in
            let html = try? await publication.get(url.removingFragment())?.read().asString().get()
            guard let self else { return }
            if let html, let note = EPUBFootnoteTarget.noteHTML(id: id, inDocument: html) {
                let text = Self.plainText(fromHTML: note)
                if !text.isEmpty {
                    activeNote = EPUBNote(text: text, anchor: anchor)
                    return
                }
            }
            self.followInternalLink(link)
        }
        return false
    }

    /// 拦截自定义插图链接（Readium 对外部 scheme 走 `presentExternalURL`）；普通 http(s) 链接仍交给系统打开。
    func navigator(_ navigator: Navigator, presentExternalURL url: URL) {
        if let textSource = textBook?.source as? TextChapterSource,
           let remoteURL = textSource.illustrationURL(forActionHref: url.absoluteString) {
            let chapter = locator.flatMap { navigationIndex?.resourceIndex(for: $0.href) } ?? 0
            remoteIllustration = IllustrationViewerPresentation(
                urls: textSource.chapterIllustrationURLs(forChapter: chapter),
                start: remoteURL
            )
            return
        }
        if ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            UIApplication.shared.open(url)
        }
    }

    /// 新章节的 WebView 创建时触发（此时已开始加载，注入的脚本不保证作用于当页，
    /// 所以根背景透明改由 RS__backgroundColor 在 HTML 注入阶段完成，见 makeNavigator）。
    func navigator(_ navigator: EPUBNavigatorViewController, setupUserScripts userContentController: WKUserContentController) {
        guard navigator === self.navigator else { return }
        // 此回调在新章节的 WebView 创建时触发；待其加入视图层级后再设为透明。
        createdWebViews += 1
        Self.shareable.notice(ReaderDiagnosticMessage.readiumWebViewCreated(count: createdWebViews))
        DispatchQueue.main.async { [weak self] in self?.makeWebViewsTransparent() }
    }

    /// WebView 加载完成后读取 html（ReadiumCSS 已设透明）或 body 的计算底色。
    /// 相邻章节预加载时就已读好，翻页滑入时边距颜色与书页同步出现。
    private func observePageBackground(of webView: WKWebView) {
        guard pageLoadObservations.object(forKey: webView) == nil else { return }
        let observation = webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] webView, _ in
            DispatchQueue.main.async {
                guard let self, !webView.isLoading, webView.url != nil else { return }
                self.readPageBackground(of: webView)
                // 离屏邻章加载不会改变当前章标注。此时强制重注会令正在准备的跨章纸面失效。
                // 真正进入邻章后由 locationDidChange 刷新；资源不明确时仍保留原有重注。
                if self.textBook != nil, let url = webView.url, let locator = self.locator,
                   let loaded = self.navigationIndex?.resourceIndex(forDocumentURL: url),
                   let current = self.navigationIndex?.resourceIndex(for: locator.href), loaded != current { return }
                // 章节 WebView 装载完成后再套标注；重开书时首次 apply 往往早于正文装载。
                self.refreshAnnotationDecorations(force: true)
            }
        }
        pageLoadObservations.setObject(observation, forKey: webView)
    }

    func readPageBackground(of webView: WKWebView) {
        let rule = ReaderBookBackgroundFollow(storedValue: UserDefaults.standard.string(forKey: SettingsKey.readerBookBackgroundFollow))
        let revision = navigatorRevision
        let script = EPUBReadiumPageBackground.script(
            ignoresNearWhite: rule == .ignoreNearWhite, threshold: ReaderBookBackgroundFollow.nearWhiteThreshold)
        webView.evaluateJavaScript(script) { [weak self, weak webView] result, _ in
            guard let self, let webView, self.navigatorRevision == revision,
                  rule == ReaderBookBackgroundFollow(storedValue: UserDefaults.standard.string(forKey: SettingsKey.readerBookBackgroundFollow)) else { return }
            let color = (result as? String).flatMap(Self.opaqueColor(fromCSS:))
            if let color { self.pageBackgrounds.setObject(color, forKey: webView) } else { self.pageBackgrounds.removeObject(forKey: webView) }
            self.applyPageBackground(to: webView)
        }
    }

    /// 按“书页底色铺满四周”规则给章节视图上色；不跟随时保持透明，露出宿主阅读背景。
    private func applyPageBackground(to webView: WKWebView) {
        guard let spreadView = webView.superview else { return }
        var followed: UIColor?
        if let color = pageBackgrounds.object(forKey: webView) {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            let bounds = navigator?.view.bounds ?? spreadView.bounds
            let hasImage = backgrounds.image(dark: isDarkMode, landscape: bounds.width > bounds.height) != nil
            let rule = ReaderBookBackgroundFollow(storedValue: UserDefaults.standard.string(forKey: SettingsKey.readerBookBackgroundFollow))
            if rule.follows(red: red, green: green, blue: blue, hasBackgroundImage: hasImage) { followed = color }
        }
        if spreadView.backgroundColor != (followed ?? .clear) { spreadView.backgroundColor = followed ?? .clear }
    }

    /// 阅读背景或深浅色变化后，按现有底色重新套用规则。
    func reapplyPageBackgrounds() {
        for case let webView as WKWebView in pageBackgrounds.keyEnumerator().allObjects {
            applyPageBackground(to: webView)
        }
    }

    /// 解析 `rgb(r, g, b)`／`rgba(r, g, b, a)`；透明或无法解析时返回 nil。
    static func opaqueColor(fromCSS css: String) -> UIColor? {
        guard let open = css.firstIndex(of: "("), let close = css.lastIndex(of: ")"), open < close else { return nil }
        let parts = css[css.index(after: open)..<close].split(separator: ",")
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count >= 3 else { return nil }
        let alpha = parts.count > 3 ? parts[3] : 1
        guard alpha > 0 else { return nil }
        return UIColor(red: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: alpha)
    }

    /// Readium 只为固定版式书籍关闭 WebView 的不透明绘制；流式书籍的 WebView 会画出
    /// 自己的底色盖住阅读背景，因此逐个关闭。导航器根视图在 viewDidLoad 时也会涂成主题底色，
    /// 而首次打开不会触发 presentationDidChange，这里一并清空，否则 WebView 四周的边距露出白底。
    private func makeWebViewsTransparent() {
        guard let root = navigator?.view else { return }
        if root.backgroundColor != .clear { root.backgroundColor = .clear }
        var stack: [UIView] = [root]
        while let view = stack.popLast() {
            if let webView = view as? WKWebView { observePageBackground(of: webView) }
            if let webView = view as? WKWebView, webView.isOpaque {
                webView.isOpaque = false
                webView.underPageBackgroundColor = .clear
            }
            if let scrollView = view as? UIScrollView {
                gestureProbe.attach(to: scrollView.panGestureRecognizer)
                #if targetEnvironment(macCatalyst)
                mouseSelection?.deferPaging(scrollView.panGestureRecognizer)
                #endif
            }
            stack.append(contentsOf: view.subviews)
        }
    }

    private static func plainText(fromHTML html: String) -> String {
        guard let data = html.data(using: .utf8),
              let attributed = try? NSAttributedString(
                data: data,
                options: [.documentType: NSAttributedString.DocumentType.html,
                          .characterEncoding: String.Encoding.utf8.rawValue],
                documentAttributes: nil) else {
            return html
        }
        return attributed.string.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// ReadiumCSS 的颜色类型只输出 #RRGGBB；根背景需要 `transparent`。
struct TransparentCSSColor: CSSColor {
    func css() -> String? { "transparent" }
}


/// 给 Readium 内部滚动视图的拖动手势追加观察目标，只在开始拖动时回调（是否取消由回调决定）；
/// 同时在导航器根视图挂载不拦截触摸的点按观察器，记录每次点按在窗口坐标系中的位置（WebKit 点击 `<a>` 链接时
/// Readium 的 JS tap 事件不会触发，需由原生手势提前记录注脚锚点）。
@MainActor
final class ReadiumGestureProbe: NSObject, UIGestureRecognizerDelegate {
    private let onBegan: (UIPanGestureRecognizer) -> Void
    private let onTapLocation: (CGRect) -> Void
    private let onTapPoint: (CGPoint) -> Void
    private let attached = NSHashTable<UIGestureRecognizer>.weakObjects()
    private let tapAttachedViews = NSHashTable<UIView>.weakObjects()

    init(onBegan: @escaping (UIPanGestureRecognizer) -> Void,
         onTapLocation: @escaping (CGRect) -> Void = { _ in },
         onTapPoint: @escaping (CGPoint) -> Void = { _ in }) {
        self.onBegan = onBegan
        self.onTapLocation = onTapLocation
        self.onTapPoint = onTapPoint
    }

    func attach(to recognizer: UIPanGestureRecognizer) {
        guard !attached.contains(recognizer) else { return }
        attached.add(recognizer)
        recognizer.addTarget(self, action: #selector(handle(_:)))
    }

    func attachTapObserver(to view: UIView) {
        guard !tapAttachedViews.contains(view) else { return }
        tapAttachedViews.add(view)
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = self
        view.addGestureRecognizer(tap)
    }

    @objc private func handle(_ recognizer: UIPanGestureRecognizer) {
        if recognizer.state == .began { onBegan(recognizer) }
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, let view = recognizer.view else { return }
        let point = recognizer.location(in: view)
        let rect = view.convert(CGRect(origin: point, size: .zero).insetBy(dx: -8, dy: -10), to: nil)
        onTapLocation(rect)
        onTapPoint(point)
    }

    nonisolated func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                                       shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

// MARK: - 仿真翻页的独立预取与落页事务

extension ReadiumEPUBReaderModel {
    var curlRightToLeft: Bool { navigator?.settings.readingProgression == .rtl }
    func curlForward(atRightEdge right: Bool) -> Bool { right != curlRightToLeft }

    /// 仿真翻页当前书是否可用。竖排书被 Readium 强制为滚动（CSS 多栏不支持竖排分页），
    /// `ReadiumPageCurlController.available` 恒为 false；开关若仍可点，用户只会看到「开了没反应」。
    /// 导航器尚未建立时按可用处理，避免开书瞬间设置项闪烁成不可用。
    var supportsPageCurl: Bool {
        guard let navigator else { return true }
        return navigator.settings.verticalText == false && navigator.settings.scroll == false
    }
    var curlPaperColor: UIColor {
        UIColor(backgrounds.color(dark: isDarkMode,
            fallback: settings.appearance.background(system: isDarkMode ? .dark : .light)))
    }
    func curlPaperBackground(size: CGSize) -> UIImage? {
        backgrounds.image(dark: isDarkMode, landscape: size.width > size.height)
    }
    var curlAppearanceKey: String {
        // 缓存键必须稳定；未排序的 JSON 会让同一份样式反复失效并阻塞用户翻页。
        // 末尾附带主导航器的标注装饰修订号与书签修订号，确保增删改完成后自动失效旧卷页快照。
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return ((try? encoder.encode(style).base64EncodedString()) ?? "")
            + "|\(isDarkMode)|\(backgrounds.revision)|\(UserDefaults.standard.string(forKey: SettingsKey.readerBookBackgroundFollow) ?? "")|\(annotationDecorationRevision)|\(bookmarkRevision)"
    }

    func afterCurlRestores(_ action: @escaping @MainActor () -> Void) -> Bool {
        guard curlBusy, let cancelCurl else { return false }
        Task { await cancelCurl(); action() }
        return true
    }

    /// 影子导航器每次套用装饰都更换组名，再清空旧组，强制 Readium 重新注入 DOM 避免同组 diff 跳过。
    private func applyCurlSnapshotDecorations(_ decorations: [Decoration], to snapshot: EPUBNavigatorViewController) {
        let group = "user-annotations-preview-\(UUID().uuidString)"
        let previous = curlSnapshotDecorationGroup
        curlSnapshotDecorationGroup = group
        snapshot.apply(decorations: decorations, in: group)
        if previous != group { snapshot.apply(decorations: [], in: previous) }
    }

    /// 预取导航器由卷页宿主持有，仅复用 Publication 与配置，不参与模型进度或正文交互。
    func makeCurlSnapshotNavigator() throws -> EPUBNavigatorViewController? {
        guard let publication, let locator else { return nil }
        // 影子导航保留前1个位置，并提前2个位置预加载后一章，使翻近章末时下一章 WebView 已提前挂载排版。
        var config = navigatorConfiguration()
        config.preloadPreviousPositionCount = 1
        config.preloadNextPositionCount = 2
        let snapshot = try EPUBNavigatorViewController(publication: publication, initialLocation: locator, config: config)
        snapshot.delegate = self
        // 卷页快照直接截取自这个导航器；先补上与主阅读器相同的标注，否则动画期间高亮会消失。
        let index = navigationIndex?.resourceIndex(for: locator.href) ?? 0
        if let cached = cachedChapterAnnotationDecorations[index] {
            applyCurlSnapshotDecorations(cached, to: snapshot)
        } else if let cached = cachedAnnotationDecorations, cached.chapter == index {
            applyCurlSnapshotDecorations(cached.decorations, to: snapshot)
        } else {
            let generation = annotationRefreshGeneration
            Task { [weak self, weak snapshot] in
                guard let self, let snapshot else { return }
                let decorations = await self.annotationDecorations(chapter: index)
                guard self.annotationRefreshGeneration == generation else { return }
                self.cachedChapterAnnotationDecorations[index] = decorations
                self.applyCurlSnapshotDecorations(decorations, to: snapshot)
            }
        }
        return snapshot
    }

    func curlSnapshotBackground(_ web: WKWebView) async -> UIColor? {
        let urlKey = web.url?.absoluteString ?? ""
        let appearance = curlAppearanceKey
        if !urlKey.isEmpty,
           let cached = curlWebBackgrounds.object(forKey: web) as? CachedCurlWebBackground,
           cached.url == urlKey, cached.appearanceKey == appearance {
            return cached.color
        }
        let rule = ReaderBookBackgroundFollow(storedValue: UserDefaults.standard.string(forKey: SettingsKey.readerBookBackgroundFollow))
        let script = EPUBReadiumPageBackground.script(ignoresNearWhite: rule == .ignoreNearWhite, threshold: ReaderBookBackgroundFollow.nearWhiteThreshold)
        let result: String? = await withCheckedContinuation { continuation in
            web.evaluateJavaScript(script) { value, _ in continuation.resume(returning: value as? String) }
        }
        let computed: UIColor?
        if let result, let color = Self.opaqueColor(fromCSS: result) {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            let bounds = navigator?.view.bounds ?? web.bounds
            let hasImage = backgrounds.image(dark: isDarkMode, landscape: bounds.width > bounds.height) != nil
            computed = rule.follows(red: r, green: g, blue: b, hasBackgroundImage: hasImage) ? color : nil
        } else {
            computed = nil
        }
        if !urlKey.isEmpty {
            curlWebBackgrounds.setObject(CachedCurlWebBackground(url: urlKey, appearanceKey: appearance, color: computed) as AnyObject, forKey: web)
        }
        return computed
    }

    /// 临近章首/章尾或短章节时，在后台提前解析相邻章的摘录高亮，消除跨章快照等待。
    func warmAdjacentChapterAnnotations(around locator: Locator) {
        guard let bookKey = bookmarkKey, let publication,
              let index = navigationIndex?.resourceIndex(for: locator.href) else { return }
        let progression = locator.locations.progression ?? 0
        let shortChapter = (positionsPerResource[index] ?? 1) <= 3
        var neighbors: [Int] = []
        if (shortChapter || progression >= 0.7), publication.readingOrder.indices.contains(index + 1) {
            neighbors.append(index + 1)
        }
        if (shortChapter || progression <= 0.3), publication.readingOrder.indices.contains(index - 1) {
            neighbors.append(index - 1)
        }
        for neighbor in neighbors where cachedChapterAnnotationDecorations[neighbor] == nil {
            if settings.annotations.annotations(for: bookKey, chapter: neighbor, chapterID: webChapterID(neighbor)).isEmpty {
                cachedChapterAnnotationDecorations[neighbor] = []
                continue
            }
            let generation = annotationRefreshGeneration
            Task { [weak self] in
                guard let self else { return }
                let decorations = await self.annotationDecorations(chapter: neighbor)
                guard self.annotationRefreshGeneration == generation else { return }
                self.cachedChapterAnnotationDecorations[neighbor] = decorations
            }
        }
    }

    func syncCurlSnapshotAnnotations(in snapshot: EPUBNavigatorViewController, locator: Locator) async {
        guard let index = navigationIndex?.resourceIndex(for: locator.href) else { return }
        if let cached = cachedChapterAnnotationDecorations[index] {
            applyCurlSnapshotDecorations(cached, to: snapshot)
        } else if let cached = cachedAnnotationDecorations, cached.chapter == index {
            cachedChapterAnnotationDecorations[index] = cached.decorations
            applyCurlSnapshotDecorations(cached.decorations, to: snapshot)
        } else if let bookKey = bookmarkKey, !settings.annotations.annotations(for: bookKey, chapter: index, chapterID: webChapterID(index)).isEmpty {
            let generation = annotationRefreshGeneration
            let decorations = await annotationDecorations(chapter: index)
            guard annotationRefreshGeneration == generation else { return }
            cachedChapterAnnotationDecorations[index] = decorations
            applyCurlSnapshotDecorations(decorations, to: snapshot)
        } else {
            cachedChapterAnnotationDecorations[index] = []
            applyCurlSnapshotDecorations([], to: snapshot)
        }
    }

    /// 判断当前 Locator 在指定方向上是否已明确处于全书起点边界（避免首屏在影子导航器上来回跳页探测上一页）。
    func isAtCurlBookBoundary(_ locator: Locator, forward: Bool) -> Bool {
        guard !forward, let publication, !publication.readingOrder.isEmpty,
              navigationIndex?.resourceIndex(for: locator.href) == 0,
              let progression = locator.locations.progression else { return false }
        return progression <= 0.0000001
    }

    func beginCurlPreview(snapshot: EPUBNavigatorViewController? = nil) -> UUID? {
        guard curlPreview == nil, status == .ready, let navigator, let origin = locator else { return nil }
        let id = UUID()
        if snapshot == nil { textPositionTask?.cancel(); textProgressGeneration += 1 }
        curlPreview = CurlPreviewSession(id: id, origin: origin, navigator: navigator, snapshot: snapshot ?? navigator)
        curlBusy = true
        return id
    }

    func logCurl(_ stage: String, since: TimeInterval? = nil) {
        let ms = since.map { max(0, Int((ProcessInfo.processInfo.systemUptime - $0) * 1000)) } ?? 0
        Self.shareable.notice(ReaderDiagnosticMessage.readiumCurl(stage: stage, elapsed: ms))
    }

    /// 只在同资源、可重排单视口中吸收页首的亚像素抖动。没有可靠页宽时仍按精确位置匹配。
    func curlMatches(_ current: Locator, _ target: Locator, in source: EPUBNavigatorViewController) -> Bool {
        guard current.href == target.href else { return false }
        let a = current.locations.progression ?? 0, b = target.locations.progression ?? 0
        if abs(a - b) < 0.0000001 { return true }
        guard publication?.metadata.layout != .fixed, !source.settings.scroll,
              let visible = source.viewport?.resources, visible.count == 1, let resource = visible.first,
              resource.href == current.href else { return false }
        let start = resource.progression.lowerBound
        let width = resource.progression.upperBound - start
        let tolerance = min(width * 0.001, 0.00001)
        return tolerance > 0 && abs(a - start) < tolerance && abs(b - start) < tolerance
    }

    // go 完成不等于排版位置已稳定。跨章向后时会先报告临时的 100%，
    // 分页正文的真实首可见进度应小于 1；连续稳定采样后才能缓存或提交。
    // 同章内仅滚动 WebView 视口，不发生跨章重排，采用更短采样间隔并减少一次稳定采样；跨章仍保持完整采样次数。
    func settledCurlLocation(in navigator: EPUBNavigatorViewController, matching destination: Locator? = nil, differentFrom previous: Locator? = nil, minimumStable: Int = 3, attempts: Int = 300) async -> Locator? {
        var candidate: Locator?, stable = 0
        for _ in 0..<attempts {
            if Task.isCancelled { return nil }
            var sleepNanoseconds: UInt64 = 20_000_000
            if let current = navigator.currentLocation {
                let progression = current.locations.progression ?? 0
                let canonical = publication?.metadata.layout == .fixed || progression < 1
                let matches = destination.map { curlMatches(current, $0, in: navigator) } ?? true
                let changed = previous.map { !curlMatches(current, $0, in: navigator) } ?? true
                if canonical && matches && changed {
                    let sameResource = (destination != nil && current.href == destination?.href)
                        || (previous != nil && current.href == previous?.href)
                    let requiredStable = sameResource ? max(1, minimumStable - 1) : minimumStable
                    stable = candidate.map { curlMatches(current, $0, in: navigator) } == true ? stable + 1 : 0
                    candidate = current
                    if stable >= requiredStable { return current }
                    if sameResource { sleepNanoseconds = 8_000_000 }
                } else { candidate = nil; stable = 0 }
            }
            try? await Task.sleep(nanoseconds: sleepNanoseconds)
        }
        return nil
    }

    private func curlNeighbor(in navigator: EPUBNavigatorViewController, forward: Bool) async throws -> Locator? {
        let previous = navigator.currentLocation
        let moved = forward ? await navigator.goForward(options: .none) : await navigator.goBackward(options: .none)
        try Task.checkCancellation()
        guard moved else {
            // 导航器繁忙也会拒绝移动。仅在首尾资源的边界明确时缓存“没有邻页”。
            if let previous, let publication, let index = navigationIndex?.resourceIndex(for: previous.href) {
                let edge = forward ? publication.readingOrder.count - 1 : 0
                guard index == edge else { throw CurlNavigationError.locationUnavailable }
                if let range = navigator.viewport?.resources.first(where: { $0.href == previous.href })?.progression,
                   forward ? range.upperBound < 0.9999999 : range.lowerBound > 0.0000001 {
                    throw CurlNavigationError.locationUnavailable
                }
            }
            return nil
        }
        if let current = await settledCurlLocation(in: navigator, differentFrom: previous) {
            if navigator !== self.navigator, current.href != previous?.href {
                await syncCurlSnapshotAnnotations(in: navigator, locator: current)
            }
            warmAdjacentChapterAnnotations(around: current)
            return current
        }
        try Task.checkCancellation()
        throw CurlNavigationError.locationUnavailable
    }

    func previewCurlNeighbor(forward: Bool, transaction: UUID) async throws -> Locator? {
        guard let preview = curlPreview, preview.id == transaction, self.navigator === preview.navigator else { return nil }
        return try await curlNeighbor(in: preview.snapshot, forward: forward)
    }

    /// 只移动独立预取导航器。后台预热不占用真实阅读事务，也不改变 curlBusy、正文或持久化位置。
    func prefetchCurlNeighbor(in snapshot: EPUBNavigatorViewController, from origin: Locator, forward: Bool, resetOrigin: Bool) async throws -> Locator? {
        let current = snapshot.currentLocation
        if resetOrigin || current?.href != origin.href || abs((current?.locations.progression ?? 0) - (origin.locations.progression ?? 0)) > 0.0000001 {
            guard await snapshot.go(to: origin, options: .none),
                  await settledCurlLocation(in: snapshot, matching: origin) != nil else {
                try Task.checkCancellation()
                throw CurlNavigationError.locationUnavailable
            }
        }
        try Task.checkCancellation()
        return try await curlNeighbor(in: snapshot, forward: forward)
    }

    private enum CurlNavigationError: Error { case locationUnavailable }

    func restoreCurlPreview(_ transaction: UUID) async -> Bool {
        guard let preview = curlPreview, preview.id == transaction,
              await preview.snapshot.go(to: preview.origin, options: .none) else { return false }
        return await settledCurlLocation(in: preview.snapshot, matching: preview.origin) != nil
    }

    /// 取消预取或手势只释放事务；真实导航器始终保留原页。只有明确落页才导航并发布一次位置。
    /// 成功时返回落页后稳定的 Locator，取消或失败返回 nil。
    /// 准备只移动影子导航器，不能发布进度，也无需在真实阅读器上执行恢复跳转。
    func finishCurlPreview(_ transaction: UUID) -> Locator? {
        guard let preview = curlPreview, preview.id == transaction else { return nil }
        curlPreview = nil
        curlBusy = false
        return navigator === preview.navigator ? preview.origin : nil
    }

    func curlReachedBoundary(forward: Bool) {
        if forward, isAtWebNovelEnd { pendingWebPositionWrite = false; onReachedEnd?() }
    }

    /// 当前会话 id；控制器在连续翻页时复用它，而不是每页新开事务。
    var activeCurlPreview: UUID? { curlPreview?.id }

    /// 只提交一页，不关闭会话。真实导航器按顺序追赶显示游标时使用。
    @discardableResult
    func commitCurlPreview(_ transaction: UUID, target: Locator, forward: Bool) async -> Locator? {
        guard let preview = curlPreview, preview.id == transaction, self.navigator === preview.navigator else { return nil }
        let started = ProcessInfo.processInfo.systemUptime
        var landing: Locator?
        // 忙碌时 go 可能拒绝请求或在回调前返回。先确认真实页，再有界重试，绝不重复执行相对翻页。
        for attempt in 0..<3 {
            guard !Task.isCancelled, curlPreview?.id == transaction, navigator === preview.navigator else { return nil }
            if attempt > 0 {
                logCurl("retry", since: started)
#if DEBUG
                curlRetries += 1
#endif
                try? await Task.sleep(nanoseconds: 60_000_000)
                guard !Task.isCancelled, curlPreview?.id == transaction, navigator === preview.navigator else { return nil }
            }
#if DEBUG
            if validatesPagination {
                let flags = ProcessInfo.processInfo.arguments
                if flags.contains("-architectureCurlRetry"), curlRetries < 2 { continue }
                if flags.contains("-architectureCurlReject"), !curlRejectionInjected {
                    if attempt == 2 { curlRejectionInjected = true }
                    continue
                }
            }
#endif
            let alreadyThere = preview.navigator.currentLocation.map { curlMatches($0, target, in: preview.navigator) } == true
            if !alreadyThere {
                _ = await preview.navigator.go(to: target, options: .none)
            }
            guard curlPreview?.id == transaction, navigator === preview.navigator else { return nil }
            landing = await settledCurlLocation(in: preview.navigator, matching: target, minimumStable: 2,
                                                attempts: [24, 48, 110][attempt])
            if landing != nil { break }
        }
        guard let settled = landing, curlPreview?.id == transaction, navigator === preview.navigator else {
            logCurl("failed", since: started)
            // 未确认的回调被会话拦截。优先恢复最后成功提交的真实位置，不写入预测页。
            if !Task.isCancelled, curlPreview?.id == transaction, navigator === preview.navigator,
               let confirmed = locator, preview.navigator.currentLocation.map({ !curlMatches($0, confirmed, in: preview.navigator) }) == true {
                _ = await preview.navigator.go(to: confirmed, options: .none)
                _ = await settledCurlLocation(in: preview.navigator, matching: confirmed, attempts: 50)
            }
            return nil
        }
        logCurl("commit", since: started)
        curlPreview?.committing = true
        markNavigation(forward ? "turnForward" : "turnBackward")
        self.navigator(preview.navigator, locationDidChange: settled)
        curlPreview?.committing = false
#if DEBUG
        curlCompletedTurns += 1
#endif
        return settled
    }

    func endCurlPreview(_ transaction: UUID) {
        guard curlPreview?.id == transaction else { return }
        curlPreview = nil; curlBusy = false
        if let locator, let index = navigationIndex,
           let resource = index.resourceIndex(for: locator.href),
           index.needsLayoutMeasurement(resource: resource),
           tocMeasuredResource != resource {
            refreshReadiumTOCHighlight(for: locator, measure: true)
        }
    }
}
