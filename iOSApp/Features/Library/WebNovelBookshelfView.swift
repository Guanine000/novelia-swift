// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// 书库标签顶部的两种书架模式，记住用户上次选择。
enum LibraryShelfMode: String, CaseIterable, Identifiable {
    case local
    case webNovel

    var id: String { rawValue }

    var title: String {
        switch self {
        case .local: "本地书库"
        case .webNovel: "网络小说"
        }
    }
}

/// 书库大标题切换菜单：「本地书库 ⌄」 / 「网络小说 ⌄」，复用系统大标题位置与 34pt 字号。
struct LibraryShelfSwitcherMenu: View {
    @Binding var mode: LibraryShelfMode

    var body: some View {
        Menu {
            ForEach(LibraryShelfMode.allCases) { item in
                Button {
                    guard mode != item else { return }
                    NoveliaHaptics.selection()
                    mode = item
                } label: {
                    if mode == item {
                        Label(item.title, systemImage: "checkmark")
                    } else {
                        Text(item.title)
                    }
                }
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(mode.title)
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(NoveliaStyle.ink)
                Image(systemName: "chevron.down")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(NoveliaStyle.muted)
                    .offset(y: -2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("切换书库视图，当前：\(mode.title)")
        .accessibilityIdentifier("library-shelf-switcher")
    }
}

/// 网络小说书架封面：有可靠封面 URL 时展示原图，否则复用本地书库文字封面样式；
/// 配色按稳定作品 ID 固定，确保同一本书在收藏、历史、已缓存与续读卡中一致。
struct WebNovelCoverView: View, Equatable {
    let novelID: String
    let title: String
    let author: String
    var coverURL: URL? = nil
    /// 为 `nil` 时填满父容器（用于封面网格），避免每格嵌套 GeometryReader。
    var width: CGFloat? = 52
    var height: CGFloat? = 72
    var elevated = false

    private static let palettes: [(top: Color, bottom: Color, ink: Color)] = [
        (Color(red: 0.24, green: 0.34, blue: 0.31), Color(red: 0.14, green: 0.21, blue: 0.19), Color(white: 0.95)), // 青瓷深绿
        (Color(red: 0.25, green: 0.31, blue: 0.42), Color(red: 0.15, green: 0.19, blue: 0.28), Color(white: 0.95)), // 靛蓝纸
        (Color(red: 0.44, green: 0.30, blue: 0.27), Color(red: 0.28, green: 0.18, blue: 0.16), Color(white: 0.96)), // 陶土红棕
        (Color(red: 0.36, green: 0.29, blue: 0.40), Color(red: 0.22, green: 0.17, blue: 0.26), Color(white: 0.95)), // 暮紫
        (Color(red: 0.38, green: 0.35, blue: 0.29), Color(red: 0.24, green: 0.22, blue: 0.18), Color(white: 0.95)), // 羊皮褐
        (Color(red: 0.23, green: 0.26, blue: 0.29), Color(red: 0.14, green: 0.16, blue: 0.18), Color(white: 0.94)), // 墨灰
    ]

    private var palette: (top: Color, bottom: Color, ink: Color) {
        let index = WebNovelBookshelfLogic.stablePaletteIndex(for: novelID, count: Self.palettes.count)
        return Self.palettes[index]
    }

    private var referenceWidth: CGFloat { width ?? 108 }
    private var referenceHeight: CGFloat { height ?? 150 }

    init(novel: Novel, coverURL: URL? = nil, width: CGFloat? = 52, height: CGFloat? = 72, elevated: Bool = false) {
        self.novelID = novel.id
        self.title = novel.title
        self.author = novel.author
        self.coverURL = coverURL
        self.width = width
        self.height = height
        self.elevated = elevated
    }

    var body: some View {
        Group {
            if let coverURL {
                CoverImage(url: coverURL, contentMode: .fill) { textCover }
            } else {
                textCover
            }
        }
        .frame(width: width, height: height)
        .frame(maxWidth: width == nil ? .infinity : nil, maxHeight: height == nil ? .infinity : nil)
        .noveliaBookCoverStyle(cornerRadius: NoveliaStyle.radiusSmall, elevated: elevated)
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }

    private var textCover: some View {
        let theme = palette
        let w = referenceWidth
        let h = referenceHeight
        return ZStack(alignment: .topLeading) {
            LinearGradient(
                colors: [theme.top, theme.bottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Rectangle()
                .fill(theme.ink.opacity(0.18))
                .frame(width: 1)
                .padding(.leading, max(5, w * 0.12))
            VStack(alignment: .leading, spacing: max(2, h * 0.03)) {
                Text(title)
                    .font(.system(size: max(8, min(14, w * 0.145)), weight: .semibold, design: .serif))
                    .foregroundStyle(theme.ink)
                    .lineLimit(w < 56 ? 2 : 3)
                    .multilineTextAlignment(.leading)
                    .minimumScaleFactor(0.75)
                if w >= 62, !author.isEmpty {
                    Text(author)
                        .font(.system(size: max(7, min(10, w * 0.10)), weight: .regular))
                        .foregroundStyle(theme.ink.opacity(0.68))
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                Text("WEB")
                    .font(.system(size: max(7, min(9, w * 0.12)), weight: .bold, design: .monospaced))
                    .foregroundStyle(theme.ink.opacity(0.82))
                    .padding(.horizontal, max(3, w * 0.05))
                    .padding(.vertical, 1.5)
                    .background(theme.ink.opacity(0.14), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
            }
            .padding(.leading, max(8, w * 0.18))
            .padding(.trailing, max(4, w * 0.09))
            .padding(.vertical, max(5, h * 0.09))
        }
    }
}

/// 网络小说书架主视图（书库 Tab → 网络小说）：默认打开「收藏」，另有「历史」与「已缓存」。
/// 只消费已注入的 5.1 依赖、账号、收藏、阅读历史与离线缓存，不直接引用 AppServices。
struct WebNovelBookshelfView: View {
    enum SectionTab: String, CaseIterable, Identifiable {
        case favorites
        case history
        case cached

        var id: String { rawValue }
        var title: String {
            switch self {
            case .favorites: "收藏"
            case .history: "历史"
            case .cached: "已缓存"
            }
        }
    }

    private struct DirectReadingTarget: Identifiable, Hashable {
        let id = UUID()
        let novel: Novel
        let chapterIndex: Int
    }

    private struct UncachedResumePrompt: Identifiable {
        let id = UUID()
        let bookID: String
        let bookTitle: String
        let catalog: Novel?
        let targetChapterTitle: String?
        let targetChapterIndex: Int?
        let cachedChapters: [WebNovelCachedChapterSummary]
    }

    @Binding var shelfMode: LibraryShelfMode
    @Environment(\.browseReading) private var browseReading
    @EnvironmentObject private var auth: AccountAuthStore
    @EnvironmentObject private var favorites: FavoritesStore
    @EnvironmentObject private var readingHistory: ReadingHistoryStore
    @EnvironmentObject private var readerSettings: ReaderSettings
    @EnvironmentObject private var libraryDeps: LibraryDependencies
    @EnvironmentObject private var webDAVSync: WebDAVSyncStore
    @EnvironmentObject private var webDownloads: WebNovelDownloadStore
    @EnvironmentObject private var wenkuDownloads: WenkuLocalLibraryStore
    @EnvironmentObject private var downloadQueue: DownloadQueue

    @State private var selectedSection: SectionTab = .favorites
    @State private var selectedFolderID: String? = nil
    @State private var isSearching = false
    @State private var searchQuery = ""
    @State private var showsOfflineManagement = false
    @State private var showsDownloadQueue = false
    @State private var showsFolders = false
    @State private var syncTask: Task<Void, Never>?
    @State private var hasTriggeredSync = false
    @State private var isShowingSyncProgress = false
    /// 网络小说书架的列表 / 封面网格布局，记住上次选择。
    @AppStorage("library.webNovelBooksLayout") private var booksLayout: LibraryBooksLayout = .list

    private let gridColumns = [GridItem(.adaptive(minimum: 96, maximum: 140), spacing: 14)]
    @State private var cachedBooks: [WebNovelCachedBookItem] = []
    @State private var isLoadingCached = false
    @State private var cachedLoadError: String?
    @State private var isResolvingContinue = false
    @State private var directReadingTarget: DirectReadingTarget?
    @State private var uncachedPrompt: UncachedResumePrompt?
    @State private var localChaptersSheetBook: WebNovelCachedBookItem?
    @State private var openedDetailNovel: Novel?
    @State private var confirmingClearBook: WebNovelCachedBookItem?
    @State private var confirmsClearHistory = false
    @State private var actionError: String?

    private var accountScope: String { auth.offlineAccountScope }

    private var normalizedSearchQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func matchesSearch(title: String, author: String) -> Bool {
        let q = normalizedSearchQuery
        guard isSearching, !q.isEmpty else { return true }
        return title.localizedCaseInsensitiveContains(q) || author.localizedCaseInsensitiveContains(q)
    }

    private var mergedHistory: [WebNovelHistoryEntry] {
        WebNovelBookshelfLogic.mergedHistory(
            cloudItems: readingHistory.items,
            localRecords: readingHistory.localRecords
        )
    }

    private var displayedHistory: [WebNovelHistoryEntry] {
        mergedHistory.filter { matchesSearch(title: $0.novel.title, author: $0.novel.author) }
    }

    private var sortedFavorites: [Novel] {
        WebNovelBookshelfLogic.sortedFavorites(
            favorites: favorites.novels,
            folderID: selectedFolderID,
            history: mergedHistory
        ).filter { matchesSearch(title: $0.title, author: $0.author) }
    }

    private var displayedCachedBooks: [WebNovelCachedBookItem] {
        cachedBooks.filter { matchesSearch(title: $0.title, author: $0.author) }
    }

    private var cachedCatalogsByID: [String: Novel] {
        var result: [String: Novel] = [:]
        for item in cachedBooks {
            if let catalog = item.catalogSnapshot {
                result[item.id] = catalog
            }
        }
        return result
    }

    private var cachedSummaryByID: [String: WebNovelCachedBookItem] {
        Dictionary(uniqueKeysWithValues: cachedBooks.map { ($0.id, $0) })
    }

    private var continueCandidate: WebNovelContinueReadingCandidate? {
        WebNovelBookshelfLogic.continueReadingCandidate(
            history: mergedHistory,
            favoriteIDs: Set(favorites.novels.map(\.id)),
            cachedCatalogs: cachedCatalogsByID
        )
    }

    private var historyByID: [String: WebNovelHistoryEntry] {
        Dictionary(uniqueKeysWithValues: mergedHistory.map { ($0.id, $0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isSearching {
                LibraryShelfSwitcherMenu(mode: $shelfMode)
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                    .padding(.bottom, 6)
                    .frame(maxWidth: 760)
                if downloadQueue.hasBannerItems {
                    DownloadQueueBanner(queue: downloadQueue) { showsDownloadQueue = true }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 6)
                        .frame(maxWidth: 760)
                }
            }
            sectionPicker
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 10)
                .frame(maxWidth: 760)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    switch selectedSection {
                    case .favorites:
                        favoritesContent
                    case .history:
                        historyContent
                    case .cached:
                        cachedContent
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 28)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .refreshable {
                await refreshCurrentSection()
            }
        }
        .compatScrollDismissesKeyboardInteractively()
        .safeAreaInset(edge: .top) {
            if isSearching {
                shelfSearchBar
            }
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .compatTopBarLeading) {
                if webDAVSync.isEnabled {
                    Button {
                        if hasTriggeredSync || webDAVSync.isSyncing {
                            isShowingSyncProgress = true
                        } else {
                            hasTriggeredSync = true
                            syncTask = Task { await webDAVSync.sync(web: webDownloads, wenku: wenkuDownloads) }
                        }
                    } label: {
                        if webDAVSync.isSyncing {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                    }
                    .accessibilityLabel(webDAVSync.isSyncing ? "查看同步进度" : "WebDAV 同步")
                }
            }
            ToolbarItemGroup(placement: .compatTopBarTrailing) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isSearching.toggle()
                        if !isSearching { searchQuery = "" }
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .accessibilityLabel("搜索网络小说书架")
                trailingMoreMenu
            }
        }
        .compatNavigationDestination(isPresented: $showsOfflineManagement) {
            OfflineChapterManagementView()
        }
        .compatNavigationDestination(isPresented: $showsDownloadQueue) {
            DownloadQueueView()
        }
        .compatNavigationDestination(item: $directReadingTarget) { target in
            ReaderView(novel: target.novel, startingAt: target.chapterIndex)
        }
        .compatNavigationDestination(item: $openedDetailNovel) { novel in
            NovelDetailView(novel: novel)
        }
        .sheet(isPresented: $showsFolders) {
            CloudFolderEditor(
                folders: favorites.folders,
                create: { try await favorites.createFolder(title: $0, account: auth.username ?? "") },
                rename: { try await favorites.renameFolder(id: $0, title: $1, account: auth.username ?? "") },
                delete: { try await favorites.deleteFolder(id: $0, account: auth.username ?? "") }
            )
        }
        .sheet(isPresented: $isShowingSyncProgress) {
            WebDAVSyncProgressPanel(onCancel: {
                syncTask?.cancel()
                webDAVSync.cancelAutomaticSync()
            }) {
                syncTask = Task { await webDAVSync.sync(web: webDownloads, wenku: wenkuDownloads) }
            }
            .compatPresentationDetents(.height(280))
            .compatPresentationDragIndicatorVisible()
        }
        .onValueChange(of: webDAVSync.isEnabled) { _, isEnabled in
            if !isEnabled { syncTask?.cancel() }
        }
        .sheet(item: $uncachedPrompt) { prompt in
            UncachedResumeChapterSheet(
                bookTitle: prompt.bookTitle,
                targetChapterTitle: prompt.targetChapterTitle,
                targetChapterIndex: prompt.targetChapterIndex,
                catalog: prompt.catalog,
                cachedChapters: prompt.cachedChapters,
                onSelectCachedChapter: { entry in
                    uncachedPrompt = nil
                    openCachedEntry(bookID: prompt.bookID, bookTitle: prompt.bookTitle, catalog: prompt.catalog, entry: entry)
                },
                onOpenCatalog: { catalog in
                    uncachedPrompt = nil
                    openedDetailNovel = catalog
                }
            )
        }
        .sheet(item: $localChaptersSheetBook) { book in
            WebNovelLocalCachedChaptersSheet(
                book: book,
                onSelectChapter: { entry in
                    localChaptersSheetBook = nil
                    openCachedEntry(bookID: book.id, bookTitle: book.title, catalog: book.catalogSnapshot, entry: entry)
                }
            )
        }
        .confirmationDialog(
            "清理《\(confirmingClearBook?.title ?? "")》的离线缓存？",
            isPresented: Binding(
                get: { confirmingClearBook != nil },
                set: { if !$0 { confirmingClearBook = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("清理缓存", role: .destructive) {
                if let target = confirmingClearBook {
                    confirmingClearBook = nil
                    clearBookCache(target)
                }
            }
            Button("取消", role: .cancel) { confirmingClearBook = nil }
        } message: {
            Text("仅移除本书的离线章节和目录快照，不会删除阅读历史、阅读进度或书签。")
        }
        .alert("清空云端阅读历史？", isPresented: $confirmsClearHistory) {
            Button("清空", role: .destructive) {
                guard let identity = auth.sessionIdentity else { return }
                Task {
                    guard auth.sessionIdentity == identity else { return }
                    do { try await readingHistory.clear(account: identity.account) }
                    catch { if auth.sessionIdentity == identity { actionError = error.localizedDescription } }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这会删除当前账号在网页端和本机的网络小说阅读历史，不影响本地书库与离线章节缓存。")
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { actionError != nil },
                set: { if !$0 { actionError = nil } }
            )
        ) {
            Button("好", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .onValueChange(of: auth.sessionIdentity) { _, _ in
            selectedFolderID = nil
            confirmingClearBook = nil
            confirmsClearHistory = false
            uncachedPrompt = nil
            localChaptersSheetBook = nil
            actionError = nil
        }
        .task(id: auth.sessionIdentity) {
            await reloadCachedBooks()
            if auth.username != nil {
                async let favTask: Void = favorites.refreshIfNeeded(account: auth.username)
                async let histTask: Void = readingHistory.refreshIfNeeded(account: auth.username)
                _ = await (favTask, histTask)
            }
        }
        .onValueChange(of: selectedSection) { _, section in
            if section == .cached {
                Task { await reloadCachedBooks() }
            }
        }
        .onAppear {
            Task { await reloadCachedBooks() }
        }
    }

    // MARK: - 顶部分段与工具栏

    private var sectionPicker: some View {
        Picker("网络小说分区", selection: $selectedSection) {
            ForEach(SectionTab.allCases) { section in
                Text(section.title).tag(section)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("web-novel-shelf-section-picker")
    }

    private var shelfSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(NoveliaStyle.muted)
            TextField("搜索书名或作者", text: $searchQuery)
                .font(NoveliaStyle.fontBody)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(NoveliaStyle.muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索词")
            }
            Button("取消") {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isSearching = false
                    searchQuery = ""
                }
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(NoveliaStyle.brandGreen)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusMedium)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 4)
        .background(NoveliaStyle.paper)
    }

    private var trailingMoreMenu: some View {
        Menu {
            Picker("视图方式", selection: $booksLayout) {
                Label("列表视图", systemImage: "list.bullet").tag(LibraryBooksLayout.list)
                Label("封面网格", systemImage: "square.grid.3x3").tag(LibraryBooksLayout.grid)
            }
            Divider()
            Button {
                Task { await refreshCurrentSection() }
            } label: {
                Label("刷新当前列表", systemImage: "arrow.clockwise")
            }
            if auth.username != nil {
                Button { showsFolders = true } label: {
                    Label("管理收藏夹", systemImage: "folder")
                }
            }
            Button { showsDownloadQueue = true } label: {
                Label(downloadQueue.activeCount > 0 ? "下载队列（\(downloadQueue.activeCount)）" : "下载队列",
                      systemImage: "arrow.down.circle")
            }
            Button { showsOfflineManagement = true } label: {
                Label("离线章节管理", systemImage: "internaldrive")
            }
            Divider()
            if auth.username != nil {
                Button {
                    guard let identity = auth.sessionIdentity else { return }
                    Task {
                        guard auth.sessionIdentity == identity else { return }
                        do { try await readingHistory.setPaused(!readingHistory.isPaused, account: identity.account) }
                        catch { if auth.sessionIdentity == identity { actionError = error.localizedDescription } }
                    }
                } label: {
                    Label(readingHistory.isPaused ? "继续记录阅读历史" : "暂停记录阅读历史",
                          systemImage: readingHistory.isPaused ? "play.circle" : "pause.circle")
                }
                Button(role: .destructive) { confirmsClearHistory = true } label: {
                    Label("清空阅读历史", systemImage: "trash")
                }
            } else {
                Button { auth.isLoginPresented = true } label: {
                    Label("登录 Novelia 账号", systemImage: "person.crop.circle")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("网络小说书架菜单")
    }

    // MARK: - 收藏分区

    @ViewBuilder
    private var favoritesContent: some View {
        if !isSearching || normalizedSearchQuery.isEmpty, let candidate = continueCandidate {
            WebNovelContinueCard(
                candidate: candidate,
                isResolving: isResolvingContinue,
                onContinue: { continueReading(candidate) }
            )
            .accessibilityIdentifier("web-novel-continue-card")
        }

        if favorites.folders.count > 1, auth.username != nil {
            folderFilterBar
        }

        let displayed = sortedFavorites
        let emptyState = WebNovelBookshelfLogic.classifyEmptyState(
            itemCount: displayed.count,
            isLoading: favorites.isLoading,
            requiresLogin: true,
            isLoggedIn: auth.username != nil,
            errorMessage: favorites.errorMessage
        )

        switch emptyState {
        case .none:
            if let error = favorites.errorMessage {
                offlineInlineBanner(message: "当前展示本机已保存收藏（\(error)）") {
                    Task { await favorites.refresh(account: auth.username) }
                }
            }
            if booksLayout == .grid {
                LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 16) {
                    ForEach(displayed) { novel in
                        let readEntry = historyByID[novel.id]
                        let cached = cachedSummaryByID[novel.id]
                        BrowseDetailLink(destination: .novel(novel)) {
                            WebNovelGridCell(
                                novel: novel,
                                subtitle: favoriteSubtitle(novel: novel, history: readEntry),
                                badgeText: cacheBadgeText(for: cached),
                                badgeTone: cached?.isCatalogOnly == true ? .muted : .accent
                            )
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) { removeFavorite(novel) } label: {
                                Label("取消收藏", systemImage: "heart.slash")
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            } else {
                ForEach(displayed) { novel in
                    let readEntry = historyByID[novel.id]
                    let cached = cachedSummaryByID[novel.id]
                    BrowseDetailLink(destination: .novel(novel)) {
                        WebNovelShelfRow(
                            novel: novel,
                            subtitle: favoriteSubtitle(novel: novel, history: readEntry),
                            badgeText: cacheBadgeText(for: cached),
                            badgeTone: cached?.isCatalogOnly == true ? .muted : .accent
                        )
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) { removeFavorite(novel) } label: {
                            Label("取消收藏", systemImage: "heart.slash")
                        }
                    }
                }
            }
            if favorites.canLoadMore && auth.username != nil {
                if favorites.isLoadingMore {
                    HStack { Spacer(); ProgressView("正在加载更多收藏…"); Spacer() }
                        .padding(.vertical, 8)
                } else {
                    Button("加载更多收藏") { Task { await favorites.loadMore(account: auth.username) } }
                        .font(.system(size: 13, weight: .semibold))
                        .tint(NoveliaStyle.brandGreen)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
        case .loginRequired:
            CompatUnavailable {
                Label("登录后查看网络小说收藏", systemImage: "person.crop.circle.badge.checkmark")
            } description: {
                Text("登录 Novelia 账号后同步网页收藏；未登录时仍可在「已缓存」阅读本机缓存作品。")
            } actions: {
                Button("登录 Novelia 账号") { auth.isLoginPresented = true }
                    .buttonStyle(.borderedProminent)
                    .tint(NoveliaStyle.brandGreen)
            }
            .padding(.vertical, 18)
        case .loading:
            HStack { Spacer(); ProgressView("正在同步网页收藏…"); Spacer() }
                .padding(.vertical, 28)
        case .offlineUnavailable(let message):
            CompatUnavailable {
                Label("断网无法加载收藏", systemImage: "wifi.slash")
            } description: {
                Text("\(message)\n本机暂无已保存的收藏副本，可先切到「已缓存」查看离线作品。")
            } actions: {
                Button("重新加载") { Task { await favorites.refresh(account: auth.username) } }
                    .buttonStyle(.borderedProminent)
                    .tint(NoveliaStyle.brandGreen)
                Button("查看已缓存") { selectedSection = .cached }
                    .buttonStyle(.bordered)
                    .tint(NoveliaStyle.brandGreen)
            }
            .padding(.vertical, 18)
        case .trulyEmpty:
            if isSearching && !normalizedSearchQuery.isEmpty {
                CompatSearchUnavailable(text: normalizedSearchQuery)
                    .padding(.vertical, 18)
            } else {
                CompatUnavailable {
                    Label(selectedFolderID == nil ? "暂无收藏作品" : "此收藏夹为空", systemImage: "heart")
                } description: {
                    Text(selectedFolderID == nil ? "在「发现」中收藏网络小说后，会按最近实际阅读时间排在书架上。" : "切换到「全部」或在其他收藏夹中查看。")
                } actions: {
                    if selectedFolderID != nil {
                        Button("查看全部收藏") { selectedFolderID = nil }
                            .buttonStyle(.bordered)
                            .tint(NoveliaStyle.brandGreen)
                    }
                }
                .padding(.vertical, 18)
            }
        }
    }

    private var folderFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                folderChip(title: "全部", isSelected: selectedFolderID == nil) {
                    selectedFolderID = nil
                }
                ForEach(favorites.folders) { folder in
                    folderChip(title: folder.title, isSelected: selectedFolderID == folder.id) {
                        selectedFolderID = folder.id
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func folderChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? .white : NoveliaStyle.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    isSelected ? NoveliaStyle.brandGreen : NoveliaStyle.card,
                    in: Capsule()
                )
                .overlay(
                    Capsule().stroke(isSelected ? Color.clear : NoveliaStyle.hairline, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 历史分区

    @ViewBuilder
    private var historyContent: some View {
        if readingHistory.isPaused && auth.username != nil {
            Label("云端阅读历史上报已暂停，本机实际阅读仍会保留在当前账号下。", systemImage: "pause.circle")
                .font(NoveliaStyle.fontFootnote)
                .foregroundStyle(NoveliaStyle.muted)
        }

        let entries = displayedHistory
        let emptyState = WebNovelBookshelfLogic.classifyEmptyState(
            itemCount: entries.count,
            isLoading: readingHistory.isLoading,
            requiresLogin: false,
            isLoggedIn: auth.username != nil,
            errorMessage: auth.username != nil ? readingHistory.errorMessage : nil
        )

        switch emptyState {
        case .none:
            if let error = readingHistory.errorMessage, auth.username != nil {
                offlineInlineBanner(message: "当前展示本机已保存历史（\(error)）") {
                    Task { await readingHistory.refresh(account: auth.username) }
                }
            }
            if booksLayout == .grid {
                LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 16) {
                    ForEach(entries) { entry in
                        let cached = cachedSummaryByID[entry.id]
                        let isFavorited = favorites.novels.contains { $0.id == entry.id }
                        BrowseDetailLink(destination: .novel(entry.novel)) {
                            WebNovelGridCell(
                                novel: entry.novel,
                                subtitle: historySubtitle(entry: entry),
                                badgeText: cacheBadgeText(for: cached) ?? (isFavorited ? nil : "未收藏"),
                                badgeTone: cached != nil ? (cached?.isCatalogOnly == true ? .muted : .accent) : .muted
                            )
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) { deleteHistoryEntry(entry) } label: {
                                Label("删除记录", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            } else {
                ForEach(entries) { entry in
                    let cached = cachedSummaryByID[entry.id]
                    let isFavorited = favorites.novels.contains { $0.id == entry.id }
                    BrowseDetailLink(destination: .novel(entry.novel)) {
                        WebNovelShelfRow(
                            novel: entry.novel,
                            subtitle: historySubtitle(entry: entry),
                            badgeText: cacheBadgeText(for: cached) ?? (isFavorited ? nil : "未收藏"),
                            badgeTone: cached != nil ? (cached?.isCatalogOnly == true ? .muted : .accent) : .muted
                        )
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) { deleteHistoryEntry(entry) } label: {
                            Label("删除记录", systemImage: "trash")
                        }
                    }
                }
            }
            if readingHistory.canLoadMore && auth.username != nil {
                if readingHistory.isLoadingMore {
                    HStack { Spacer(); ProgressView("正在加载更多历史…"); Spacer() }
                        .padding(.vertical, 8)
                } else {
                    Button("加载更多历史") { Task { await readingHistory.loadMore(account: auth.username, retry: true) } }
                        .font(.system(size: 13, weight: .semibold))
                        .tint(NoveliaStyle.brandGreen)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
        case .loginRequired:
            EmptyView()
        case .loading:
            HStack { Spacer(); ProgressView("正在加载阅读历史…"); Spacer() }
                .padding(.vertical, 28)
        case .offlineUnavailable(let message):
            CompatUnavailable {
                Label("断网无法加载历史", systemImage: "wifi.slash")
            } description: {
                Text("\(message)\n本机暂无已保存的阅读历史副本。")
            } actions: {
                Button("重新加载") { Task { await readingHistory.refresh(account: auth.username) } }
                    .buttonStyle(.borderedProminent)
                    .tint(NoveliaStyle.brandGreen)
            }
            .padding(.vertical, 18)
        case .trulyEmpty:
            if isSearching && !normalizedSearchQuery.isEmpty {
                CompatSearchUnavailable(text: normalizedSearchQuery)
                    .padding(.vertical, 18)
            } else {
                CompatUnavailable {
                    Label("暂无阅读历史", systemImage: "clock")
                } description: {
                    Text(auth.username == nil
                         ? "打开网络小说章节实际阅读后，记录会显示在这里；登录账号还可同步网页端历史。"
                         : "实际读过的网络小说会按最近阅读时间显示在这里，包含未收藏的作品。")
                } actions: {
                    if auth.username == nil {
                        Button("登录 Novelia 账号") { auth.isLoginPresented = true }
                            .buttonStyle(.borderedProminent)
                            .tint(NoveliaStyle.brandGreen)
                    }
                }
                .padding(.vertical, 18)
            }
        }
    }

    // MARK: - 已缓存分区

    @ViewBuilder
    private var cachedContent: some View {
        let displayed = displayedCachedBooks
        let emptyState = WebNovelBookshelfLogic.classifyEmptyState(
            itemCount: displayed.count,
            isLoading: isLoadingCached,
            requiresLogin: false,
            isLoggedIn: auth.username != nil,
            errorMessage: cachedLoadError
        )

        switch emptyState {
        case .none:
            if booksLayout == .grid {
                LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 16) {
                    ForEach(displayed) { book in
                        cachedBookCard(book, isGrid: true)
                    }
                }
                .padding(.vertical, 4)
            } else {
                ForEach(displayed) { book in
                    cachedBookCard(book, isGrid: false)
                }
            }
        case .loading:
            HStack { Spacer(); ProgressView("正在读取本机缓存…"); Spacer() }
                .padding(.vertical, 28)
        case .offlineUnavailable(let message):
            CompatUnavailable {
                Label("读取本机缓存失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("重试") { Task { await reloadCachedBooks() } }
                    .buttonStyle(.borderedProminent)
                    .tint(NoveliaStyle.brandGreen)
            }
            .padding(.vertical, 18)
        case .loginRequired, .trulyEmpty:
            if isSearching && !normalizedSearchQuery.isEmpty {
                CompatSearchUnavailable(text: normalizedSearchQuery)
                    .padding(.vertical, 18)
            } else {
                CompatUnavailable {
                    Label("暂无已缓存作品", systemImage: "tray")
                } description: {
                    Text("当前账号下还没有本机缓存目录或离线章节。即使未收藏、无阅读历史，缓存后也会直接出现在这里。")
                }
                .padding(.vertical, 18)
            }
        }
    }

    @ViewBuilder
    private func cachedBookCard(_ book: WebNovelCachedBookItem, isGrid: Bool) -> some View {
        let cellContent = Group {
            if isGrid {
                WebNovelGridCell(
                    novel: book.displayNovel,
                    subtitle: cachedBookSubtitle(book),
                    badgeText: cachedBookBadge(book),
                    badgeTone: book.isCatalogOnly ? .muted : .accent
                )
            } else {
                WebNovelShelfRow(
                    novel: book.displayNovel,
                    subtitle: cachedBookSubtitle(book),
                    badgeText: cachedBookBadge(book),
                    badgeTone: book.isCatalogOnly ? .muted : .accent
                )
            }
        }

        if let catalog = book.catalogSnapshot {
            BrowseDetailLink(destination: .novel(catalog)) {
                cellContent
            }
            .buttonStyle(.plain)
            .contextMenu {
                if !book.cachedChapters.isEmpty {
                    Button { localChaptersSheetBook = book } label: {
                        Label("查看已缓存章节", systemImage: "list.bullet")
                    }
                }
                Button(role: .destructive) { confirmingClearBook = book } label: {
                    Label("清理本书缓存", systemImage: "trash")
                }
            }
        } else {
            Button {
                localChaptersSheetBook = book
            } label: {
                cellContent
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button(role: .destructive) { confirmingClearBook = book } label: {
                    Label("清理本书缓存", systemImage: "trash")
                }
            }
        }
    }

    // MARK: - 辅助展示与操作

    private func offlineInlineBanner(message: String, retry: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(NoveliaStyle.warning)
            Text(message)
                .font(NoveliaStyle.fontCaption)
                .foregroundStyle(NoveliaStyle.muted)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button("重试", action: retry)
                .font(.system(size: 12, weight: .semibold))
                .tint(NoveliaStyle.brandGreen)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusMedium)
    }

    private func favoriteSubtitle(novel: Novel, history: WebNovelHistoryEntry?) -> String {
        if let readAt = history?.lastReadAt {
            if let chapter = history?.chapterTitle, !chapter.isEmpty {
                return "读至 \(chapter) · \(Self.relativeTime(readAt))"
            }
            return "最近阅读 · \(Self.relativeTime(readAt))"
        }
        if let totalCharacters = novel.totalCharacters, totalCharacters > 0 {
            return "未读 · \(totalCharacters.formatted()) 字"
        }
        return "尚未阅读"
    }

    private func historySubtitle(entry: WebNovelHistoryEntry) -> String {
        var parts: [String] = []
        if let chapter = entry.chapterTitle, !chapter.isEmpty {
            parts.append(chapter)
        } else if let idx = entry.chapterIndex {
            parts.append("第 \(idx + 1) 章")
        }
        if let readAt = entry.lastReadAt {
            parts.append(Self.relativeTime(readAt))
        }
        return parts.isEmpty ? entry.novel.author : parts.joined(separator: " · ")
    }

    private func cachedBookSubtitle(_ book: WebNovelCachedBookItem) -> String {
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(book.totalBytes), countStyle: .file)
        if book.isCatalogOnly {
            return "仅缓存目录（\(book.totalCatalogChapterCount) 章）· 正文未下载"
        }
        if book.isChaptersOnly {
            return "已缓存 \(book.cachedChapterCount) 章 · \(sizeText) · 无目录快照"
        }
        if book.totalCatalogChapterCount > 0 {
            return "已缓存 \(book.cachedChapterCount) / \(book.totalCatalogChapterCount) 章 · \(sizeText)"
        }
        return "已缓存 \(book.cachedChapterCount) 章 · \(sizeText)"
    }

    private func cachedBookBadge(_ book: WebNovelCachedBookItem) -> String {
        if book.isCatalogOnly { return "仅目录" }
        if book.isChaptersOnly { return "本机章节" }
        return "\(book.cachedChapterCount) 章离线"
    }

    private func cacheBadgeText(for book: WebNovelCachedBookItem?) -> String? {
        guard let book else { return nil }
        if book.isCatalogOnly { return "仅目录" }
        if book.cachedChapterCount > 0 { return "已缓存 \(book.cachedChapterCount) 章" }
        return nil
    }

    private func refreshCurrentSection() async {
        await reloadCachedBooks()
        switch selectedSection {
        case .favorites:
            await favorites.refresh(account: auth.username)
            if auth.username != nil {
                await readingHistory.refresh(account: auth.username)
            }
        case .history:
            await readingHistory.refresh(account: auth.username)
        case .cached:
            break
        }
    }

    @MainActor
    private func reloadCachedBooks() async {
        let scope = accountScope
        isLoadingCached = true
        cachedLoadError = nil
        defer { if scope == accountScope { isLoadingCached = false } }
        do {
            async let snapshots = readerSettings.offlineChapters.catalogSnapshots(account: scope)
            async let entries = readerSettings.offlineChapters.entries(account: scope)
            let loadedSnapshots = await snapshots
            let loadedEntries = try await entries
            guard scope == accountScope, !Task.isCancelled else { return }
            cachedBooks = WebNovelBookshelfLogic.cachedBooks(snapshots: loadedSnapshots, entries: loadedEntries)
        } catch {
            guard scope == accountScope, !Task.isCancelled else { return }
            cachedLoadError = error.localizedDescription
        }
    }

    private func continueReading(_ candidate: WebNovelContinueReadingCandidate) {
        guard !isResolvingContinue else { return }
        let scope = accountScope
        let identity = auth.sessionIdentity
        isResolvingContinue = true
        Task {
            defer { isResolvingContinue = false }
            let cachedItem = cachedSummaryByID[candidate.novel.id]
            let catalogSnapshot: Novel?
            if let existing = cachedItem?.catalogSnapshot {
                catalogSnapshot = existing
            } else {
                catalogSnapshot = await readerSettings.offlineChapters.cachedCatalog(bookID: candidate.novel.id, account: scope)
            }
            let cachedChapterIDs = await readerSettings.offlineChapters.cachedChapterIDs(bookID: candidate.novel.id, account: scope)
            let cachedEntries = cachedItem?.cachedChapters ?? []
            guard scope == accountScope, identity == auth.sessionIdentity else { return }

            let offlineResolution = WebNovelBookshelfLogic.resolveOfflineResume(
                candidate: candidate,
                catalog: catalogSnapshot,
                cachedChapterIDs: cachedChapterIDs,
                cachedChapters: cachedEntries
            )

            switch offlineResolution {
            case .openCatalogChapter(let novel, let chapterIndex):
                openReader(novel: novel, chapterIndex: chapterIndex)
                return
            case .openCachedEntry(let novel, let entry):
                openCachedEntry(bookID: novel.id, bookTitle: novel.title, catalog: catalogSnapshot, entry: entry)
                return
            case .uncachedOffline(let catalog, _, let targetIndex, let targetTitle, let cachedChapters):
                // 目标章节未缓存：先尝试联网解析，联网失败时绝不自动跳章或改写进度，交由用户手动选章。
                if let onlineTarget = await resolveOnlineContinue(candidate: candidate, identity: identity, scope: scope) {
                    guard scope == accountScope, identity == auth.sessionIdentity else { return }
                    openReader(novel: onlineTarget.novel, chapterIndex: onlineTarget.chapterIndex)
                    return
                }
                guard scope == accountScope, identity == auth.sessionIdentity else { return }
                uncachedPrompt = UncachedResumePrompt(
                    bookID: candidate.novel.id,
                    bookTitle: candidate.novel.title,
                    catalog: catalog,
                    targetChapterTitle: targetTitle ?? candidate.chapterTitle,
                    targetChapterIndex: targetIndex ?? candidate.chapterIndex,
                    cachedChapters: cachedChapters
                )
            }
        }
    }

    private func resolveOnlineContinue(
        candidate: WebNovelContinueReadingCandidate,
        identity: AccountSessionIdentity?,
        scope: String
    ) async -> (novel: Novel, chapterIndex: Int)? {
        if let cloudItem = candidate.cloudItem, let account = identity?.account {
            if let continuation = try? await readingHistory.continuation(for: cloudItem, account: account) {
                try? await readerSettings.offlineChapters.saveCatalog(continuation.novel, account: scope)
                let resolvedIndex: Int
                if continuation.didResolveCloudPosition {
                    resolvedIndex = continuation.chapterIndex
                } else if let targetID = candidate.chapterID,
                          let idx = continuation.novel.chapters.firstIndex(where: { $0.id == targetID }) {
                    resolvedIndex = idx
                } else if let idx = candidate.chapterIndex, continuation.novel.chapters.indices.contains(idx) {
                    resolvedIndex = idx
                } else {
                    resolvedIndex = continuation.chapterIndex
                }
                return (continuation.novel, resolvedIndex)
            }
        }
        guard let providerId = candidate.novel.providerId, let novelId = candidate.novel.novelId else { return nil }
        guard let fetched = try? await libraryDeps.catalog.novel(providerId: providerId, novelId: novelId),
              !fetched.chapters.isEmpty else { return nil }
        try? await readerSettings.offlineChapters.saveCatalog(fetched, account: scope)
        if let targetID = candidate.chapterID,
           let idx = fetched.chapters.firstIndex(where: { $0.id == targetID }) {
            return (fetched, idx)
        }
        if let idx = candidate.chapterIndex, fetched.chapters.indices.contains(idx) {
            return (fetched, idx)
        }
        return nil
    }

    private func openCachedEntry(
        bookID: String,
        bookTitle: String,
        catalog: Novel?,
        entry: WebNovelCachedChapterSummary
    ) {
        let scope = accountScope
        Task {
            if let catalog,
               let idx = catalog.chapters.firstIndex(where: { $0.id == entry.chapterID }) {
                openReader(novel: catalog, chapterIndex: idx)
                return
            }
            guard let chapter = await readerSettings.offlineChapters.cachedChapter(entryID: entry.entryID, account: scope) else {
                actionError = "无法读取该已缓存章节，请重新缓存后再试。"
                return
            }
            guard scope == accountScope else { return }
            let parts = bookID.split(separator: "/").map(String.init)
            let providerId = parts.count >= 3 && parts[0] == "remote" ? parts[1] : nil
            let novelId = parts.count >= 3 && parts[0] == "remote" ? parts[2...].joined(separator: "/") : nil
            let offlineNovel = Novel(
                id: bookID,
                title: bookTitle,
                author: providerId ?? "本机缓存",
                summary: "当前展示本机已缓存章节正文。",
                genres: [],
                chapters: [chapter],
                accent: .moss,
                providerId: providerId,
                novelId: novelId
            )
            openReader(novel: offlineNovel, chapterIndex: 0)
        }
    }

    private func openReader(novel: Novel, chapterIndex: Int) {
        if let browseReading {
            browseReading(.online(novel, chapterIndex))
        } else {
            directReadingTarget = DirectReadingTarget(novel: novel, chapterIndex: chapterIndex)
        }
    }

    private func removeFavorite(_ novel: Novel) {
        guard let identity = auth.sessionIdentity else { return }
        Task {
            guard auth.sessionIdentity == identity else { return }
            do { try await favorites.remove(novel, account: identity.account) }
            catch { if auth.sessionIdentity == identity { actionError = error.localizedDescription } }
        }
    }

    private func deleteHistoryEntry(_ entry: WebNovelHistoryEntry) {
        let scope = accountScope
        if let cloudItem = entry.cloudItem, let identity = auth.sessionIdentity {
            Task {
                guard auth.sessionIdentity == identity else { return }
                do { try await readingHistory.delete(cloudItem, account: identity.account) }
                catch { if auth.sessionIdentity == identity { actionError = error.localizedDescription } }
            }
        } else {
            readingHistory.deleteLocalRecord(novelID: entry.id, accountScope: scope)
        }
    }

    private func clearBookCache(_ book: WebNovelCachedBookItem) {
        let scope = accountScope
        Task {
            do {
                try await readerSettings.offlineChapters.remove(account: scope, bookID: book.id)
                guard scope == accountScope else { return }
                await reloadCachedBooks()
            } catch {
                guard scope == accountScope else { return }
                actionError = error.localizedDescription
            }
        }
    }

    static func relativeTime(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - 顶部继续阅读横卡

private struct WebNovelContinueCard: View {
    let candidate: WebNovelContinueReadingCandidate
    let isResolving: Bool
    let onContinue: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            BrowseDetailLink(destination: .novel(candidate.novel)) {
                HStack(spacing: 12) {
                    WebNovelCoverView(novel: candidate.novel, width: 52, height: 72, elevated: true)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("继续阅读")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(NoveliaStyle.brandGreen)
                            if !candidate.isFavorited {
                                Text("未收藏")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(NoveliaStyle.muted)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(NoveliaStyle.muted.opacity(0.12), in: Capsule())
                            }
                        }
                        Text(candidate.novel.title)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(NoveliaStyle.ink)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(subtitleText)
                            .font(NoveliaStyle.fontCaption)
                            .foregroundStyle(NoveliaStyle.muted)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onContinue) {
                Group {
                    if isResolving {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    } else {
                        Text("继续")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(minWidth: 54, minHeight: 34)
                .padding(.horizontal, 12)
                .background(NoveliaStyle.brandGreen, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isResolving)
            .accessibilityLabel("继续阅读《\(candidate.novel.title)》")
            .accessibilityIdentifier("web-novel-continue-button")
        }
        .padding(12)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
    }

    private var subtitleText: String {
        let time = WebNovelBookshelfView.relativeTime(candidate.readAt)
        if let title = candidate.chapterTitle, !title.isEmpty {
            return "\(title) · \(time)"
        }
        if let idx = candidate.chapterIndex {
            return "第 \(idx + 1) 章 · \(time)"
        }
        return "最近阅读 · \(time)"
    }
}

// MARK: - 书架列表行

private struct WebNovelShelfRow: View {
    enum BadgeTone { case accent, muted }

    let novel: Novel
    let subtitle: String
    var badgeText: String? = nil
    var badgeTone: BadgeTone = .accent

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            WebNovelCoverView(novel: novel, width: 48, height: 66)
            VStack(alignment: .leading, spacing: 4) {
                Text(novel.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !novel.author.isEmpty {
                    Text(novel.author)
                        .font(NoveliaStyle.fontFootnote)
                        .foregroundStyle(NoveliaStyle.muted)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text(subtitle)
                        .font(NoveliaStyle.fontCaption)
                        .foregroundStyle(NoveliaStyle.muted.opacity(0.9))
                        .lineLimit(1)
                    if let badgeText {
                        Text(badgeText)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(badgeTone == .accent ? NoveliaStyle.brandGreen : NoveliaStyle.muted)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                (badgeTone == .accent ? NoveliaStyle.brandGreen : NoveliaStyle.muted).opacity(0.12),
                                in: Capsule()
                            )
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(NoveliaStyle.muted.opacity(0.45))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusMedium)
        .contentShape(Rectangle())
    }
}

// MARK: - 封面网格单元

private struct WebNovelGridCell: View {
    let novel: Novel
    let subtitle: String
    var badgeText: String? = nil
    var badgeTone: WebNovelShelfRow.BadgeTone = .accent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 用透明占位锁定 96:134 封面比例，避免封面内文字行数不同撑开高度。
            Color.clear
                .aspectRatio(96.0 / 134.0, contentMode: .fit)
                .overlay {
                    WebNovelCoverView(novel: novel, width: nil, height: nil)
                        .equatable()
                }
                .overlay(alignment: .topTrailing) {
                    if let badgeText {
                        Text(badgeText)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(
                                (badgeTone == .accent ? NoveliaStyle.brandGreen : Color.black.opacity(0.62)),
                                in: Capsule()
                            )
                            .padding(6)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity)

            Text(novel.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(NoveliaStyle.ink)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(height: 34, alignment: .topLeading)
            Text(subtitle)
                .font(NoveliaStyle.fontMicro)
                .foregroundStyle(NoveliaStyle.muted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
    }
}

// MARK: - 续读章节未缓存提示（不自动跳章、不改写进度）

private struct UncachedResumeChapterSheet: View {
    @Environment(\.dismiss) private var dismiss
    let bookTitle: String
    let targetChapterTitle: String?
    let targetChapterIndex: Int?
    let catalog: Novel?
    let cachedChapters: [WebNovelCachedChapterSummary]
    let onSelectCachedChapter: (WebNovelCachedChapterSummary) -> Void
    let onOpenCatalog: (Novel) -> Void

    private var targetLabel: String {
        if let targetChapterTitle, !targetChapterTitle.isEmpty { return "《\(targetChapterTitle)》" }
        if let targetChapterIndex { return "第 \(targetChapterIndex + 1) 章" }
        return "上次阅读章节"
    }

    var body: some View {
        CompatNavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("续读章节未缓存", systemImage: "wifi.slash")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(NoveliaStyle.warning)
                        Text("《\(bookTitle)》的\(targetLabel)尚未下载到本机，当前无法联网加载。为保护你的阅读进度，不会自动跳转到其他章节。")
                            .font(NoveliaStyle.fontBody)
                            .foregroundStyle(NoveliaStyle.muted)
                    }
                    .padding(.vertical, 4)
                }

                if !cachedChapters.isEmpty {
                    Section("手动选择本机已缓存章节") {
                        ForEach(cachedChapters) { entry in
                            Button {
                                onSelectCachedChapter(entry)
                            } label: {
                                HStack {
                                    Text(entry.title)
                                        .font(NoveliaStyle.fontBody)
                                        .foregroundStyle(NoveliaStyle.ink)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(entry.bytes), countStyle: .file))
                                        .font(NoveliaStyle.fontCaption)
                                        .foregroundStyle(NoveliaStyle.muted)
                                }
                            }
                        }
                    }
                } else {
                    Section {
                        Text("本书目前没有已下载的离线章节正文。")
                            .font(NoveliaStyle.fontBody)
                            .foregroundStyle(NoveliaStyle.muted)
                    }
                }

                if let catalog {
                    Section {
                        Button("查看已缓存目录") {
                            onOpenCatalog(catalog)
                        }
                        .foregroundStyle(NoveliaStyle.brandGreen)
                    }
                }
            }
            .navigationTitle("无法离线续读")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 无目录快照时的本机已缓存章节列表

private struct WebNovelLocalCachedChaptersSheet: View {
    @Environment(\.dismiss) private var dismiss
    let book: WebNovelCachedBookItem
    let onSelectChapter: (WebNovelCachedChapterSummary) -> Void

    var body: some View {
        CompatNavigationStack {
            List {
                Section {
                    Text("当前仅保存了本机章节正文，没有完整目录快照。选择以下已缓存章节即可离线阅读。")
                        .font(NoveliaStyle.fontFootnote)
                        .foregroundStyle(NoveliaStyle.muted)
                }
                Section("本机已缓存章节（\(book.cachedChapters.count) 章）") {
                    ForEach(book.cachedChapters) { entry in
                        Button {
                            onSelectChapter(entry)
                        } label: {
                            HStack {
                                Text(entry.title)
                                    .font(NoveliaStyle.fontBody)
                                    .foregroundStyle(NoveliaStyle.ink)
                                    .lineLimit(2)
                                Spacer(minLength: 8)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(entry.bytes), countStyle: .file))
                                    .font(NoveliaStyle.fontCaption)
                                    .monospacedDigit()
                                    .foregroundStyle(NoveliaStyle.muted)
                            }
                        }
                    }
                }
            }
            .navigationTitle(book.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
