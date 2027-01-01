import SwiftUI
import OSLog
import UIKit
import UniformTypeIdentifiers

private struct TXTScrollEndFrames: PreferenceKey {
    enum Part: Hashable { case viewport, footer, chapterEnd(Int) }
    static let defaultValue: [Part: CGRect] = [:]

    static func reduce(value: inout [Part: CGRect], nextValue: () -> [Part: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

struct DownloadedWebNovelTXTReader: View {
    @Environment(\.readerCloseAction) private var readerCloseAction
    @Environment(\.dismiss) private var keyboardDismiss
    @State private var isShowingKeyboardSettings = false
    @EnvironmentObject private var settings: ReaderSettings
    private var fontSize: Double { settings.fontSize }
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.speechHandoff) private var speechHandoff
    @Environment(\.libraryReaderContext) private var libraryReaderContext
    let url: URL
    let title: String
    let rules: TXTChapterRuleConfiguration
    var statisticsID: String? = nil
    @State private var readingTimePoint = ReadingTimePoint.start
    @State private var lastManualScroll: TimeInterval = -1
    @State private var adjustmentRevision = 0
    @State private var isShowingAdjustment = false
    @State private var chapters: [TXTChapter]?
    @State private var chapterIndex = 0
    /// 加载后的内容哈希，用作阅读位置的键（与分页模式共享）。
    @State private var contentHash: String?
    @State private var bodyChunks: [String] = []
    @State private var bodyChunksChapterIndex: Int?
    @State private var bookQuestion: BookQuestionSource?
    @State private var isShowingSearch = false
    @State private var chapterAtTop = false
    @State private var searchTab = ReaderBookmarksSearchSheet.Tab.search
    @State private var selectedSearchHit: BookTextSearch.Hit?
    @State private var tocReturnID: UUID?
    @State private var jumpHistory = ReadingJumpHistory<ScrollReadingReturnPoint>()
    @State private var visibleAnchor: String?
    @State private var endFrames: [TXTScrollEndFrames.Part: CGRect] = [:]
    @State private var endSwipeStartedAtBottom: Bool?
    @GestureState private var isTrackingEndSwipe = false
    @State private var passageSelection: ScrollPassageSelection?
    @State private var unitStarts: [Int] = []
    // 只在正文或标注变化时解析引文，滚动位置变动不重复扫描整章。
    @State private var resolvedMarks: [(NSRange, ReaderAnnotation)] = []
    @State private var marksRevision = 0
    @State private var returnAnchor: String?
    @State private var preferenceID: String?
    @State private var isShowingContents = false
    @State private var tocTab = ReaderTOCTab.contents
    @State private var tocExpanded = Set<Int>()
    @AppStorage(SettingsKey.appPaperStyle) private var appPaperStyleRaw = AppPaperStyle.gray.rawValue
    @State private var errorMessage: String?
    /// 目录字数的来源（已解析的书），打开目录时才统计。
    @State private var parsedBook: TXTParsedBook?
    @State private var tocWordCounts: ReaderTOCWordCounts?
    @State private var noteLocationWarning = false
    @Environment(\.noteOpening) private var noteOpening
    @StateObject private var autoRead = ReaderAutoSession()
    @StateObject private var speech = SpeechPlaybackController()
    @StateObject private var txtSession = TXTReadingSession()
    @State private var isShowingSpeech = false
    @State private var speechPosition: SpeechReadingPosition?

    private var appearance: ReaderAppearance {
        settings.appearance
    }

    @AppStorage(SettingsKey.readerEPUBReadium) private var prefersReadium = false

    private var engine: ReaderEnginePolicy.Engine {
        ReaderEnginePolicy.current.engine(for: .txt, paged: settings.pagedTextReading, prefersReadium: prefersReadium)
    }

    private var currentJumpPoint: ScrollReadingReturnPoint {
        .init(chapter: chapterIndex, anchor: chapterAtTop ? nil : visibleAnchor)
    }

    /// 滚动按目录章展示，已有分页摘录按 36 KB 分割后的单元编号存储。
    /// 用原始换行边界切分后再投影，避免标题和前面长章造成后续标注串章。
    private func passageUnits(_ index: Int) -> [(unit: Int, start: Int, text: String)] {
        guard let chapters, chapters.indices.contains(index), unitStarts.indices.contains(index) else { return [] }
        let body = chapters[index].body
        let cuts = TextChapterSource.unitCuts(utf8: body.utf8, maximumUTF8: 36_000)
        var start = 0
        return cuts.indices.dropLast().map { part in
            let lower = body.utf8.index(body.utf8.startIndex, offsetBy: cuts[part])
            let upper = body.utf8.index(body.utf8.startIndex, offsetBy: cuts[part + 1])
            let text = settings.projection.apply(String(body[lower..<upper]))
            defer { start += text.utf16.count }
            return (unitStarts[index] + part, start, text)
        }
    }

    private func openBookQuestion() {
        let index = chapterIndex
        guard let chapters, chapters.indices.contains(index) else { return }
        let projection = settings.projection
        let chunks = bodyChunks
        let chunk = visibleAnchor.flatMap { Int($0.dropFirst("text-chunk-".count)) }
        let prefix: @MainActor () async -> Int = {
            guard let chunk, chunks.indices.contains(chunk), bodyChunksChapterIndex == index else { return 0 }
            let text = projection.apply(chapters[index].body)
            return ReaderTextRanges.sourceRanges(of: chunks, in: text)[chunk]?.lowerBound ?? 0
        }
        bookQuestion = BookQuestionSource(chapter: index, prefix: prefix, load: { chapter in
            guard chapter >= 0, chapter <= index else { throw CancellationError() }
            return RecapChapter(index: chapter, title: chapters[chapter].title, text: projection.apply(chapters[chapter].body))
        }, jump: jumpToTextHit)
    }

    private func jumpToTextHit(_ hit: BookTextSearch.Hit) {
        jumpHistory.record(currentJumpPoint)
        returnAnchor = nil
        speech.pause()
        chapterIndex = hit.chapterIndex
        selectedSearchHit = hit
    }

    private func selectPassage(_ offset: Int) {
        guard let key = preferenceID, let chapters, chapters.indices.contains(chapterIndex),
              let part = passageUnits(chapterIndex).last(where: { $0.start <= offset }), !part.text.isEmpty else { return }
        passageSelection = ScrollPassageSelection(key: key, chapter: part.unit, chapterID: nil,
            title: chapters[chapterIndex].title, text: part.text, offset: offset - part.start,
            projection: settings.projection.identity)
    }

    private func passageMarks() -> [(NSRange, ReaderAnnotation)] {
        var result: [(NSRange, ReaderAnnotation)] = []
        guard let key = preferenceID else { return result }
        let items = settings.annotations.annotations(for: key)
        guard !items.isEmpty else { return result }
        for part in passageUnits(chapterIndex) {
            for item in items where item.chapterIndex == part.unit {
                guard var range = ReaderAnnotationResolver.resolve(item, in: part.text) else { continue }
                range.location += part.start
                result.append((range, item))
            }
        }
        return result
    }

    private func jumpToAnnotation(_ item: ReaderAnnotation) {
        guard let index = unitStarts.lastIndex(where: { $0 <= item.chapterIndex }),
              let part = passageUnits(index).first(where: { $0.unit == item.chapterIndex }),
              let chapters else { return }
        let offset = part.start + ReaderPassage(chapter: index, annotation: item).offset(in: part.text)
        let body = settings.projection.apply(chapters[index].body)
        let chunks = ReaderTextChunker.chunks(body, maximumCharacters: 200)
        let ranges = ReaderTextRanges.sourceRanges(of: chunks, in: body)
        guard let chunk = ranges.lastIndex(where: { ($0?.lowerBound ?? Int.max) <= offset }) else { return }
        jumpHistory.record(currentJumpPoint)
        selectedSearchHit = nil
        speech.pause()
        returnAnchor = "text-chunk-\(chunk)"
        chapterIndex = index
        isShowingContents = false
    }

    private func jumpToChapter(_ index: Int) {
        guard index != chapterIndex else { return }
        jumpHistory.record(currentJumpPoint)
        selectedSearchHit = nil
        returnAnchor = nil
        chapterIndex = index
    }

    private func returnToReading(_ direction: ReadingJumpDirection = .back) {
        var next = jumpHistory
        guard let point = next.travel(direction, from: currentJumpPoint),
              chapters?.indices.contains(point.chapter) == true else { return }
        tocReturnID = nil
        selectedSearchHit = nil
        returnAnchor = point.anchor ?? "txt-reader-top"
        chapterIndex = point.chapter
        jumpHistory = next
    }

    var body: some View {
        Group {
        if preferenceID == nil { ProgressView("准备阅读偏好…") }
        else if engine != .scroll {
            TXTPagedReader(engine: engine, url: url, title: title, rules: rules, statisticsID: statisticsID,
                           session: txtSession, adjustmentRevision: adjustmentRevision,
                           isAdjustmentActive: { isShowingAdjustment }, onAdjust: { isShowingAdjustment = true })
                .id(adjustmentRevision)
        } else {
            scrollReader
                .alert("无法精确定位摘录", isPresented: $noteLocationWarning) {
                    Button("好") {}
                } message: { Text("原文或分章已变化，请核对当前位置。原摘录仍保留在笔记中心。") }
                .modifier(NoteSourceCapture(store: settings.annotations, drawerOpen: isShowingContents, key: chapters == nil ? nil : preferenceID, title: title) { item in
                    guard let index = unitStarts.lastIndex(where: { $0 <= item.chapterIndex }),
                          let chapters, chapters.indices.contains(index) else { return nil }
                    return chapters[index].title
                })
                .modifier(ReaderAutoModifier(session: autoRead, speech: speech, scroll: true,
                    blocked: isShowingSearch || isShowingSpeech || isShowingKeyboardSettings || isShowingContents || isShowingAdjustment, step: autoScroll))
                .modifier(ReaderRecapPresentation(store: settings.recaps,
                    source: parsedBook.map {
                        .txt($0, title: title, chapter: chapterIndex,
                             currentUnitFraction: currentChapterReadFraction,
                             projection: settings.projection)
                    },
                    active: bodyChunksChapterIndex == chapterIndex && !speech.isActive && !isShowingContents
                        && !isShowingSearch && !isShowingSpeech && !isShowingAdjustment,
                    libraryBookKey: statisticsID))
                .trackReadingTime(ReadingBook(id: statisticsID ?? "txt:\(url.lastPathComponent)", title: title, kind: .txt),
                                  ready: !isShowingAdjustment && chapters?.indices.contains(chapterIndex) == true && bodyChunksChapterIndex == chapterIndex,
                                  session: txtSession.coordinator)
        }
        }
        .compatSheet(isPresented: $isShowingAdjustment) {
            TXTChapterAdjustmentView(url: url, rules: rules) { adjustmentRevision += 1 }
        }
        .task(id: url) {
            let hash = try? await Task.detached(priority: .userInitiated) {
                try FileContentHash.cachedSHA256(url)
            }.value
            guard !Task.isCancelled else { return }
            let id = "txt:" + (hash ?? url.lastPathComponent)
            settings.activateBook(id); preferenceID = id
            ReaderKeepScreenOn.activate()
        }
        .onValueChange(of: isShowingAdjustment) { _, active in
            txtSession.setAdjustmentSuspended(active)
        }
        .onValueChange(of: engine) { _, newEngine in
            txtSession.switchEngine(to: newEngine, restoring: true)
        }
        .onDisappear {
            txtSession.close(reason: .exited)
            if let preferenceID { settings.deactivateBook(preferenceID) }
            ReaderKeepScreenOn.deactivate()
        }
    }

    private func autoScroll(_ distance: CGFloat) -> ReaderAutoSession.Step {
        autoRead.advanceScroll(distance, chapter: chapterIndex, ready: bodyChunksChapterIndex == chapterIndex) {
            if ProcessInfo.processInfo.systemUptime - lastManualScroll > 1 { lastManualScroll = ProcessInfo.processInfo.systemUptime }
        } atBottom: {
            let last = isAtLastTXTChapter
            goToNextChapter()
            return !last
        }
    }

    private var shortcutActions: [ReaderShortcut: () -> Void] {
        [
            .contents: { tocTab = .contents; isShowingContents = true },
            .bookmarks: { tocTab = .bookmarks; isShowingContents = true },
            .speech: { isShowingSpeech = true },
            .settings: { isShowingKeyboardSettings = true },
            .autoRead: { autoRead.pause(); autoRead.showingOptions = true },
            .notes: { tocTab = .annotations; isShowingContents = true },
            .question: { openBookQuestion() }
        ]
    }

    @ViewBuilder private var extraReaderMenu: some View {
        Button {
            speech.stop()
            isShowingAdjustment = true
        } label: {
            Label("TXT分章调整", systemImage: "text.alignleft")
        }
        .accessibilityLabel("TXT分章调整")
        if let context = libraryReaderContext {
            LibraryReaderMenuItems(showCompletionCard: context.session.showCompletionCard)
        }
        Button {
            let chunk = visibleAnchor.flatMap { Int($0.dropFirst("text-chunk-".count)) } ?? 0
            if let chapters, chapters.indices.contains(chapterIndex), bodyChunks.indices.contains(chunk) {
                let ranges = ReaderTextRanges.sourceRanges(of: bodyChunks, in: settings.projection.apply(chapters[chapterIndex].body))
                selectPassage(ranges[chunk]?.lowerBound ?? 0)
            }
        } label: { Label("选段标注", systemImage: "highlighter") }
        ReaderHistoryActions(backCount: jumpHistory.backCount, canForward: jumpHistory.canForward) { direction in
            tocReturnID = nil
            returnToReading(direction)
        }
        ReaderRecapMenu(store: settings.recaps)
    }

    private var scrollReader: some View {
        Group {
            if let chapters, chapters.indices.contains(chapterIndex) {
                let chapter = chapters[chapterIndex]
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            Color.clear.frame(height: 1).id("txt-reader-top")
                            if let volumeTitle = chapter.volumeTitle {
                                Text(volumeTitle)
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .foregroundStyle(NoveliaStyle.brandGreen)
                            }
                            Text(chapter.title)
                                .font(.system(size: 25, weight: .bold, design: .rounded))
                                .foregroundStyle(appearance.primaryText(system: systemColorScheme))
                            if bodyChunksChapterIndex == chapterIndex {
                                let ranges = ReaderTextRanges.sourceRanges(of: bodyChunks, in: settings.projection.apply(chapter.body))
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    ForEach(bodyChunks.indices, id: \.self) { index in
                                        SpeechTXTChunk(value: highlightedChunk(bodyChunks[index], sourceRange: ranges[index]),
                                                       text: bodyChunks[index], baseOffset: ranges[index]?.lowerBound ?? 0,
                                                       chapter: chapterIndex)
                                            .id("text-chunk-\(index)")
                                            .background(GeometryReader { geometry in Color.clear.preference(key: ReaderScrollFrames.self, value: ["text-chunk-\(index)": geometry.frame(in: .global)]) })
                                            .font(.system(size: fontSize, design: .serif))
                                            .lineSpacing(9)
                                            .foregroundStyle(appearance.primaryText(system: systemColorScheme))
                                            .textSelection(.enabled)
                                    }
                                }
                            } else {
                                ProgressView("正在排版章节…")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .overlay(alignment: .bottom) {
                            if bodyChunksChapterIndex == chapterIndex, isAtLastTXTChapter {
                                endFrame(.chapterEnd(chapterIndex)).frame(height: 1)
                            }
                        }
                        .frame(maxWidth: 720, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.horizontal, 22)
                        .padding(.top, 20)
                        .padding(.bottom, 36)
                        .background(GeometryReader { geometry in
                            ReaderAutoScrollProbe(session: autoRead).allowsHitTesting(false).preference(key: ReaderChapterTop.self, value: geometry.frame(in: .named("reader-scroll")).minY)
                        })
                    }
                    .environment(\.scrollPassageMarks, ScrollPassageMarks(marks: resolvedMarks, select: selectPassage))
                    .task(id: "\(chapterIndex)|\(marksRevision)|\(adjustmentRevision)|\(settings.projection.identity)") {
                        resolvedMarks = passageMarks()
                    }
                    .coordinateSpace(name: "reader-scroll")
                    .onPreferenceChange(ReaderChapterTop.self) { chapterAtTop = $0 >= -1 }
                    .modifier(ReaderPullBookmark(key: preferenceID,
                        page: (chapterIndex, 0.0..<0.000001), title: chapter.title, atTop: chapterAtTop,
                        snippet: { String(chapter.body.prefix(120)) }))
                    .overlay(alignment: .bottomLeading) {
                        if jumpHistory.backCount > 0 {
                            ReaderTOCReturnButton(jumpID: $tocReturnID, action: { returnToReading() })
                        }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        ReaderActionBar(actions: shortcutActions) { extraReaderMenu }
                            .padding(.vertical, 4).background(.regularMaterial)
                    }
                    .background(endFrame(.viewport))
                    .onValueChange(of: chapterIndex) { _, _ in
                        endSwipeStartedAtBottom = nil
                        guard returnAnchor == nil else { return }
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo("txt-reader-top", anchor: .top)
                        }
                    }
                    .simultaneousGesture(DragGesture(minimumDistance: 12)
                        .updating($isTrackingEndSwipe) { _, tracking, _ in tracking = true }
                        .onChanged { _ in
                            if endSwipeStartedAtBottom == nil { endSwipeStartedAtBottom = canFinishScrolledTXT }
                            speech.suspendFollow(true); lastManualScroll = ProcessInfo.processInfo.systemUptime
                        }
                        .onEnded { value in
                            let startedAtBottom = endSwipeStartedAtBottom == true
                            endSwipeStartedAtBottom = nil
                            guard startedAtBottom, value.translation.height < -80 else { return }
                            finishScrolledTXT()
                        })
                    .onValueChange(of: isTrackingEndSwipe) { _, tracking in
                        guard !tracking else { return }
                        // 手势取消时也清空起点；让正常结束的 onEnded 先消费它。
                        DispatchQueue.main.async {
                            if !isTrackingEndSwipe { endSwipeStartedAtBottom = nil }
                        }
                    }
                    .pageKeyboardActions(enabled: !isShowingSearch && !isShowingContents && !isShowingSpeech
                        && !isShowingAdjustment && !isShowingKeyboardSettings,
                        readerKeyboardActions(search: { searchTab = .search; isShowingSearch = true }, contents: { tocTab = .contents; isShowingContents = true },
                            settings: { isShowingKeyboardSettings = true }, close: { if let readerCloseAction { readerCloseAction() } else { keyboardDismiss() } })
                        + PageKeyAction.scrollPages(onManualScroll: { autoRead.pause(); speech.suspendFollow(true); lastManualScroll = ProcessInfo.processInfo.systemUptime })
                        + [.init(input: UIKeyCommand.inputLeftArrow, title: "上一章", perform: { _ in autoRead.pause(); goToPreviousChapter() }),
                           .init(input: UIKeyCommand.inputRightArrow, title: "下一章", perform: { _ in autoRead.pause(); goToNextChapter() })]
                        + readerExtendedKeyboardActions(
                            bookmarks: { tocTab = .bookmarks; isShowingContents = true },
                            speech: { isShowingSpeech = true },
                            previousChapter: { autoRead.pause(); goToPreviousChapter() },
                            nextChapter: { autoRead.pause(); goToNextChapter() },
                            decreaseFontSize: { settings.adjustFontSize(by: -1) },
                            increaseFontSize: { settings.adjustFontSize(by: 1) }
                        ))
                    .onPreferenceChange(ReaderScrollFrames.self) { visibleAnchor = ReaderScrollFrames.visible($0) }
                    .task(id: "\(selectedSearchHit?.id ?? "")|\(bodyChunksChapterIndex ?? -1)|\(returnAnchor ?? "")") {
                        guard bodyChunksChapterIndex == chapterIndex else { return }
                        await Task.yield()
                        if let anchor = returnAnchor { proxy.scrollTo(anchor, anchor: .top); returnAnchor = nil }
                        else if let hit = selectedSearchHit, hit.chapterIndex == chapterIndex,
                            let index = ReaderTextRanges.sourceRanges(of: bodyChunks, in: settings.projection.apply(chapter.body)).firstIndex(where: { $0?.contains(hit.utf16Offset) == true }) {
                            proxy.scrollTo("text-chunk-\(index)", anchor: .center)
                        }
                    }
                    .onValueChange(of: speechPosition) { _, _ in scrollToSpeech(proxy) }
                    .onValueChange(of: bodyChunksChapterIndex) { _, _ in scrollToSpeech(proxy) }
                    .safeAreaInset(edge: .bottom) {
                        VStack(spacing: 4) {
                            ReaderRemainingTimeView(store: settings.remainingTime, source: scrollTimeSource,
                                point: readingTimePoint, mode: "scroll|" + settings.projection.identity,
                                active: !speech.isActive && !isShowingContents && !isShowingSearch && !isShowingSpeech
                                    && !isShowingAdjustment && bodyChunksChapterIndex == chapterIndex,
                                isListening: speech.isActive)
                            chapterControls(count: chapters.count)
                        }
                        .background(endFrame(.footer))
                    }
                    .onPreferenceChange(TXTScrollEndFrames.self) { endFrames = $0 }
                }
            } else if let errorMessage {
                CompatUnavailable("无法读取 TXT", systemImage: "doc.text.magnifyingglass", description: Text(errorMessage))
            } else {
                ProgressView("正在打开 TXT…")
            }
        }
        .background(ReaderBackgroundView(dark: appearance.isDark(system: systemColorScheme), fallback: appearance.background(system: systemColorScheme)).ignoresSafeArea())
        .preferredColorScheme(appearance.preferredColorScheme)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .compatToolbar(.hidden, for: .tabBar)
        .modifier(ReaderSpeechPresentation(controller: speech, isPresented: $isShowingSpeech,
                                          anchor: { SpeechAnchor(chapterIndex: chapterIndex, progression: 0,
                                                               chapterUTF16Length: 0, startIndexHint: nil) },
                                          title: title,
                                          bookKey: preferenceID,
                                          isReady: chapters != nil,
                                          chapterTitle: { index in
                                              guard let chapters, chapters.indices.contains(index) else { return nil }
                                              return chapters[index].title
                                          },
                                          jumpToSpoken: { scrollToSpeechForce() },
                                          onResumeSaved: { point in
                                              guard let chapters, chapters.indices.contains(point.chapterIndex) else { return }
                                              chapterIndex = point.chapterIndex
                                              speech.start(from: point.anchor)
                                          }, onProgressSave: { point in
                                              guard let contentHash, point.bookKey == "txt:" + contentHash,
                                                    let chapters, chapters.indices.contains(point.chapterIndex), !isShowingAdjustment,
                                                    parsedBook?.rulesFingerprint == settings.txtReaderIdentities[contentHash] else { return }
                                              let saved = settings.positions.txtPosition(hash: contentHash) ?? TXTReadingPosition(chapter: point.chapterIndex)
                                              // 滚动听书只有逻辑章号。同一章沿用 movingToChapter，避免每次续听把分页单元和偏移清掉。
                                              var position = saved.movingToChapter(point.chapterIndex)
                                              position.tocChapterCount = chapters.count
                                              guard position != saved || settings.positions.all()["txt:\(contentHash)"] == nil else { return }
                                              if let parsedBook {
                                                  txtSession.commitPosition(
                                                      chapter: ReadingChapterIdentity(index: point.chapterIndex),
                                                      expectedFileHash: contentHash,
                                                      expectedRulesFingerprint: parsedBook.rulesFingerprint,
                                                      expectedEngine: .scroll,
                                                      cause: .speech
                                                  ) {
                                                      settings.positions.recordTXT(hash: contentHash, position: position)
                                                  }
                                              }
                                          },
                                          onSpeechHandoff: { txtSession.markSpeechHandoff() }) {
                        let current = chapters ?? []
                        return SystemSpeechEngine(chapterCount: current.count, onReadingPosition: { position, preferences in
                            speechPosition = position
                            if let position, preferences.followsReadingPosition { chapterIndex = position.chapterIndex }
                        }) { index in
                            guard current.indices.contains(index) else { return "" }
                            return settings.projection.apply(current[index].body)
                        }
                    })
        .toolbar {
            ToolbarItem(placement: .principal) {
                ReaderBookTitle(title: title, chapter: chapters.flatMap { $0.indices.contains(chapterIndex) ? $0[chapterIndex].title : nil } ?? "") { EmptyView() }
            }
            ToolbarItem(placement: .compatTopBarTrailing) {
                ReaderSearchButton { searchTab = .search; isShowingSearch = true }
            }
        }
        .onReceive(settings.annotations.objectWillChange) { _ in marksRevision &+= 1 }
        .compatSheet(item: $bookQuestion) { BookQuestionSheet(source: $0) }
        .compatSheet(item: $passageSelection) { ScrollPassageSheet(source: $0) }
        .compatSheet(isPresented: $isShowingSearch) {
            ReaderBookmarksSearchSheet(store: settings.bookmarks, bookKey: preferenceID ?? "txt:unknown",
                chapterCount: chapters?.count ?? 0, chapterTitle: { chapters?[$0].title },
                chapterText: { settings.projection.apply(chapters?[$0].body ?? "") },
                onJump: { index, _ in jumpToChapter(index) }, onSearchHit: jumpToTextHit, tab: searchTab)
                .keyboardDismissible()
        }
        .compatSheet(isPresented: $isShowingKeyboardSettings) { ScrollReaderKeyboardSettings() }
        .onValueChange(of: settings.projectionRevision) { _, _ in speech.stop() }
        .readerSideDrawer(isPresented: $isShowingContents, isDark: appearance.isDark(system: systemColorScheme)) {
            let palette = ReaderPaperPalette(isDark: appearance.isDark(system: systemColorScheme))
            let list = chapters ?? []
            let levels = [Int](repeating: 0, count: list.count)
            let drawerItems: [ReaderTOCDrawerItem] = list.indices.map { index in
                ReaderTOCDrawerItem(
                    id: index,
                    originalIndex: index,
                    title: list[index].title,
                    level: 0,
                    subtitle: list[index].volumeTitle,
                    trailingText: tocWordCounts?.entry(index),
                    isCurrent: index == chapterIndex
                )
            }
            let bookmarkKey = preferenceID ?? "txt:unknown"
            let bookmarkCount = settings.bookmarks.bookmarks(for: bookmarkKey).count
            ReaderUnifiedDrawer(
                bookTitle: title,
                tabs: [.contents, .bookmarks, .annotations],
                selection: $tocTab,
                tabCounts: [.bookmarks: bookmarkCount, .annotations: settings.annotations.annotations(for: bookmarkKey).count],
                palette: palette,
                onClose: { isShowingContents = false },
                contents: {
                    ReaderTOCPane(
                        items: drawerItems,
                        levels: levels,
                        totalChapterCount: list.count,
                        totalWords: tocWordCounts?.total,
                        currentScrollID: list.indices.contains(chapterIndex) ? AnyHashable(chapterIndex) : nil,
                        currentEntryIndex: list.indices.contains(chapterIndex) ? chapterIndex : nil,
                        palette: palette,
                        emptyTitle: "没有目录",
                        emptyDescription: "当前 TXT 暂无章节目录。",
                        expanded: $tocExpanded,
                        onSelect: { index in
                            if index != chapterIndex {
                                tocReturnID = UUID()
                            }
                            jumpToChapter(index)
                            isShowingContents = false
                        }
                    ) {
                        EmptyView()
                    }
                    .task {
                        if tocWordCounts == nil, let parsedBook {
                            tocWordCounts = await BookWordCounter.txtTOCCounts(parsedBook)
                        }
                    }
                },
                bookmarks: {
                    ReaderBookmarksDrawerPane(
                        store: settings.bookmarks,
                        bookKey: bookmarkKey,
                        chapterTitle: { list.indices.contains($0) ? list[$0].title : nil },
                        palette: palette
                    ) { index, _ in
                        jumpToChapter(index)
                        isShowingContents = false
                    }
                },
                annotations: {
                    ReaderAnnotationsDrawerPane(store: settings.annotations, bookKey: bookmarkKey, bookTitle: title,
                        chapterTitle: { unit in
                            guard let index = unitStarts.lastIndex(where: { $0 <= unit }), list.indices.contains(index) else { return nil }
                            return list[index].title
                        }, palette: palette, currentChapter: unitStarts.indices.contains(chapterIndex) ? unitStarts[chapterIndex] : nil,
                        onJump: jumpToAnnotation)
                },
                images: { EmptyView() }
            )
        }
        .task(id: "\(url.path)|\(adjustmentRevision)") {
            do {
                // 每份文件内容只解码和划分章节一次（TXTBookCache）；
                // 重新打开、切换模式或重建此视图时复用结果。
                let trace = DiagnosticContext.newTraceID()
                TXTDiagnosticLog.logger.info("TXT open requested; trace=\(trace, privacy: .public), source=open, mode=scroll, mono=\(DiagnosticContext.monotonicMilliseconds(), privacy: .public)")
                let book = try await settings.txtBook(url: url, rules: rules, trace: trace)
                let starts = await TXTPagedUnits.shared.starts(for: book)
                guard !Task.isCancelled else { return }
                unitStarts = starts
                if adjustmentRevision > 0 {
                    jumpHistory = .init(); returnAnchor = nil; selectedSearchHit = nil
                    speechPosition = nil; visibleAnchor = nil; bodyChunksChapterIndex = nil
                }
                if let saved = settings.positions.txtPosition(hash: book.contentHash) {
                    chapterIndex = min(max(saved.chapter, 0), max(book.chapters.count - 1, 0))
                }
                let id = "txt:" + book.contentHash
                settings.activateBook(id); preferenceID = id
                contentHash = book.contentHash
                parsedBook = book
                tocWordCounts = nil
                chapters = book.chapters
                if let item = noteOpening?.take() {
                    if item.bookKey == id, let index = starts.lastIndex(where: { $0 <= item.chapterIndex }),
                       let part = passageUnits(index).first(where: { $0.unit == item.chapterIndex }) {
                        if item.noteScope == nil, ReaderAnnotationResolver.resolve(item, in: part.text) == nil {
                            noteLocationWarning = true
                        }
                        jumpToAnnotation(item)
                    } else { noteLocationWarning = true }
                }
                txtSession.openOrUpdate(
                    fileHash: book.contentHash,
                    adjustmentRevision: adjustmentRevision,
                    rulesFingerprint: book.rulesFingerprint,
                    chapter: ReadingChapterIdentity(index: chapterIndex),
                    engine: .scroll,
                    restoring: true
                )
                if adjustmentRevision > 0, !book.text.isEmpty,
                   let position = settings.positions.txtPosition(hash: book.contentHash), let unit = position.unit {
                    let projection = settings.projection
                    let map = try await Task.detached(priority: .userInitiated) {
                        try TXTAdjustmentCoordinates(text: book.text, chapters: book.chapters, projection: projection)
                    }.value
                    if map.units.indices.contains(unit), let raw = map.rawOffset(unit: unit, offset: position.offset ?? 0),
                       let first = map.units.first(where: { $0.chapter == chapterIndex })?.spans.first,
                       book.chapters.indices.contains(chapterIndex) {
                        let body = book.chapters[chapterIndex].body as NSString
                        let offset = min(body.length, max(0, raw - first.raw.lowerBound))
                        let visibleOffset = projection.apply(body.substring(to: offset)).utf16.count
                        selectedSearchHit = .init(chapterIndex: chapterIndex, progression: 0, before: "", match: "", after: "", utf16Offset: visibleOffset)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                let nsError = error as NSError
                ShareableLogger(category: "txt").error(
                    AppDiagnosticMessage.txtReaderLoadFailed(mode: "scroll", domain: nsError.domain, code: nsError.code)
                )
                errorMessage = error.localizedDescription
            }
        }
        .task(id: "time|\(visibleAnchor ?? "")|\(bodyChunksChapterIndex ?? -1)|\(parsedBook?.rulesFingerprint ?? "")") {
            do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
            guard let chapters, chapters.indices.contains(chapterIndex), bodyChunksChapterIndex == chapterIndex,
                  let anchor = visibleAnchor, let index = Int(anchor.replacingOccurrences(of: "text-chunk-", with: "")),
                  bodyChunks.indices.contains(index) else { return }
            let text = settings.projection.apply(chapters[chapterIndex].body)
            let ranges = ReaderTextRanges.sourceRanges(of: bodyChunks, in: text)
            guard let range = ranges[index] else { return }
            readingTimePoint = .init(resource: chapterIndex, fraction: Double(range.lowerBound) / Double(max(1, text.utf16.count)),
                reason: ProcessInfo.processInfo.systemUptime - lastManualScroll < 2 ? .forward : .reset)
        }
        .onValueChange(of: chapterIndex) { _, newIndex in
            lastManualScroll = -1
            readingTimePoint = .init(resource: newIndex, fraction: 0)
            if speechPosition?.chapterIndex != newIndex { speech.suspendFollow(true) }
            guard !isShowingAdjustment, let contentHash, let parsedBook,
                  parsedBook.rulesFingerprint == settings.txtReaderIdentities[contentHash] else { return }
            let saved = settings.positions.txtPosition(hash: contentHash) ?? TXTReadingPosition(chapter: newIndex)
            var position = saved.movingToChapter(newIndex)
            if let chapters { position.tocChapterCount = chapters.count }
            guard position != saved || settings.positions.all()["txt:\(contentHash)"] == nil else { return }
            txtSession.commitPosition(
                chapter: ReadingChapterIdentity(index: newIndex),
                expectedFileHash: contentHash,
                expectedRulesFingerprint: parsedBook.rulesFingerprint,
                expectedEngine: .scroll,
                cause: .turn
            ) {
                settings.positions.recordTXT(hash: contentHash, position: position)
            }
        }
        .task(id: "\(url.path)|\(parsedBook?.rulesFingerprint ?? "")|\(chapterIndex)|\(chapters?.count ?? 0)|\(settings.projection.identity)") {
            guard let chapters, chapters.indices.contains(chapterIndex) else { return }
            let body = settings.projection.apply(chapters[chapterIndex].body)
            let chunks = await Task.detached(priority: .userInitiated) {
                ReaderTextChunker.chunks(body, maximumCharacters: 200)
            }.value
            guard !Task.isCancelled else { return }
            bodyChunks = chunks
            bodyChunksChapterIndex = chapterIndex
        }
    }

    private var scrollTimeSource: LocalReadingTimeSource? {
        guard let parsedBook else { return nil }
        let projection = settings.projection
        return .init(id: "txt:" + parsedBook.contentHash + "|" + parsedBook.rulesFingerprint + "|" + projection.identity) {
            try await ReadingTimeMetrics.loadTXT(parsedBook, projection: projection, paged: false)
        }
    }

    private var isAtLastTXTChapter: Bool {
        guard let chapters, !chapters.isEmpty else { return false }
        return chapterIndex >= chapters.count - 1
    }

    private func endFrame(_ part: TXTScrollEndFrames.Part) -> some View {
        GeometryReader { geometry in
            Color.clear.preference(key: TXTScrollEndFrames.self, value: [part: geometry.frame(in: .global)])
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var canFinishScrolledTXT: Bool {
        guard libraryReaderContext != nil, !isShowingAdjustment, isAtLastTXTChapter,
              bodyChunksChapterIndex == chapterIndex else { return false }
        return LibraryReadingCompletion.isTXTEndVisible(
            endMarker: endFrames[.chapterEnd(chapterIndex)],
            viewport: endFrames[.viewport],
            footer: endFrames[.footer]
        )
    }

    private func goToPreviousChapter() {
        chapterIndex = max(0, chapterIndex - 1)
    }

    private func goToNextChapter(explicitlyRequested: Bool = false) {
        guard let chapters, chapters.indices.contains(chapterIndex) else { return }
        if isAtLastTXTChapter {
            finishScrolledTXT(explicitlyRequested: explicitlyRequested)
        } else {
            chapterIndex += 1
        }
    }

    /// 只有实际看见最后一章的正文末尾，才写入满进度并弹出完读卡。
    private func finishScrolledTXT(explicitlyRequested: Bool = false) {
        guard canFinishScrolledTXT, let session = libraryReaderContext?.session,
              let contentHash, let chapters, let parsedBook,
              parsedBook.rulesFingerprint == settings.txtReaderIdentities[contentHash] else { return }
        let saved = settings.positions.txtPosition(hash: contentHash)
        var position = (saved ?? TXTReadingPosition(chapter: chapterIndex)).movingToChapter(chapterIndex)
        position.tocChapterCount = chapters.count
        position.chapterProgression = 1
        if position != saved || settings.positions.all()["txt:\(contentHash)"] == nil {
            txtSession.commitPosition(
                chapter: ReadingChapterIdentity(index: chapterIndex),
                expectedFileHash: contentHash,
                expectedRulesFingerprint: parsedBook.rulesFingerprint,
                expectedEngine: .scroll,
                cause: .turn
            ) {
                settings.positions.recordTXT(hash: contentHash, position: position)
            }
        }
        session.reachedEnd(explicitlyRequested: explicitlyRequested)
    }

    private var currentChapterReadFraction: Double {
        guard bodyChunksChapterIndex == chapterIndex, !bodyChunks.isEmpty else {
            return readingTimePoint.resource == chapterIndex ? readingTimePoint.fraction : 0
        }
        let anchorIndex = visibleAnchor
            .flatMap { Int($0.replacingOccurrences(of: "text-chunk-", with: "")) } ?? 0
        let visibleEndChunk = min(bodyChunks.count, max(1, anchorIndex + 4))
        return min(1, max(readingTimePoint.resource == chapterIndex ? readingTimePoint.fraction : 0,
                          Double(visibleEndChunk) / Double(bodyChunks.count)))
    }

    private func highlightedChunk(_ text: String, sourceRange: Range<Int>?) -> AttributedString {
        var value = AttributedString(text)
        if speech.settings.highlightsSpokenText, speechPosition?.chapterIndex == chapterIndex, let sourceRange {
            SpeechTextHighlight.apply(ReaderTextRanges.localRange(speechPosition?.sentenceRange, in: sourceRange), text: text, to: &value)
        }
        if let hit = selectedSearchHit, hit.chapterIndex == chapterIndex, let sourceRange {
            ReaderTextHighlight.apply(ReaderTextRanges.localRange(hit.utf16Offset..<(hit.utf16Offset + hit.match.utf16.count), in: sourceRange), text: text, to: &value)
        }
        return value
    }

    /// 「回到朗读处」按钮：外层拿不到 ScrollViewProxy，通过锚点定位（与搜索命中同一套滚动键）。
    private func scrollToSpeechForce() {
        guard let position = speechPosition, position.chapterIndex == chapterIndex,
              bodyChunksChapterIndex == chapterIndex, let chapters,
              chapters.indices.contains(chapterIndex) else { return }
        let ranges = ReaderTextRanges.sourceRanges(of: bodyChunks, in: settings.projection.apply(chapters[chapterIndex].body))
        guard let index = ranges.firstIndex(where: { $0?.contains(position.currentOffset) == true }) else { return }
        // 复用「回到刚才阅读处」的锚点机制触发滚动，拿不到 proxy 也能定位。
        returnAnchor = "text-chunk-\(index)"
    }

    private func scrollToSpeech(_ proxy: ScrollViewProxy) {
        guard speech.settings.followsReadingPosition, let position = speechPosition,
              position.chapterIndex == chapterIndex, bodyChunksChapterIndex == chapterIndex,
              let chapters, chapters.indices.contains(chapterIndex) else { return }
        let ranges = ReaderTextRanges.sourceRanges(of: bodyChunks, in: settings.projection.apply(chapters[chapterIndex].body))
        guard let index = ranges.firstIndex(where: { $0?.contains(position.currentOffset) == true }) else { return }
        proxy.scrollTo("text-chunk-\(index)", anchor: .center)
    }

    private func chapterControls(count: Int) -> some View {
        HStack {
            Button {
                goToPreviousChapter()
            } label: {
                Label("上一章", systemImage: "chevron.left")
            }
            .disabled(chapterIndex == 0)
            Spacer()
            Text("\(chapterIndex + 1) / \(count)")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(appearance.secondaryText(system: systemColorScheme))
            Spacer()
            Button {
                goToNextChapter(explicitlyRequested: true)
            } label: {
                Label(isAtLastTXTChapter && libraryReaderContext != nil ? "查看完读卡" : "下一章",
                      systemImage: "chevron.right")
                    .labelStyle(.titleAndIcon)
            }
            .disabled(isAtLastTXTChapter && !canFinishScrolledTXT)
        }
        .font(.system(size: 13, weight: .semibold))
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.regularMaterial)
    }
}

/// 支持 YueduCoreText 和 Readium 排版的 TXT。长章节拆分为单元；阅读位置
/// 按文件内容（SHA-256）保存为单元序号 + 文本偏移量。
private struct TXTPagedReader: View {
    let engine: ReaderEnginePolicy.Engine
    @EnvironmentObject private var settings: ReaderSettings
    @Environment(\.libraryReaderContext) private var libraryReaderContext
    let url: URL
    let title: String
    let rules: TXTChapterRuleConfiguration
    var statisticsID: String? = nil
    @ObservedObject var session: TXTReadingSession
    let adjustmentRevision: Int
    var isAdjustmentActive: () -> Bool
    var onAdjust: () -> Void

    @State private var book: PagedTextBook?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let book {
                #if NOVELIA_READIUM_ONLY
                ReadiumEPUBReaderView(bookURL: nil, textBook: book, accessory: nil,
                                      statisticsBook: ReadingBook(id: statisticsID ?? "txt:\(url.lastPathComponent)", title: title, kind: .txt),
                                      onReachedEnd: { finishPagedTXT(book) })
                #else
                if #available(iOS 17, *), engine == .native {
                    EPUBReaderView(bookURL: nil, textBook: book, accessory: nil,
                                   statisticsBook: ReadingBook(id: statisticsID ?? "txt:\(url.lastPathComponent)", title: title, kind: .txt),
                                   onReachedEnd: { finishPagedTXT(book) })
                } else {
                    ReadiumEPUBReaderView(bookURL: nil, textBook: book, accessory: nil,
                                          statisticsBook: ReadingBook(id: statisticsID ?? "txt:\(url.lastPathComponent)", title: title, kind: .txt),
                                          onReachedEnd: { finishPagedTXT(book) })
                }
                #endif
            } else if let errorMessage {
                CompatUnavailable("无法读取 TXT", systemImage: "doc.text.magnifyingglass", description: Text(errorMessage))
            } else {
                ProgressView("正在打开 TXT…")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .compatToolbar(.hidden, for: .tabBar)
        .task(id: url) { await load() }
    }

    private func finishPagedTXT(_ book: PagedTextBook) {
        guard let session = libraryReaderContext?.session, !isAdjustmentActive(),
              let parsed = book.localRecapBook, let source = book.source as? TextChapterSource,
              settings.txtReaderIdentities[parsed.contentHash] == parsed.rulesFingerprint,
              source.chapterCount > 0, !source.toc.isEmpty,
              let lastChapter = source.tocEntry(containingUnit: source.chapterCount - 1) else { return }
        let saved = settings.positions.txtPosition(hash: parsed.contentHash)
        var position = (saved ?? TXTReadingPosition(chapter: lastChapter)).movingToChapter(lastChapter)
        position.tocChapterCount = source.toc.count
        position.chapterProgression = 1
        if position != saved {
            self.session.commitPosition(
                chapter: ReadingChapterIdentity(index: lastChapter),
                expectedFileHash: parsed.contentHash,
                expectedRulesFingerprint: parsed.rulesFingerprint,
                expectedEngine: engine,
                cause: .turn
            ) {
                settings.positions.recordTXT(hash: parsed.contentHash, position: position)
            }
        }
        session.reachedEnd()
    }

    private func load() async {
        do {
            let trace = DiagnosticContext.newTraceID()
            TXTDiagnosticLog.logger.info("TXT open requested; trace=\(trace, privacy: .public), source=open, mode=paged, mono=\(DiagnosticContext.monotonicMilliseconds(), privacy: .public)")
            let parsed = try await settings.txtBook(url: url, rules: rules, trace: trace)
            let identity = "txt|\(parsed.contentHash)|\(parsed.rulesFingerprint)"
            let units = await TXTPagedUnits.shared.units(for: parsed, identity: identity)
            guard !Task.isCancelled else { return }
            let hash = parsed.contentHash
            settings.activateBook("txt:" + hash)
            let source = TextChapterSource(bookTitle: title, units: units, layoutIdentity: identity)
            let start = (settings.positions.txtPosition(hash: hash) ?? TXTReadingPosition(chapter: 0)).pagedStart(in: source)
            let initialChapter = source.tocEntry(containingUnit: start.unit) ?? 0
            let expectedEngine = engine
            session.openOrUpdate(
                fileHash: hash,
                adjustmentRevision: adjustmentRevision,
                rulesFingerprint: parsed.rulesFingerprint,
                chapter: ReadingChapterIdentity(index: initialChapter),
                engine: expectedEngine,
                restoring: true
            )
            book = PagedTextBook(
                source: source, startUnit: start.unit, startOffset: start.offset,
                onPosition: { [weak source] unit, offset in
                    guard !isAdjustmentActive(), settings.txtReaderIdentities[hash] == parsed.rulesFingerprint, let source else { return }
                    let tocCount = source.toc.isEmpty ? nil : source.toc.count
                    let chapter = source.tocEntry(containingUnit: unit) ?? 0
                    let saved = settings.positions.txtPosition(hash: hash)
                    var position = TXTReadingPosition(chapter: chapter, unit: unit,
                                                      offset: offset, unitCount: source.chapterCount,
                                                      tocChapterCount: tocCount)
                    // 恢复同一位置时保留已确认的进度；回翻后不把旧章末带到新位置。
                    if let saved, saved.chapter == chapter, saved.unit == unit, saved.offset == offset,
                       saved.tocChapterCount == tocCount {
                        position.chapterProgression = saved.chapterProgression
                    }
                    // 打开时会报告恢复的页面；若重新写入时间戳，下次同步时
                    // 此设备可能覆盖另一台设备较新的阅读位置。
                    guard position != saved else { return }
                    session.commitPosition(
                        chapter: ReadingChapterIdentity(index: chapter),
                        expectedFileHash: hash,
                        expectedRulesFingerprint: parsed.rulesFingerprint,
                        expectedEngine: expectedEngine,
                        cause: .turn
                    ) {
                        settings.positions.recordTXT(hash: hash, position: position)
                    }
                }, readiumIdentity: identity,
                positionUpdatedAt: settings.positions.all()["txt:\(hash)"]?.updatedAt,
                bookmarkKey: "txt:\(hash)",
                tocWordCounts: { await BookWordCounter.txtTOCCounts(parsed) },
                adjustTXTChapters: onAdjust,
                localRecapBook: parsed,
                localTimeMetrics: { projection in
                    try await ReadingTimeMetrics.loadTXT(parsed, projection: projection, paged: true)
                })
        } catch {
            guard !Task.isCancelled else { return }
            let nsError = error as NSError
            ShareableLogger(category: "txt").error(
                AppDiagnosticMessage.txtReaderLoadFailed(mode: "paged", domain: nsError.domain, code: nsError.code)
            )
            errorMessage = error.localizedDescription
        }
    }
}

/// 最近一本 TXT 的分页单元，在主线程之外构建。打开时仅扫描
/// 单元边界（段落在单元排版时拆分）；保留最近一本书，
/// 使重新打开或从滚动切换到分页时能够立即复用。
private actor TXTPagedUnits {
    static let shared = TXTPagedUnits()
    private var last: (identity: String, units: [TextChapterSource.Unit])?

    func starts(for book: TXTParsedBook) -> [Int] {
        let all = units(for: book, identity: "txt|\(book.contentHash)|\(book.rulesFingerprint)")
        return all.indices.filter { all[$0].tocTitle != nil }
    }

    func units(for book: TXTParsedBook, identity: String) -> [TextChapterSource.Unit] {
        if let last, last.identity == identity { return last.units }
        let units = TextChapterSource.units(lazilySplitting: book.chapters.map {
            TextChapterBody(title: $0.title, subtitle: $0.volumeTitle, body: $0.body)
        })
        last = (identity, units)
        return units
    }
}

private struct SpeechTXTChunk: View {
    let value: AttributedString
    let text: String
    let baseOffset: Int
    let chapter: Int
    @Environment(\.scrollPassageMarks) private var marks
    @Environment(\.readerSpeechActions) private var actions
    var body: some View {
        Text(marks.apply(value, text: text, offset: baseOffset))
            .contextMenu {
                if let select = marks.select { Button("选段标注") { select(baseOffset) } }
                SpeechSentenceMenu(text: text, baseOffset: baseOffset, chapter: chapter)
            }
            .environment(\.openURL, OpenURLAction { url in
                if url.scheme == "novelia-speech" { actions.toggle(); return .handled }
                return .systemAction
            })
    }
}
