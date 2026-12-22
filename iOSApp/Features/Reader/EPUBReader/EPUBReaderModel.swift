import OSLog
import SwiftUI
import UIKit
import Combine
import YueduCoreText
#if canImport(NoveliaIOSCore)
import NoveliaIOSCore
#endif


// MARK: - 阅读模型
//
// 不变量：
// 1. 手势中的下一页、动画结束后的落页引用同一个 PageID（见 EPUBPageBook）。
// 2. 字号 / 视口尺寸变化 → generation += 1，整组页面作废重排；翻页动画进行中
//    （isAnimating）不切换代次。
// 3. 跨章节翻页必须先把目标章排版完成，才允许开始动画。

@MainActor
@available(iOS 17, *)
final class EPUBReaderModel: ObservableObject {
    enum Status: Equatable {
        case idle
        case opening
        case ready
        case failed(String)
    }

    @Published var status: Status = .idle {
        // 打开时 pageBook/location 先于 ready 变化，高亮计算会被状态守卫跳过；就绪后再补算一次。
        didSet { if status == .ready { refreshAnnotationHighlights() } }
    }
    @Published private(set) var source: (any EPUBChapterSource)?
    /// 来源为 EPUB 时保存其容器；目录诊断与文件哈希阅读位置仅适用于 EPUB。
    var container: EPUBContainer? { source as? EPUBContainer }
    private(set) var pageBook: EPUBPageBook? {
        didSet { refreshAnnotationHighlights() }
    }
    struct AnnotationHighlight: Identifiable, Equatable {
        let id: UUID
        let rect: CGRect
        let color: UIColor
        let style: ReaderAnnotation.MarkStyle
        let vertical: Bool
    }
    @Published var annotationHighlights: [AnnotationHighlight] = []
    /// 每次持久化标注变化递增，保证相邻页标注变更时 SwiftUI 也会刷新仿真卷页缓存。
    @Published private(set) var annotationRevision: Int = 0
    /// 每次本地或在线书签变化递增，保证平移槽位与仿真卷页纸面同步刷新书签丝带。
    @Published private(set) var bookmarkRevision: Int = 0
    var onlineNovelForBookmarks: Novel?
    /// 当前是否正在选择正文文字；非 Published，仅用于实时屏蔽下拉书签手势而不触发整页重绘。
    var isSelectingText = false
    @Published var annotationError: String?
    @Published private(set) var readingTimePoint = ReadingTimePoint.start
    private var recapTXT: TXTParsedBook?
    private var textTimeMetrics: (@Sendable (ReadingTextProjection) async throws -> ReadingTimeMetrics)?
    @Published var location = EPUBReadingLocation(spineIndex: 0, pageIndex: 0) {
        didSet {
            refreshSearchHighlight()
            refreshAnnotationHighlights()
            trimPageCaches()
            logLocationChange(from: oldValue)
            notifyVerticalFallbackIfNeeded(spineIndex: location.spineIndex)
            readingTimePoint = .init(resource: location.spineIndex,
                fraction: currentPageRange?.range.lowerBound ?? 0,
                reason: locationCause == "turnForward" && !isRestoringPosition && activeRelayouts == 0 ? .forward : .reset)
            guard !isRestoringPosition, activeRelayouts == 0, status == .ready else { return }
            if let positionHandler {
                positionHandler(location.spineIndex, pageBook?.savedOffset(spineIndex: location.spineIndex, pageIndex: location.pageIndex))
            } else if let openedBookHash {
                guard webContext == nil || locationCause != nil else { return }
                let offset = pageBook?.savedOffset(spineIndex: location.spineIndex, pageIndex: location.pageIndex)
                let length = pageBook?.savedLength(spineIndex: location.spineIndex)
                let progression = offset.flatMap { offset in length.map { EPUBChapterProgress.progression(offset: offset, length: $0) } }
                if webContext == nil {
                    let cause: ReadingPositionCause = switch locationCause {
                    case "speech": .speech
                    case "toc", "bookmark", "search", "scrubber", "jump": .jump
                    default: .turn
                    }
                    readingSession.commitPosition(
                        chapter: ReadingChapterIdentity(index: location.spineIndex),
                        expectedFileHash: openedBookHash,
                        cause: cause
                    ) {
                        settings.positions.recordEPUB(
                            hash: openedBookHash, fraction: overallProgress, spineIndex: location.spineIndex, chapterOffset: offset,
                            chapterProgression: progression,
                            nativeChapterOffset: pageBook?.sourceOffset(spineIndex: location.spineIndex, pageIndex: location.pageIndex),
                            nativeSourceHash: pageBook?.sourceHash(spineIndex: location.spineIndex))
                    }
                } else {
                    let cause: ReadingPositionCause = locationCause == "speech" ? .speech : .turn
                    readingSession.commitPosition(
                        chapter: ReadingChapterIdentity(index: location.spineIndex),
                        expectedFileHash: openedBookHash,
                        cause: cause
                    ) {
                        settings.recordEPUBPosition(hash: openedBookHash, fraction: overallProgress, spineIndex: location.spineIndex,
                                                   chapterOffset: offset, chapterProgression: progression, context: webContext, paths: webChapterPaths)
                    }
                }
            }
        }
    }
    var localRecapSource: LocalRecapSource? {
        guard status == .ready else { return nil }
        let pageUpper = min(1, max(0, currentPageRange?.range.upperBound ?? 0))
        if let book = recapTXT, let source = source as? TextChapterSource {
            let chapter = source.tocEntry(containingUnit: location.spineIndex) ?? 0
            let firstUnit = source.firstUnit(ofTOCEntry: chapter) ?? location.spineIndex
            return .txt(book, title: source.bookTitle, chapter: chapter,
                        currentUnitInChapter: max(0, location.spineIndex - firstUnit),
                        currentUnitFraction: pageUpper, pagedUnits: true,
                        projection: settings.projection)
        }
        guard let container, let hash = openedBookHash else { return nil }
        return .epub(container, hash: hash, currentSpine: location.spineIndex,
                     currentSpineProgression: pageUpper, projection: settings.projection)
    }
    var localTimeSource: LocalReadingTimeSource? {
        guard status == .ready, let source else { return nil }
        let projection = settings.projection
        if source is TextChapterSource, let metrics = textTimeMetrics, let key = textBookmarkKey, key.hasPrefix("txt:") {
            let identity = (source as? TextChapterSource)?.layoutIdentity ?? key
            return .init(id: identity + "|" + projection.identity, load: { try await metrics(projection) })
        }
        guard let container, let hash = openedBookHash else { return nil }
        let starts = source.toc.compactMap(\.spineIndex)
        return .epub(url: container.fileURL, hash: hash, spines: Array(container.spine.indices),
                     starts: starts.isEmpty ? Array(container.spine.indices) : starts, projection: projection)
    }

    let readingSession = EPUBReadingSession()
    var openedBookHash: String?
    var textBookmarkKey: String?
    var textTOCWordCounts: (@Sendable () async -> ReaderTOCWordCounts)?
    @Published var speechHighlightRects: [CGRect] = []
    var speechPosition: SpeechReadingPosition?
    var speechSettings = SpeechSettings.default
    @Published var searchHighlightRects: [CGRect] = []
    @Published var readingReturnPoint: (chapter: Int, progression: Double)?
    var searchHit: BookTextSearch.Hit?
    var searchPositionMap: (chapter: Int, hash: String?, map: EPUBSourcePositionMap)?
    var onManualNavigation: (() -> Void)?
    var isRestoringPosition = false
    private var restoredNativePosition: (offset: Int, hash: String)?
    /// 正在进行的重排数量。重排期间位置会临时归零，此时的变化不写入阅读位置；
    /// 用计数而不是保存/恢复布尔值，避免新重排取消旧重排时旧任务的收尾把状态写乱。
    var activeRelayouts = 0 {
        didSet { readingSession.setRelayoutSuspended(activeRelayouts > 0) }
    }
    /// 尚未完成的保位重排所要回到的位置。重排开始时会把位置归零并换成空的分页结果，
    /// 若它被下一次重排取消（例如切到后台时系统截图导致深浅色或尺寸来回切换），
    /// 后一次必须沿用这里的锚点，不能从已归零的状态重新计算，否则会落到本章第一页。
    /// `page`／`pages` 是重排前实际显示的页码与本章页数，只用于诊断日志。
    private var pendingRelayoutUsesSavedOffset = false
    private var pendingRelayoutAnchor: (spine: Int, offset: Int?, fraction: CGFloat, page: Int, pages: Int)?
    /// 当前这次位置写入的来源（翻页、目录跳转、进度条等），只用于诊断日志，写入后立即清空。
    var locationCause: String?
    @Published private(set) var generation = 0
    @Published var style = EPUBReaderStyle()
    @Published var isAnimating = false
    @Published var isLayingOut = false
    /// 当前展示的注脚弹窗；nil = 无弹窗。关闭弹层不改变阅读位置。
    @Published var activeNote: EPUBNote?

    /// 书内图片（点图查看与目录页“图片”）；仅 EPUB 挂上容器。
    let imageLibrary = ReaderImageLibrary()
    /// 在线分页章节的远程插图查看器；点击正文插图或折叠链接时弹出。
    @Published var remoteIllustration: IllustrationViewerPresentation?
    /// 后台预取章节的在线插图下载完成后登记于此，翻入该章时静默重排替换占位图。
    var staleIllustrationChapters = Set<Int>()
    /// 普通链接点击提示（本轮不导航）。
    @Published var plainLinkMessage: String?
    /// 当前章原计划竖排但因包含竖排暂不支持的版式而回退横排时的提示文本；每代次每章最多提示一次。
    @Published var verticalFallbackMessage: String?
    private var notifiedVerticalFallbackSpines = Set<Int>()
    @Published var isShowingTOCDiagnosticsPrompt = false
    @Published var isTOCDiagnosticsExpanded = false {
        didSet {
            guard oldValue != isTOCDiagnosticsExpanded,
                  let key = tocDiagnosticsPreferenceKey else { return }
            UserDefaults.standard.set(isTOCDiagnosticsExpanded, forKey: "\(key).expanded")
        }
    }
    private var tocDiagnosticsPreferenceKey: String?

    /// 视口顶部安全区高度（用于补齐 iPad 隐藏状态栏后的顶部基准安全区）。
    var safeAreaTop: CGFloat = 0

    /// 视口内容区尺寸（由界面测量后注入；变化即触发重排）。
    var viewportSize: CGSize = .zero {
        didSet {
            if oldValue != viewportSize, oldValue != .zero, status == .ready {
                // 尺寸变化会整章重排；记录前后尺寸，判断是旋转、分屏还是界面元素改变了阅读区。
                EPUBLayoutLog.shareable.notice(ReaderDiagnosticMessage.viewportChanged(trace: traceID, fromWidth: Int(oldValue.width.rounded()), fromHeight: Int(oldValue.height.rounded()), toWidth: Int(viewportSize.width.rounded()), toHeight: Int(viewportSize.height.rounded())))
                let rotated = (oldValue.width > oldValue.height) != (viewportSize.width > viewportSize.height)
                scheduleRelayout(rotated ? .rotate : .resize)
            }
        }
    }

    var displayScale: CGFloat = UIScreen.main.scale

    /// 视口宽高比（宽/高），用于 @media 的 device-aspect-ratio 条件求值。
    var usesDoublePage: Bool { style.doublePage == true }
    var leafWidth: CGFloat { viewportSize.width / (usesDoublePage ? 2 : 1) }
    var pageStride: Int { usesDoublePage ? 2 : 1 }

    var writingDirectionRequest: EPUBWritingDirectionRequest {
        switch style.writingDirection ?? .bookDefault {
        case .bookDefault: .bookDefault
        case .horizontal: .horizontal
        case .verticalRTL: .verticalRTL
        }
    }

    /// 指定章节是否采用从右向左翻页（竖排模式）。已排版时以实际生效方向为准（含单章回退横排）。
    func isRightToLeft(spineIndex: Int) -> Bool {
        if let effective = pageBook?.writingMode(spineIndex: spineIndex) {
            return effective == .verticalRTL
        }
        switch writingDirectionRequest {
        case .verticalRTL: return true
        case .horizontal: return false
        case .bookDefault: return source?.prefersVerticalByDefault == true
        }
    }

    var isCurrentChapterRightToLeft: Bool {
        isRightToLeft(spineIndex: location.spineIndex)
    }

    /// 双页模式下，第 `leaf`（0 为当前页，1 为下一页）在视口中的水平起点。
    /// 竖排（右翻左）时第 0 页在右半屏、第 1 页在左半屏。
    func leafOriginX(for leaf: Int, spineIndex: Int) -> CGFloat {
        guard usesDoublePage else { return 0 }
        return isRightToLeft(spineIndex: spineIndex) ? CGFloat(1 - leaf) * leafWidth : CGFloat(leaf) * leafWidth
    }

    /// 视口水平坐标 `x` 命中的双页序号（0 为当前页，1 为下一页）。
    func leafIndex(atX x: CGFloat, spineIndex: Int) -> Int {
        guard usesDoublePage else { return 0 }
        return isRightToLeft(spineIndex: spineIndex) ? (x < leafWidth ? 1 : 0) : (x >= leafWidth ? 1 : 0)
    }

    /// 用户打开或翻入因竖排准入限制自动回退为横排的正文章节时弹窗提示（纯 SVG 封面/彩插静默回退；同一代次每章仅提示一次）。
    func notifyVerticalFallbackIfNeeded(spineIndex: Int) {
        guard status == .ready, activeRelayouts == 0,
              !notifiedVerticalFallbackSpines.contains(spineIndex),
              pageBook?.shouldAlertVerticalFallback(spineIndex: spineIndex) == true else { return }
        notifiedVerticalFallbackSpines.insert(spineIndex)
        verticalFallbackMessage = "本章包含竖排排版暂不支持的版式，已自动回退为横排显示。"
    }
    var selectionLeaf = 0
    struct SpreadCacheEntry {
        let secondLeafAvailable: Bool
        let image: CGImage
    }
    var spreadCache: [EPUBPageID: SpreadCacheEntry] = [:]
    var scheduledRenders = Set<EPUBPageID>()

    var viewportAspectRatio: CGFloat {
        leafWidth / max(viewportSize.height, 1)
    }

    /// 当前等待中的代次重排任务；新任务会取消旧任务。
    private var relayoutTask: Task<Void, Never>?
    private var openTask: Task<Void, Never>?
    /// 按 spine 预取相邻章节；阅读器移开或代次变化时取消。
    private var prefetchTasks: [Int: Task<Void, Never>] = [:]
    /// 当前代次的目录、链接、定位和调试跳转排版任务。
    var layoutTasks: [UUID: Task<Void, Never>] = [:]
    var navigateTaskID: UUID?
    /// 关联本次阅读器会话的打开、排版和关闭日志。
    private(set) var traceID = DiagnosticContext.newTraceID()
    /// 限定共享排版结果范围的内容身份；在线章节为 `nil`。
    var layoutBookID: String?
    var bookKind = "epub"
    private let layoutCoordinator: EPUBLayoutCoordinator
    private static let styleDefaultsKey = ReaderSettings.epubStyleKey

    let settings: ReaderSettings
    // 与界面观察和同步使用同一实例，独立验证环境也不回查生产背景。
    let backgrounds: ReaderBackgroundStore
    let webContext: WebNovelEPUBContext?
    let onReachedEnd: (() -> Void)?

    init(settings: ReaderSettings, backgrounds: ReaderBackgroundStore, webContext: WebNovelEPUBContext? = nil, onReachedEnd: (() -> Void)? = nil, layoutCoordinator: EPUBLayoutCoordinator = .shared) {
        self.settings = settings
        self.backgrounds = backgrounds
        self.webContext = webContext; self.onReachedEnd = onReachedEnd
        self.layoutCoordinator = layoutCoordinator
        annotationObservation = settings.annotations.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.annotationRevision &+= 1
                self.refreshAnnotationHighlights()
            }
        }
        bookmarkObservation = settings.bookmarks.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.bookmarkRevision &+= 1 }
        }
        onlineBookmarkObservation = NotificationCenter.default.publisher(
            for: UserDefaults.didChangeNotification, object: settings.defaults
        ).sink { [weak self] _ in
            Task { @MainActor in
                guard let self, self.onlineNovelForBookmarks != nil else { return }
                self.bookmarkRevision &+= 1
            }
        }
        EPUBLocalFonts.registerSavedFonts()
        if let data = settings.defaults.data(forKey: settings.styleStorageKey),
           let saved = try? JSONDecoder().decode(EPUBReaderStyle.self, from: data) {
            style = saved
        }
        style.fontSize = CGFloat(settings.fontSize)
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.trimPageCaches(radius: 0) }
        }
    }

    deinit {
        if let memoryWarningObserver { NotificationCenter.default.removeObserver(memoryWarningObserver) }
        annotationObservation?.cancel()
        bookmarkObservation?.cancel()
        onlineBookmarkObservation?.cancel()
    }

    private var memoryWarningObserver: NSObjectProtocol?
    private var annotationObservation: AnyCancellable?
    private var bookmarkObservation: AnyCancellable?
    private var onlineBookmarkObservation: AnyCancellable?

    /// 在 3× 分辨率下，每页位图约占 14 MB。保留可见页面和两侧各 `radius`
    /// 页（可跨越相邻章节）；其他页面再次进入可视范围时，
    /// 从缓存的排版结果重新渲染。
    private func trimPageCaches(radius: Int = 3) {
        guard let pageBook else { return }
        var keep = Set<EPUBPageID>()
        let spine = location.spineIndex
        let count = pageCount(spineIndex: spine)
        for offset in -radius...(radius + pageStride - 1) {
            let index = location.pageIndex + offset
            if index < 0 {
                let previous = pageCount(spineIndex: spine - 1)
                if previous + index >= 0 { keep.insert(pageID(spine - 1, previous + index)) }
            } else if index >= count {
                keep.insert(pageID(spine + 1, index - count))
            } else {
                keep.insert(pageID(spine, index))
            }
        }
        pageBook.dropRenderedImages(keeping: keep)
        spreadCache = spreadCache.filter { keep.contains($0.key) }
    }

    var statusMessage: String {
        if case .failed(let message) = status { return message }
        return ""
    }

    /// 目录为空时的诊断原因（来自容器解析）。
    var tocDiagnosticText: String? {
        guard let container, container.toc.isEmpty else { return nil }
        return container.tocDiagnostic ?? "目录为空，原因未知"
    }

    var tocFallbackDiagnosticText: String? {
        container?.tocFallbackDiagnostic
    }

    /// 目录上方统一展示并允许折叠、复制的 EPUB 兼容性诊断。
    var tocDiagnosticMessages: [String] {
        guard let container else { return [] }
        var messages: [String] = []
        if let fallback = container.tocFallbackDiagnostic {
            messages.append(fallback)
        }
        if container.strippedScriptCount > 0 {
            messages.append("本书包含 \(container.strippedScriptCount) 处脚本内容，已忽略（脚本不参与显示）。")
        }
        if container.opacityRewriteCount > 0 {
            messages.append("本书包含 \(container.opacityRewriteCount) 处 opacity 透明度，已转换为等价文字颜色（当前排版引擎不支持 opacity 属性）。")
        }
        if container.mediaQueryRewriteCount > 0 {
            messages.append("本书包含 \(container.mediaQueryRewriteCount) 个 @media 规则块，已按设备条件求值（当前排版引擎不支持媒体查询；不匹配的规则被忽略）。")
        }
        if let count = pageBook?.tableFallbackChapterCount, count > 0 {
            messages.append("已排版章节中有 \(count) 章使用不受支持的伪表格结构，已改为普通块布局；插图保留，表格化居中效果不保留。")
        }
        if container.flexGridRewriteCount > 0 {
            messages.append("本书包含 \(container.flexGridRewriteCount) 处 Flex/Grid 布局声明，已回退为普通块布局以显示内容；相关内容的专属对齐和间距效果可能不同。")
        }
        if container.positionRewriteCount > 0 {
            messages.append("本书包含 \(container.positionRewriteCount) 处绝对／固定定位（position: absolute/fixed/sticky），当前排版引擎不支持，已改为按文档顺序显示；相关内容不再固定在原位置。")
        }
        if container.textShadowRewriteCount > 0 {
            messages.append("本书包含 \(container.textShadowRewriteCount) 处文字阴影（text-shadow），当前排版引擎不支持阴影，已改用阴影颜色作为文字颜色以保证可读。")
        }
        if container.toc.isEmpty, let diagnostic = container.tocDiagnostic {
            messages.append(diagnostic)
        }
        return messages
    }

    // MARK: 链接 / 注脚命中

    /// 视图点击点 → 链接语义。注脚返回其文本；普通链接返回 href（本轮不导航）。
    /// 点按位置是正文图片时打开查看器并返回 true（只用于页面中部，左右两侧仍翻页）。
    func openImage(at point: CGPoint) -> Bool {
        guard let pageBook else { return false }
        let leaf = leafIndex(atX: point.x, spineIndex: location.spineIndex)
        let id = pageID(location.spineIndex, location.pageIndex + leaf)
        let localPoint = CGPoint(x: point.x - leafOriginX(for: leaf, spineIndex: location.spineIndex), y: point.y)
        guard let imgSource = pageBook.imageSource(at: localPoint, for: id) else { return false }
        if let container,
           let path = EPUBContainer.resolveImagePath(src: imgSource, chapterHref: container.chapterHref(at: id.spineIndex)) {
            imageLibrary.presentTapped(path: path)
            return true
        }
        if let textSource = source as? TextChapterSource,
           let url = textSource.illustrationURL(forResourcePath: imgSource) {
            remoteIllustration = IllustrationViewerPresentation(
                urls: textSource.chapterIllustrationURLs(forChapter: id.spineIndex),
                start: url
            )
            return true
        }
        return false
    }

    func linkHit(at point: CGPoint) -> EPUBLinkHit? {
        guard let pageBook else { return nil }
        let leaf = leafIndex(atX: point.x, spineIndex: location.spineIndex)
        let id = pageID(location.spineIndex, location.pageIndex + leaf)
        let localPoint = CGPoint(x: point.x - leafOriginX(for: leaf, spineIndex: location.spineIndex), y: point.y)
        guard let region = pageBook.linkRegion(at: localPoint, for: id) else { return nil }
        switch region.semantic {
        case .noteref:
            if let text = pageBook.footnoteText(forHref: region.href, id: id), !text.isEmpty {
                return .footnote(text)
            }
            // noteref 但找不到注脚正文：不翻页，给出提示而不是静默。
            return .plain("未找到注脚正文（\(region.href)）")
        case .plain:
            // 多看／Sigil 注释插件的 `<a class="duokan-footnote" href="#note_1">` 不带 noteref，
            // 引擎仍把 `li.duokan-footnote-item` 收集为注脚正文；指向本章注脚的普通链接同样弹层，
            // 否则同章锚点跳转不定位，点击看起来毫无反应。
            if region.href.hasPrefix("#"), let text = pageBook.footnoteText(forHref: region.href, id: id), !text.isEmpty {
                return .footnote(text)
            }
            return .plain(region.href)
        }
    }

    // MARK: 打开

    /// 仅启动一次打开流程；阅读器视图在 `onAppear` 时调用此方法，离开时调用 `close()`。
    func start(url: URL) {
        guard status == .idle, openTask == nil else { return }
        openTask = Task { [weak self] in
            await self?.open(url: url)
            if !Task.isCancelled { self?.openTask = nil }
        }
    }

    /// 容器打开失败时尚无章节来源；重新读取原文件，沿用可取消的打开任务。
    func retryOpening(url: URL) {
        guard case .failed = status, source == nil, openTask == nil else { return }
        status = .idle
        start(url: url)
    }

    func start(textBook: PagedTextBook) {
        guard status == .idle, openTask == nil else { return }
        if let id = textBook.preferenceKey ?? textBook.bookmarkKey { settings.activateBook(id) }
        reloadStoredStyle()
        recapTXT = textBook.localRecapBook
        textTimeMetrics = textBook.localTimeMetrics
        textBookmarkKey = textBook.bookmarkKey
        onlineNovelForBookmarks = textBook.onlineNovel
        textTOCWordCounts = textBook.tocWordCounts
        openTask = Task { [weak self] in
            await self?.open(source: textBook.source, unit: textBook.startUnit,
                             offset: textBook.startOffset, onPosition: textBook.onPosition)
            if !Task.isCancelled { self?.openTask = nil }
        }
    }

    /// 阅读器离开屏幕时，停止其启动的所有排版任务。已完成的章节排版
    /// 保留在共享协调器缓存中，供下次打开同一本书复用。
    func close() {
        readingSession.close(reason: .exited)
        var cancelled = cancelLayoutTasks()
        if let openTask {
            openTask.cancel()
            cancelled += 1
            self.openTask = nil
        }
        if status == .opening { status = .idle }
        EPUBLayoutLog.shareable.notice(ReaderDiagnosticMessage.readerClosed(trace: traceID, generation: generation, cancelledTasks: cancelled))
    }

    /// 取消等待中的重排、预取和导航排版任务；返回已运行的任务数。
    @discardableResult
    private func cancelLayoutTasks() -> Int {
        var count = 0
        if let relayoutTask { relayoutTask.cancel(); count += 1 }
        relayoutTask = nil
        for task in prefetchTasks.values { task.cancel(); count += 1 }
        prefetchTasks.removeAll()
        for task in layoutTasks.values { task.cancel(); count += 1 }
        layoutTasks.removeAll()
        navigateTaskID = nil
        return count
    }

    /// 运行当前代次的排版操作，使重排或关闭时可以取消它。
    @discardableResult
    func track(_ operation: @escaping @MainActor () async -> Void) -> UUID {
        let id = UUID()
        layoutTasks[id] = Task { [weak self] in
            await operation()
            self?.layoutTasks[id] = nil
        }
        return id
    }

    /// 替换等待中的重排任务：取消旧代次排版，不让它们继续运行到结束。
    /// 分屏或台前调度连续拖拽改变窗口尺寸（`.resize`）时先短暂防抖，
    /// 期间保留当前 `pageBook` 画面与锚点，避免每一帧都清空页面并启动排版。
    func scheduleRelayout(_ reason: EPUBLayoutReason) {
        guard source != nil, status != .idle, status != .opening else { return }
        let cancelled = cancelLayoutTasks()
        EPUBLayoutLog.shareable.notice(ReaderDiagnosticMessage.relayoutScheduled(trace: traceID, generation: generation, reason: reason.rawValue, cancelledTasks: cancelled))
        relayoutTask = Task { [weak self] in
            if reason == .resize {
                do { try await Task.sleep(nanoseconds: 120_000_000) } catch { return }
            }
            await self?.relayout(keepingCurrentSpine: true, reason: reason)
            // 替换操作总会先取消此任务，因此未被取消的完成结果仍属于当前任务。
            if !Task.isCancelled { self?.relayoutTask = nil }
        }
    }

    func layoutContext(_ reason: EPUBLayoutReason) -> EPUBLayoutContext {
        EPUBLayoutContext(bookID: layoutBookID, kind: bookKind, trace: traceID, reason: reason,
                          totalSpine: source?.chapterCount ?? 0, currentSpine: location.spineIndex)
    }

    func open(url: URL) async {
        reloadStoredStyle()
        status = .opening
        restoredNativePosition = nil
        isRestoringPosition = true
        bookKind = "epub"
        let start = ContinuousClock.now
        var stage = "hash"
        var restored = false
        EPUBLayoutLog.logger.info("EPUB open started; kind=epub, trace=\(self.traceID, privacy: .public), source=open, mono=\(DiagnosticContext.monotonicMilliseconds(), privacy: .public)")
        defer { logOpenOutcome(stage: stage, start: start, restored: restored) }
        do {
            if settings.nativePageCurlEnabled {
                MetalPageCurlViewController.prewarmPipelineInBackground()
            }
            // 并行计算文件哈希与打开 EPUB 容器，避免大体积插图本进书时串行等待两次全文件/ZIP I/O。
            async let hashTask: String = Task.detached(priority: .userInitiated) {
                try FileContentHash.cachedSHA256(url)
            }.value
            async let containerTask = EPUBContainer.open(fileURL: url)
            let bookHash = try await hashTask
            try Task.checkCancellation()
            stage = "container"
            let container = try await containerTask
            try Task.checkCancellation()
            container.displayProjection = settings.projection
            self.source = container
            imageLibrary.attach(container)
            openedBookHash = bookHash
            layoutBookID = "epub|" + bookHash + "|" + settings.projection.identity
            stage = "layout"
            lastLayoutFailure = nil
            // 直接排版保存位置的章节，避免先排版第 0 章再恢复位置。
            let saved = settings.epubPosition(hash: bookHash, context: webContext, paths: webChapterPaths)
            if let offset = saved?.nativeChapterOffset, let hash = saved?.nativeSourceHash {
                restoredNativePosition = (offset, hash)
            }
            if let spine = saved?.chapterIndex, let offset = saved?.chapterOffset, container.spine.indices.contains(spine) {
                restored = true
                await relayout(keepingCurrentSpine: false, reason: .restore, target: (spine, offset))
            } else if let spine = saved?.chapterIndex, let progression = saved?.chapterProgression, container.spine.indices.contains(spine) {
                // Readium 阅读器保存的位置：保留同一章节，按章节文本长度定位。
                restored = true
                await relayout(keepingCurrentSpine: false, reason: .restore, target: (spine, nil), targetProgression: progression)
            } else {
                await relayout(keepingCurrentSpine: false, reason: .first, target: (0, nil))
            }
            isRestoringPosition = false
            if status == .ready, !restored, let fraction = saved?.fraction, fraction > 0 {
                restored = true
                seek(to: fraction, restoring: true)
            }
            if status == .ready {
                readingSession.open(
                    fileHash: bookHash,
                    webNovelID: webContext?.bookKey,
                    contentVersion: settings.projection.identity,
                    initialChapter: ReadingChapterIdentity(index: location.spineIndex),
                    engine: .native,
                    restoring: restored
                )
                prepareTOCDiagnosticsPrompt(bookHash: bookHash)
            }
        } catch {
            isRestoringPosition = false
            lastLayoutFailure = EPUBLayoutLog.failure(error)
            if error is CancellationError { return }
            status = .failed(describeLayoutError(error))
        }
    }

    /// 生成内容的阅读位置回调：（单元序号，单元文本中的 UTF-16 偏移量）。
    var positionHandler: ((Int, Int?) -> Void)?

    /// 在指定单元和可选文本偏移量处打开生成的章节（TXT / 在线小说）。
    /// 阅读位置通过 `onPosition` 报告，不使用 EPUB 文件哈希存储。
    func open(source: any EPUBChapterSource, unit: Int, offset: Int?,
              onPosition: @escaping (Int, Int?) -> Void) async {
        status = .opening
        restoredNativePosition = nil
        isRestoringPosition = true
        positionHandler = onPosition
        if let text = source as? TextChapterSource {
            text.displayProjection = settings.projection
            text.onIllustrationsUpdated = { [weak self] chapterIndex in
                guard let self, self.status == .ready else { return }
                if chapterIndex == self.location.spineIndex {
                    self.staleIllustrationChapters.remove(chapterIndex)
                    self.scheduleRelayout(.styleChange)
                } else {
                    self.staleIllustrationChapters.insert(chapterIndex)
                }
            }
        }
        self.source = source
        layoutBookID = (source as? TextChapterSource)?.layoutIdentity.map { $0 + "|" + settings.projection.identity }
        bookKind = layoutBookID == nil ? "online" : "txt"
        let startTime = ContinuousClock.now
        EPUBLayoutLog.logger.info("\(EPUBLayoutLog.label(kind: self.bookKind), privacy: .public) open started; kind=\(self.bookKind, privacy: .public), trace=\(self.traceID, privacy: .public), source=open, mono=\(DiagnosticContext.monotonicMilliseconds(), privacy: .public)")
        defer { logOpenOutcome(stage: "layout", start: startTime, restored: offset != nil) }
        guard source.chapterCount > 0 else {
            isRestoringPosition = false
            status = .failed("没有可阅读的章节。")
            return
        }
        let start = min(max(unit, 0), source.chapterCount - 1)
        let localOffset = await (source as? TextChapterSource)?.onlineStartOffset(at: start)
        guard !Task.isCancelled else { return }
        let targetOffset = localOffset ?? offset
        await relayout(keepingCurrentSpine: false, reason: targetOffset == nil ? .first : .restore, target: (start, targetOffset))
        isRestoringPosition = false
        if status == .ready {
            onPosition(location.spineIndex, pageBook?.savedOffset(spineIndex: location.spineIndex, pageIndex: location.pageIndex))
        }
    }

    /// 失败后重新排版当前章节（例如网络章节未加载成功）。
    func retry() {
        guard case .failed = status, source != nil, !isLayingOut else { return }
        cancelLayoutTasks()
        status = .opening
        relayoutTask = Task { [weak self] in
            await self?.relayout(keepingCurrentSpine: true, reason: .retry)
            if !Task.isCancelled { self?.relayoutTask = nil }
        }
    }

    /// 因取消以外的原因导致预取失败的相邻章节。
    @Published var failedChapters = Set<Int>()

    var neighborLoadFailed: Bool {
        failedChapters.contains(location.spineIndex + 1) || failedChapters.contains(location.spineIndex - 1)
    }

    func retryNeighbors() {
        failedChapters.removeAll()
        prefetchNeighbors(of: location.spineIndex)
    }

    /// 最近一次排版或打开错误的类型，供打开结果摘要日志使用。
    var lastLayoutFailure: (kind: String, code: Int)?

    /// 每次打开书籍记录一行结果；章节日志记录各章节详情。
    private func logOpenOutcome(stage: String, start: ContinuousClock.Instant, restored: Bool) {
        let elapsed = EPUBLayoutLog.milliseconds(since: start)
        let failure = lastLayoutFailure
        let mono = DiagnosticContext.monotonicMilliseconds()
        if Task.isCancelled || failure?.kind == "cancelled" {
            EPUBLayoutLog.logger.info("\(EPUBLayoutLog.label(kind: self.bookKind), privacy: .public) open cancelled; kind=\(self.bookKind, privacy: .public), trace=\(self.traceID, privacy: .public), elapsedMs=\(elapsed, privacy: .public), mono=\(mono, privacy: .public)")
        } else if case .failed = status {
            let failure = failure ?? ("other", 0)
            EPUBLayoutLog.shareable.error("\(EPUBLayoutLog.label(kind: self.bookKind)) open failed; kind=\(self.bookKind), trace=\(self.traceID), stage=\(stage), error=\(failure.kind), code=\(failure.code), elapsedMs=\(elapsed), mono=\(mono)")
        } else {
            let book = DiagnosticContext.bookTag(layoutBookID ?? "private-\(traceID)")
            let spine = source?.chapterCount ?? 0
            let toc = source?.toc.count ?? 0
            let pages = pageCount(spineIndex: location.spineIndex)
            EPUBLayoutLog.shareable.notice(ReaderDiagnosticMessage.openSucceeded(label: EPUBLayoutLog.label(kind: bookKind), kind: bookKind, trace: traceID, book: book, totalSpine: spine, toc: toc, currentSpine: location.spineIndex, currentChapterPages: pages, restored: restored, elapsedMs: elapsed, mono: mono))
        }
    }

    private func prepareTOCDiagnosticsPrompt(bookHash: String) {
        // 网络小说更新面板可能仍在呈现；目录说明保留在目录中，避免打开新版时抢占更新/续读面板。
        guard webContext == nil else { return }
        guard !tocDiagnosticMessages.isEmpty else { return }
        let key = "epubPrototype.tocDiagnostics.v2.\(bookHash)"
        tocDiagnosticsPreferenceKey = key
        let defaults = UserDefaults.standard
        if let savedExpansion = defaults.object(forKey: "\(key).expanded") as? Bool {
            isTOCDiagnosticsExpanded = savedExpansion
        } else {
            isTOCDiagnosticsExpanded = false
        }
        guard !defaults.bool(forKey: "\(key).shown") else { return }
        defaults.set(true, forKey: "\(key).shown")
        isShowingTOCDiagnosticsPrompt = true
    }

    // MARK: 主题与排版配置

    /// 跟随系统深浅色（由视图在 colorScheme 变化时同步）。变化触发代次重排。
    @Published private(set) var isDarkMode = false

    /// 页面底色（浅色=米色纸面，深色=近黑）。
    var pageBackground: UIColor {
        let settings = self.settings
        return UIColor(backgrounds.color(dark: isDarkMode,
            fallback: settings.appearance.background(system: isDarkMode ? .dark : .light)))
    }

    /// 正文颜色（浅色=黑，深色=近白）。
    var pageTextColor: UIColor {
        UIColor(settings.appearance.primaryText(system: isDarkMode ? .dark : .light))
    }

    /// 页面底色（SwiftUI 视图背景用）。
    var pageBackgroundColor: Color {
        Color(pageBackground)
    }

    var bookBackgroundFollow = ReaderBookBackgroundFollow.default
    private var backgroundRefreshTask: Task<Void, Never>?
    /// 合并短时间内密集出现的背景或字体通知（用于防抖，不用于解决竞态）。
    func refreshBackground() {
        backgroundRefreshTask?.cancel()
        backgroundRefreshTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
            self?.scheduleRelayout(.backgroundChange)
        }
    }

    func setDarkMode(_ dark: Bool) {
        guard dark != isDarkMode, !isAnimating else { return }
        isDarkMode = dark
        source?.themeTextColor = pageTextColor
        scheduleRelayout(.themeChange)
    }

    /// 等待当前翻页或排版完成后，通过一次重排应用共享字体和主题变化。
    func synchronizeSharedSettings(systemIsDark: Bool) {
        guard !isAnimating, !isLayingOut else { return }
        let settings = self.settings
        let dark = settings.isDark(systemIsDark: systemIsDark)
        let font = CGFloat(settings.fontSize)
        guard dark != isDarkMode || font != style.fontSize else { return }
        let reason: EPUBLayoutReason = font != style.fontSize ? .fontChange : .themeChange
        isDarkMode = dark
        style.fontSize = font
        source?.themeTextColor = pageTextColor
        scheduleRelayout(reason)
    }

    var effectiveReaderCSS: String? {
        style.readerCSS(for: settings.projection)
    }

    func makeConfig() -> BrowserLayoutConfig {
        let contentInsets = style.effectiveContentInsets(safeAreaTop: safeAreaTop)
        let contentWidth = max(1, leafWidth - contentInsets.left - contentInsets.right)
        let contentHeight = max(1, viewportSize.height - contentInsets.top - contentInsets.bottom)
        var config = BrowserLayoutConfig()
        config.renderWidth = contentWidth
        config.renderHeight = contentHeight
        config.rootFontSize = style.fontSize
        let effectiveFont = style.fontFamily ?? settings.projection.preferredCJKFontFamily
        config.fontFamilies = effectiveFont.map { [$0] } ?? []
        config.lineSpacing = style.lineSpacing
        config.paragraphSpacing = style.paragraphSpacing
        config.contentInsets = contentInsets
        config.textColor = pageTextColor
        config.backgroundColor = backgrounds.image(dark: isDarkMode, landscape: viewportSize.width > viewportSize.height) == nil ? pageBackground : .clear
        switch style.textAlignment ?? .bookDefault {
        case .bookDefault: config.defaultTextAlignment = .natural
        case .justified: config.defaultTextAlignment = .justified
        case .left: config.defaultTextAlignment = .left
        }
        config.writingMode = .horizontal
        EPUBPageBook.applyEngineWorkarounds(to: &config)
        if let spacing = style.letterSpacing, spacing > 0 {
            config.letterSpacing = spacing
        }
        return config
    }

    /// 重排当前章（以及前后相邻章的预取）。generation 递增使旧页面全部失效。
    /// `target` 用于在源文本偏移量处打开章节（打开书籍或恢复保存位置）。
    private func relayout(keepingCurrentSpine: Bool, reason: EPUBLayoutReason,
                          target: (spine: Int, offset: Int?)? = nil, targetProgression: Double? = nil) async {
        guard let container = source else { return }
        activeRelayouts += 1
        defer {
            activeRelayouts -= 1
            if activeRelayouts == 0 {
                notifyVerticalFallbackIfNeeded(spineIndex: location.spineIndex)
            }
        }
        container.themeTextColor = pageTextColor
        // 预取和跳转任务属于即将被替换的代次。
        for task in prefetchTasks.values { task.cancel() }
        prefetchTasks.removeAll()
        for task in layoutTasks.values { task.cancel() }
        layoutTasks.removeAll()
        let anchor: (spine: Int, offset: Int?, fraction: CGFloat, page: Int, pages: Int)
        let resumed: Bool
        let usesSavedOffset: Bool
        if target == nil, keepingCurrentSpine, let pending = pendingRelayoutAnchor {
            anchor = pending
            usesSavedOffset = pendingRelayoutUsesSavedOffset
            resumed = true
        } else {
            usesSavedOffset = target != nil && reason == .restore
            let spine = target?.spine ?? (keepingCurrentSpine ? location.spineIndex : 0)
            let previousCount = max(pageCount(spineIndex: spine), 1)
            // 重新分页时保持屏幕上显示同一段文本；比例仅用于
            // 没有文本的页面作为回退。
            anchor = (
                spine,
                target != nil ? target?.offset
                    : (keepingCurrentSpine ? pageBook?.sourceOffset(spineIndex: spine, pageIndex: location.pageIndex) : nil),
                keepingCurrentSpine && target == nil ? CGFloat(location.pageIndex) / CGFloat(previousCount) : 0,
                location.pageIndex,
                pageCount(spineIndex: spine)
            )
            resumed = false
        }
        pendingRelayoutAnchor = anchor
        pendingRelayoutUsesSavedOffset = usesSavedOffset
        let spineIndex = anchor.spine
        let previousFraction = anchor.fraction
        let previousOffset = anchor.offset
        spreadCache.removeAll()
        failedChapters.removeAll()
        notifiedVerticalFallbackSpines.removeAll()
        verticalFallbackMessage = nil
        generation += 1
        let book = EPUBPageBook(generation: generation, coordinator: layoutCoordinator,
                                ignoresNearWhite: bookBackgroundFollow == .ignoreNearWhite)
        book.onPagesChanged = { [weak self] in
            self?.refreshAnnotationHighlights()
            self?.objectWillChange.send()
        }
        pageBook = book
        location.pageIndex = 0
        location.spineIndex = spineIndex

        isLayingOut = true
        defer { isLayingOut = false }
        do {
            try await book.layoutChapter(spineIndex, container: container, config: makeConfig(),
                                         aspectRatio: viewportAspectRatio, readerCSS: effectiveReaderCSS,
                                         writingDirection: writingDirectionRequest,
                                         verticalTypographyOptimization: style.isVerticalTypographyOptimizationEnabled,
                                         context: layoutContext(reason))
            if book.generation == generation {
                pendingRelayoutAnchor = nil
                status = .ready
                location.spineIndex = spineIndex
                var restoreOffset = previousOffset.map { usesSavedOffset ? book.restoredOffset(spineIndex: spineIndex, savedOffset: $0) : $0 } ?? targetProgression.flatMap { progression in
                    book.sourceLength(spineIndex: spineIndex).map { EPUBChapterProgress.offset(progression: progression, length: $0) }
                }
                if usesSavedOffset, let native = restoredNativePosition,
                   book.sourceHash(spineIndex: spineIndex) == native.hash {
                    restoreOffset = native.offset
                }
                restoredNativePosition = nil
                let anchorKind: String
                if let restoreOffset, let page = book.pageIndex(spineIndex: spineIndex, containingSourceOffset: restoreOffset) {
                    location.pageIndex = page
                    anchorKind = previousOffset != nil ? "offset" : "progression"
                } else {
                    location.pageIndex = min(Int(previousFraction * CGFloat(max(pageCount(spineIndex: spineIndex), 1))),
                                             max(pageCount(spineIndex: spineIndex) - 1, 0))
                    anchorKind = "fraction"
                }
                if usesDoublePage { location.pageIndex = (location.pageIndex / 2) * 2 }
                // 重排是阅读中唯一会在用户不操作时移动位置的路径；记录前后页码与定位方式，
                // fraction 表示没找到原文本、按比例落页，最容易产生跳页。
                EPUBLayoutLog.shareable.notice(ReaderDiagnosticMessage.relayoutPositioned(label: EPUBLayoutLog.label(kind: bookKind), trace: traceID, generation: generation, reason: reason.rawValue, spine: spineIndex, fromPage: anchor.page, fromPages: anchor.pages, toPage: location.pageIndex, toPages: pageCount(spineIndex: spineIndex), anchor: anchorKind, resumed: resumed))
                prefetchNeighbors(of: spineIndex)
                applyDebugJumpIfNeeded()
            }
        } catch {
            if book.generation == generation {
                lastLayoutFailure = EPUBLayoutLog.failure(error)
                // 已取消的重排任务被新任务替代，或阅读器已关闭；只有取消时保留锚点。
                if EPUBLayoutLog.failure(error).kind != "cancelled" {
                    pendingRelayoutAnchor = nil
                    status = .failed(describeLayoutError(error))
                }
            }
        }
    }

    private var didApplyDebugJump = false

    /// 调试：Debug 构建中 `-prototypeJumpSpine <n>` 打开后自动跳到指定 spine（0 起），供自动化目检。
    private func applyDebugJumpIfNeeded() {
        #if DEBUG
        guard !didApplyDebugJump, let container else { return }
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-prototypeJumpSpine"),
              index + 1 < arguments.count, let target = Int(arguments[index + 1]),
              container.spine.indices.contains(target) else { return }
        didApplyDebugJump = true
        location.spineIndex = target
        location.pageIndex = 0
        track { [weak self] in
            guard let self else { return }
            isLayingOut = true
            defer { isLayingOut = false }
            guard let book = pageBook, !book.isChapterComplete(target) else { return }
            try? await book.layoutChapter(target, container: container, config: makeConfig(),
                                          aspectRatio: viewportAspectRatio, readerCSS: effectiveReaderCSS,
                                          writingDirection: writingDirectionRequest,
                                          verticalTypographyOptimization: style.isVerticalTypographyOptimizationEnabled,
                                          context: layoutContext(.navigate))
        }
        prefetchNeighbors(of: target)
        #endif
    }

    /// 空闲时预排前后相邻章，让跨章拖动时目标页位图已经就位。
    /// 仅预取前后两个相邻章节；取消已移开章节的预取，
    /// 同一章节已有预取任务运行时不重复启动。
    func prefetchNeighbors(of spineIndex: Int) {
        guard let container = source, let book = pageBook else { return }
        let neighbors = [spineIndex + 1, spineIndex - 1].filter { (0..<container.chapterCount).contains($0) }
        for (spine, task) in prefetchTasks where !neighbors.contains(spine) {
            task.cancel()
            prefetchTasks[spine] = nil
        }
        let generationSnapshot = generation
        for neighbor in neighbors {
            guard !book.isChapterComplete(neighbor), prefetchTasks[neighbor] == nil else { continue }
            let config = makeConfig()
            let direction = writingDirectionRequest
            let optimizeVertical = style.isVerticalTypographyOptimizationEnabled
            let context = layoutContext(.prefetch)
            prefetchTasks[neighbor] = Task { [weak self] in
                guard let self else { return }
                do {
                    try await book.layoutChapter(neighbor, container: container, config: config,
                                                 aspectRatio: viewportAspectRatio, readerCSS: effectiveReaderCSS,
                                                 writingDirection: direction,
                                                 verticalTypographyOptimization: optimizeVertical,
                                                 context: context)
                    failedChapters.remove(neighbor)
                } catch {
                    // 预取结果挂在当前 book 上，代次切换即整体作废
                    let kind = EPUBLayoutLog.failure(error).kind
                    // 章节内容永久缺失或损坏时重试也不会成功，不值得反复弹
                    // 「相邻章节加载失败」；用户真翻到那一章会看到具体错误页。
                    if generationSnapshot == generation,
                       kind != "cancelled",
                       !EPUBLayoutLog.isPermanentContentFailure(kind) {
                        failedChapters.insert(neighbor)
                    }
                }
                if generationSnapshot == generation { prefetchTasks[neighbor] = nil }
            }
        }
    }
}
