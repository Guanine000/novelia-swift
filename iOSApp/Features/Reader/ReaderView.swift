import SwiftUI
import UIKit
import Network

enum ReaderAppearance: String, CaseIterable, Identifiable {
    case light
    case dark
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light: "浅色"
        case .dark: "深色"
        case .system: "跟随系统"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: nil
        }
    }

    func isDark(system scheme: ColorScheme) -> Bool {
        switch self {
        case .light: false
        case .dark: true
        case .system: scheme == .dark
        }
    }

    func background(system scheme: ColorScheme) -> Color {
        isDark(system: scheme)
            ? Color(red: 0.08, green: 0.08, blue: 0.09)
            : AppPaperStyle.from(storedValue: UserDefaults.standard.string(forKey: SettingsKey.appPaperStyle)).swatchColor
    }

    func card(system scheme: ColorScheme) -> Color {
        isDark(system: scheme) ? Color(red: 0.14, green: 0.14, blue: 0.15) : .white
    }

    func primaryText(system scheme: ColorScheme) -> Color {
        isDark(system: scheme) ? Color(red: 0.91, green: 0.91, blue: 0.92) : NoveliaStyle.ink
    }

    func secondaryText(system scheme: ColorScheme) -> Color {
        isDark(system: scheme) ? Color(red: 0.68, green: 0.68, blue: 0.71) : NoveliaStyle.muted
    }
}

struct ReaderView: View {
    @Environment(\.readerCloseAction) private var readerCloseAction
    @Environment(\.dismiss) private var keyboardDismiss
    @State private var isShowingKeyboardSettings = false
    @EnvironmentObject private var readerDeps: ReaderDependencies
    @EnvironmentObject private var settings: ReaderSettings
    private var fontSize: Double { settings.fontSize }
    let novel: Novel
    @EnvironmentObject private var auth: AccountAuthStore
    @EnvironmentObject private var readingHistory: ReadingHistoryStore
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var chapterIndex: Int
    @State private var readyChapter: PrefetchAnchor?
    @AppStorage(SettingsKey.readerMode) private var modeRaw = ReaderMode.bilingual.rawValue
    @AppStorage(SettingsKey.readerBilingualOrder) private var bilingualOrderRaw = ReaderBilingualOrder.originalFirst.rawValue
    @AppStorage(SettingsKey.readerTranslationSource) private var translationSourceRaw = NovelTranslationSource.gpt.rawValue
    @AppStorage(SettingsKey.readerFoldIllustrations) private var foldIllustrations = false
    @AppStorage(SettingsKey.appPaperStyle) private var appPaperStyleRaw = AppPaperStyle.gray.rawValue
    @State private var illustrationViewer: IllustrationViewerPresentation?
    @AppStorage private var savedChapterIndex: Int
    @State private var loadedChapters: [String: NovelChapter] = [:]
    @State private var isLoadingChapter = false
    @State private var chapterError: String?
    @State private var retry = OnlineChapterRetry()
    @State private var noteLocationWarning = false
    @Environment(\.noteOpening) private var noteOpening
    @StateObject private var autoRead = ReaderAutoSession()
    @StateObject private var speech = SpeechPlaybackController()
    @State private var isShowingSpeech = false
    /// 章节目录与书签统一为半屏纸面抽屉，便于边看正文边跳章。
    @State private var isShowingChapterDirectory = false
    @State private var drawerTab = ReaderTOCTab.contents
    @State private var bookQuestion: BookQuestionSource?
    @State private var isShowingSearch = false
    @State private var chapterAtTop = false
    @State private var searchTab = ReaderBookmarksSearchSheet.Tab.search
    @State private var selectedSearchHit: BookTextSearch.Hit?
    @State private var tocReturnID: UUID?
    @State private var jumpHistory = ReadingJumpHistory<ScrollReadingReturnPoint>()
    @State private var visibleAnchor: String?
    @State private var manualScrollKey: String?
    private var scrollKey: String { "\(auth.offlineAccountScope)|\(chapter.id)|\(contentVersion)" }
    private func beginManualScroll() {
        speech.suspendFollow(true)
        if manualScrollKey != scrollKey { manualScrollKey = scrollKey }
    }
    @State private var pendingPassage: ReaderPassage?
    @State private var passageSelection: ScrollPassageSelection?
    // 只在正文或标注变化时解析引文，滚动位置变动不重复扫描整章。
    @State private var resolvedMarks: [(NSRange, ReaderAnnotation)] = []
    @State private var marksRevision = 0
    @State private var returnAnchor: String?
    @State private var speechPosition: SpeechReadingPosition?
    @StateObject private var scrollRenderCache = OnlineScrollRenderCache()
    @StateObject private var onlineSession = OnlineReadingSession()

    init(novel: Novel, startingAt: Int) {
        self.novel = novel
        _chapterIndex = State(initialValue: min(max(0, startingAt), max(0, novel.chapters.count - 1)))
        _savedChapterIndex = AppStorage(wrappedValue: 0, ReadingProgressStore.chapterKey(novelID: novel.id))
    }

    private var chapter: NovelChapter {
        let listed = novel.chapters[chapterIndex]
        return loadedChapters[listed.id] ?? listed
    }
    private var bilingualOrder: ReaderBilingualOrder { ReaderBilingualOrder(rawValue: bilingualOrderRaw) ?? .originalFirst }
    private var mode: ReaderMode { ReaderMode(rawValue: modeRaw) ?? .bilingual }
    private var appearance: ReaderAppearance { settings.appearance }
    private var translationSource: NovelTranslationSource {
        NovelTranslationSource(rawValue: translationSourceRaw) ?? .gpt
    }
    private var readerBackground: Color { appearance.background(system: systemColorScheme) }
    private var readerPrimaryText: Color { appearance.primaryText(system: systemColorScheme) }
    private var readerSecondaryText: Color { appearance.secondaryText(system: systemColorScheme) }

    @AppStorage(SettingsKey.readerEPUBReadium) private var prefersReadium = false

    private var engine: ReaderEnginePolicy.Engine {
        ReaderEnginePolicy.current.engine(for: .online, paged: settings.pagedTextReading, prefersReadium: prefersReadium)
    }
    private var currentChapterIdentity: ReadingChapterIdentity {
        ReadingChapterIdentity(index: chapterIndex, stableID: chapter.id)
    }
    private var contentVersion: String {
        OnlineReadingSession.contentVersion(
            mode: modeRaw,
            translationSource: translationSourceRaw,
            bilingualOrder: bilingualOrderRaw,
            foldIllustrations: foldIllustrations,
            projectionRevision: settings.projectionRevision
        )
    }

    private var currentJumpPoint: ScrollReadingReturnPoint {
        .init(chapter: chapterIndex, anchor: chapterAtTop ? nil : visibleAnchor)
    }

    private func openBookQuestion() {
        let index = chapterIndex
        let offset = visibleAnchor.flatMap { Int($0.dropFirst("text-offset-".count)) } ?? 0
        let version = contentVersion
        let account = auth.offlineAccountScope
        bookQuestion = BookQuestionSource(chapter: index, prefix: { offset }, load: { number in
            guard number >= 0, number <= index, version == contentVersion, account == auth.offlineAccountScope else {
                throw CancellationError()
            }
            let listed = novel.chapters[number]
            let cached = await settings.offlineChapters.cached(book: novel, chapter: listed.id, account: account)
            guard let item = loadedChapters[listed.id] ?? cached ?? (listed.originalText.isEmpty ? nil : listed) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            return RecapChapter(index: number, title: listed.title, text: displayedText(item))
        }, jump: jumpToTextHit)
    }

    private func jumpToTextHit(_ hit: BookTextSearch.Hit) {
        jumpHistory.record(currentJumpPoint)
        pendingPassage = nil
        returnAnchor = nil
        speech.pause()
        chapterIndex = hit.chapterIndex
        selectedSearchHit = hit
    }

    private func selectPassage(_ offset: Int) {
        let text = displayedText(chapter)
        guard !text.isEmpty else { return }
        passageSelection = ScrollPassageSelection(key: novel.passageKey, chapter: chapterIndex,
            chapterID: chapter.id, title: chapter.title, text: text, offset: offset,
            projection: settings.projection.identity)
    }

    private func jumpToPassage(_ target: ReaderPassage) {
        guard novel.chapters.indices.contains(target.chapter) else { return }
        speech.pause()
        jumpHistory.record(currentJumpPoint)
        returnAnchor = nil
        selectedSearchHit = nil
        pendingPassage = target
        chapterIndex = target.chapter
    }

    private func passageMarks(_ text: String) -> [(NSRange, ReaderAnnotation)] {
        let items = settings.annotations.annotations(for: novel.passageKey, chapter: chapterIndex, chapterID: chapter.id)
        return items.compactMap { item in
            ReaderAnnotationResolver.resolve(item, in: text).map { ($0, item) }
        }
    }

    private func jumpToChapter(_ index: Int) {
        guard index != chapterIndex else { return }
        pendingPassage = nil
        jumpHistory.record(currentJumpPoint)
        selectedSearchHit = nil
        returnAnchor = nil
        chapterIndex = index
    }

    private func returnToReading(_ direction: ReadingJumpDirection = .back) {
        var next = jumpHistory
        guard let point = next.travel(direction, from: currentJumpPoint),
              novel.chapters.indices.contains(point.chapter) else { return }
        tocReturnID = nil
        pendingPassage = nil
        selectedSearchHit = nil
        returnAnchor = point.anchor ?? novel.chapters[point.chapter].id
        chapterIndex = point.chapter
        jumpHistory = next
    }

    var body: some View {
        Group {
        if engine != .scroll {
            OnlinePagedReader(
                engine: engine,
                novel: novel,
                chapterIndex: $chapterIndex,
                readyChapter: $readyChapter,
                session: onlineSession,
                contentVersion: contentVersion
            )
        } else {
            scrollReader
                .alert("无法精确定位摘录", isPresented: $noteLocationWarning) {
                    Button("好") {}
                } message: { Text("原文或分章已变化，请核对当前位置。原摘录仍保留在笔记中心。") }
                .modifier(NoteSourceCapture(store: settings.annotations, drawerOpen: isShowingChapterDirectory, key: novel.passageKey, title: novel.title) { item in
                    novel.chapters.first { $0.id == item.chapterID }?.title
                })
                .onAppear {
                    if let item = noteOpening?.take(), item.bookKey == novel.passageKey,
                       let index = novel.chapters.firstIndex(where: { $0.id == item.chapterID }) {
                        if item.noteScope == nil { pendingPassage = ReaderPassage(chapter: index, annotation: item, fromNoteCenter: true) }
                        chapterIndex = index
                    }
                }
                .modifier(ReaderAutoModifier(session: autoRead, speech: speech, scroll: true,
                    blocked: isShowingSearch || isShowingSpeech || isShowingKeyboardSettings || isShowingChapterDirectory, step: autoScroll))
                .trackReadingTime(ReadingBook(id: "online:\(novel.id)", title: novel.title, kind: .online),
                                  ready: !chapter.originalText.isEmpty,
                                  session: onlineSession.coordinator)
        }
        }
        .background {
            if settings.prefetch.enabled, novel.isRemote,
               let anchor = readyChapter, anchor.index == chapterIndex,
               anchor.identity == auth.sessionIdentity, chapterIndex + 1 < novel.chapters.count {
                ReaderPrefetchDriver(novel: novel, anchor: anchor)
            }
        }
        .environment(\.speechBookRoute, .online(novel))
        .environment(\.readerOnlineNovel, novel)
        .onAppear {
            settings.activateBook("online:" + novel.id)
            ReaderKeepScreenOn.activate()
            onlineSession.openIfNeeded(
                novelID: novel.id,
                providerID: novel.providerId,
                chapter: currentChapterIdentity,
                engine: engine,
                contentVersion: contentVersion,
                restoring: true
            )
        }
        .onDisappear {
            onlineSession.close(reason: .exited)
            settings.deactivateBook("online:" + novel.id)
            ReaderKeepScreenOn.deactivate()
        }
        .onValueChange(of: engine) { _, newEngine in
            onlineSession.switchEngine(to: newEngine, contentVersion: contentVersion, restoring: true)
        }
        .onValueChange(of: contentVersion) { _, newVersion in
            onlineSession.updateContentVersion(newVersion, restoring: true)
        }
        .onValueChange(of: settings.projectionRevision) { _, _ in speech.stop() }
    }

    private func autoScroll(_ distance: CGFloat) -> ReaderAutoSession.Step {
        if chapterError != nil && chapter.originalText.isEmpty { autoRead.pause(); return .waiting }
        return autoRead.advanceScroll(distance, chapter: chapterIndex, ready: !isLoadingChapter && !chapter.originalText.isEmpty) {
            if manualScrollKey != scrollKey { beginManualScroll() }
        } atBottom: {
            guard chapterIndex + 1 < novel.chapters.count else { return false }
            changeChapter(by: 1)
            return true
        }
    }

    private var shortcutActions: [ReaderShortcut: () -> Void] {
        [
            .contents: { drawerTab = .contents; isShowingChapterDirectory = true },
            .bookmarks: { drawerTab = .bookmarks; isShowingChapterDirectory = true },
            .speech: { isShowingSpeech = true },
            .settings: { isShowingKeyboardSettings = true },
            .autoRead: { autoRead.pause(); autoRead.showingOptions = true },
            .notes: { drawerTab = .annotations; isShowingChapterDirectory = true },
            .question: { openBookQuestion() }
        ]
    }

    @ViewBuilder private var extraReaderMenu: some View {
        Button {
            selectPassage(visibleAnchor.flatMap { Int($0.dropFirst("text-offset-".count)) } ?? 0)
        } label: { Label("选段标注", systemImage: "highlighter") }
        ReaderHistoryActions(backCount: jumpHistory.backCount, canForward: jumpHistory.canForward) { direction in
            tocReturnID = nil
            returnToReading(direction)
        }
    }

    private var scrollReader: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 25) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("\(novel.title.uppercased())  ·  \(chapterIndex + 1) / \(novel.chapters.count)")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .compatTracking(1.2)
                            .foregroundStyle(NoveliaStyle.brandGreen)
                        Text(chapter.title)
                            .font(.system(size: 27, weight: .bold, design: .rounded))
                            .lineSpacing(4)
                            .foregroundStyle(readerPrimaryText)
                        let chapterUpdateDate = chapter.formattedUpdateDate ?? novel.chapters[chapterIndex].formattedUpdateDate
                        Text("著 · \(novel.author)" + (chapterUpdateDate.map { "  ·  更新于 \($0)" } ?? ""))
                            .font(NoveliaStyle.fontBody)
                            .foregroundStyle(readerSecondaryText)
                    }
                    .padding(.top, 14)
                    .id("online-reader-top")

                    Rectangle()
                        .fill(NoveliaStyle.brandGreen.opacity(0.28))
                        .frame(width: 44, height: 3)
                        .clipShape(Capsule())

                    if isLoadingChapter && chapter.originalText.isEmpty {
                        HStack { Spacer(); ProgressView("加载章节…"); Spacer() }
                            .padding(.vertical, 28)
                    } else if let chapterError, chapter.originalText.isEmpty {
                        CompatUnavailable {
                            Label("章节加载失败", systemImage: "wifi.exclamationmark")
                        } description: {
                            Text(chapterError)
                        } actions: {
                            Button("重试") {
                                retry.request(chapter.id)
                            }
                                .buttonStyle(.borderedProminent)
                                .tint(NoveliaStyle.brandGreen)
                        }
                    } else {
                        readerText.id(chapter.id)
                            .task(id: "\(scrollKey)|\(chapter.originalText.isEmpty)") { await restoreScroll(proxy) }
                    }

                    if let chapterError, !chapter.originalText.isEmpty {
                        Text("章节内容已缓存；刷新失败：\(chapterError)")
                            .font(NoveliaStyle.fontFootnote)
                            .foregroundStyle(NoveliaStyle.muted)
                    }

                    HStack {
                        Button {
                            changeChapter(by: -1)
                        } label: {
                            Label("上一章", systemImage: "chevron.left")
                        }
                        .disabled(chapterIndex == 0)
                        Spacer()
                        Button {
                            changeChapter(by: 1)
                        } label: {
                            Label("下一章", systemImage: "chevron.right")
                                .labelStyle(.titleAndIcon)
                        }
                        .disabled(chapterIndex >= novel.chapters.count - 1)
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .tint(NoveliaStyle.brandGreen)
                    .padding(.top, 10)
                    .padding(.bottom, 35)
                }
                .padding(.horizontal, 23)
                .frame(maxWidth: 660)
                .frame(maxWidth: .infinity)
                .background(GeometryReader { geometry in
                    ReaderAutoScrollProbe(session: autoRead).allowsHitTesting(false).preference(key: ReaderChapterTop.self, value: geometry.frame(in: .named("reader-scroll")).minY)
                })
            }
            .coordinateSpace(name: "reader-scroll")
            .onPreferenceChange(ReaderChapterTop.self) { chapterAtTop = $0 >= -1 }
            .modifier(ReaderPullBookmark(key: novel.passageKey,
                page: (chapterIndex, 0.0..<0.000001), title: chapter.title, chapterID: chapter.id, atTop: chapterAtTop,
                snippet: { String(displayedText(chapter).prefix(120)) }))
            .overlay(alignment: .bottomLeading) {
                if jumpHistory.backCount > 0 {
                    ReaderTOCReturnButton(jumpID: $tocReturnID, action: { returnToReading() })
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ReaderActionBar(actions: shortcutActions) { extraReaderMenu }
                    .padding(.vertical, 4).background(.regularMaterial)
            }
            .background(ReaderBackgroundView(dark: appearance.isDark(system: systemColorScheme), fallback: readerBackground).ignoresSafeArea())
            .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { _ in beginManualScroll() })
            .pageKeyboardActions(enabled: !isShowingSearch && !isShowingChapterDirectory && !isShowingSpeech
                && !isShowingKeyboardSettings,
                readerKeyboardActions(search: { searchTab = .search; isShowingSearch = true }, contents: { drawerTab = .contents; isShowingChapterDirectory = true },
                    settings: { isShowingKeyboardSettings = true }, close: { if let readerCloseAction { readerCloseAction() } else { keyboardDismiss() } })
                + PageKeyAction.scrollPages(onManualScroll: { autoRead.pause(); beginManualScroll() })
                + [.init(input: UIKeyCommand.inputLeftArrow, title: "上一章", perform: { _ in autoRead.pause(); changeChapter(by: -1) }),
                   .init(input: UIKeyCommand.inputRightArrow, title: "下一章", perform: { _ in autoRead.pause(); changeChapter(by: 1) })]
                + readerExtendedKeyboardActions(
                    bookmarks: { drawerTab = .bookmarks; isShowingChapterDirectory = true },
                    speech: { isShowingSpeech = true },
                    previousChapter: { autoRead.pause(); changeChapter(by: -1) },
                    nextChapter: { autoRead.pause(); changeChapter(by: 1) },
                    decreaseFontSize: { settings.adjustFontSize(by: -1) },
                    increaseFontSize: { settings.adjustFontSize(by: 1) }
                ))
            .onPreferenceChange(ReaderScrollFrames.self) { frames in
                let next = ReaderScrollFrames.visible(frames)
                guard next != visibleAnchor else { return }
                visibleAnchor = next
                guard manualScrollKey == scrollKey, onlineSession.currentEngine == .scroll,
                      onlineSession.currentContentVersion == contentVersion, !isLoadingChapter,
                      let next, let offset = Int(next.dropFirst("text-offset-".count)) else { return }
                saveScrollAnchor(offset)
            }
            .onDisappear { manualScrollKey = nil }
            .task(id: "\(pendingPassage?.id.uuidString ?? "")|\(chapter.originalText.isEmpty)|\(selectedSearchHit?.id ?? "")|\(chapter.id)|\(isLoadingChapter)|\(returnAnchor ?? "")") {
                guard !isLoadingChapter else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                if let target = pendingPassage, target.chapter == chapterIndex {
                    let snapshot = renderSnapshot(for: chapter)
                    guard !snapshot.joinedText.isEmpty else { return }
                    if target.fromNoteCenter, target.match(in: snapshot.joinedText) == nil { noteLocationWarning = true }
                    let offset = target.offset(in: snapshot.joinedText)
                    if target.fromNoteCenter {
                        // 新页面的惰性容器可能尚未创建目标段落。先定位外层行，再等目标文本块参与布局。
                        await revealNote(offset: offset, snapshot: snapshot, proxy: proxy)
                        guard !Task.isCancelled else { return }
                    } else if let row = snapshot.ranges.compactMap({ $0 }).last(where: { $0.lowerBound <= offset }) {
                        proxy.scrollTo("text-block-\(row.lowerBound)", anchor: .top)
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        scrollToFind(proxy, offset: min(offset, max(row.lowerBound, row.upperBound - 1)))
                    }
                    pendingPassage = nil
                } else if let anchor = returnAnchor { proxy.scrollTo(anchor, anchor: .top); returnAnchor = nil }
                else if let hit = selectedSearchHit, hit.chapterIndex == chapterIndex { scrollToFind(proxy, offset: hit.utf16Offset) }
            }
            .onValueChange(of: speechPosition) { _, position in
                guard let position else { return }
                if chapterIndex != position.chapterIndex { chapterIndex = position.chapterIndex }
                scrollToSpeech(proxy)
            }
            .onValueChange(of: chapterIndex) { _, newIndex in
                manualScrollKey = nil
                if speechPosition?.chapterIndex != newIndex { speech.suspendFollow(true) }
                guard novel.chapters.indices.contains(newIndex) else { return }
                let target = ReadingChapterIdentity(index: newIndex, stableID: novel.chapters[newIndex].id)
                onlineSession.ensureOpenedIfIdle(
                    novelID: novel.id,
                    providerID: novel.providerId,
                    chapter: target,
                    engine: .scroll,
                    contentVersion: contentVersion,
                    restoring: false
                )
                savedChapterIndex = newIndex
                onlineSession.handleScrollChapterChanged(chapter: target) {
                    settings.recordWebPosition(id: novel.id, chapterIndex: newIndex)
                }
                guard returnAnchor == nil else { return }
                // 自动跨章时正文可能还未加载，标题始终存在。
                if autoRead.phase == .running {
                    proxy.scrollTo("online-reader-top", anchor: .top)
                    return
                }
                withAnimation(.easeInOut(duration: 0.2)) {
                    proxy.scrollTo(novel.chapters[newIndex].id, anchor: .top)
                }
            }
            .modifier(ReaderSpeechPresentation(controller: speech, isPresented: $isShowingSpeech,
                                          anchor: { SpeechAnchor(chapterIndex: chapterIndex, progression: 0,
                                                               chapterUTF16Length: 0, startIndexHint: nil) },
                                          title: novel.title,
                                          bookKey: "online:" + novel.id,
                                          chapterTitle: { index in novel.chapters.indices.contains(index) ? novel.chapters[index].title : nil },
                                          jumpToSpoken: { scrollToSpeech(proxy, force: true) },
                                          onResumeSaved: { point in
                                              guard novel.chapters.indices.contains(point.chapterIndex) else { return }
                                              chapterIndex = point.chapterIndex
                                              speech.start(from: point.anchor)
                                          },
                                          onSpeechHandoff: { onlineSession.markSpeechHandoff() }) {
                        SystemSpeechEngine(chapterCount: novel.chapters.count, onReadingPosition: { position, _ in
                            speechPosition = position
                        }) { index in
                            guard novel.chapters.indices.contains(index) else { return "" }
                            let listed = novel.chapters[index]
                            let cached = loadedChapters[listed.id] ?? listed
                            if !cached.originalText.isEmpty || !cached.translatedText.isEmpty {
                                return displayedText(cached)
                            }
                            guard novel.isRemote, let providerId = novel.providerId,
                                  let novelId = novel.novelId else { return "" }
                            let fetched = try await settings.offlineChapters.chapter(listed, book: novel, account: auth.offlineAccountScope, service: readerDeps.content)
                            loadedChapters[listed.id] = fetched
                            return displayedText(fetched)
                        }
                    })
        .toolbar {
                ToolbarItem(placement: .compatTopBarTrailing) {
                    ReaderSearchButton { searchTab = .search; isShowingSearch = true }
                }
            }
            .onAppear {
                savedChapterIndex = chapterIndex
                onlineSession.ensureOpenedIfIdle(
                    novelID: novel.id,
                    providerID: novel.providerId,
                    chapter: currentChapterIdentity,
                    engine: .scroll,
                    contentVersion: contentVersion,
                    restoring: true
                )
                onlineSession.handleScrollAppear(
                    chapter: currentChapterIdentity,
                    isRestoringSavedPosition: settings.isRestoringWebPosition(id: novel.id, chapterIndex: chapterIndex)
                ) {
                    settings.recordWebPosition(id: novel.id, chapterIndex: chapterIndex)
                }
            }
            .task(id: "\(scrollKey)-\(retry.attempt)") {
                let target = currentChapterIdentity
                let chapterID = target.stableID ?? chapter.id
                onlineSession.ensureOpenedIfIdle(
                    novelID: novel.id,
                    providerID: novel.providerId,
                    chapter: target,
                    engine: .scroll,
                    contentVersion: contentVersion,
                    restoring: true
                )
                guard let loadToken = onlineSession.beginScrollLoad(chapter: target) else { return }
                // 强制刷新只消费一次，切到别章后仍优先读磁盘缓存。
                let refresh = retry.consume(for: chapterID)
                guard await loadChapter(refresh: refresh, loadToken: loadToken),
                      !Task.isCancelled,
                      onlineSession.completeScrollLoad(loadToken) else { return }
                readyChapter = PrefetchAnchor(index: chapterIndex, identity: auth.sessionIdentity)
                readingHistory.recordLocalRead(
                    novel: novel,
                    chapterID: chapterID,
                    chapterIndex: chapterIndex,
                    chapterTitle: chapter.title,
                    accountScope: auth.offlineAccountScope
                )
                await readingHistory.recordRead(novel: novel, chapterId: chapterID, account: auth.username)
            }
        }
        .onReceive(settings.annotations.objectWillChange) { _ in marksRevision &+= 1 }
        .compatSheet(item: $bookQuestion) { BookQuestionSheet(source: $0) }
        .compatSheet(item: $passageSelection) { ScrollPassageSheet(source: $0) }
        .compatSheet(isPresented: $isShowingSearch) {
            if searchTab == .bookmarks {
                OnlineBookmarkList(novel: novel, jump: jumpToPassage)
            } else {
            ReaderBookmarksSearchSheet(store: settings.bookmarks, bookKey: "online:" + novel.id,
                chapterCount: novel.chapters.count, chapterTitle: { novel.chapters[$0].title }, chapterText: { index in
                    let listed = novel.chapters[index]
                    let cached = await settings.offlineChapters.cached(book: novel, chapter: listed.id, account: auth.offlineAccountScope)
                    guard let chapter = loadedChapters[listed.id] ?? cached ?? (listed.originalText.isEmpty ? nil : listed) else { throw CocoaError(.fileReadNoSuchFile) }
                    return displayedText(chapter)
                }, onJump: { index, _ in jumpToChapter(index) }, scopeDescription: "仅搜索已加载和本机缓存章节，不会下载未缓存正文。",
                onSearchHit: jumpToTextHit, tab: searchTab)
                .keyboardDismissible()
            }
        }
        .compatSheet(isPresented: $isShowingKeyboardSettings) { ScrollReaderKeyboardSettings(online: true) }
        .readerSideDrawer(isPresented: $isShowingChapterDirectory, isDark: appearance.isDark(system: systemColorScheme)) {
            ChapterDirectoryView(novel: novel, selectedIndex: Binding(get: { chapterIndex }, set: { index in
                guard index != chapterIndex else { return }
                if drawerTab == .contents { tocReturnID = UUID() }
                jumpToChapter(index)
            }), initialTab: $drawerTab, appearance: appearance, onPassage: jumpToPassage, onClose: { isShowingChapterDirectory = false })
        }
        .compatSheet(item: $illustrationViewer) { presentation in
            RemoteIllustrationViewer(urls: presentation.urls, startIndex: presentation.startIndex)
        }
        .environment(\.readerSearchRange, selectedSearchHit.flatMap { $0.chapterIndex == chapterIndex ? $0.utf16Offset..<($0.utf16Offset + $0.match.utf16.count) : nil })
        .environment(\.speechChapterIndex, chapterIndex)
        .onValueChange(of: modeRaw) { _, _ in speech.stop() }
        .onValueChange(of: translationSourceRaw) { _, _ in speech.stop() }
        .onValueChange(of: bilingualOrderRaw) { _, _ in
            speech.stop()
            selectedSearchHit = nil
            jumpHistory = .init()
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                ReaderBookTitle(title: novel.title, chapter: chapter.title) { EmptyView() }
            }
        }
        .navigationTitle("阅读")
        .navigationBarTitleDisplayMode(.inline)
        .compatToolbar(.hidden, for: .tabBar)
        .preferredColorScheme(appearance.preferredColorScheme)
    }

    @ViewBuilder
    private var readerText: some View {
        let snapshot = renderSnapshot(for: chapter)
        LazyVStack(alignment: .leading, spacing: mode == .bilingual ? 35 : 15) {
            if snapshot.missingTranslation { unavailableTranslationMessage }
            ForEach(snapshot.layout.rows) { row in
                switch row.kind {
                case let .text(text, isOriginal, range):
                    if !text.isEmpty {
                        ReaderTextBlock(text: text, fontSize: fontSize,
                                        color: isOriginal && mode == .bilingual ? readerSecondaryText : readerPrimaryText,
                                        speechRange: range.flatMap { ReaderTextRanges.localRange(speechHighlightRange, in: $0) },
                                        baseOffset: range?.lowerBound)
                            .id("text-block-\(range?.lowerBound ?? -1)")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                case let .bilingualPair(items):
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(items.indices, id: \.self) { pieceIndex in
                            let item = items[pieceIndex]
                            if !item.text.isEmpty {
                                ReaderTextBlock(text: item.text, fontSize: fontSize,
                                                color: item.isOriginal ? readerSecondaryText : readerPrimaryText,
                                                speechRange: item.range.flatMap { ReaderTextRanges.localRange(speechHighlightRange, in: $0) },
                                                baseOffset: item.range?.lowerBound)
                                    .id("text-block-\(item.range?.lowerBound ?? -1)")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                case let .image(url):
                    OnlineIllustrationBlock(url: url, folded: foldIllustrations) {
                        illustrationViewer = IllustrationViewerPresentation(urls: snapshot.imageURLs, start: url)
                    }
                }
            }
        }
        .environment(\.scrollPassageMarks, ScrollPassageMarks(marks: resolvedMarks, select: selectPassage))
        .task(id: "\(scrollKey)|\(marksRevision)|\(snapshot.joinedText.hashValue)") {
            resolvedMarks = passageMarks(snapshot.joinedText)
        }
    }

    private var unavailableTranslationMessage: some View {
        Text("当前章节暂无\(translationSource.title)译文。可在阅读设置中切换译源。")
            .font(NoveliaStyle.fontBody)
            .foregroundStyle(readerSecondaryText)
    }

    private func changeChapter(by offset: Int) {
        let next = chapterIndex + offset
        guard novel.chapters.indices.contains(next) else { return }
        chapterIndex = next
        savedChapterIndex = next
    }

    /// 与当前显示模式/译源一致，字符偏移才能映射回正文。插图不进入正文偏移。
    private func displayedText(_ raw: NovelChapter) -> String {
        renderSnapshot(for: raw).joinedText
    }

    private func renderSnapshot(for raw: NovelChapter) -> OnlineScrollRenderSnapshot {
        scrollRenderCache.snapshot(
            for: raw,
            mode: mode,
            translationSource: translationSource,
            bilingualOrder: bilingualOrder,
            projection: settings.projection
        )
    }

    private var speechHighlightRange: Range<Int>? {
        speech.settings.highlightsSpokenText && speechPosition?.chapterIndex == chapterIndex ? speechPosition?.sentenceRange : nil
    }

    private func saveScrollAnchor(_ offset: Int) {
        OnlineChapterAnchor(chapterID: chapter.id, text: renderSnapshot(for: chapter).joinedText, offset: offset)?
            .save(settings.defaults, book: novel.id, account: auth.offlineAccountScope)
    }

    /// 先定位懒加载行，再定位行内文本块。搜索、朗读和手动操作优先于恢复。
    private func restoreScroll(_ proxy: ScrollViewProxy) async {
        guard autoRead.phase != .running, pendingPassage == nil, !chapter.originalText.isEmpty, manualScrollKey != scrollKey, selectedSearchHit == nil,
              returnAnchor == nil, speechPosition == nil else { return }
        let snapshot = renderSnapshot(for: chapter)
        guard let saved = OnlineChapterAnchor.read(settings.defaults, book: novel.id,
            account: auth.offlineAccountScope, chapter: chapter.id) else {
            if !snapshot.missingTranslation { saveScrollAnchor(0) }
            return
        }
        guard let offset = saved.resolve(in: snapshot.joinedText), offset > 0,
              let index = snapshot.ranges.lastIndex(where: { ($0?.lowerBound ?? Int.max) <= offset }),
              let range = snapshot.ranges[index] else { return }
        let chunks = ReaderTextChunker.chunks(snapshot.texts[index], maximumCharacters: 200)
        let ranges = ReaderTextRanges.sourceRanges(of: chunks, in: snapshot.texts[index])
        let local = ranges.compactMap { $0 }.last { $0.lowerBound <= offset - range.lowerBound }?.lowerBound ?? 0
        await Task.yield()
        guard !Task.isCancelled, manualScrollKey != scrollKey else { return }
        proxy.scrollTo("text-block-\(range.lowerBound)", anchor: .top)
        await Task.yield()
        guard !Task.isCancelled, manualScrollKey != scrollKey, selectedSearchHit == nil,
              returnAnchor == nil, speechPosition == nil else { return }
        proxy.scrollTo("text-offset-\(range.lowerBound + local)", anchor: .top)
    }

    private func scrollToSpeech(_ proxy: ScrollViewProxy, force: Bool = false) {
        // 自动跟读只在开关打开时滚动；「回到朗读处」按钮无视开关。
        if !force, !speech.settings.followsReadingPosition { return }
        guard let position = speechPosition, position.chapterIndex == chapterIndex else { return }
        let snapshot = renderSnapshot(for: chapter)
        guard let index = snapshot.ranges.firstIndex(where: { $0?.contains(position.currentOffset) == true }),
              let range = snapshot.ranges[index] else { return }
        let chunks = ReaderTextChunker.chunks(snapshot.texts[index], maximumCharacters: 200)
        let localRanges = ReaderTextRanges.sourceRanges(of: chunks, in: snapshot.texts[index])
        guard let chunk = localRanges.compactMap({ $0 }).first(where: { $0.contains(position.currentOffset - range.lowerBound) }) else { return }
        proxy.scrollTo("text-offset-\(range.lowerBound + chunk.lowerBound)", anchor: .center)
    }

    private func revealNote(offset: Int, snapshot: OnlineScrollRenderSnapshot, proxy: ScrollViewProxy) async {
        guard let row = snapshot.layout.rows.first(where: { row in
            switch row.kind {
            case .text(_, _, let range): return range?.contains(offset) == true
            case .bilingualPair(let items): return items.contains { $0.range?.contains(offset) == true }
            case .image: return false
            }
        }) else { noteLocationWarning = true; return }
        for _ in 0..<3 {
            do { try await Task.sleep(nanoseconds: 120_000_000) } catch { return }
            guard manualScrollKey != scrollKey else { return }
            proxy.scrollTo(row.id, anchor: .center)
            await Task.yield()
            guard !Task.isCancelled else { return }
            scrollToFind(proxy, offset: offset)
        }
    }

    private func scrollToFind(_ proxy: ScrollViewProxy, offset: Int) {
        let snapshot = renderSnapshot(for: chapter)
        guard let index = snapshot.ranges.firstIndex(where: { $0?.contains(offset) == true }),
              let range = snapshot.ranges[index] else { return }
        let chunks = ReaderTextChunker.chunks(snapshot.texts[index], maximumCharacters: 200)
        let localRanges = ReaderTextRanges.sourceRanges(of: chunks, in: snapshot.texts[index])
        guard let chunk = localRanges.compactMap({ $0 }).first(where: { $0.contains(offset - range.lowerBound) }) else { return }
        proxy.scrollTo("text-offset-\(range.lowerBound + chunk.lowerBound)", anchor: .center)
    }


    @MainActor
    private func loadChapter(refresh: Bool, loadToken: ReadingLoadToken) async -> Bool {
        guard onlineSession.isCurrent(loadToken) else { return false }
        chapterError = nil
        isLoadingChapter = false
        guard novel.isRemote else { return false }
        guard chapter.originalText.isEmpty else { return true }
        isLoadingChapter = true
        defer {
            if !Task.isCancelled, onlineSession.isCurrent(loadToken) {
                isLoadingChapter = false
            }
        }
        do {
            let listed = chapter
            let loaded = try await settings.offlineChapters.chapter(listed, book: novel, account: auth.offlineAccountScope, service: readerDeps.content, refresh: refresh)
            try Task.checkCancellation()
            guard onlineSession.isCurrent(loadToken) else { return false }
            loadedChapters[listed.id] = loaded
            return true
        } catch {
            guard !Task.isCancelled, onlineSession.isCurrent(loadToken) else { return false }
            chapterError = error.localizedDescription
            return false
        }
    }
}

extension NovelChapter {
    /// 章节列出翻译来源时，返回所选来源的段落；
    /// 仅包含单一译文的章节返回 nil。
    func selectedTranslation(source: NovelTranslationSource) -> [String]? {
        guard let translationsBySource else { return nil }
        return translationsBySource[source] ?? []
    }

    func displayedTranslation(source: NovelTranslationSource) -> [String] {
        selectedTranslation(source: source) ?? translatedText.components(separatedBy: "\n\n")
    }

    func bilingualParagraphs(source: NovelTranslationSource) -> [NovelBilingualParagraph] {
        if let selected = selectedTranslation(source: source) {
            return Self.pair(originalText.components(separatedBy: "\n\n"), selected)
        }
        if let bilingualParagraphs, !bilingualParagraphs.isEmpty { return bilingualParagraphs }
        return Self.pair(originalText.components(separatedBy: "\n\n"), translatedText.components(separatedBy: "\n\n"))
    }

    /// 阅读器是否显示“此来源没有译文”的提示。
    func lacksTranslation(mode: ReaderMode, source: NovelTranslationSource) -> Bool {
        switch mode {
        case .original: false
        case .translated: displayedTranslation(source: source).allSatisfy(\.isEmpty)
        case .bilingual:
            bilingualParagraphs(source: source).isEmpty
                || selectedTranslation(source: source)?.allSatisfy(\.isEmpty) == true
        }
    }

    private static func pair(_ originals: [String], _ translations: [String]) -> [NovelBilingualParagraph] {
        (0..<max(originals.count, translations.count)).compactMap { index in
            let original = originals.indices.contains(index) ? originals[index] : ""
            let translation = translations.indices.contains(index) ? translations[index] : ""
            guard !original.isEmpty || !translation.isEmpty else { return nil }
            return NovelBilingualParagraph(original: original, translation: translation)
        }
    }

    /// 所选显示模式下供分页阅读器使用的章节文本；在文字投影前识别官方 `<图片>` 段落。
    func pagedContent(novelTitle: String, mode: ReaderMode, source: NovelTranslationSource,
                      order: ReaderBilingualOrder = .originalFirst, foldIllustrations: Bool = false) -> TextChapterContent {
        let originals = originalText.components(separatedBy: "\n\n")
        let translations = displayedTranslation(source: source)
        let count = mode == .original ? originals.count : max(originals.count, translations.count)
        var paragraphs: [TextChapterParagraph] = []
        for index in 0..<count {
            let original = originals.indices.contains(index) ? originals[index] : ""
            if let url = ChapterIllustration.httpsURL(in: original) {
                paragraphs.append(TextChapterParagraph(text: "", role: .body, illustrationURL: url))
                continue
            }
            let translation = translations.indices.contains(index) ? translations[index] : ""
            switch mode {
            case .original:
                paragraphs += TextChapterXHTML.paragraphs(fromLines: original)
            case .translated:
                paragraphs += TextChapterXHTML.paragraphs(fromLines: translation)
            case .bilingual:
                paragraphs += order.ordered(
                    original: TextChapterXHTML.paragraphs(fromLines: original, role: .secondary),
                    translation: TextChapterXHTML.paragraphs(fromLines: translation)).flatMap { $0 }
            }
        }
        if lacksTranslation(mode: mode, source: source) {
            paragraphs.append(TextChapterParagraph(text: "当前章节暂无\(source.title)译文。可在右上角菜单切换译源。", role: .note))
        }
        return TextChapterContent(title: title, subtitle: novelTitle, paragraphs: paragraphs,
                                  linksURLs: true, foldIllustrations: foldIllustrations)
    }
}

private struct ChapterDirectoryView: View {
    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var auth: AccountAuthStore
    @State private var cachedIDs = Set<String>()
    @State private var expanded = Set<Int>()
    @Environment(\.colorScheme) private var systemColorScheme
    let novel: Novel
    @Binding var selectedIndex: Int
    @Binding var initialTab: ReaderTOCTab
    let appearance: ReaderAppearance
    let onPassage: (ReaderPassage) -> Void
    @State private var missingChapter = false
    // 通过外层绑定收起抽屉，直接 dismiss 会让下一次打开时绑定仍为 true。
    let onClose: () -> Void

    private var bookmarkCount: Int {
        let json = settings.defaults.string(forKey: SettingsKey.bookmarks(novelID: novel.id)) ?? "[]"
        return ((try? JSONDecoder().decode(Set<String>.self, from: Data(json.utf8))) ?? []).count + settings.bookmarks.bookmarks(for: novel.passageKey).count
    }

    var body: some View {
        let palette = ReaderPaperPalette(isDark: appearance.isDark(system: systemColorScheme))
        let levels = [Int](repeating: 0, count: novel.chapters.count)
        let drawerItems: [ReaderTOCDrawerItem] = novel.chapters.indices.map { index in
            let chapter = novel.chapters[index]
            let isCached = cachedIDs.contains(chapter.id)
            return ReaderTOCDrawerItem(
                id: chapter.id,
                originalIndex: index,
                title: chapter.title,
                level: 0,
                subtitle: chapter.formattedUpdateDate,
                isCached: isCached,
                isCurrent: index == selectedIndex
            )
        }
        let currentID: AnyHashable? = novel.chapters.indices.contains(selectedIndex) ? AnyHashable(novel.chapters[selectedIndex].id) : nil
        return ReaderUnifiedDrawer(
            bookTitle: novel.title,
            tabs: [.contents, .bookmarks, .annotations],
            selection: $initialTab,
            tabCounts: [.bookmarks: bookmarkCount, .annotations: settings.annotations.annotations(for: novel.passageKey).count],
            palette: palette,
            onClose: onClose,
            contents: {
                ReaderTOCPane(
                    items: drawerItems,
                    levels: levels,
                    totalChapterCount: novel.chapters.count,
                    cachedCount: cachedIDs.count,
                    currentScrollID: currentID,
                    currentEntryIndex: novel.chapters.indices.contains(selectedIndex) ? selectedIndex : nil,
                    palette: palette,
                    emptyTitle: "没有目录",
                    emptyDescription: "当前作品暂无可阅读的章节。",
                    expanded: $expanded,
                    onSelect: { index in
                        selectedIndex = index
                        onClose()
                    }
                ) {
                    EmptyView()
                }
                .task {
                    cachedIDs = await settings.offlineChapters.cachedChapterIDs(bookID: novel.id, account: auth.offlineAccountScope)
                }
            },
            bookmarks: {
                OnlineBookmarksDrawerPane(novel: novel, palette: palette, store: settings.bookmarks) { passage in
                    onPassage(passage)
                    onClose()
                }
            },
            annotations: {
                ReaderAnnotationsDrawerPane(store: settings.annotations, bookKey: novel.passageKey, bookTitle: novel.title,
                    chapterTitle: { novel.chapters.indices.contains($0) ? novel.chapters[$0].title : nil },
                    palette: palette, currentChapter: selectedIndex, chapterID: novel.passageChapter, onlineNovel: novel) { item in
                    guard let index = novel.chapters.firstIndex(where: { $0.id == item.chapterID }) else {
                        missingChapter = true
                        return
                    }
                    onPassage(ReaderPassage(chapter: index, annotation: item))
                    onClose()
                }
            },
            images: { EmptyView() }
        )
        .alert("原章节已不在目录中，摘录快照仍然保留。", isPresented: $missingChapter) { Button("好") {} }
    }
}

private enum OnlineScrollPiece {
    case text(String, isOriginal: Bool)
    case bilingualPair([(text: String, isOriginal: Bool)])
    case image(URL)

    var texts: [String] {
        switch self {
        case let .text(value, _): [value]
        case let .bilingualPair(items): items.map(\.text)
        case .image: []
        }
    }

    var imageURL: URL? {
        if case let .image(url) = self { return url }
        return nil
    }
}

private struct OnlineScrollRow: Identifiable {
    enum Kind {
        case text(String, isOriginal: Bool, range: Range<Int>?)
        case bilingualPair([(text: String, isOriginal: Bool, range: Range<Int>?)])
        case image(URL)
    }

    let id: String
    let kind: Kind
}

private struct OnlineScrollLayout {
    let rows: [OnlineScrollRow]

    init(pieces: [OnlineScrollPiece], ranges: [Range<Int>?]) {
        var rows: [OnlineScrollRow] = []
        var textIndex = 0
        for (index, piece) in pieces.enumerated() {
            switch piece {
            case let .text(text, isOriginal):
                let range = ranges.indices.contains(textIndex) ? ranges[textIndex] : nil
                rows.append(OnlineScrollRow(id: "t-\(index)", kind: .text(text, isOriginal: isOriginal, range: range)))
                textIndex += 1
            case let .bilingualPair(items):
                let mapped = items.map { item -> (text: String, isOriginal: Bool, range: Range<Int>?) in
                    let range = ranges.indices.contains(textIndex) ? ranges[textIndex] : nil
                    textIndex += 1
                    return (text: item.text, isOriginal: item.isOriginal, range: range)
                }
                rows.append(OnlineScrollRow(id: "p-\(index)", kind: .bilingualPair(mapped)))
            case let .image(url):
                rows.append(OnlineScrollRow(id: "i-\(index)-\(url.absoluteString)", kind: .image(url)))
            }
        }
        self.rows = rows
    }
}

private struct OnlineScrollRenderSnapshot {
    let texts: [String]
    let joinedText: String
    let ranges: [Range<Int>?]
    let imageURLs: [URL]
    let layout: OnlineScrollLayout
    let missingTranslation: Bool
}

/// 在线滚动阅读的派生快照缓存：避免朗读高亮、工具栏显隐或滚动更新时重复做整章投影、拆段与布局计算。
@MainActor
private final class OnlineScrollRenderCache: ObservableObject {
    private struct Key: Equatable {
        let chapter: NovelChapter
        let mode: ReaderMode
        let translationSource: NovelTranslationSource
        let bilingualOrder: ReaderBilingualOrder
        let projection: ReadingTextProjection
    }

    private var cachedKey: Key?
    private var cachedSnapshot: OnlineScrollRenderSnapshot?

    func snapshot(for raw: NovelChapter, mode: ReaderMode, translationSource: NovelTranslationSource,
                  bilingualOrder: ReaderBilingualOrder, projection: ReadingTextProjection) -> OnlineScrollRenderSnapshot {
        let key = Key(chapter: raw, mode: mode, translationSource: translationSource,
                      bilingualOrder: bilingualOrder, projection: projection)
        if cachedKey == key, let cachedSnapshot {
            return cachedSnapshot
        }
        // 插图标记在文字投影之前识别，避免简繁或标点处理改掉 `<图片>`。
        let originals = raw.originalText.components(separatedBy: "\n\n")
        let translations = raw.displayedTranslation(source: translationSource)
        let count = mode == .original ? originals.count : max(originals.count, translations.count)
        var pieces: [OnlineScrollPiece] = []
        pieces.reserveCapacity(count)
        for index in 0..<count {
            let original = originals.indices.contains(index) ? originals[index] : ""
            if let url = ChapterIllustration.httpsURL(in: original) {
                pieces.append(.image(url))
                continue
            }
            let projectedOriginal = projection.apply(original)
            let projectedTranslation = projection.apply(translations.indices.contains(index) ? translations[index] : "")
            switch mode {
            case .original:
                pieces.append(.text(projectedOriginal, isOriginal: false))
            case .translated:
                pieces.append(.text(projectedTranslation, isOriginal: false))
            case .bilingual:
                let ordered = bilingualOrder.ordered(
                    original: (text: projectedOriginal, isOriginal: true),
                    translation: (text: projectedTranslation, isOriginal: false))
                pieces.append(.bilingualPair(ordered))
            }
        }
        let texts = pieces.flatMap(\.texts)
        let joinedText = texts.joined(separator: "\n\n")
        let ranges = ReaderTextRanges.sourceRanges(of: texts, in: joinedText)
        let imageURLs = pieces.compactMap(\.imageURL)
        let selectedEmpty = raw.selectedTranslation(source: translationSource)?.allSatisfy { projection.apply($0).isEmpty } == true
        let missingTranslation = mode != .original && (texts.isEmpty || selectedEmpty) && imageURLs.isEmpty
        let snapshot = OnlineScrollRenderSnapshot(
            texts: texts,
            joinedText: joinedText,
            ranges: ranges,
            imageURLs: imageURLs,
            layout: OnlineScrollLayout(pieces: pieces, ranges: ranges),
            missingTranslation: missingTranslation
        )
        cachedKey = key
        cachedSnapshot = snapshot
        return snapshot
    }
}

private struct OnlineIllustrationBlock: View {
    let url: URL
    let folded: Bool
    let onOpen: () -> Void
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if folded {
                DisclosureGroup("插图（点击展开）") { illustration }
                    .font(NoveliaStyle.fontBody)
            } else {
                illustration
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var illustration: some View {
        Button {
            if failed { attempt += 1 }
            else if image != nil { onOpen() }
        } label: {
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 520)
                } else if failed {
                    VStack(spacing: 8) {
                        Image(systemName: "photo.badge.exclamationmark")
                        Text("插图加载失败")
                            .font(NoveliaStyle.fontFootnote)
                        Text("重试")
                            .font(NoveliaStyle.fontCaption)
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 120)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("查看插图")
        .task(id: "\(url.absoluteString)#\(attempt)") {
            failed = false
            image = await CoverImageLoader.shared.image(for: url, maxPixelSize: 2048)
            failed = image == nil
        }
    }
}

private struct Paragraphs: View {
    let paragraphs: [String]
    let speechRange: Range<Int>?
    let fontSize: Double
    let color: Color

    init(text: String, fontSize: Double, color: Color, speechRange: Range<Int>? = nil) {
        self.init(paragraphs: text.components(separatedBy: "\n\n"), fontSize: fontSize, color: color, speechRange: speechRange)
    }

    init(paragraphs: [String], fontSize: Double, color: Color, speechRange: Range<Int>? = nil) {
        self.speechRange = speechRange
        self.paragraphs = paragraphs
        self.fontSize = fontSize
        self.color = color
    }

    var body: some View {
        let ranges = ReaderTextRanges.sourceRanges(of: paragraphs, in: paragraphs.joined(separator: "\n\n"))
        LazyVStack(alignment: .leading, spacing: 15) {
            ForEach(paragraphs.indices, id: \.self) { index in
                ReaderTextBlock(text: paragraphs[index], fontSize: fontSize, color: color,
                                speechRange: ranges[index].flatMap { ReaderTextRanges.localRange(speechRange, in: $0) },
                                baseOffset: ranges[index]?.lowerBound)
                    .id("text-block-\(ranges[index]?.lowerBound ?? -1)")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct ReaderTextBlock: View {
    let text: String
    let fontSize: Double
    let color: Color
    /// 当前章的朗读句范围（已收窄到本块）；nil 表示不显示朗读高亮。
    var speechRange: Range<Int>? = nil
    /// 本块首字符在整章正文中的 UTF-16 偏移，用于把搜索命中与朗读偏移换算到块内。
    var baseOffset: Int? = nil

    private var chunks: [String] { ReaderTextChunker.chunks(text, maximumCharacters: 200) }

    var body: some View {
        let ranges = ReaderTextRanges.sourceRanges(of: chunks, in: text)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(chunks.indices, id: \.self) { index in
                let offset = (baseOffset ?? 0) + (ranges[index]?.lowerBound ?? 0)
                LinkedReaderText(text: chunks[index], color: color,
                                 speechRange: ranges[index].flatMap { ReaderTextRanges.localRange(speechRange, in: $0) },
                                 baseOffset: offset)
                    .id("text-offset-\(offset)")
                    .background(GeometryReader { geometry in Color.clear.preference(key: ReaderScrollFrames.self, value: ["text-offset-\(offset)": geometry.frame(in: .global)]) })
                    .font(.system(size: CGFloat(fontSize), weight: .regular, design: .serif))
                    .lineSpacing(fontSize * 0.48)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// 让章节正文中的 URL 显示为可交互链接，同时保留阅读器字体与搜索命中、朗读句底色。
private struct LinkedReaderText: View {
    let text: String
    let color: Color
    var speechRange: Range<Int>? = nil
    var baseOffset: Int = 0
    @Environment(\.readerSpeechActions) private var speechActions
    @Environment(\.speechChapterIndex) private var speechChapterIndex
    @Environment(\.scrollPassageMarks) private var marks
    @Environment(\.readerSearchRange) private var searchRange

    private var attributedText: AttributedString {
        var value = AttributedString(text)
        value.foregroundColor = color
        SpeechTextHighlight.apply(speechRange, text: text, to: &value)
        ReaderTextHighlight.apply(ReaderTextRanges.localRange(searchRange, in: baseOffset..<(baseOffset + text.utf16.count)), text: text, to: &value)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return value
        }
        let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches {
            guard let url = match.url,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  let range = Range(match.range, in: value) else { continue }
            value[range].link = url
            value[range].foregroundColor = UIColor.link
            value[range].underlineStyle = .single
        }
        return value
    }

    var body: some View {
        Text(marks.apply(attributedText, text: text, offset: baseOffset))
            .tint(.accentColor)
            .contextMenu {
                if let select = marks.select { Button("选段标注") { select(baseOffset) } }
                SpeechSentenceMenu(text: text, baseOffset: baseOffset, chapter: speechChapterIndex)
            }
            .environment(\.openURL, OpenURLAction { url in
                if url.scheme == "novelia-speech" { speechActions.toggle(); return .handled }
                return .systemAction
            })
    }
}

/// 限制滚动时每个 SwiftUI Text 视图需要测量的文本量。
enum ReaderTextChunker {
    static func chunks(_ text: String, maximumCharacters: Int = 2_400) -> [String] {
        guard !text.isEmpty else { return [" "] }
        guard maximumCharacters > 0 else { return [text] }

        var result: [String] = []
        var start = text.startIndex
        while start < text.endIndex {
            let limit = text.index(start, offsetBy: maximumCharacters, limitedBy: text.endIndex) ?? text.endIndex
            if limit == text.endIndex {
                result.append(String(text[start..<text.endIndex]))
                break
            }

            let preferredBreak = text[start..<limit].lastIndex(of: "\n")
            let minimumBreak = text.index(start, offsetBy: maximumCharacters / 2, limitedBy: limit) ?? limit
            let boundary: String.Index
            if let preferredBreak, preferredBreak >= minimumBreak {
                boundary = text.index(after: preferredBreak)
            } else {
                boundary = limit
            }
            result.append(String(text[start..<boundary]))
            start = boundary
        }
        return result
    }
}

/// 支持 YueduCoreText 和 Readium 的在线章节。单元序号就是小说章节序号；
/// 章内锚点仅保留在本机，服务器阅读历史与书签仍按章节记录。
private struct OnlinePagedReader: View {
    let engine: ReaderEnginePolicy.Engine
    @EnvironmentObject private var readerDeps: ReaderDependencies

    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var auth: AccountAuthStore
    @EnvironmentObject private var readingHistory: ReadingHistoryStore
    let novel: Novel
    @Binding var chapterIndex: Int
    @Binding var readyChapter: PrefetchAnchor?
    @ObservedObject var session: OnlineReadingSession
    let contentVersion: String
    @AppStorage(SettingsKey.readerMode) private var modeRaw = ReaderMode.bilingual.rawValue
    @AppStorage(SettingsKey.readerBilingualOrder) private var bilingualOrderRaw = ReaderBilingualOrder.originalFirst.rawValue
    @AppStorage(SettingsKey.readerTranslationSource) private var translationSourceRaw = NovelTranslationSource.gpt.rawValue
    @AppStorage(SettingsKey.readerFoldIllustrations) private var foldIllustrations = false
    @AppStorage(SettingsKey.appPaperStyle) private var appPaperStyleRaw = AppPaperStyle.gray.rawValue
    @AppStorage private var savedChapterIndex: Int

    init(
        engine: ReaderEnginePolicy.Engine,
        novel: Novel,
        chapterIndex: Binding<Int>,
        readyChapter: Binding<PrefetchAnchor?>,
        session: OnlineReadingSession,
        contentVersion: String
    ) {
        self.engine = engine
        self.novel = novel
        _chapterIndex = chapterIndex
        _readyChapter = readyChapter
        self.session = session
        self.contentVersion = contentVersion
        _savedChapterIndex = AppStorage(wrappedValue: 0, ReadingProgressStore.chapterKey(novelID: novel.id))
    }

    private var bilingualOrder: ReaderBilingualOrder { ReaderBilingualOrder(rawValue: bilingualOrderRaw) ?? .originalFirst }
    private var mode: ReaderMode { ReaderMode(rawValue: modeRaw) ?? .bilingual }
    private var translationSource: NovelTranslationSource { NovelTranslationSource(rawValue: translationSourceRaw) ?? .gpt }
    private var currentChapterID: String? {
        novel.chapters.indices.contains(chapterIndex) ? novel.chapters[chapterIndex].id : nil
    }

    var body: some View {
        // 显示模式或来源变化后，用新正文重新解析本机锚点。
        Group {
            #if NOVELIA_READIUM_ONLY
            ReadiumEPUBReaderView(bookURL: nil, textBook: makeBook(), accessory: nil,
                                  statisticsBook: ReadingBook(id: "online:\(novel.id)", title: novel.title, kind: .online))
            #else
            if #available(iOS 17, *), engine == .native {
                EPUBReaderView(bookURL: nil, textBook: makeBook(), accessory: nil,
                               statisticsBook: ReadingBook(id: "online:\(novel.id)", title: novel.title, kind: .online))
            } else {
                ReadiumEPUBReaderView(bookURL: nil, textBook: makeBook(), accessory: nil,
                                      statisticsBook: ReadingBook(id: "online:\(novel.id)", title: novel.title, kind: .online))
            }
            #endif
        }
        .id("\(contentVersion)|\(auth.offlineAccountScope)")
    }

    private func makeBook() -> PagedTextBook {
        let novel = novel, mode = mode, source = translationSource, order = bilingualOrder, folded = foldIllustrations
        let units = novel.chapters.map { listed in
            TextChapterSource.Unit(tocTitle: listed.title) {
                try await settings.offlineChapters.chapter(listed, book: novel, account: auth.offlineAccountScope, service: readerDeps.content)
                    .pagedContent(novelTitle: novel.title, mode: mode, source: source, order: order, foldIllustrations: folded)
            }
        }
        let imageLoader = TextChapterImageLoader(
            cachedImage: { url, maxPixel in CoverImageLoader.shared.cachedImage(for: url, maxPixelSize: maxPixel) },
            loadImage: { url, maxPixel in await CoverImageLoader.shared.image(for: url, maxPixelSize: maxPixel) },
            loadRawData: { url in await CoverImageLoader.shared.rawData(for: url) }
        )
        let expectedEngine = engine
        let expectedVersion = contentVersion
        let account = auth.offlineAccountScope
        let chapters = TextChapterSource(bookTitle: novel.title, units: units, imageLoader: imageLoader)
        chapters.extractPositionText = BookTextSearch.plainText(html:)
        if let currentChapterID, let anchor = OnlineChapterAnchor.read(settings.defaults, book: novel.id,
            account: account, chapter: currentChapterID), anchor.offset > 0 {
            chapters.resolveOnlineOffset = anchor.resolve(in:)
        }
        return PagedTextBook(
            source: chapters,
            startUnit: chapterIndex, startOffset: nil,
            onPosition: { unit, offset in
                guard auth.offlineAccountScope == account else { return }
                chapterChanged(to: unit, expectedEngine: expectedEngine, expectedVersion: expectedVersion) {
                    guard let offset, let text = chapters.cachedPositionText(at: unit) else { return }
                    OnlineChapterAnchor(chapterID: novel.chapters[unit].id, text: text, offset: offset)?
                        .save(settings.defaults, book: novel.id, account: account)
                }
            }, bookmarkKey: novel.passageKey, preferenceKey: novel.passageKey,
            onlineNovel: novel,
            searchChapterText: { index in
                let listed = novel.chapters[index]
                guard let chapter = await settings.offlineChapters.cached(book: novel, chapter: listed.id, account: auth.offlineAccountScope) else { throw CocoaError(.fileReadNoSuchFile) }
                let html = TextChapterXHTML.document(chapter.pagedContent(novelTitle: novel.title, mode: mode, source: source, order: order, foldIllustrations: folded))
                return BookTextSearch.plainText(html: settings.projection.applyHTML(html))
            })
    }

    private func chapterChanged(to unit: Int, expectedEngine: ReaderEnginePolicy.Engine, expectedVersion: String, saveAnchor: () -> Void) {
        // 每次翻页后调用；由 OnlineReadingSession 统一校验引擎、渲染版本、章节去重、恢复守卫与可取消历史上报。
        guard novel.chapters.indices.contains(unit) else { return }
        let chapterID = novel.chapters[unit].id
        let target = ReadingChapterIdentity(index: unit, stableID: chapterID)
        session.ensureOpenedIfIdle(
            novelID: novel.id,
            providerID: novel.providerId,
            chapter: target,
            engine: expectedEngine,
            contentVersion: expectedVersion,
            restoring: true
        )
        let reportHistory: (@MainActor () async -> Void)?
        if novel.isRemote {
            let history = readingHistory
            let currentNovel = novel
            let account = auth.username
            let accountScope = auth.offlineAccountScope
            let chapterTitle = currentNovel.chapters.indices.contains(unit) ? currentNovel.chapters[unit].title : nil
            reportHistory = {
                history.recordLocalRead(
                    novel: currentNovel,
                    chapterID: chapterID,
                    chapterIndex: unit,
                    chapterTitle: chapterTitle,
                    accountScope: accountScope
                )
                await history.recordRead(novel: currentNovel, chapterId: chapterID, account: account)
            }
        } else {
            reportHistory = nil
        }
        session.handlePagedPosition(
            chapter: target,
            expectedEngine: expectedEngine,
            expectedVersion: expectedVersion,
            isRestoringSavedPosition: { settings.isRestoringWebPosition(id: novel.id, chapterIndex: unit) },
            onUpdateChapterIndex: {
                readyChapter = PrefetchAnchor(index: unit, identity: auth.sessionIdentity)
                chapterIndex = unit
                savedChapterIndex = unit
            },
            onRecordPosition: {
                settings.recordWebPosition(id: novel.id, chapterIndex: unit)
            },
            onPageTurn: saveAnchor,
            onReportHistory: reportHistory
        )
    }

}

private extension NovelChapter {
    func projected(_ projection: ReadingTextProjection) -> NovelChapter {
        NovelChapter(id: id, title: title, originalText: projection.apply(originalText), translatedText: projection.apply(translatedText),
            bilingualParagraphs: bilingualParagraphs?.map { NovelBilingualParagraph(original: projection.apply($0.original), translation: projection.apply($0.translation)) },
            translationsBySource: translationsBySource?.mapValues { $0.map(projection.apply) }, originalTitle: originalTitle, volumeTitle: volumeTitle, originalVolumeTitle: originalVolumeTitle)
    }
}

/// 只从滚动正文加载成功或分页引擎实际落章的位置开始，排版预读不触发下一轮。
private struct PrefetchAnchor: Equatable {
    let index: Int
    let identity: AccountSessionIdentity?
}

private struct ReaderPrefetchDriver: View {
    let novel: Novel
    let anchor: PrefetchAnchor
    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var auth: AccountAuthStore
    @EnvironmentObject private var dependencies: ReaderDependencies
    @EnvironmentObject private var queue: DownloadQueue
    @Environment(\.scenePhase) private var scene
    @State private var path: NWPath?
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    private struct Trigger: Equatable {
        let book: String
        let anchor: PrefetchAnchor
        let policy: ChapterPrefetchPolicy
        let permitted: Bool
    }

    var body: some View {
        let policy = settings.prefetch
        let permitted = scene == .active && queue.permitsPrefetch && policy.allows(
            connected: path?.status == .satisfied, wifi: path?.usesInterfaceType(.wifi) == true,
            lowPower: lowPower)
        let trigger = Trigger(book: novel.id, anchor: anchor, policy: policy, permitted: permitted)
        Color.clear
            .allowsHitTesting(false)
            .task {
                let monitor = NWPathMonitor()
                let paths = AsyncStream<NWPath> { continuation in
                    monitor.pathUpdateHandler = { continuation.yield($0) }
                    monitor.start(queue: DispatchQueue(label: "novelia.prefetch.path"))
                }
                defer { monitor.cancel() }
                for await update in paths { path = update }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
            .task(id: trigger, priority: .utility) {
                guard permitted else { return }
                // 连续跳章时只处理最终停留位置。
                do { try await Task.sleep(nanoseconds: 800_000_000) } catch { return }
                guard !Task.isCancelled, auth.sessionIdentity == anchor.identity,
                      settings.prefetch == policy, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
                let cache = settings.offlineChapters, service = dependencies.content
                let account = auth.offlineAccountScope, book = novel, index = anchor.index
                await queue.runPrefetch {
                    // 预取失败仅停止本轮，正文阅读继续走原来的显式加载与重试。
                    try? await cache.prefetch(after: index, book: book, account: account, service: service, policy: policy)
                }
            }
    }
}
