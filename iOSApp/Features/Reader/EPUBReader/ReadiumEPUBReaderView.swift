import ReadiumNavigator
import SwiftUI
import UIKit

// MARK: - Readium EPUB 阅读界面
//
// 外观与 EPUBReaderView 一致：全屏正文、覆盖式顶栏与底栏、点击中部显隐工具栏、
// 左右边缘点击或横向滑动翻页，可选 Readium 自带平移或系统仿真卷页。

struct ReadiumEPUBReaderView: View {
    @EnvironmentObject private var backgrounds: ReaderBackgroundStore
    @EnvironmentObject private var settings: ReaderSettings
    let bookURL: URL?
    var textBook: PagedTextBook? = nil
    var accessory: AnyView? = nil
    var statisticsBook: ReadingBook? = nil
    var webContext: WebNovelEPUBContext? = nil
    var onReachedEnd: (() -> Void)? = nil
    var body: some View {
        ReadiumEPUBReaderViewContent(bookURL: bookURL, textBook: textBook, accessory: accessory,
                          statisticsBook: statisticsBook, settings: settings, backgrounds: backgrounds, webContext: webContext, onReachedEnd: onReachedEnd)
    }
}

private struct ReadiumEPUBReaderViewContent: View {
    @EnvironmentObject private var readerDeps: ReaderDependencies
    @Environment(\.speechBookRoute) private var bookRoute
    @Environment(\.speechHandoff) private var speechHandoff
    @Environment(\.libraryReaderContext) private var libraryReaderContext
    @ObservedObject private var settings: ReaderSettings
    @ObservedObject private var backgrounds: ReaderBackgroundStore
    @Environment(\.noteOpening) private var noteOpening
    @StateObject private var autoRead = ReaderAutoSession()
    @StateObject private var model: ReadiumEPUBReaderModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerCloseAction) private var readerCloseAction
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var showChrome = true
    @State private var isShowingTOC = false
    @State private var tocReturnID: UUID?
    /// 目录诊断说明默认隐藏，在设置里打开调试选项后才显示。
    @AppStorage(ReaderDebugOptions.showsTOCDiagnosticsKey) private var showsTOCDiagnostics = false
    /// 目录中已展开的分组（条目序号）；每次打开目录时重置为只展开当前章节所在分组。
    @State private var tocExpanded = Set<Int>()
    @State private var tocTab = ReaderTOCTab.contents
    @State private var tocWordCounts: ReaderTOCWordCounts?
    @State private var isShowingStyle = false
    @State private var isShowingSpeech = false
    @State private var bookQuestion: BookQuestionSource?
    @State private var isShowingBookmarks = false
    @State private var bookmarksTab = ReaderBookmarksSearchSheet.Tab.search
    @State private var isScrubbing = false
    @State private var scrubProgress = 0.0
    @State private var draftStyle = EPUBReaderStyle()
    @AppStorage(SettingsKey.readerBookBackgroundFollow) private var bookBackgroundFollow = ReaderBookBackgroundFollow.default.rawValue
    @AppStorage(SettingsKey.appPaperStyle) private var appPaperStyleRaw = AppPaperStyle.gray.rawValue
    @State private var batteryLevel: Float = -1
    @State private var wasBatteryMonitoringEnabled = false
    let bookURL: URL?
    var textBook: PagedTextBook? = nil
    var accessory: AnyView? = nil
    var statisticsBook: ReadingBook? = nil

    private var pageBackground: SwiftUI.Color {
        settings.appearance.background(system: model.isDarkMode ? .dark : .light)
    }


    init(bookURL: URL?, textBook: PagedTextBook?, accessory: AnyView?, statisticsBook: ReadingBook?, settings: ReaderSettings, backgrounds: ReaderBackgroundStore, webContext: WebNovelEPUBContext?, onReachedEnd: (() -> Void)?) {
        self.bookURL = bookURL; self.textBook = textBook; self.accessory = accessory
        self.statisticsBook = statisticsBook
        _settings = ObservedObject(wrappedValue: settings)
        _backgrounds = ObservedObject(wrappedValue: backgrounds)
        _model = StateObject(wrappedValue: ReadiumEPUBReaderModel(settings: settings, backgrounds: backgrounds, webContext: webContext, onReachedEnd: onReachedEnd))
    }

    private var readingSurface: some View {
        GeometryReader { geometry in
            ZStack {
                // 书籍自带的页面底色由模型涂在各章节视图上，随书页一起滑动。
                ReaderBackgroundView(dark: model.isDarkMode, fallback: pageBackground).ignoresSafeArea()
                switch model.status {
                case .idle, .opening:
                    ProgressView(textBook == nil ? "正在解析 EPUB…" : "正在打开章节…")
                case .failed(let message):
                    CompatUnavailable {
                        Label("无法打开", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message).textSelection(.enabled)
                    } actions: {
                        if textBook != nil {
                            Button("重试") { model.retryTextLoad() }
                        } else if let bookURL {
                            Button("重新打开") { model.retryOpening(url: bookURL) }
                        }
                        Button("复制错误说明") { UIPasteboard.general.string = message }
                        Button("关闭阅读器") { dismiss() }
                    }
                case .ready:
                    ReadiumNavigatorHost(model: model, curlEnabled: settings.readiumPageCurlEnabled)
                        .id(model.navigatorRevision)
                        // 只延伸到上下边缘；横屏时左右仍避开刘海。
                        .ignoresSafeArea(edges: settings.readiumPageCurlEnabled ? .all : .vertical)
                        // 底栏不再放上一页／下一页按钮，保留 VoiceOver 的翻页动作。
                        .accessibilityAdjustableAction { direction in
                            switch direction {
                            case .increment: model.goForward()
                            case .decrement: model.goBackward()
                            @unknown default: break
                            }
                        }
                }
            }
            .overlay(alignment: .top) {
                if showChrome {
                    topBar
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 0) {
                    if let failure = model.textLoadFailure {
                        Button { model.retryTextLoad() } label: {
                            Label("\(failure) · 点击重试", systemImage: "arrow.clockwise")
                                .font(.footnote).lineLimit(2).padding(8)
                        }
                        .background(.regularMaterial)
                    }
                    if model.jumpHistory.backCount > 0 {
                        ReaderTOCReturnButton(jumpID: $tocReturnID) {
                            model.returnToReading()
                        }
                        .environment(\.colorScheme, settings.appearance.preferredColorScheme ?? colorScheme)
                    }
                    bottomBar
                }
            }
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(NoveliaStyle.brandGreen.opacity(0.8))
                    .frame(width: max(4, geometry.size.width * model.overallProgress), height: 2.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(edges: .bottom)
                    .allowsHitTesting(false)
            }
        }
        // 书签／搜索面板弹出键盘时不缩小阅读视口，避免整书重新分页并跳页。
        .ignoresSafeArea(.keyboard)
#if DEBUG
        .overlay(alignment: .topLeading) {
            if model.validatesPagination {
                Text(model.curlReady ? "ready" : (model.curlBusy ? "busy" : "idle"))
                    .font(.system(size: 1)).opacity(0.01)
                    .accessibilityIdentifier("readium-validation-curl-state")
                    .allowsHitTesting(false)
                Text("\(model.curlPreparationCount),\(model.curlCompletedTurns),\(model.curlCancelledTurns)").accessibilityIdentifier("readium-validation-curl-counts").font(.system(size: 1)).opacity(0.01).allowsHitTesting(false)
                Text(verbatim: "\(model.curlTurnReadyMilliseconds),\(model.curlSnapshotCount)").accessibilityIdentifier("readium-validation-curl-performance").font(.system(size: 1)).opacity(0.01).allowsHitTesting(false)
                Text(verbatim: "\(model.curlRetries),\(model.curlWindowHits),\(model.curlWindowDepth)")
                    .accessibilityIdentifier("readium-validation-curl-window").font(.system(size: 1)).opacity(0.01).allowsHitTesting(false)
                Text(verbatim: "\(model.locator?.href.string ?? "-"),\(model.curlChapterCount),\(model.curlWaitCount)")
                    .accessibilityIdentifier("readium-validation-curl-chapter").font(.system(size: 1)).opacity(0.01).allowsHitTesting(false)
                Text("\(model.curlPaperDifference)").accessibilityIdentifier("readium-validation-curl-difference").font(.system(size: 1)).opacity(0.01).allowsHitTesting(false)
                Text("\(model.curlDocumentCount)").accessibilityIdentifier("readium-validation-curl-document").font(.system(size: 1)).opacity(0.01).allowsHitTesting(false)
                Text(model.curlOpeningMilliseconds.map(String.init).joined(separator: ",")).accessibilityIdentifier("readium-validation-curl-opening").font(.system(size: 1)).opacity(0.01).allowsHitTesting(false)
                Text(model.diagnosticsComplete ? "done" : (model.isScanningDiagnostics ? "scanning" : "idle")).accessibilityIdentifier("readium-validation-diagnostics").font(.system(size: 1)).opacity(0.01).allowsHitTesting(false)
                Text("\(model.curlLiveSnapshotCount)").accessibilityIdentifier("readium-validation-curl-live-snapshots").font(.system(size: 1)).opacity(0.01).allowsHitTesting(false)
                Text("\(model.curlPreparedDirections)").accessibilityIdentifier("readium-validation-curl-directions").font(.system(size: 1)).opacity(0.01).allowsHitTesting(false)
                Text(verbatim: "\(model.curlBetweenTurnsMilliseconds),\(model.curlInputLost)").accessibilityIdentifier("readium-validation-curl-burst").font(.system(size: 1)).opacity(0.01).allowsHitTesting(false)
                Text(model.curlInputTrace).accessibilityIdentifier("readium-validation-curl-input").font(.system(size: 1)).opacity(0.01).allowsHitTesting(false)
                Text(model.curlPreparationFailure).accessibilityIdentifier("readium-validation-curl-failure").font(.system(size: 1)).opacity(0.01).allowsHitTesting(false)
                Text(model.validationVisibleParagraphs)
                    .font(.system(size: 1)).opacity(0.01)
                    .accessibilityIdentifier("readium-validation-visible-paragraphs")
                    .allowsHitTesting(false)
            }
            Text("\(model.appliedAnnotationDecorationCount)")
                .font(.system(size: 1)).opacity(0.01)
                .accessibilityIdentifier("readium-annotation-count")
                .allowsHitTesting(false)
        }
#endif
        .compatToolbar(.hidden, for: .navigationBar)
        .compatToolbar(.hidden, for: .tabBar)
        .statusBarHidden(true)
        .trackReadingTime(statisticsBook ?? ReadingBook(id: "epub:\(bookURL?.lastPathComponent ?? "text")",
                                                       title: bookURL?.deletingPathExtension().lastPathComponent ?? "阅读", kind: .epub),
                          ready: model.status == .ready,
                          session: model.readingSession.coordinator)
        .onAppear {
            wasBatteryMonitoringEnabled = UIDevice.current.isBatteryMonitoringEnabled
            UIDevice.current.isBatteryMonitoringEnabled = true
            batteryLevel = UIDevice.current.batteryLevel
            model.onCenterTap = { withAnimation(.easeInOut(duration: 0.15)) { showChrome.toggle() } }
        }
        .task {
            model.speechSelection = readerDeps.speech
            if let textBook { await model.open(textBook: textBook, systemIsDark: colorScheme == .dark) }
            else if let bookURL { await model.open(url: bookURL, systemIsDark: colorScheme == .dark) }
        }
        .modifier(ReaderAutoModifier(session: autoRead, speech: model.speech, scroll: false,
            blocked: !keyboardEnabled, step: autoTurn))
    }

    var body: some View {
        readingSurface
        .modifier(NoteSourceCapture(store: settings.annotations, drawerOpen: isShowingTOC, key: model.status == .ready ? model.bookmarkKey : nil,
                                    legacy: model.legacyBookmarkKey, title: model.bookTitle) { item in
            guard item.chapterIndex < model.chapterCount else { return nil }
            return model.chapterTitle(item.chapterIndex)
        })
        .task(id: noteTargetReady) { openNoteTarget() }
        .pageKeyboardActions(enabled: keyboardEnabled, keyboardActions)
        .modifier(ReaderRecapPresentation(store: settings.recaps, source: model.localRecapSource,
            active: model.status == .ready && !model.speech.isActive && !isShowingTOC && !isShowingStyle
                && !isShowingBookmarks && !isShowingSpeech && model.activeNote == nil,
            libraryBookKey: statisticsBook?.id))
        .onAppear {
            if speechHandoff?.openRequest == nil { speechHandoff?.release() }
            model.speech.onProgressSave = { [weak model = model] point in model?.recordListeningProgress(point) }
            model.speech.bookRoute = bookRoute
            model.speech.bookTitle = model.bookTitle
            model.speech.bookKey = model.bookmarkKey ?? settings.activeBookID
            model.speech.onJumpToSpoken = { [weak model = model] in model?.jumpToSpoken() }
            model.speech.chapterTitleProvider = { [weak model = model] in model?.chapterTitle($0) }
            model.speech.refreshSavedResume()
        }
        .onDisappear {
            model.speech.cancelVoicePreviewRecovery()
            model.speech.flushResumePoint()
            // 离开阅读器时把会话交给跨页迷你条继续。Readium 官方引擎绑定导航器，
            // 因此连同模型一起保留（retained），否则导航器随视图释放、朗读立即失效。
            if model.speech.isActive {
                model.readingSession.markSpeechHandoff()
                speechHandoff?.adopt(model.speech, retained: model)
            } else {
                model.closeReadingSession()
            }
            if !wasBatteryMonitoringEnabled {
                UIDevice.current.isBatteryMonitoringEnabled = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            batteryLevel = UIDevice.current.batteryLevel
        }
        .onValueChange(of: colorScheme) { _, scheme in
            // 进入后台后系统以浅色、深色分别截取快照；此时重建导航器会丢失当前页，回到前台再同步。
            guard scenePhase != .background else { return }
            model.synchronizeSharedSettings(systemIsDark: scheme == .dark)
        }
        .onValueChange(of: scenePhase) { _, phase in
            if phase != .active { model.speech.flushResumePoint() }
            if phase != .background { model.synchronizeSharedSettings(systemIsDark: colorScheme == .dark) }
        }
        .alert("仿真翻页暂时不可用",
               isPresented: Binding(get: { model.curlError != nil }, set: { if !$0 { model.curlError = nil } })) {
            Button("好") { model.curlError = nil }
        } message: { Text(model.curlError ?? "") }
        .onValueChange(of: settings.fontSize) { _, _ in model.synchronizeSharedSettings(systemIsDark: colorScheme == .dark) }
        .onValueChange(of: settings.projectionRevision) { _, _ in model.reloadBookPreferences(url: bookURL) }
        .onValueChange(of: settings.appearanceRaw) { _, _ in model.synchronizeSharedSettings(systemIsDark: colorScheme == .dark) }
        .onValueChange(of: backgrounds.revision) { _, _ in model.refreshBackground() }
        .onValueChange(of: appPaperStyleRaw) { _, _ in model.refreshBackground() }
        .onValueChange(of: bookBackgroundFollow) { _, _ in model.refreshPageBackgroundRule() }
        .onAppear { ReaderKeepScreenOn.activate() }
        .onDisappear { ReaderKeepScreenOn.deactivate() }
        .task(id: model.status) {
            guard model.status == .ready else { return }
            model.speech.bookTitle = model.bookTitle
            model.speech.bookKey = model.bookmarkKey ?? settings.activeBookID
            model.speech.bookRoute = bookRoute
            model.speech.refreshSavedResume()
            if speechHandoff?.pendingResume?.bookKey == model.speech.bookKey {
                model.prepareSpeech()
                if let playback = speechHandoff?.takePendingResume(bookKey: model.speech.bookKey ?? "", into: model.speech), !playback.retainedPlayback {
                    model.speech.start(from: playback.anchor, readiumLocator: playback.locator)
                }
            }
        }
        // 全书资源诊断只在用户实际查看诊断目录时运行，不能与首屏 WebKit 排版竞争。
        .task(id: model.status == .ready && showsTOCDiagnostics && isShowingTOC && tocTab == .contents) {
            guard model.status == .ready, showsTOCDiagnostics, isShowingTOC, tocTab == .contents else { return }
            await model.scanBookDiagnostics()
        }
        .readerSideDrawer(isPresented: $isShowingTOC, isDark: model.isDarkMode) { tocSheet }
        .modifier(ReaderImagePresenter(library: model.imageLibrary, chapterTitle: { model.imageChapterTitle($0) },
                                       onJump: { model.jump(toImage: $0) }))
        .compatSheet(item: $model.remoteIllustration) { presentation in
            RemoteIllustrationViewer(urls: presentation.urls, startIndex: presentation.startIndex)
        }
        .modifier(ReaderPullBookmark(key: model.currentBookmarkKey ?? model.bookmarkKey,
            page: model.status == .ready ? model.currentPageRange : nil, title: model.currentChapterTitle,
            chapterID: model.currentPageRange.flatMap { model.webChapterID($0.chapter) },
            chromeVisible: showChrome,
            showsRibbon: !model.curlCoversLiveSurface,
            isPullBlocked: {
                #if targetEnvironment(macCatalyst)
                if model.mouseSelection?.dragging == true { return true }
                #endif
                return model.navigator?.currentSelection != nil
            },
            resolveLiveTarget: {
                guard model.status == .ready, let live = model.livePageRange() else { return nil }
                let chapterID = model.webChapterID(live.chapter)
                let liveKey = chapterID == nil ? (model.legacyBookmarkKey ?? model.bookmarkKey) : model.bookmarkKey
                return ReaderPullBookmark.BookmarkTarget(chapter: live.chapter, range: live.range,
                                                          chapterID: chapterID, key: liveKey)
            },
            snippet: { await model.currentPageSnippet() }))
        .compatSheet(item: $bookQuestion) { BookQuestionSheet(source: $0) }
        .compatSheet(isPresented: $isShowingBookmarks) {
            if bookmarksTab == .bookmarks, let novel = textBook?.onlineNovel {
                OnlineBookmarkList(novel: novel) { model.jump(toPassage: $0) }
            } else if let key = model.bookmarkKey ?? settings.activeBookID {
                ReaderBookmarksSearchSheet(store: settings.bookmarks, bookKey: key, chapterCount: model.chapterCount,
                                           chapterTitle: { model.chapterTitle($0) },
                                           chapterText: { index in if let cached = textBook?.searchChapterText { return try await cached(index) }; return try await model.chapterPlainText(index) },
                                           onJump: { model.jump(toChapter: $0, progression: $1) },
                                           legacyBookKey: model.legacyBookmarkKey,
                                           chapterIDAtIndex: { model.webChapterID($0) },
                                           resolveChapter: { model.bookmarkIndex($0) }, scopeDescription: textBook?.searchChapterText == nil ? nil : "仅搜索已缓存章节，不会下载未缓存正文。", onSearchHit: { model.showSearchHit($0) }, tab: bookmarksTab)
                    .keyboardDismissible()
            }
        }
        .compatSheet(isPresented: $isShowingStyle) { styleSheet.keyboardDismissible() }
        .compatSheet(item: $model.activeAnnotation) { target in
            AnnotationEditorSheet(target: target.draft, store: model.settings.annotations, quick: target.quick)
        }
        .alert("摘录与笔记", isPresented: Binding(
            get: { model.annotationError != nil },
            set: { if !$0 { model.annotationError = nil } })) {
            Button("好") { model.annotationError = nil }
        } message: {
            Text(model.annotationError ?? "")
        }
        .overlay(alignment: .bottom) {
            ReaderSpeechBar(controller: model.speech, openPanel: { isShowingSpeech = true })
        }
        .compatSheet(isPresented: $isShowingSpeech) {
            SpeechControlView(controller: model.speech, session: model.speech.session,
                              anchor: model.speechAnchor, title: model.bookTitle,
                              onEngineChange: { model.prepareSpeech() },
                              onStart: { model.startSpeechFromVisiblePage() },
                              onResumeSaved: { point in
                                  model.resumeSpeech(at: point)
                              })
        }
        .overlay {
            if let note = model.activeNote {
                EPUBNotePopover(note: note) {
                    withAnimation(.easeOut(duration: 0.14)) { model.activeNote = nil }
                }
            }
        }
        .animation(.easeOut(duration: 0.16), value: model.activeNote?.id)
    }

    // MARK: 顶栏

    private func autoTurn(_ distance: CGFloat) -> ReaderAutoSession.Step {
        guard model.status == .ready, !model.curlBusy, !model.curlCoversLiveSurface,
              let navigator = model.navigator, navigator.currentSelection == nil else { return .waiting }
        if model.isAtWebNovelEnd {
            model.curlReachedBoundary(forward: true)
            return .finished
        }
        if let last = navigator.viewport?.resources.last,
           model.navigationIndex?.resourceIndex(for: last.href) == model.chapterCount - 1,
           last.progression.upperBound >= 0.9999999 { return .finished }
        model.goForward()
        return .moved
    }

    private var keyboardEnabled: Bool {
        !isShowingTOC && !isShowingStyle && !isShowingBookmarks
            && !isShowingSpeech && model.activeNote == nil && model.activeAnnotation == nil
    }
    private var keyboardActions: [PageKeyAction] {
        var actions = readerKeyboardActions(search: { bookmarksTab = .search; isShowingBookmarks = true },
            contents: { model.isTOCDiagnosticsExpanded = false; tocTab = .contents; isShowingTOC = true }, settings: { draftStyle = model.style; isShowingStyle = true },
            close: { if let readerCloseAction { readerCloseAction() } else { dismiss() } })
        if model.status == .ready {
            actions += PageKeyAction.pages(previous: { autoRead.pause(); model.speech.suspendFollow(true); model.goBackward() }, next: { autoRead.pause(); model.speech.suspendFollow(true); model.goForward() })
            let currentChapter = model.currentPageRange?.chapter ?? 0
            actions += readerExtendedKeyboardActions(
                bookmarks: { tocTab = .bookmarks; isShowingTOC = true },
                annotations: model.bookmarkKey != nil ? { tocTab = .annotations; isShowingTOC = true } : nil,
                speech: { isShowingSpeech = true },
                previousChapter: model.chapterCount > 1 ? { autoRead.pause(); model.speech.suspendFollow(true); model.jump(toChapter: max(0, currentChapter - 1), progression: 0) } : nil,
                nextChapter: model.chapterCount > 1 ? { autoRead.pause(); model.speech.suspendFollow(true); model.jump(toChapter: min(model.chapterCount - 1, currentChapter + 1), progression: 0) } : nil,
                decreaseFontSize: { settings.adjustFontSize(by: -1) },
                increaseFontSize: { settings.adjustFontSize(by: 1) }
            )
        }
        return actions
    }

    private var noteTargetReady: Bool {
        noteOpening != nil && model.status == .ready && model.currentPageRange != nil && model.viewportRestoration == nil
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
        // 显隐沿用条件包含：隐藏时顶栏整体不参与布局。
        ReaderTopBarShell(
            bookTitle: model.bookTitle.isEmpty ? "阅读器" : model.bookTitle,
            chapterTitle: model.currentChapterTitle,
            search: { bookmarksTab = .search; isShowingBookmarks = true },
            titleTrailer: {
                // 在线分页仍需区分引擎，标识随章节名一起放进顶栏。
                if textBook != nil { engineBadge }
            }
        )
    }

    private var engineBadge: some View {
        Text("Readium")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(NoveliaStyle.brandGreen.opacity(0.18), in: Capsule())
            .accessibilityLabel("Readium 引擎")
    }

    // MARK: 底栏

    private var shortcutActions: [ReaderShortcut: () -> Void] {
        var items: [ReaderShortcut: () -> Void] = [
            .contents: { model.isTOCDiagnosticsExpanded = false; tocTab = .contents; isShowingTOC = true },
            .bookmarks: { tocTab = .bookmarks; isShowingTOC = true },
            .speech: { model.prepareSpeech(); isShowingSpeech = true },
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
            items[.images] = { model.isTOCDiagnosticsExpanded = false; tocTab = .images; isShowingTOC = true }
        }
        return items
    }

    @ViewBuilder private var extraReaderMenu: some View {
        if textBook == nil { Text("Readium 阅读引擎") }
        if let action = textBook?.adjustTXTChapters {
            Button {
                model.speech.stop()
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
            readingTime: AnyView(ReaderRemainingTimeView(store: settings.remainingTime,
                source: model.localTimeSource, point: model.readingTimePoint, mode: "paged|" + settings.projection.identity,
                active: model.status == .ready && model.viewportRestoration == nil && !isScrubbing && !model.speech.isActive
                    && !isShowingTOC && !isShowingStyle && !isShowingBookmarks && !isShowingSpeech
                    && model.activeNote == nil, isListening: model.speech.isActive))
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
            model.speech.suspendFollow(true)
            model.jump(toChapter: index, progression: 0)
        } label: {
            Image(systemName: forward ? "chevron.right" : "chevron.left").frame(width: 44, height: 44)
        }
        .accessibilityLabel(forward ? "下一章" : "上一章")
        .disabled(model.status != .ready || index < 0 || index >= model.chapterCount || isScrubbing)
    }

    /// 位置、进度条与百分比。拆成独立视图，避免 `body` 的类型推导过重。
    /// 引擎未就绪时整行不可用，与合并前的行为一致。
    private var positionAndScrub: some View {
        ReaderPositionRow(
            positionTexts: [
                .chapterPage: model.locationDescription,
                .chapterProgress: model.chapterProgressDescription,
                .bookProgress: model.bookProgressDescription
            ],
            previewText: isScrubbing ? scrubPreviewText : nil,
            value: scrubBinding,
            onEditingChanged: handleScrub,
            percentText: FractionText.percent(isScrubbing ? scrubProgress : model.overallProgress),
            scrubDisabled: model.status != .ready
        )
        .disabled(model.status != .ready)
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

    /// 拖动进度条时预览目标位置。Readium 的章节定位需要按进展异步查询，这里只给全书百分比。
    private var scrubPreviewText: String {
        "全书 \(FractionText.percent(isScrubbing ? scrubProgress : model.overallProgress))"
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
        let tocEntries = model.toc
        let levels = tocEntries.map(\.level)
        let hasChildrenFlags = TOCOutline.hasChildren(levels: levels)
        let leafCounts = TOCOutline.leafDescendantCounts(levels: levels)
        let totalChapterCount = max(tocEntries.indices.filter { !hasChildrenFlags[$0] }.count, tocEntries.isEmpty ? 0 : 1)
        let currentItemID = model.currentTOCIndex
        let currentEntryPos = currentItemID.flatMap { current in tocEntries.firstIndex(where: { $0.id == current }) }
        let drawerItems: [ReaderTOCDrawerItem] = tocEntries.indices.map { index in
            let item = tocEntries[index]
            let isGroup = hasChildrenFlags[index]
            let wordText = tocWordCounts?.entry(index)
            let groupParts = [leafCounts[index] > 0 ? "\(leafCounts[index])章" : nil, wordText].compactMap { $0 }
            let trailing: String? = isGroup
                ? (groupParts.isEmpty ? nil : groupParts.joined(separator: " · "))
                : wordText
            return ReaderTOCDrawerItem(
                id: item.id,
                originalIndex: index,
                title: item.title,
                level: item.level,
                trailingText: trailing,
                isCurrent: currentItemID == item.id,
                hasChildren: isGroup
            )
        }

        return ReaderUnifiedDrawer(
            bookTitle: model.bookTitle,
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
                    currentScrollID: currentItemID.map { AnyHashable($0) },
                    currentEntryIndex: currentEntryPos,
                    palette: palette,
                    emptyTitle: "没有目录",
                    emptyDescription: model.tocNotice ?? "本书未提供目录。",
                    expanded: $tocExpanded,
                    onSelect: { index in
                        guard tocEntries.indices.contains(index) else { return }
                        isShowingTOC = false
                        model.jump(to: tocEntries[index]) {
                            tocReturnID = UUID()
                        }
                    }
                ) {
                    VStack(spacing: 0) {
#if DEBUG
                        if model.validatesPagination {
                            Text(model.diagnosticsComplete ? "done" : (model.isScanningDiagnostics ? "scanning" : "idle"))
                                .accessibilityIdentifier("readium-validation-toc-diagnostics")
                                .font(.system(size: 1)).opacity(0.01).allowsHitTesting(false)
                        }
#endif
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
                        bookTitle: model.bookTitle.isEmpty ? "阅读" : model.bookTitle,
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
                    chapterTitle: { model.imageChapterTitle($0) },
                    onJump: { entry in
                        isShowingTOC = false
                        model.jump(toImage: entry)
                    },
                    palette: palette
                )
            }
        )
    }

    // MARK: 阅读设置

    private var styleSheet: some View {
        ReaderStyleSheet(draftStyle: $draftStyle,
                         appliedStyle: model.style,
                         canApply: model.status == .ready && !model.curlBusy,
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
                         hasLocalMetrics: model.localTimeSource != nil, supportsTextMode: textBook != nil, supportsReadiumPageTurn: model.supportsPageCurl)
            .environmentObject(settings)
            .environmentObject(backgrounds)
            .environmentObject(readerDeps)
    }
}

// MARK: - 导航器宿主

/// 把模型当前的 EPUBNavigatorViewController 作为子控制器嵌入；重建导航器时由 `.id` 换新宿主。
private struct ReadiumNavigatorHost: UIViewControllerRepresentable {
    @Environment(\.characterLookup) private var characterLookup
    @Environment(\.aiContextExplain) private var aiContextExplain
    @ObservedObject var model: ReadiumEPUBReaderModel
    let curlEnabled: Bool

    func makeUIViewController(context: Context) -> ReadiumNavigatorContainer {
        let container = ReadiumNavigatorContainer()
        container.onCharacterLookup = characterLookup
        container.onAIContextExplain = aiContextExplain
        container.onSpeakSelection = { [weak model] selection in model?.startSpeech(selection: selection) }
        container.onHighlightSelection = { [weak model] selection in model?.addAnnotation(selection: selection) }
        container.onStyleSelection = { [weak model] selection in model?.addAnnotation(selection: selection, editAfter: true, quick: true) }
        container.onBookmarkSelection = { [weak model] selection in model?.addAnnotation(selection: selection, bookmark: true) }
        container.onNoteSelection = { [weak model] selection in
            model?.addAnnotation(selection: selection, editAfter: true)
        }
        if let navigator = model.navigator {
            container.embed(navigator)
            // 导航器位置可能在宿主嵌入前就已回报；视图真正挂上后再套一次标注装饰。
            model.refreshAnnotationDecorations(force: true)
        }
        container.configureCurl(model: model, enabled: curlEnabled)
        return container
    }

    func updateUIViewController(_ container: ReadiumNavigatorContainer, context: Context) {
        container.onCharacterLookup = characterLookup
        container.onAIContextExplain = aiContextExplain
        container.onHighlightSelection = { [weak model] selection in model?.addAnnotation(selection: selection) }
        container.onStyleSelection = { [weak model] selection in model?.addAnnotation(selection: selection, editAfter: true, quick: true) }
        container.onBookmarkSelection = { [weak model] selection in model?.addAnnotation(selection: selection, bookmark: true) }
        container.onNoteSelection = { [weak model] selection in
            model?.addAnnotation(selection: selection, editAfter: true)
        }
        if let navigator = model.navigator, container.embedded !== navigator {
            container.embed(navigator)
            model.refreshAnnotationDecorations(force: true)
        }
        container.configureCurl(model: model, enabled: curlEnabled)
    }
}

final class ReadiumNavigatorContainer: UIViewController {
    private weak var readerModel: ReadiumEPUBReaderModel?
    private var viewportRestorationTask: Task<Void, Never>?
    private var curlController: ReadiumPageCurlController?
    private var curlEnabled = false
    func configureCurl(model: ReadiumEPUBReaderModel, enabled: Bool) {
        readerModel = model
        curlEnabled = enabled
        if enabled, curlController == nil, let navigator = embedded as? EPUBNavigatorViewController {
            let controller = ReadiumPageCurlController(model: model, host: self, navigator: navigator)
            addChild(controller); view.addSubview(controller.view); controller.didMove(toParent: self)
            controller.view.frame = view.bounds
            controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            curlController = controller
        }
        curlController?.configure(enabled: enabled)
        view.setNeedsLayout()
    }

    var onCharacterLookup: ((String) -> Void)?
    var onAIContextExplain: ((String, String?) -> Void)?
    @objc func lookupCharacterSelection() {
        guard let navigator = embedded as? EPUBNavigatorViewController,
              let selection = navigator.currentSelection,
              let text = selection.locator.text.highlight else { return }
        navigator.clearSelection()
        navigator.view.endEditing(true)
        onCharacterLookup?(text)
    }
    @objc func explainSelectionWithAI() {
        guard let navigator = embedded as? EPUBNavigatorViewController,
              let selection = navigator.currentSelection,
              let text = selection.locator.text.highlight else { return }
        let context = [selection.locator.text.before, text, selection.locator.text.after]
            .compactMap { $0 }
            .joined()
        navigator.clearSelection()
        navigator.view.endEditing(true)
        onAIContextExplain?(text, context.isEmpty ? nil : context)
    }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(lookupCharacterSelection) { return onCharacterLookup != nil }
        if action == #selector(explainSelectionWithAI) { return onAIContextExplain != nil }
        if action == #selector(highlightSelection) { return onHighlightSelection != nil }
        if action == #selector(styleSelection) { return onStyleSelection != nil }
        if action == #selector(bookmarkSelection) { return onBookmarkSelection != nil }
        if action == #selector(noteSelection) { return onNoteSelection != nil }
        return super.canPerformAction(action, withSender: sender)
    }
    var onSpeakSelection: ((Selection) -> Void)?
    @objc func speakSelection() {
        guard let selection = (embedded as? EPUBNavigatorViewController)?.currentSelection else { return }
        onSpeakSelection?(selection)
    }
    var onHighlightSelection: ((Selection) -> Void)?
    var onStyleSelection: ((Selection) -> Void)?
    @objc func styleSelection() {
        guard let selection = (embedded as? EPUBNavigatorViewController)?.currentSelection else { return }
        onStyleSelection?(selection)
    }
    var onBookmarkSelection: ((Selection) -> Void)?
    @objc func bookmarkSelection() {
        guard let selection = (embedded as? EPUBNavigatorViewController)?.currentSelection else { return }
        onBookmarkSelection?(selection)
    }
    var onNoteSelection: ((Selection) -> Void)?
    @objc func highlightSelection() {
        guard let selection = (embedded as? EPUBNavigatorViewController)?.currentSelection else { return }
        onHighlightSelection?(selection)
    }
    @objc func noteSelection() {
        guard let selection = (embedded as? EPUBNavigatorViewController)?.currentSelection else { return }
        onNoteSelection?(selection)
    }
    private(set) weak var embedded: UIViewController?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    func embed(_ child: UIViewController) {
        if let curlController {
            curlController.detach()
            curlController.willMove(toParent: nil); curlController.view.removeFromSuperview(); curlController.removeFromParent()
            self.curlController = nil
        }
        if let embedded {
            embedded.willMove(toParent: nil)
            embedded.view.removeFromSuperview()
            embedded.removeFromParent()
        }
        child.willMove(toParent: nil)
        child.view.removeFromSuperview()
        child.removeFromParent()
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(child.view)
        child.didMove(toParent: self)
        embedded = child
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        // 必须先保存锚点，再让 UIKit 把尺寸变化传给 Readium 子控制器。
        let restoration: UUID?
        if view.window?.windowScene?.activationState == .background {
            restoration = nil
        } else {
            viewportRestorationTask?.cancel()
            restoration = readerModel?.beginViewportTransition()
        }
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            guard let self, let restoration else { return }
            self.viewportRestorationTask = Task { [weak self] in
                await self?.readerModel?.finishViewportTransition(restoration)
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Readium 在加载与应用设置时会把根视图涂成背景色；保持透明以显示阅读背景图。
        embedded?.view.backgroundColor = .clear
        let safe = view.safeAreaInsets
        embedded?.view.frame = curlEnabled
            ? view.bounds.inset(by: UIEdgeInsets(top: 0, left: safe.left, bottom: 0, right: safe.right)) : view.bounds
        curlController?.view.frame = view.bounds
    }
}
