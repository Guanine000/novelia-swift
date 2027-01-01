import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - EPUB 阅读界面（全屏阅读页）
//
// 布局与交互参考 Yuedu-reader 的阅读器行为（仅参考布局/交互，不复制源码、
// 不使用其品牌素材）：全屏正文，点击中部显隐工具栏，左右侧点击翻页，
// 注脚点击在标记旁弹出深色气泡显示注释文本。工具栏为覆盖层，显隐不改变正文视口，
// 因此不会触发重排。
//
// 分页不变量见 EPUBPageBook：预览页与落页共用同一份排版结果。


#if !NOVELIA_READIUM_ONLY
// 引擎可以链接到旧系统，但原生分页界面依赖新版菜单与计时接口，旧系统保留 Readium。
@available(iOS 17, *)
struct EPUBReaderView: View {
    @EnvironmentObject private var backgrounds: ReaderBackgroundStore
    @EnvironmentObject private var settings: ReaderSettings
    let bookURL: URL?
    var textBook: PagedTextBook? = nil
    var accessory: AnyView? = nil
    var statisticsBook: ReadingBook? = nil
    var webContext: WebNovelEPUBContext? = nil
    var onReachedEnd: (() -> Void)? = nil
    var body: some View {
        EPUBReaderViewContent(bookURL: bookURL, textBook: textBook, accessory: accessory,
                          statisticsBook: statisticsBook, settings: settings, backgrounds: backgrounds, webContext: webContext, onReachedEnd: onReachedEnd)
    }
}

@available(iOS 17, *)
private struct EPUBReaderViewContent: View {
    @ObservedObject private var settings: ReaderSettings
    @ObservedObject private var backgrounds: ReaderBackgroundStore
    @Environment(\.noteOpening) private var noteOpening
    @StateObject private var autoRead = ReaderAutoSession()
    @StateObject private var model: EPUBReaderModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerCloseAction) private var readerCloseAction
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.speechHandoff) private var speechHandoff
    @Environment(\.libraryReaderContext) private var libraryReaderContext
    @AppStorage(SettingsKey.readerBookBackgroundFollow) private var bookBackgroundFollow = ReaderBookBackgroundFollow.default.rawValue
    @AppStorage(SettingsKey.appPaperStyle) private var appPaperStyleRaw = AppPaperStyle.gray.rawValue
    @State private var isShowingTOC = false
    @State private var tocReturnID: UUID?
    /// 目录中已展开的分组（条目序号）；每次打开目录时重置为只展开当前章节所在分组。
    @State private var tocExpanded = Set<Int>()
    @State private var tocTab = ReaderTOCTab.contents
    @State private var tocWordCounts: ReaderTOCWordCounts?
    @State private var isShowingStyle = false
    @StateObject private var speech = SpeechPlaybackController()
    @State private var isShowingSpeech = false
    @State private var bookQuestion: BookQuestionSource?
    @State private var isShowingBookmarks = false
    @State private var bookmarksTab = ReaderBookmarksSearchSheet.Tab.search
    @State private var didCopyDiagnostics = false
    /// 目录诊断说明与 spine 编号默认隐藏，在设置里打开调试选项后才显示。
    @AppStorage(ReaderDebugOptions.showsTOCDiagnosticsKey) private var showsTOCDiagnostics = false
    @State private var showChrome = true
    @State private var isScrubbing = false
    @State private var scrubProgress = 0.0
    @State private var draftStyle = EPUBReaderStyle()
    @State private var batteryLevel: Float = -1
    @State private var wasBatteryMonitoringEnabled = false
    let bookURL: URL?
    var textBook: PagedTextBook? = nil

    /// TXT / 在线小说包装视图提供的额外顶部栏控件。
    var accessory: AnyView? = nil
    var statisticsBook: ReadingBook? = nil


    init(bookURL: URL?, textBook: PagedTextBook?, accessory: AnyView?, statisticsBook: ReadingBook?, settings: ReaderSettings, backgrounds: ReaderBackgroundStore, webContext: WebNovelEPUBContext?, onReachedEnd: (() -> Void)?) {
        self.bookURL = bookURL; self.textBook = textBook; self.accessory = accessory
        self.statisticsBook = statisticsBook
        _settings = ObservedObject(wrappedValue: settings)
        _backgrounds = ObservedObject(wrappedValue: backgrounds)
        _model = StateObject(wrappedValue: EPUBReaderModel(settings: settings, backgrounds: backgrounds, webContext: webContext, onReachedEnd: onReachedEnd))
    }

    private var readingSurface: some View {
        GeometryReader { geometry in
            ZStack {
                ReaderBackgroundView(dark: model.isDarkMode, fallback: model.pageBackgroundColor).ignoresSafeArea()
                switch model.status {
                case .idle, .opening:
                    ProgressView(textBook == nil ? "正在解析 EPUB…" : "正在排版…")
                case .failed(let message):
                    CompatUnavailable {
                        Label("无法读取或排版", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message).textSelection(.enabled)
                    } actions: {
                        if model.source != nil {
                            Button("重试") { model.retry() }
                                .buttonStyle(.borderedProminent)
                                .tint(NoveliaStyle.brandGreen)
                        } else if let bookURL {
                            Button("重新打开") { model.retryOpening(url: bookURL) }
                                .buttonStyle(.borderedProminent)
                        }
                        if model.source?.toc.isEmpty == false {
                            Button("选择其他章节") { isShowingTOC = true }
                        }
                        Button("复制错误说明") { UIPasteboard.general.string = message }
                        Button("关闭阅读器") { dismiss() }
                    }
                case .ready:
                    EPUBReaderPageSurface(model: model, speech: speech, showChrome: $showChrome, size: geometry.size,
                                          pageInsets: geometry.safeAreaInsets, curlEnabled: settings.nativePageCurlEnabled,
                                          speechRects: model.speechHighlightRects, searchRects: model.searchHighlightRects,
                                          annotationHighlights: model.annotationHighlights,
                                          annotationRevision: model.annotationRevision,
                                          bookmarkRevision: model.bookmarkRevision)
                        .equatable()
                        // 底栏不再放上一页／下一页按钮，保留 VoiceOver 的翻页动作。
                        .accessibilityAdjustableAction { direction in
                            switch direction {
                            case .increment: model.commitTurn(forward: true)
                            case .decrement: model.commitTurn(forward: false)
                            @unknown default: break
                            }
                        }
                }
                if model.isLayingOut {
                    ProgressView().scaleEffect(1.4)
                        .padding(22)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .overlay(alignment: .top) {
                if showChrome {
                    topBar
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 8) {
                    if model.status == .ready, model.neighborLoadFailed {
                        Button("相邻章节加载失败，点击重试", systemImage: "arrow.clockwise") {
                            model.retryNeighbors()
                        }
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.thinMaterial, in: Capsule())
                    }
                    if model.jumpHistory.backCount > 0 {
                        ReaderTOCReturnButton(jumpID: $tocReturnID) {
                            model.returnToReading()
                        }
                        .environment(\.colorScheme, settings.appearance.preferredColorScheme ?? colorScheme)
                        .disabled(model.isLayingOut || model.isAnimating)
                    }
                    bottomBar
                }
            }
            .overlay(alignment: .bottom) {
                // 常驻细进度条：工具栏隐藏时仍可见当前阅读进度。
                Rectangle()
                    .fill(NoveliaStyle.brandGreen.opacity(0.8))
                    .frame(width: max(4, geometry.size.width * model.overallProgress), height: 2.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(edges: .bottom)
            }
            .onValueChange(of: geometry.size) { _, newSize in
                // 进入后台后系统会按其他方向/尺寸截取快照，这些临时尺寸不触发重排。
                guard scenePhase != .background else { return }
                model.safeAreaTop = geometry.safeAreaInsets.top
                model.viewportSize = newSize
            }
            .onValueChange(of: colorScheme) { _, newScheme in
                synchronizeSettings(systemIsDark: newScheme == .dark)
            }
            .onValueChange(of: scenePhase) { _, phase in
                // 回到前台后按当时的真实外观与尺寸补一次同步；没有变化时不会重排。
                guard phase != .background else { return }
                synchronizeSettings(systemIsDark: colorScheme == .dark)
                model.safeAreaTop = geometry.safeAreaInsets.top
                if model.viewportSize != geometry.size {
                    model.viewportSize = geometry.size
                }
            }
            .onAppear {
                model.bookBackgroundFollow = ReaderBookBackgroundFollow(storedValue: bookBackgroundFollow)
                model.onManualNavigation = { speech.suspendFollow(true) }
                wasBatteryMonitoringEnabled = UIDevice.current.isBatteryMonitoringEnabled
                UIDevice.current.isBatteryMonitoringEnabled = true
                updateBatteryLevel()
                synchronizeSettings(systemIsDark: colorScheme == .dark)
                model.safeAreaTop = geometry.safeAreaInsets.top
                if model.viewportSize != geometry.size {
                    model.viewportSize = geometry.size
                }
                ReaderKeepScreenOn.activate()
                if let textBook {
                    model.start(textBook: textBook)
                } else if let bookURL {
                    model.start(url: bookURL)
                }
            }
            .onDisappear {
                model.onManualNavigation = nil
                // 停止已关闭书籍的排版；重新打开时复用缓存中已完成的章节。
                model.close()
                if !wasBatteryMonitoringEnabled {
                    UIDevice.current.isBatteryMonitoringEnabled = false
                }
                ReaderKeepScreenOn.deactivate()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
                updateBatteryLevel()
            }
            .compatSheet(isPresented: Binding(get: { showsTOCDiagnostics && model.isShowingTOCDiagnosticsPrompt },
                                        set: { model.isShowingTOCDiagnosticsPrompt = $0 })) { tocDiagnosticsPrompt }
            .onValueChange(of: showsTOCDiagnostics) { _, enabled in
                if !enabled { model.isShowingTOCDiagnosticsPrompt = false }
            }
        }
        // 书签／搜索面板弹出键盘时不缩小阅读视口，避免整书重新分页并跳页。
        .ignoresSafeArea(.keyboard)
        .compatToolbar(.hidden, for: .navigationBar)
        .compatToolbar(.hidden, for: .tabBar)
        // 阅读器已经在自己的浮层中显示时间和电量。
        // 切换系统状态栏会改变安全区高度，并触发书籍重新分页。
        .statusBarHidden(true)
        .trackReadingTime(statisticsBook ?? ReadingBook(id: "epub:\(bookURL?.lastPathComponent ?? "sample")",
                                                       title: bookURL?.deletingPathExtension().lastPathComponent ?? "样例书", kind: .epub),
                          ready: model.status == .ready,
                          session: model.readingSession.coordinator)
        .environmentObject(autoRead)
        .modifier(ReaderAutoModifier(session: autoRead, speech: speech, scroll: false,
            blocked: !keyboardEnabled, step: autoTurn))
    }

    var body: some View {
        readingSurface
        .modifier(NoteSourceCapture(store: settings.annotations, drawerOpen: isShowingTOC, key: model.status == .ready ? model.bookmarkKey : nil,
                                    legacy: model.legacyBookmarkKey, title: model.source?.bookTitle ?? "") { item in
            guard item.chapterIndex < model.chapterCount else { return nil }
            return model.chapterTitle(item.chapterIndex)
        })
        .task(id: noteTargetReady) { openNoteTarget() }
        .pageKeyboardActions(enabled: keyboardEnabled, keyboardActions)
        .modifier(ReaderRecapPresentation(store: settings.recaps, source: model.localRecapSource,
            active: model.status == .ready && !model.isLayingOut && !speech.isActive
                && !isShowingTOC && !isShowingStyle && !isShowingBookmarks && !isShowingSpeech
                && model.activeNote == nil && model.plainLinkMessage == nil && model.verticalFallbackMessage == nil,
            libraryBookKey: statisticsBook?.id))
        .modifier(ReaderSpeechPresentation(controller: speech, isPresented: $isShowingSpeech,
                                  anchor: { model.speechAnchor },
                                  title: model.source?.bookTitle ?? "阅读器",
                                  bookKey: model.bookmarkKey ?? settings.activeBookID,
                                  isReady: model.status == .ready,
                                  chapterTitle: { model.chapterTitle($0) },
                                  jumpToSpoken: { model.jumpToSpeechPosition() },
                                  onResumeSaved: { point in resumeSpeech(at: point) },
                                  onProgressSave: { [weak model = model] point in model?.recordListeningProgress(point) },
                                  onSpeechHandoff: { [weak model = model] in model?.readingSession.markSpeechHandoff() }) {
                SystemSpeechEngine(chapterCount: model.chapterCount,
                                   onReadingPosition: { position, settings in model.updateSpeechPosition(position, settings: settings) }) { index in
                    try await model.speechChapterText(index)
                }
            })
        .readerSideDrawer(isPresented: $isShowingTOC, isDark: model.isDarkMode) { tocSheet }
        .modifier(ReaderImagePresenter(library: model.imageLibrary, chapterTitle: { model.chapterTitle($0) },
                                       onJump: { model.jump(toImage: $0) }))
        .compatSheet(item: $model.remoteIllustration) { presentation in
            RemoteIllustrationViewer(urls: presentation.urls, startIndex: presentation.startIndex)
        }
        .modifier(ReaderPullBookmark(key: model.currentBookmarkKey ?? model.bookmarkKey,
            page: model.status == .ready ? model.currentPageRange : nil, title: currentChapterTitle,
            chapterID: model.currentPageRange.flatMap { model.webChapterID($0.chapter) },
            chromeVisible: showChrome,
            showsRibbon: false,
            isPullBlocked: { model.isSelectingText },
            snippet: { model.currentPageSnippet }))
        .compatSheet(item: $bookQuestion) { BookQuestionSheet(source: $0) }
        .compatSheet(isPresented: $isShowingBookmarks) {
            if bookmarksTab == .bookmarks, let novel = textBook?.onlineNovel {
                OnlineBookmarkList(novel: novel) { model.jump(toPassage: $0) }
            } else if let key = model.bookmarkKey ?? settings.activeBookID {
                ReaderBookmarksSearchSheet(store: settings.bookmarks, bookKey: key, chapterCount: model.chapterCount,
                                           chapterTitle: { model.chapterTitle($0) },
                                           chapterText: { index in if let cached = textBook?.searchChapterText { _ = try await cached(index) }; return try await model.chapterPlainText(index) },
                                           onJump: { model.jump(toChapter: $0, progression: $1) },
                                           legacyBookKey: model.legacyBookmarkKey,
                                           chapterIDAtIndex: { model.webChapterID($0) },
                                           resolveChapter: { model.bookmarkIndex($0) }, scopeDescription: textBook?.searchChapterText == nil ? nil : "仅搜索已缓存章节，不会下载未缓存正文。", onSearchHit: { model.showSearchHit($0) }, tab: bookmarksTab)
                    .keyboardDismissible()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("NoveliaImportedFontsChanged"))) { _ in model.refreshBackground() }
        .onValueChange(of: settings.fontSize) { _, _ in synchronizeSettings(systemIsDark: colorScheme == .dark) }
        .onValueChange(of: settings.projectionRevision) { _, _ in speech.stop(); model.reloadBookPreferences() }
        .onValueChange(of: settings.appearanceRaw) { _, _ in synchronizeSettings(systemIsDark: colorScheme == .dark) }
        .onValueChange(of: model.isAnimating) { _, active in
            if !active { synchronizeSettings(systemIsDark: colorScheme == .dark) }
        }
        .onValueChange(of: model.isLayingOut) { _, active in
            if !active { synchronizeSettings(systemIsDark: colorScheme == .dark) }
        }
        .onValueChange(of: bookBackgroundFollow) { _, value in
            model.bookBackgroundFollow = ReaderBookBackgroundFollow(storedValue: value)
            model.refreshBackground()
        }
        .onValueChange(of: appPaperStyleRaw) { _, _ in model.refreshBackground() }
        .onValueChange(of: backgrounds.revision) { _, _ in model.refreshBackground() }
        .compatSheet(isPresented: $isShowingStyle) { styleSheet.keyboardDismissible() }
        .overlay {
            if let note = model.activeNote {
                EPUBNotePopover(note: note) {
                    withAnimation(.easeOut(duration: 0.14)) { model.activeNote = nil }
                }
            }
        }
        .animation(.easeOut(duration: 0.16), value: model.activeNote?.id)
        .alert("链接", isPresented: .init(
            get: { model.plainLinkMessage != nil },
            set: { if !$0 { model.plainLinkMessage = nil } }
        )) {
            Button("好", role: .cancel) { model.plainLinkMessage = nil }
        } message: {
            Text(model.plainLinkMessage ?? "")
        }
        .alert("已自动回退横排", isPresented: .init(
            get: { model.verticalFallbackMessage != nil },
            set: { if !$0 { model.verticalFallbackMessage = nil } }
        )) {
            Button("好", role: .cancel) { model.verticalFallbackMessage = nil }
        } message: {
            Text(model.verticalFallbackMessage ?? "")
        }
    }

    /// 从上次收听位置继续：先跳到该章，再按当前阅读位置起播。
    private func resumeSpeech(at point: SpeechResumePoint) {
        model.jump(toChapter: point.chapterIndex, progression: point.progression)
        speech.start(from: point.anchor)
    }

    // MARK: 顶部工具栏（覆盖层，显隐不改视口）

    private var noteTargetReady: Bool {
        noteOpening != nil && model.status == .ready && model.currentPageRange != nil && !model.isLayingOut
    }

    private func openNoteTarget() {
        guard noteTargetReady, let item = noteOpening?.take() else { return }
        guard let target = item.readingTarget(key: model.bookmarkKey, legacy: model.legacyBookmarkKey,
                                             count: model.chapterCount, chapterID: { model.webChapterID($0) }) else {
            model.annotationError = "书籍或章节已变化，无法定位原文。已保留笔记快照。"
            return
        }
        if target.noteScope == .chapter { model.jump(toChapter: target.chapterIndex, progression: 0) }
        else { model.jump(toPassage: ReaderPassage(chapter: target.chapterIndex, annotation: target, fromNoteCenter: true)) }
    }

    private var topBar: some View {
        ReaderTopBarShell(
            bookTitle: model.source?.bookTitle ?? "阅读器",
            chapterTitle: currentChapterTitle,
            search: { bookmarksTab = .search; isShowingBookmarks = true },
            titleTrailer: { EmptyView() }
        )
        .opacity(showChrome ? 1 : 0)
        .disabled(!showChrome)
    }

    private func autoTurn(_ distance: CGFloat) -> ReaderAutoSession.Step {
        guard model.status == .ready, !model.isAnimating, !model.isLayingOut else { return .waiting }
        if model.canTurn(forward: true) {
            return autoRead.turnNative?() == true ? .moved : .waiting
        }
        let chapter = model.location.spineIndex
        guard chapter == model.chapterCount - 1, model.pageBook?.isChapterComplete(chapter) == true else { return .waiting }
        model.blockedTurn(forward: true)
        return .finished
    }

    private var keyboardEnabled: Bool {
        !isShowingTOC && !isShowingStyle && !isShowingBookmarks
            && !isShowingSpeech && model.activeNote == nil
            && model.plainLinkMessage == nil && model.verticalFallbackMessage == nil
    }
    private var keyboardActions: [PageKeyAction] {
        var actions = readerKeyboardActions(search: { bookmarksTab = .search; isShowingBookmarks = true },
            contents: { tocTab = .contents; isShowingTOC = true }, settings: { draftStyle = model.style; isShowingStyle = true },
            close: { if let readerCloseAction { readerCloseAction() } else { dismiss() } })
        if model.status == .ready {
            actions += PageKeyAction.pages(
                previous: { autoRead.pause(); speech.suspendFollow(true); model.commitTurn(forward: false) },
                next: { autoRead.pause(); speech.suspendFollow(true); model.commitTurn(forward: true) },
                isRightToLeft: model.isCurrentChapterRightToLeft
            )
            let currentChapter = model.currentPageRange?.chapter ?? 0
            actions += readerExtendedKeyboardActions(
                bookmarks: { tocTab = .bookmarks; isShowingTOC = true },
                annotations: model.bookmarkKey != nil ? { tocTab = .annotations; isShowingTOC = true } : nil,
                speech: { isShowingSpeech = true },
                previousChapter: model.chapterCount > 1 ? { autoRead.pause(); speech.suspendFollow(true); model.jump(toChapter: max(0, currentChapter - 1), progression: 0) } : nil,
                nextChapter: model.chapterCount > 1 ? { autoRead.pause(); speech.suspendFollow(true); model.jump(toChapter: min(model.chapterCount - 1, currentChapter + 1), progression: 0) } : nil,
                decreaseFontSize: { settings.adjustFontSize(by: -1) },
                increaseFontSize: { settings.adjustFontSize(by: 1) }
            )
        }
        return actions
    }

    private var currentChapterTitle: String {
        guard let source = model.source else { return "" }
        if let index = model.currentTOCIndex {
            return source.toc[index].title
        }
        return source.bookTitle
    }

    // MARK: 底部状态栏（页码 + 进度条）

    private var shortcutActions: [ReaderShortcut: () -> Void] {
        var items: [ReaderShortcut: () -> Void] = [
            .contents: { tocTab = .contents; isShowingTOC = true },
            .bookmarks: { tocTab = .bookmarks; isShowingTOC = true },
            .speech: { isShowingSpeech = true },
            .settings: { draftStyle = model.style; isShowingStyle = true },
            .autoRead: { autoRead.pause(); autoRead.showingOptions = true }
        ]
        if model.currentPageRange != nil {
            items[.question] = { bookQuestion = model.questionSource(cached: textBook?.searchChapterText) }
        }
        if model.bookmarkKey != nil {
            items[.notes] = { tocTab = .annotations; isShowingTOC = true }
        }
        if model.imageLibrary.isAvailable {
            items[.images] = { tocTab = .images; isShowingTOC = true }
        }
        return items
    }

    @ViewBuilder private var extraReaderMenu: some View {
        if let action = textBook?.adjustTXTChapters {
            Button {
                speech.stop()
                action()
            } label: {
                Label("TXT分章调整", systemImage: "text.alignleft")
            }
            .accessibilityLabel("TXT分章调整")
        }
        if let accessory { accessory }
        if let context = libraryReaderContext {
            LibraryReaderMenuItems(showCompletionCard: context.session.showCompletionCard)
        }
        if model.localRecapSource != nil { ReaderRecapMenu(store: settings.recaps) }
        ReaderHistoryActions(backCount: model.jumpHistory.backCount, canForward: model.jumpHistory.canForward) { direction in
            tocReturnID = nil
            model.returnToReading(direction)
        }
    }

    private var bottomBar: some View {
        ReaderBottomBarShell(
            showChrome: showChrome,
            batteryLevel: Double(batteryLevel),
            hiddenPercentText: showChrome ? nil : FractionText.percent(model.overallProgress),
            hiddenBackground: settings.nativePageCurlEnabled ? .clear : model.pageBackgroundColor,
            readingTime: AnyView(ReaderRemainingTimeView(store: settings.remainingTime,
                source: model.localTimeSource, point: model.readingTimePoint, mode: "paged|" + settings.projection.identity,
                active: model.status == .ready && !model.isLayingOut && !isScrubbing && !speech.isActive
                    && !isShowingTOC && !isShowingStyle && !isShowingBookmarks && !isShowingSpeech
                    && model.activeNote == nil && model.plainLinkMessage == nil && model.verticalFallbackMessage == nil,
                isListening: speech.isActive))
        ) {
            let index = model.currentPageRange?.chapter ?? 0
            HStack(spacing: 4) {
                chapterButton(index - 1, forward: false)
                positionAndScrub
                chapterButton(index + 1, forward: true)
            }
            ReaderActionBar(actions: shortcutActions) { extraReaderMenu }
                .disabled(model.status != .ready)
        }
    }

    private func chapterButton(_ index: Int, forward: Bool) -> some View {
        Button {
            speech.suspendFollow(true)
            model.jump(toChapter: index, progression: 0)
        } label: {
            Image(systemName: forward ? "chevron.right" : "chevron.left").frame(width: 44, height: 44)
        }
        .accessibilityLabel(forward ? "下一章" : "上一章")
        .disabled(model.status != .ready || index < 0 || index >= model.chapterCount || isScrubbing)
    }

    /// 位置、进度条与百分比。拆成独立视图，避免 `body` 的类型推导过重。
    private var positionAndScrub: some View {
        ReaderPositionRow(
            positionTexts: [
                .chapterPage: showsTOCDiagnostics ? model.locationDescription : model.pageDescription,
                .chapterProgress: model.chapterProgressDescription,
                .bookProgress: model.bookProgressDescription
            ],
            previewText: isScrubbing ? scrubPreviewText : nil,
            value: scrubBinding,
            onEditingChanged: handleScrub,
            percentText: FractionText.percent(isScrubbing ? scrubProgress : model.overallProgress),
            scrubDisabled: model.status != .ready || model.isAnimating || model.isLayingOut
        )
    }

    private var scrubBinding: Binding<Double> {
        Binding(get: { isScrubbing ? scrubProgress : model.overallProgress },
                set: { scrubProgress = $0 })
    }

    private func handleScrub(editing: Bool) {
        if editing {
            scrubProgress = model.overallProgress
            withAnimation(.easeInOut(duration: 0.15)) { isScrubbing = true }
        } else {
            withAnimation(.easeInOut(duration: 0.15)) { isScrubbing = false }
            model.seek(to: scrubProgress)
        }
    }

    /// 拖动进度条时预览目标位置：章节名来自与 `seek(to:)` 相同的章节权重换算。
    private var scrubPreviewText: String {
        let progress = isScrubbing ? scrubProgress : model.overallProgress
        let percent = FractionText.percent(progress)
        if let title = model.chapterTitle(forProgress: progress) {
            return "\(title) · 全书 \(percent)"
        }
        return "全书 \(percent)"
    }

    private func updateBatteryLevel() {
        batteryLevel = UIDevice.current.batteryLevel
    }

    // MARK: 统一阅读抽屉（方案 B）

    private var drawerTabs: [ReaderTOCTab] {
        var tabs: [ReaderTOCTab] = [.contents, .bookmarks]
        if model.bookmarkKey != nil { tabs.append(.annotations) }
        if model.imageLibrary.isAvailable { tabs.append(.images) }
        return tabs
    }

    private var drawerTabCounts: [ReaderTOCTab: Int] {
        var counts: [ReaderTOCTab: Int] = [:]
        if let novel = textBook?.onlineNovel {
            let json = settings.defaults.string(forKey: SettingsKey.bookmarks(novelID: novel.id)) ?? "[]"
            if let ids = try? JSONDecoder().decode(Set<String>.self, from: Data(json.utf8)) {
                counts[.bookmarks] = ids.count + settings.bookmarks.bookmarks(for: novel.passageKey).count
            }
        } else if let key = model.bookmarkKey ?? settings.activeBookID {
            let legacy = model.legacyBookmarkKey.map { settings.bookmarks.bookmarks(for: $0).filter { model.webChapterID($0.chapterIndex) == nil } } ?? []
            counts[.bookmarks] = settings.bookmarks.bookmarks(for: key).count + legacy.count
        }
        if let key = model.bookmarkKey ?? settings.activeBookID {
            counts[.annotations] = settings.annotations.annotations(for: key).count
        }
        if let images = model.imageLibrary.images {
            counts[.images] = images.count
        }
        return counts
    }

    private var tocSheet: some View {
        let palette = ReaderPaperPalette(isDark: model.isDarkMode)
        let tocEntries = model.source?.toc ?? []
        let levels = tocEntries.map(\.level)
        let hasChildrenFlags = TOCOutline.hasChildren(levels: levels)
        let leafCounts = TOCOutline.leafDescendantCounts(levels: levels)
        let totalChapterCount = max(tocEntries.indices.filter { !hasChildrenFlags[$0] }.count, tocEntries.count == 0 ? 0 : 1)
        let currentIndex = model.currentTOCIndex
        let drawerItems: [ReaderTOCDrawerItem] = tocEntries.indices.map { index in
            let entry = tocEntries[index]
            let isGroup = hasChildrenFlags[index]
            let wordText = tocWordCounts?.entry(index)
            let groupParts = [leafCounts[index] > 0 ? "\(leafCounts[index])章" : nil, wordText].compactMap { $0 }
            let trailing: String? = isGroup
                ? (groupParts.isEmpty ? nil : groupParts.joined(separator: " · "))
                : wordText
            let detail = showsTOCDiagnostics && model.container != nil ? entry.spineIndex.map { "spine \($0 + 1)" } : nil
            return ReaderTOCDrawerItem(
                id: index,
                originalIndex: index,
                title: entry.title,
                level: entry.level,
                subtitle: detail,
                trailingText: trailing,
                isCurrent: currentIndex == index,
                hasChildren: isGroup
            )
        }

        return ReaderUnifiedDrawer(
            bookTitle: model.source?.bookTitle ?? "",
            tabs: drawerTabs,
            selection: $tocTab,
            tabCounts: drawerTabCounts,
            palette: palette,
            onClose: { isShowingTOC = false },
            contents: {
                ReaderTOCPane(
                    items: drawerItems,
                    levels: levels,
                    totalChapterCount: totalChapterCount,
                    totalWords: tocWordCounts?.total,
                    currentScrollID: currentIndex.map { AnyHashable($0) },
                    currentEntryIndex: currentIndex,
                    palette: palette,
                    emptyTitle: "没有目录",
                    emptyDescription: model.tocDiagnosticText ?? "本书未提供目录。",
                    expanded: $tocExpanded,
                    onSelect: { index in
                        guard tocEntries.indices.contains(index) else { return }
                        isShowingTOC = false
                        model.jump(to: tocEntries[index]) {
                            tocReturnID = UUID()
                        }
                    }
                ) {
                    if showsTOCDiagnostics, !model.tocDiagnosticMessages.isEmpty {
                        DisclosureGroup(isExpanded: $model.isTOCDiagnosticsExpanded) {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(Array(model.tocDiagnosticMessages.enumerated()), id: \.offset) { _, message in
                                    Text(message)
                                        .font(.footnote)
                                        .foregroundStyle(palette.muted)
                                        .textSelection(.enabled)
                                }
                            }
                            .padding(.top, 6)
                        } label: {
                            Label("目录诊断说明（\(model.tocDiagnosticMessages.count)）", systemImage: "info.circle")
                                .font(.footnote)
                                .foregroundStyle(palette.muted)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(palette.paper)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(palette.hairline).frame(height: 0.5)
                        }
                    }
                }
                .task {
                    if tocWordCounts == nil { tocWordCounts = await model.tocWordCounts() }
                }
            },
            bookmarks: {
                if let novel = textBook?.onlineNovel {
                    OnlineBookmarksDrawerPane(novel: novel, palette: palette, store: settings.bookmarks) { passage in
                        isShowingTOC = false
                        model.jump(toPassage: passage)
                    }
                } else if let key = model.bookmarkKey ?? settings.activeBookID {
                    ReaderBookmarksDrawerPane(
                        store: settings.bookmarks,
                        bookKey: key,
                        chapterTitle: { model.chapterTitle($0) },
                        palette: palette,
                        legacyBookKey: model.legacyBookmarkKey,
                        chapterIDAtIndex: { model.webChapterID($0) },
                        resolveChapter: { model.bookmarkIndex($0) }
                    ) { chapter, progression in
                        isShowingTOC = false
                        model.jump(toChapter: chapter, progression: progression)
                    }
                }
            },
            annotations: {
                if let key = model.bookmarkKey ?? settings.activeBookID {
                    ReaderAnnotationsDrawerPane(
                        store: settings.annotations,
                        bookKey: key,
                        bookTitle: model.source?.bookTitle ?? "阅读",
                        chapterTitle: { model.chapterTitle($0) },
                        palette: palette,
                        currentChapter: model.currentPageRange?.chapter,
                        chapterID: { model.webChapterID($0) }, onlineNovel: textBook?.onlineNovel
                    ) { annotation in
                        isShowingTOC = false
                        model.jump(to: annotation)
                    }
                }
            },
            images: {
                ReaderImageGallery(
                    library: model.imageLibrary,
                    chapterTitle: { model.chapterTitle($0) },
                    onJump: { entry in
                        isShowingTOC = false
                        model.jump(toImage: entry)
                    },
                    palette: palette
                )
            }
        )
    }

    private var tocDiagnosticsPrompt: some View {
        CompatNavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                Label("本书有目录与排版说明", systemImage: "info.circle")
                    .font(.headline)
                Text("打开目录可以查看本书的目录解析和排版兼容性诊断。可点击复制全部说明，也支持长按选择文字。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                DisclosureGroup(isExpanded: $model.isTOCDiagnosticsExpanded) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(model.tocDiagnosticMessages.enumerated()), id: \.offset) { _, message in
                            Text(message)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text("诊断说明（\(model.tocDiagnosticMessages.count)）")
                        .font(.subheadline.weight(.medium))
                }
                Button {
                    UIPasteboard.general.string = model.tocDiagnosticMessages.joined(separator: "\n\n")
                    didCopyDiagnostics = true
                } label: {
                    Label(didCopyDiagnostics ? "已复制" : "复制全部说明",
                          systemImage: didCopyDiagnostics ? "checkmark" : "doc.on.doc")
                }
                .disabled(model.tocDiagnosticMessages.isEmpty)
                Spacer(minLength: 0)
            }
            .padding(24)
            .navigationTitle("目录说明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .compatTopBarTrailing) {
                    Button("知道了") { model.isShowingTOCDiagnosticsPrompt = false }
                }
            }
        }
        .compatPresentationDetents(.medium)
        .compatPresentationDragIndicatorVisible()
        .onAppear { didCopyDiagnostics = false }
    }

    // MARK: 阅读设置（二级面板；点击应用后一次性重排）

    private func synchronizeSettings(systemIsDark: Bool) {
        // 进入后台后系统会分别以浅色和深色截取快照，环境外观会短暂来回切换；
        // 这时重排既浪费又可能被挂起打断，等回到前台再按实际外观同步。
        guard scenePhase != .background else { return }
        model.synchronizeSharedSettings(systemIsDark: systemIsDark)
    }

    private var styleSheet: some View {
        ReaderStyleSheet(draftStyle: $draftStyle,
                         appliedStyle: model.style,
                         canApply: !(model.isAnimating || model.isLayingOut),
                         onApply: {
                             model.applyStyle(draftStyle)
                             isShowingStyle = false
                         },
                         onClose: { isShowingStyle = false },
                         onDeletedFont: { deletedFamily in
                             if model.style.fontFamily == deletedFamily {
                                 var fallback = model.style
                                 fallback.fontFamily = nil
                                 model.applyStyle(fallback)
                             }
                         },
                         onMarkIssue: { model.markIssue() }, online: textBook?.onlineNovel != nil,
                         hasLocalMetrics: model.localTimeSource != nil, supportsTextMode: textBook != nil, supportsNativePageTurn: true)
            .environmentObject(settings)
            .environmentObject(backgrounds)
    }
}


/// 仅阅读器界面控件变化时复用页面绘制视图。分页、阅读位置或缓存页面
/// 变化时，模型仍会使此观察视图更新。
@available(iOS 17, *)
private struct EPUBReaderPageSurface: View, Equatable {
    @ObservedObject var model: EPUBReaderModel
    let speech: SpeechPlaybackController
    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var settings: ReaderSettings
    @Binding var showChrome: Bool
    let size: CGSize
    let pageInsets: EdgeInsets
    let curlEnabled: Bool
    let speechRects: [CGRect]
    let searchRects: [CGRect]
    let annotationHighlights: [EPUBReaderModel.AnnotationHighlight]
    let annotationRevision: Int
    let bookmarkRevision: Int
    @Environment(\.readerSpeechActions) private var speechActions
    @Environment(\.characterLookup) private var characterLookup
    @Environment(\.aiContextExplain) private var aiContextExplain
    @State private var translateText: String?
    @State private var showsTranslate = false
    @State private var annotationEditor: AnnotationPresentation?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.size == rhs.size && lhs.pageInsets == rhs.pageInsets && lhs.curlEnabled == rhs.curlEnabled && lhs.speechRects == rhs.speechRects && lhs.searchRects == rhs.searchRects && lhs.annotationHighlights == rhs.annotationHighlights && lhs.annotationRevision == rhs.annotationRevision && lhs.bookmarkRevision == rhs.bookmarkRevision
    }

    private var bookmarkAction: ((NSRange, String) -> Void)? {
        guard model.onlineNovelForBookmarks != nil else { return nil }
        return { range, text in model.bookmarkSelection(range, quote: text) }
    }

    var body: some View {
        EPUBPagerView(
            canTurn: { forward in model.canTurn(forward: forward) },
            onCommit: { forward in
                model.commitTurn(forward: forward)
            },
            onBlockedTurn: { model.blockedTurn(forward: $0) },
            onAnimatingChange: { animating in model.setAnimating(animating) },
            linkHitTest: { point in model.linkHit(at: point) },
            onImageTap: { point in model.openImage(at: point) },
            onNoteTap: { text, anchor in model.activeNote = EPUBNote(text: text, anchor: anchor) },
            onPlainLinkTap: { href in
                // 生成的在线章节包含折叠插图链接和网页链接；EPUB 链接仍解析为书内章节。
                if let textSource = model.source as? TextChapterSource,
                   let illustrationURL = textSource.illustrationURL(forActionHref: href) {
                    model.remoteIllustration = IllustrationViewerPresentation(
                        urls: textSource.chapterIllustrationURLs(forChapter: model.location.spineIndex),
                        start: illustrationURL
                    )
                } else if model.container == nil, let url = URL(string: href),
                          ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                    openURL(url)
                } else {
                    model.openLink(href)
                }
            },
            onCenterTap: { withAnimation(.easeInOut(duration: 0.15)) { showChrome.toggle() } },
            selectionRangeAt: { point in model.selectionRange(at: point) },
            selectionRects: { range in model.selectionRects(for: range) },
            selectedText: { range in model.selectedText(for: range) },
            selectedContext: { range in model.selectionContext(for: range) },
            speechRects: speechRects,
            onSpeechTap: { speech.toggleHighlightedSpeech() },
            onSpeakSelection: { range in
                speechActions.start(SpeechAnchor(chapterIndex: model.location.spineIndex, progression: 0,
                                                chapterUTF16Length: 0, startIndexHint: nil, sourceUTF16Offset: range.location))
            },
            characterLookup: characterLookup,
            aiContextExplain: aiContextExplain,
            selectionTranslate: { text in
                translateText = text
                showsTranslate = true
            },
            annotationHitTest: { point in model.annotationID(at: point) },
            onAnnotationTap: { id in
                if let annotation = settings.annotations.annotation(id: id) {
                    annotationEditor = .init(draft: .init(editing: annotation), quick: true)
                }
            },
            onHighlightSelection: { range, quote in
                annotationEditor = model.prepareAnnotation(range: range, quote: quote, edit: false)
            },
            onStyleSelection: { range, quote in
                annotationEditor = model.prepareAnnotation(range: range, quote: quote, edit: true, quick: true)
            },
            onBookmarkSelection: bookmarkAction,
            onNoteSelection: { range, quote in
                annotationEditor = model.prepareAnnotation(range: range, quote: quote, edit: true)
            },
            onSelectionChange: { model.isSelectingText = $0 },
            curlEnabled: curlEnabled,
            isRightToLeft: model.isCurrentChapterRightToLeft,
            paperInsets: UIEdgeInsets(top: pageInsets.top, left: pageInsets.leading, bottom: pageInsets.bottom, right: pageInsets.trailing),
            paperColor: UIColor(model.pageBackgroundColor),
            paperBackground: model.backgrounds.image(dark: model.isDarkMode, landscape: size.width > size.height),
            images: model.pagerImages()
        )
        .overlay {
            Canvas { context, _ in
                for mark in annotationHighlights {
                    let path = Path(mark.style.annotationPath(in: mark.rect, vertical: mark.vertical))
                    if mark.style == .highlight {
                        context.fill(path, with: .color(Color(uiColor: mark.color).opacity(0.35)))
                    } else {
                        context.stroke(path, with: .color(Color(uiColor: mark.color)), lineWidth: 1.6)
                    }
                }
            }
            // 卷页快照已含同一条路径，覆盖层不重复着色。
            .opacity(curlEnabled || model.isAnimating ? 0 : 1)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
        .overlay {
            Path { path in for rect in searchRects { path.addRect(rect) } }
                .fill(Color.yellow.opacity(0.35))
                .offset(x: curlEnabled ? pageInsets.leading : 0, y: curlEnabled ? pageInsets.top : 0)
                .opacity(model.isAnimating ? 0 : 1)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
        .compatSheet(item: $annotationEditor) { target in
            AnnotationEditorSheet(target: target.draft, store: settings.annotations, quick: target.quick)
        }
        .alert("摘录与笔记", isPresented: Binding(
            get: { model.annotationError != nil },
            set: { if !$0 { model.annotationError = nil } })) {
            Button("好") { model.annotationError = nil }
        } message: { Text(model.annotationError ?? "") }
        #if DEBUG
        .overlay(alignment: .topLeading) {
            Text("\(annotationHighlights.count)")
                .font(.system(size: 1)).opacity(0.01)
                .accessibilityIdentifier("native-annotation-count")
                .allowsHitTesting(false)
        }
        #endif
        .compatTranslationPresentation(isPresented: $showsTranslate, text: translateText)
        .ignoresSafeArea(edges: curlEnabled ? .all : [])
    }

}

#endif
