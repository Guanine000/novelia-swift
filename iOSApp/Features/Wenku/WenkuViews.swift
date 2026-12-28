import SwiftUI

// 同一查询或作品在不同登录周期内的收藏状态可能不同。
private struct WenkuTaskKey: Equatable {
    let value: String
    let session: AccountSessionIdentity?
    var level: WenkuCatalogLevel = .all
}

private extension WenkuCatalogLevel {
    var title: String {
        switch self {
        case .all: "全部小说"
        case .lightNovel: "轻小说"
        case .lightLiterature: "轻文学"
        case .literature: "文学"
        case .nonfiction: "非小说"
        case .adultMale: "R18男性向"
        case .adultFemale: "R18女性向"
        }
    }
}

struct WenkuView: View {
    @EnvironmentObject private var auth: AccountAuthStore
    @EnvironmentObject private var localLibrary: WenkuLocalLibraryStore
    @EnvironmentObject private var store: WenkuStore
    @State private var query = ""
    @State private var selectedLevel = WenkuCatalogLevel.all
    private var levels: [WenkuCatalogLevel] { WenkuCatalogLevel.available(to: auth.novelClaims) }
    private var level: WenkuCatalogLevel { levels.contains(selectedLevel) ? selectedLevel : .all }

    private var levelMenu: some View {
        Menu {
            Picker("文库分级", selection: $selectedLevel) {
                ForEach(levels, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
        } label: {
            Label(level == .all ? "筛选" : level.title,
                  systemImage: level == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                .font(.subheadline).lineLimit(1).minimumScaleFactor(0.85).frame(minHeight: 44)
        }
        .tint(NoveliaStyle.brandGreen)
        .accessibilityLabel("文库分级")
        .accessibilityValue(level.title)
        .accessibilityIdentifier("wenku-level")
    }

    @FocusState private var searchFocused: Bool
    @StateObject private var searchHistory = SearchHistoryStore(scope: .discoverWenku)
    /// 嵌入“发现”页时不设置自己的导航标题。
    private let embedded: Bool
    private let tabs: AnyView?

    init(initialQuery: String = "", embedded: Bool = false, tabs: AnyView? = nil) {
        _query = State(initialValue: initialQuery)
        self.embedded = embedded
        self.tabs = tabs
    }

    var body: some View {
        if embedded {
            content
        } else {
            content
                .navigationTitle("文库")
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(searchFocused ? NoveliaStyle.brandGreen : NoveliaStyle.muted)
                TextField("搜索文库作品", text: $query)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .onSubmit {
                        searchFocused = false
                        searchHistory.record(query)
                    }
                    .font(.system(size: 14))
                    .textInputAutocapitalization(.never)
                    .compatAutocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(NoveliaStyle.muted) }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .noveliaCard(cornerRadius: NoveliaStyle.radiusMedium, isSelected: searchFocused)
            .padding(.horizontal, 16)
            .padding(.top, 6)
            if searchFocused && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                SearchHistoryStrip(store: searchHistory) { term in
                    query = term
                    searchFocused = false
                    searchHistory.record(term)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            HStack(spacing: 10) {
                if let tabs { tabs } else {
                BrowseListLink {
                    WenkuFavoritesView()
                        .environmentObject(store)
                        .environmentObject(localLibrary)
                } label: {
                    Label("文库收藏", systemImage: "heart")
                }
                .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
                levelMenu
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)
            WenkuNovelList(novels: store.novels, loading: store.isLoading, error: store.errorMessage,
                           filtersBlocked: true,
                           pager: .init(page: store.page, pageCount: store.pageCount) { target in
                               Task { await store.goTo(page: target) }
                           },
                           onSearch: { searchFocused = true },
                           reload: { await store.goTo(page: store.page) })
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .environmentObject(store)
        .task {
            await localLibrary.refreshMissingMetadata()
        }
        .onValueChange(of: levels) { _, options in
            if !options.contains(selectedLevel) { selectedLevel = .all }
        }
        .onValueChange(of: auth.sessionIdentity) { _, _ in selectedLevel = .all }
        .task(id: WenkuTaskKey(value: query, session: auth.sessionIdentity, level: level)) {
            guard !store.hasLoaded(query, level: level) else { return }
            if searchFocused {
                do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
            }
            guard !Task.isCancelled else { return }
            await store.search(query, level: level)
        }
    }
}

/// 文库收藏（与网络小说收藏分开保存，并同步到 Novelia 网页端）。
struct WenkuFavoritesView: View {
    @EnvironmentObject private var auth: AccountAuthStore
    @EnvironmentObject private var store: WenkuStore
    @State private var showsFolders = false

    var body: some View {
        Group {
            if auth.username == nil {
                CompatUnavailable {
                    Label("登录后同步文库收藏", systemImage: "person.crop.circle.badge.checkmark")
                } description: {
                    Text("文库收藏与网络小说收藏分开保存，并同步到 Novelia 网页端。")
                } actions: {
                    Button("登录 Novelia 账号") { auth.isLoginPresented = true }
                        .buttonStyle(.borderedProminent).tint(NoveliaStyle.brandGreen)
                }
            } else if store.isLoadingFavorites && store.favorites.isEmpty {
                ProgressView("正在同步文库收藏…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = store.favoriteErrorMessage, store.favorites.isEmpty {
                CompatUnavailable {
                    Label("无法加载文库收藏", systemImage: "heart")
                } description: {
                    Text(error)
                } actions: {
                    Button("重试") { Task { await store.refreshFavorites(account: auth.username) } }
                        .buttonStyle(.borderedProminent).tint(NoveliaStyle.brandGreen)
                }
            } else if store.favorites.isEmpty {
                CompatUnavailable("文库收藏为空", systemImage: "books.vertical", description: Text("搜索文库作品后，在详情页添加收藏。"))
            } else {
                WenkuNovelList(
                    novels: store.favorites, loading: false, error: store.favoriteErrorMessage,
                    filtersBlocked: false, pager: nil,
                    loadMore: store.canLoadMoreFavorites ? (
                        isLoading: store.isLoadingMoreFavorites,
                        action: { await store.loadMoreFavorites(account: auth.username) }
                    ) : nil
                ) { await store.refreshFavorites(account: auth.username) }
            }
        }
        .padding(.top, 8)
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .navigationTitle("文库收藏")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .compatTopBarTrailing) {
                if auth.username != nil {
                    Button("收藏夹") { showsFolders = true }
                }
            }
        }
        .compatSheet(isPresented: $showsFolders) {
            CloudFolderEditor(folders: store.folders,
                              create: { try await store.createFolder(title: $0) },
                              rename: { try await store.renameFolder(id: $0, title: $1) },
                              delete: { try await store.deleteFolder(id: $0, account: auth.username) })
        }
        .task(id: auth.sessionIdentity) { await store.refreshFavoritesIfNeeded(account: auth.username) }
    }
}

private struct WenkuNovelList: View {
    @Environment(\.browseSelection) private var keyboardSelect
    @Environment(\.browseSelectedID) private var keyboardSelectedID
    struct Pager {
        let page: Int
        let pageCount: Int
        let select: (Int) -> Void
    }

    @EnvironmentObject private var blocked: BlockedTagsStore
    @EnvironmentObject private var localLibrary: WenkuLocalLibraryStore
    let novels: [WenkuNovelOutline]
    let loading: Bool
    let error: String?
    /// 搜索结果按标签屏蔽过滤；收藏保持原样。
    let filtersBlocked: Bool
    /// 搜索结果按页浏览；收藏按需逐页追加加载。
    let pager: Pager?
    var loadMore: (isLoading: Bool, action: () async -> Void)? = nil
    var onSearch: (() -> Void)? = nil
    let reload: () async -> Void
    /// 封面网格是文库浏览的默认形态；列表保留给偏好文字信息的场景，选择记在本机。
    @AppStorage("discover.wenkuLayout") private var layout: LibraryBooksLayout = .grid

    /// 搜索结果按标签屏蔽过滤后的可见作品；收藏不过滤。
    private var visibleNovels: [WenkuNovelOutline] {
        novels.filter { !filtersBlocked || !blocked.hides(blocked.wenkuTags[$0.id] ?? []) }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    Color.clear.frame(height: 0).id(Self.topAnchor)
                    if loading && novels.isEmpty {
                        ProgressView("正在搜索文库…").padding(36)
                    } else if let error, novels.isEmpty {
                        CompatUnavailable {
                            Label("文库请求失败", systemImage: "wifi.exclamationmark")
                        } description: {
                            Text(error)
                        } actions: {
                            Button("重试") { Task { await reload() } }
                                .buttonStyle(.borderedProminent)
                                .tint(NoveliaStyle.brandGreen)
                        }
                    } else if novels.isEmpty {
                        CompatUnavailable("没有找到作品", systemImage: "books.vertical", description: Text("换个关键词试试。"))
                    }
                    if !visibleNovels.isEmpty {
                        HStack {
                            Spacer()
                            Button {
                                layout = layout == .list ? .grid : .list
                            } label: {
                                Image(systemName: layout == .list ? "square.grid.2x2" : "list.bullet")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(NoveliaStyle.muted)
                                    .frame(width: 32, height: 32)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel(layout == .list ? "文库列表切换为网格" : "文库网格切换为列表")
                        }
                    }
                    if layout == .grid {
                        WenkuNovelGrid(novels: visibleNovels)
                            .environmentObject(localLibrary)
                    } else {
                        ForEach(visibleNovels) { novel in
                            BrowseDetailLink(destination: .wenku(novel)) {
                                WenkuNovelRow(novel: novel)
                            }
                            .id("wenku:" + novel.id)
                            .buttonStyle(.plain)
                        }
                    }
                    if let error, !novels.isEmpty {
                        Text(error).font(.footnote).foregroundStyle(NoveliaStyle.danger).padding()
                    }
                    if let loadMore {
                        if loadMore.isLoading {
                            HStack { Spacer(); ProgressView("正在加载更多收藏…"); Spacer() }
                                .padding(.vertical, 8)
                        } else {
                            Button("加载更多收藏") { Task { await loadMore.action() } }
                                .font(.system(size: 13, weight: .semibold))
                                .tint(NoveliaStyle.brandGreen)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                    }
                    if let pager, pager.pageCount > 1 || pager.page > 1 {
                        PageNavigator(page: pager.page, pageCount: pager.pageCount, isLoading: loading,
                                      onSelect: pager.select)
                            .padding(.top, 8)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 20)
            }
            .refreshable { await reload() }
            .pageKeyboardActions(browseKeyboardActions(
                destinations: visibleNovels.map(BrowseDestination.wenku), selectedID: keyboardSelectedID,
                select: keyboardSelect, read: nil, search: { onSearch?() },
                scrollTo: { id in withAnimation { proxy.scrollTo(id, anchor: .center) } })
                .filter { onSearch != nil || $0.input != "f" })
            // 翻页后回到顶部，像网页端一样从新一页的第一部作品开始看。
            .onValueChange(of: pager?.page) { _, _ in proxy.scrollTo(Self.topAnchor, anchor: .top) }
        }
    }

    private static let topAnchor = "wenku-list-top"
}

/// 文库作品的封面网格：三列自适应，封面比例与书库网格一致；收藏角标沿用列表的心形标识。
/// 网格展示中文标题，原名与收藏状态进详情页查看，保持封面驱动的浏览密度。
struct WenkuNovelGrid: View {
    @EnvironmentObject private var localLibrary: WenkuLocalLibraryStore
    let novels: [WenkuNovelOutline]

    private let columns = [GridItem(.adaptive(minimum: 96, maximum: 140), spacing: 14)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
            ForEach(novels) { novel in
                BrowseDetailLink(destination: .wenku(novel)) {
                    WenkuNovelGridCell(novel: novel)
                }
                .id("wenku:" + novel.id)
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 6)
    }
}

private struct WenkuNovelGridCell: View {
    let novel: WenkuNovelOutline

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topTrailing) {
                CoverImage(url: novel.cover.flatMap(URL.init(string:))) {
                    RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall).fill(NoveliaStyle.brandGreen.opacity(0.12))
                        .overlay(Image(systemName: "book.closed").foregroundStyle(NoveliaStyle.brandGreen))
                }
                .aspectRatio(96.0 / 134.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall))
                .shadow(color: .black.opacity(0.08), radius: 3, x: 0, y: 2)
                if novel.favored != nil {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(NoveliaStyle.brandGreen)
                        .padding(4)
                        .background(Circle().fill(NoveliaStyle.paper))
                        .offset(x: 4, y: -4)
                        .accessibilityLabel("已收藏")
                }
            }
            .frame(maxWidth: .infinity)
            // 与书库网格一致：书名预留两行高度，标题行数不同也不会让封面错位。
            Text(novel.displayTitle)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(NoveliaStyle.ink)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(height: 34, alignment: .topLeading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(novel.displayTitle + (novel.favored != nil ? "，已收藏" : ""))
        .accessibilityHint("打开文库详情")
        .accessibilityAddTraits(.isButton)
    }
}

struct WenkuNovelRow: View {
    let novel: WenkuNovelOutline

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CoverImage(url: novel.cover.flatMap(URL.init(string:))) {
                RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall).fill(NoveliaStyle.brandGreen.opacity(0.12))
                    .overlay(Image(systemName: "book.closed").foregroundStyle(NoveliaStyle.brandGreen))
            }
            .frame(width: 60, height: 84).noveliaBookCoverStyle(cornerRadius: NoveliaStyle.radiusSmall, elevated: false)
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(novel.displayTitle)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(NoveliaStyle.ink)
                        .lineLimit(2)
                    if !novel.title.isEmpty && novel.title != novel.displayTitle {
                        Text(novel.title)
                            .font(.system(size: 12))
                            .foregroundStyle(NoveliaStyle.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                HStack(spacing: 8) {
                    Text("文库小说")
                        .font(.system(size: 11))
                        .foregroundStyle(NoveliaStyle.muted.opacity(0.9))
                    if novel.favored != nil {
                        Label("已收藏", systemImage: "heart.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(NoveliaStyle.brandGreen)
                    }
                }
            }
            .frame(minHeight: 84, alignment: .top)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(NoveliaStyle.muted.opacity(0.45))
                .padding(.top, 4)
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(NoveliaStyle.hairline)
                .frame(height: 0.5)
                .padding(.leading, 74)
                .allowsHitTesting(false)
        }
    }
}

struct WenkuDetailView: View {
    @EnvironmentObject private var blocked: BlockedTagsStore
    @EnvironmentObject private var auth: AccountAuthStore
    @EnvironmentObject private var store: WenkuStore
    @EnvironmentObject private var localLibrary: WenkuLocalLibraryStore
    let outline: WenkuNovelOutline
    @State private var detail: WenkuNovelDetail?
    @State private var error: String?
    @State private var isLoading = true
    @State private var downloadRequest: WenkuDownloadRequest?
    @State private var favoriteError: String?

    @EnvironmentObject private var wenkuDeps: WenkuDependencies
    @EnvironmentObject private var readerSettings: ReaderSettings
    private var api: any WenkuCatalogService { wenkuDeps.wenku }

    @EnvironmentObject private var libraryState: LibraryStateStore
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var reversed = false
    @State private var compactTitle = false
    @State private var gallery: Gallery?
    @State private var updatingFavorite = false

    private struct Gallery: Identifiable {
        let id = UUID()
        let covers: [WenkuCoverPage]
    }

    var body: some View {
        Group {
            if let detail {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            header(detail)
                                .workTitleVisibility($compactTitle)
                                .onAppear { blocked.rememberWenku(id: detail.id, tags: detail.keywords) }
                            WorkIntroduction(summary: detail.introduction, tags: detail.keywords, wenku: true)
                            links(detail)
                            volumesSection(detail).id("wenku-volumes")
                        }
                        .padding(20).frame(maxWidth: 800).frame(maxWidth: .infinity)
                        .workBackdrop(url: detail.cover.flatMap(URL.init(string:)))
                    }
                    .coordinateSpace(name: "work-scroll")
                    .safeAreaInset(edge: .bottom, spacing: 0) { actionBar(detail, proxy: proxy) }
                }
            } else if isLoading {
                ScrollView {
                    VStack(spacing: 16) {
                        NoveliaListSkeletonCard(showsCover: true)
                        ForEach(0..<3, id: \.self) { _ in
                            NoveliaListSkeletonCard(showsCover: false)
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: 800)
                    .frame(maxWidth: .infinity, alignment: .top)
                }
            } else {
                CompatUnavailable("无法加载作品", systemImage: "wifi.exclamationmark", description: Text(error ?? "请稍后重试。"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .navigationTitle(compactTitle ? (detail?.displayTitle ?? outline.displayTitle) : "文库小说")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: WenkuTaskKey(value: outline.id, session: auth.sessionIdentity)) {
            await loadDetail()
        }
        .fullScreenCover(item: $gallery) { item in
            VolumeArtViewer(covers: item.covers)
        }
        .compatSheet(item: $downloadRequest) { request in
            WenkuDownloadSheet(
                detail: request.detail,
                volume: request.volume,
                defaults: readerSettings.defaults
            )
            .environmentObject(localLibrary)
        }
        .alert("收藏失败", isPresented: Binding(get: { favoriteError != nil }, set: { if !$0 { favoriteError = nil } })) {
            Button("好", role: .cancel) { favoriteError = nil }
        } message: { Text(favoriteError ?? "") }
    }

    @ViewBuilder private func header(_ detail: WenkuNovelDetail) -> some View {
        let art = Button {
            if let cover = detail.cover { gallery = Gallery(covers: [WenkuCoverPage(title: detail.displayTitle, source: cover)]) }
        } label: {
            CoverImage(url: detail.cover.flatMap(URL.init(string:))) {
                NoveliaStyle.brandGreen.opacity(0.12)
                    .overlay(Image(systemName: "book.closed.fill").font(.title).foregroundStyle(NoveliaStyle.brandGreen))
            }
            .frame(width: 108, height: 151)
            .noveliaBookCoverStyle(cornerRadius: 6, elevated: true)
        }.accessibilityLabel("查看作品封面").disabled(detail.cover == nil)
        let info = VStack(alignment: .leading, spacing: 7) {
            Text(detail.displayTitle).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if detail.title != detail.displayTitle {
                Text(detail.title).font(.footnote).foregroundStyle(.secondary)
            }
            if !detail.authors.isEmpty { metadataSearchLinks(label: "作者", values: detail.authors) }
            if !detail.artists.isEmpty { metadataSearchLinks(label: "画师", values: detail.artists) }
            if let publisher = detail.publisher, !publisher.isEmpty { metadataSearchValue(label: "出版社", value: publisher) }
            if let imprint = detail.imprint, !imprint.isEmpty { metadataSearchValue(label: "文库", value: imprint) }
            HStack {
                if !detail.level.isEmpty { Text("分级 " + detail.level) }
                if !detail.volumes.isEmpty { Text("\(detail.volumes.count) 卷") }
            }.font(.footnote).foregroundStyle(.secondary)
            if let updated = latestUpdateText(detail.latestPublishAt) {
                Text(updated).font(.caption).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 14) { art; info }
        } else {
            HStack(alignment: .top, spacing: 16) { art; info }
        }
    }

    private func links(_ detail: WenkuNovelDetail) -> some View {
        let linked = detail.webIds.compactMap(LinkedWebNovel.init)
        return WorkLinks {
            if let first = linked.first {
                if linked.count == 1 {
                    BrowseDetailLink(destination: .novel(first.novel)) { WorkAction("网络版", "globe") }
                } else {
                    NavigationLink {
                        List(linked, id: \.self) { item in
                            BrowseDetailLink(destination: .novel(item.novel)) { Text(item.providerTitle + " · " + item.novelId) }
                        }.navigationTitle("相关网络小说")
                    } label: { WorkAction("网络版", "globe") }
                }
            }
            if !detail.volumes.isEmpty {
                Button { showCovers(detail) } label: { WorkAction("卷封面", "photo.on.rectangle") }
            }
            NavigationLink {
                NovelCommentsView(title: detail.displayTitle, subjectKey: "wenku-\(detail.id)")
            } label: { WorkAction("评论区", "text.bubble") }
        }
    }

    private func showCovers(_ detail: WenkuNovelDetail) {
        gallery = Gallery(covers: detail.volumes.map { publication in
            let title = publication.titleZh.flatMap { $0.isEmpty ? nil : $0 } ?? publication.title
            let source = publication.coverHires.flatMap { $0.isEmpty ? nil : $0 } ?? publication.cover
            return WenkuCoverPage(title: title, source: source)
        })
    }

    private func favoriteTapped(_ detail: WenkuNovelDetail) {
        NoveliaHaptics.light()
        guard let identity = auth.sessionIdentity else { auth.isLoginPresented = true; return }
        guard !updatingFavorite else { return }
        updatingFavorite = true
        Task {
            defer { updatingFavorite = false }
            guard auth.sessionIdentity == identity else { return }
            let target = WenkuNovelOutline(
                id: detail.id,
                title: detail.title,
                titleZh: detail.titleZh,
                cover: detail.cover,
                favored: detail.favored
            )
            do {
                try await store.toggleFavorite(target, account: identity.account)
                guard auth.sessionIdentity == identity else { return }
                let folder = store.favorites.first(where: { $0.id == detail.id })?.favored
                self.detail = withFavorite(detail, folderID: folder)
                favoriteError = nil
            }
            catch { if auth.sessionIdentity == identity { favoriteError = error.localizedDescription } }
        }
    }

    private func latestUpdateText(_ timestamp: Int64?) -> String? {
        guard let timestamp, timestamp > 0 else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        return "最新更新：\(date.formatted(date: .numeric, time: .omitted))"
    }

    private func metadataSearchValue(label: String, value: String) -> some View {
        HStack(spacing: 4) {
            Text("\(label)：")
                .font(.caption)
                .foregroundStyle(NoveliaStyle.muted)
            NavigationLink {
                WenkuView(initialQuery: "\"\(value)\"")
            } label: {
                HStack(spacing: 4) {
                    Text(value).lineLimit(2)
                    Image(systemName: "magnifyingglass").font(.system(size: 9, weight: .semibold))
                }
                .font(.caption)
                .foregroundStyle(NoveliaStyle.brandGreen)
            }
            .buttonStyle(.plain)
        }
    }

    private func metadataSearchLinks(label: String, values: [String]) -> some View {
        ForEach(values.indices, id: \.self) { index in metadataSearchValue(label: label, value: values[index]) }
    }

    private func localBook(_ entry: LocalWenkuEPUB) -> LibraryBook {
        LibraryBook(origin: .wenku(entry), fileURL: localLibrary.fileURL(for: entry), coverURL: localLibrary.coverFileURL(for: entry))
    }

    private func actionBar(_ detail: WenkuNovelDetail, proxy: ScrollViewProxy) -> some View {
        let books = localLibrary.books.filter { $0.parentWenkuID == detail.id && $0.volumeID != nil }.map(localBook)
        let recent = books.compactMap { book in libraryState.status(for: book).lastReadAt.map { (book, $0) } }
            .max { $0.1 < $1.1 }?.0
        let target = recent ?? (books.count == 1 ? books.first : nil)
        let active = localLibrary.activeDownloadKeys.filter { $0.hasPrefix(detail.id + "/") }.count
        return WorkBar {
            Button { favoriteTapped(detail) } label: {
                WorkTool(detail.favored == nil ? "收藏" : "已收藏", detail.favored == nil ? "heart" : "heart.fill")
            }.disabled(updatingFavorite).accessibilityLabel(detail.favored == nil ? "收藏文库" : "已收藏")
            if let target {
                Button { withAnimation { proxy.scrollTo("wenku-volumes", anchor: .top) } } label: { WorkTool("选卷", "list.bullet") }
                BrowseReadingLink(destination: .library(target)) {
                    WorkPrimary(recent == nil ? "阅读本地卷" : "继续阅读", target.title)
                }
            } else {
                Button { withAnimation { proxy.scrollTo("wenku-volumes", anchor: .top) } } label: {
                    WorkPrimary(detail.volumeJp.isEmpty ? "暂无可下载分卷" : "选择分卷", active > 0 ? "\(active) 卷下载中" : "")
                }.disabled(detail.volumeJp.isEmpty).opacity(detail.volumeJp.isEmpty ? 0.55 : 1)
            }
        }
    }

    private func volumesSection(_ detail: WenkuNovelDetail) -> some View {
        let volumes = reversed ? Array(detail.volumeJp.reversed()) : detail.volumeJp
        return LazyVStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("分卷").font(.title3.bold())
                Text("原文 \(detail.volumeJp.count) 卷 · 译文 \(detail.volumeZh.count) 卷")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(reversed ? "倒序 ↓" : "正序 ↑") { reversed.toggle() }.font(.footnote).frame(minHeight: 44)
            }
            if volumes.isEmpty { Text("当前没有可下载的原文卷。").foregroundStyle(.secondary) }
            ForEach(volumes) { volume in
                volumeRow(detail, volume)
                Divider()
            }
        }
    }

    private func volumeRow(_ detail: WenkuNovelDetail, _ volume: WenkuVolumeAvailability) -> some View {
        let local = localLibrary.books.first { $0.parentWenkuID == detail.id && $0.volumeID == volume.volumeId }
        let key = detail.id + "/" + volume.volumeId
        let active = localLibrary.activeDownloadKeys.contains(key)
        let count = WenkuTranslator.allCases.map { volume.count(for: $0) }.max() ?? 0
        // 出版物和下载文件各有自己的目录。分卷始终显示服务器的原始标识，便于区分不同版本。
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: volume.volumeId)
                    .font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                Text(local != nil ? "已下载" : (count > 0 ? "译文最多 \(count) 段" : "仅原文"))
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("译源详情") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("有译文的章节：\(volume.total)")
                        ForEach(WenkuTranslator.allCases) { source in Text("\(source.title)　\(volume.count(for: source))") }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.font(.caption).fixedSize(horizontal: false, vertical: true)
                if let problem = localLibrary.downloadErrors[key] { Text(problem).font(.caption).foregroundStyle(NoveliaStyle.danger) }
            }
            Spacer(minLength: 0)
            VStack {
                if let local {
                    BrowseReadingLink(destination: .library(localBook(local))) { Text("阅读") }
                        .buttonStyle(.bordered).accessibilityLabel("阅读本地卷")
                }
                Button { downloadRequest = WenkuDownloadRequest(detail: detail, volume: volume) } label: {
                    Text(active ? "下载中" : (local == nil ? "下载" : "重新下载")).font(.footnote)
                }.buttonStyle(.bordered).accessibilityLabel(active ? "下载中" : "下载 EPUB")
            }.tint(NoveliaStyle.brandGreen)
        }.padding(.vertical, 12)
    }

    private func loadDetail() async {
        let identity = auth.sessionIdentity
        detail = nil
        isLoading = true
        defer { if auth.sessionIdentity == identity { isLoading = false } }
        do {
            let loaded = try await api.wenkuNovel(id: outline.id)
            guard !Task.isCancelled, auth.sessionIdentity == identity else { return }
            detail = loaded
            error = nil
        } catch {
            guard !Task.isCancelled, auth.sessionIdentity == identity else { return }
            self.error = error.localizedDescription
        }
    }

    private func withFavorite(_ old: WenkuNovelDetail, folderID: String?) -> WenkuNovelDetail {
        WenkuNovelDetail(id: old.id, title: old.title, titleZh: old.titleZh, cover: old.cover, authors: old.authors, artists: old.artists, keywords: old.keywords, publisher: old.publisher, imprint: old.imprint, latestPublishAt: old.latestPublishAt, level: old.level, introduction: old.introduction, webIds: old.webIds, volumes: old.volumes, glossary: old.glossary, visited: old.visited, favored: folderID, volumeZh: old.volumeZh, volumeJp: old.volumeJp)
    }
}

/// 文库详情页里指向对应「网络小说」详情的跳转目标，服务端返回形如 "syosetu/n8803hp"。
private struct LinkedWebNovel: Hashable {
    let providerId: String
    let novelId: String

    init?(_ raw: String) {
        let parts = raw.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        providerId = parts[0]
        novelId = parts[1]
    }

    var providerTitle: String { NovelProviderMetadata.name(providerId) }

    /// 占位 Novel：详情页加载后会补齐标题、简介与章节。
    var novel: Novel {
        Novel(
            id: "remote/\(providerId)/\(novelId)",
            title: "正在加载…",
            author: providerTitle,
            summary: "",
            genres: [],
            chapters: [],
            accent: .ocean,
            providerId: providerId,
            novelId: novelId
        )
    }
}

private struct WenkuDownloadRequest: Identifiable {
    let detail: WenkuNovelDetail
    let volume: WenkuVolumeAvailability

    var id: String { "\(detail.id)/\(volume.volumeId)" }
}

private struct WenkuDownloadSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var localLibrary: WenkuLocalLibraryStore
    let detail: WenkuNovelDetail
    let volume: WenkuVolumeAvailability
    private let defaults: UserDefaults
    @State private var storedPreferences: WenkuDownloadPreferences
    @State private var mode: WenkuEPUBMode
    @State private var translator: WenkuTranslator
    @State private var hasCustomTranslatorSelection: Bool
    @State private var translationsMode: WenkuTranslationsMode = .priority
    @EnvironmentObject private var intake: WenkuEPUBIntake
    @EnvironmentObject private var queue: DownloadQueue

    @EnvironmentObject private var wenkuDeps: WenkuDependencies
    private var api: any NovelDownloadService { wenkuDeps.downloads }
    private var downloadKey: String { "\(detail.id)/\(volume.volumeId)" }
    private var isDownloading: Bool { localLibrary.activeDownloadKeys.contains(downloadKey) }
    private var errorMessage: String? { localLibrary.downloadErrors[downloadKey] }
    private var finished: Bool { localLibrary.completedDownloadKeys.contains(downloadKey) && !isDownloading }

    init(detail: WenkuNovelDetail, volume: WenkuVolumeAvailability, defaults: UserDefaults = .standard) {
        self.detail = detail
        self.volume = volume
        self.defaults = defaults
        let saved = WenkuDownloadPreferences.load(from: defaults)
        let available = WenkuTranslator.allCases.filter { volume.count(for: $0) > 0 }
        let resolvedTranslator = saved.resolvedTranslator(availableTranslators: available)
        _storedPreferences = State(initialValue: saved)
        _mode = State(initialValue: saved.resolvedMode)
        _translator = State(initialValue: resolvedTranslator.translator)
        _hasCustomTranslatorSelection = State(initialValue: resolvedTranslator.isCustomSelection)
    }

    private var availableTranslators: [WenkuTranslator] {
        WenkuTranslator.allCases.filter { volume.count(for: $0) > 0 }
    }

    var body: some View {
        CompatNavigationStack {
            Form {
                Section("卷") {
                    Text(verbatim: volume.volumeId).accessibilityIdentifier("wenku-download-volume-id")
                    Text("有译文的章节：\(volume.total)")
                }
                Section("下载内容") {
                    Picker("内容", selection: Binding(
                        get: { mode },
                        set: { newValue in
                            guard newValue != .original else { return }
                            mode = newValue
                            storedPreferences.mode = newValue
                            storedPreferences.save(to: defaults)
                        }
                    )) {
                        ForEach(WenkuEPUBMode.allCases) { option in
                            Text(option.title).tag(option).disabled(option == .original)
                        }
                    }
                    Text("原文单独 EPUB 目前受 Novelia 上游接口限制，暂时不可下载；译文和双语文件可用。")
                        .font(.footnote).foregroundStyle(NoveliaStyle.warning)
                }
                Section("翻译源") {
                    if availableTranslators.isEmpty {
                        Text("此卷暂无可用翻译源，上游目前也未提供原文单独 EPUB 下载接口。")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Picker(
                            "翻译源",
                            selection: Binding(
                                get: { translator },
                                set: { newValue in
                                    translator = newValue
                                    hasCustomTranslatorSelection = true
                                    storedPreferences.translator = newValue
                                    storedPreferences.save(to: defaults)
                                }
                            )
                        ) {
                            ForEach(availableTranslators) { source in
                                Text("\(source.title)（\(volume.count(for: source)) 段）").tag(source)
                            }
                        }
                    }
                }
                if isDownloading {
                    Section("下载进度") {
                        if let pending = queue.pendingIntakes.first(where: { $0.id == "wenku:\(downloadKey)" }) {
                            Button("待确认入库 · 立即处理") { intake.show(queue, selected: pending.id) }
                        } else {
                            NovelFileTransferProgressView(progress: localLibrary.downloadProgress[downloadKey] ?? .waiting)
                        }
                    }
                }
                if let errorMessage { Section { Text(errorMessage).font(.footnote).foregroundStyle(NoveliaStyle.danger) } }
                if finished { Section { Label("下载完成，可在“书库”中阅读或导出", systemImage: "checkmark.circle.fill").foregroundStyle(.green) } }
                Section {
                    if isDownloading {
                        Button(role: .destructive) {
                            localLibrary.cancelDownload(key: downloadKey)
                        } label: {
                            HStack {
                                Spacer()
                                Text("取消下载")
                                Spacer()
                            }
                        }
                    } else {
                        Button {
                            guard mode == .translated || mode == .originalThenTranslation || mode == .translationThenOriginal else { return }
                            let filenameTranslators = hasCustomTranslatorSelection ? [translator] : WenkuTranslator.websiteDefaultPriority
                            let filename = mode.websiteDownloadFilename(
                                volumeId: volume.volumeId,
                                translationsMode: translationsMode,
                                translators: filenameTranslators,
                                authors: detail.authors
                            )
                            let request = DownloadRequestSnapshot.Volume(
                                parentID: detail.id, parentTitle: detail.displayTitle, volumeID: volume.volumeId,
                                filename: filename, title: "\(detail.displayTitle) · \(volume.volumeId)",
                                mode: mode.rawValue, translator: translator.rawValue, packaging: translationsMode.rawValue,
                                translators: filenameTranslators.map(\.rawValue), authors: detail.authors)
                            localLibrary.startVolume(request, api: api, intake: intake)
                        } label: {
                            HStack {
                                Spacer()
                                Text("下载到本地")
                                Spacer()
                            }
                        }
                        .disabled(availableTranslators.isEmpty)
                    }
                }
            }
            .navigationTitle("下载 EPUB")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .compatTopBarLeading) { Button("关闭") { dismiss() } }
            }
        }
    }
}

private extension Optional where Wrapped == String {
    var isNilOrEmpty: Bool { self?.isEmpty ?? true }
}

private struct WenkuCoverPage {
    let title: String
    let source: String
}

private struct VolumeArtViewer: View {
    let covers: [WenkuCoverPage]
    @State private var selected = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        TabView(selection: $selected) {
            ForEach(covers.indices, id: \.self) { index in
                VolumeArtPage(source: covers[index].source).tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .safeAreaInset(edge: .bottom) {
            if covers.indices.contains(selected) {
                Text(verbatim: covers[selected].title)
                    .font(.subheadline).multilineTextAlignment(.center)
                    .foregroundStyle(.white).padding()
            }
        }
        .background(Color.black.ignoresSafeArea())
        .safeAreaInset(edge: .top) {
            HStack {
                Text("\(selected + 1) / \(covers.count)").monospacedDigit()
                Spacer()
                Button("完成") { dismiss() }.frame(minHeight: 44)
            }.foregroundStyle(.white).padding(.horizontal)
        }
    }
}

private struct VolumeArtPage: View {
    let source: String
    @State private var image: UIImage?
    @State private var failed = false
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else if failed { Text("封面加载失败").foregroundStyle(.white) }
            else { ProgressView().tint(.white) }
        }.task(id: source) {
            guard let url = URL(string: source) else { failed = true; return }
            let loaded = await CoverImageLoader.shared.image(for: url, maxPixelSize: 2048)
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
        }
    }
}

extension WenkuLocalLibraryStore {
    /// 首次入队和恢复共用原始分卷 ID 与翻译配置。出版物封面不参与分卷定位。
    func startVolume(_ volume: DownloadRequestSnapshot.Volume, api: any NovelDownloadService,
                     intake: WenkuEPUBIntake) {
        let translators = volume.translators.compactMap(WenkuTranslator.init(rawValue:))
        guard translators.count == volume.translators.count,
              let mode = WenkuEPUBMode(rawValue: volume.mode),
              let translator = WenkuTranslator(rawValue: volume.translator),
              let packaging = WenkuTranslationsMode(rawValue: volume.packaging),
              volume.filename == mode.websiteDownloadFilename(volumeId: volume.volumeID, translationsMode: packaging,
                                                               translators: translators, authors: volume.authors) else { return }
        startDownload(key: "\(volume.parentID)/\(volume.volumeID)", filename: volume.filename, title: volume.title,
                      parentWenkuID: volume.parentID, parentWenkuTitle: volume.parentTitle, volumeID: volume.volumeID,
                      recovery: volume, fetch: { destination in
            try await api.downloadWenkuEPUB(to: destination, novelId: volume.parentID, volumeId: volume.volumeID,
                                            mode: mode, translator: translator, filenameTranslators: translators,
                                            filenameAuthors: volume.authors, translationsMode: packaging)
        }, prepareForIntake: { [weak downloadQueue] url in
            guard let downloadQueue else { throw CancellationError() }
            return try await intake.preparedFile(at: url, id: "wenku:\(volume.parentID)/\(volume.volumeID)", queue: downloadQueue)
        })
    }
}
