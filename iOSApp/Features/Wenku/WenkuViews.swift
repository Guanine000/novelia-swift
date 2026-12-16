import SwiftUI

// 同一查询或作品在不同登录周期内的收藏状态可能不同。
private struct WenkuTaskKey: Equatable {
    let value: String
    let session: AccountSessionIdentity?
}

struct WenkuView: View {
    @EnvironmentObject private var auth: AccountAuthStore
    @EnvironmentObject private var localLibrary: WenkuLocalLibraryStore
    @EnvironmentObject private var store: WenkuStore
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @StateObject private var searchHistory = SearchHistoryStore(scope: .discoverWenku)
    /// 嵌入“发现”页时不设置自己的导航标题。
    private let embedded: Bool

    init(initialQuery: String = "", embedded: Bool = false) {
        _query = State(initialValue: initialQuery)
        self.embedded = embedded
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
                BrowseListLink {
                    WenkuFavoritesView()
                        .environmentObject(store)
                        .environmentObject(localLibrary)
                } label: {
                    DiscoverShortcutChip(title: "文库收藏", systemImage: "heart.fill", tint: Color.pink, compact: true)
                }
                .buttonStyle(.plain)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 6)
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
        .task(id: WenkuTaskKey(value: query, session: auth.sessionIdentity)) {
            guard !store.hasLoaded(query) else { return }
            do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
            await store.search(query)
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
        .sheet(isPresented: $showsFolders) {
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

    var body: some View {
        Group {
            if let detail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header(detail)
                            .onAppear { blocked.rememberWenku(id: detail.id, tags: detail.keywords) }
                        if !linkedWebNovels(detail.webIds).isEmpty {
                            relatedWebNovelsSection(detail)
                        }
                        if detail.title != detail.displayTitle || latestUpdateText(detail.latestPublishAt) != nil {
                            VStack(alignment: .leading, spacing: 5) {
                                if detail.title != detail.displayTitle {
                                    Text("原名：\(detail.title)")
                                        .font(.caption)
                                        .foregroundStyle(NoveliaStyle.muted)
                                        .lineLimit(2)
                                }
                                if let latestUpdate = latestUpdateText(detail.latestPublishAt) {
                                    Label(latestUpdate, systemImage: "clock")
                                        .font(.caption)
                                        .foregroundStyle(NoveliaStyle.muted)
                                }
                            }
                        }
                        if !detail.introduction.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("简介").font(.headline)
                                Text(detail.introduction).font(.system(size: 14)).lineSpacing(5)
                            }
                        }
                        if !detail.keywords.isEmpty {
                            VStack(alignment: .leading, spacing: 11) {
                                HStack(spacing: 8) {
                                    Text("标签").font(.system(size: 19, weight: .bold, design: .rounded))
                                    Spacer(minLength: 6)
                                    TagBlockingMenu(tags: detail.keywords)
                                }
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), alignment: .leading)], alignment: .leading, spacing: 9) {
                                    ForEach(detail.keywords, id: \.self) { tag in
                                        Text(tag)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(blocked.contains(tag) ? NoveliaStyle.muted : NoveliaStyle.ink)
                                            .lineLimit(1)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .background(NoveliaStyle.card, in: Capsule())
                                    }
                                }
                            }
                        }
                        if !detail.volumes.isEmpty {
                            volumeCoverGallery(detail.volumes)
                        }
                        NavigationLink {
                            NovelCommentsView(title: detail.displayTitle, subjectKey: "wenku-\(detail.id)")
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "text.bubble").font(.title3)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("评论区").font(.headline)
                                    Text("查看或参与 Novelia 文库讨论")
                                        .font(.caption).foregroundStyle(NoveliaStyle.muted)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption)
                            }
                            .padding(14)
                            .background(NoveliaStyle.brandGreen.opacity(0.08), in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium))
                        }
                        .buttonStyle(.plain)
                        volumesSection(detail)
                    }
                    .padding(18)
                    .frame(maxWidth: 800)
                    .frame(maxWidth: .infinity, alignment: .top)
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
        .navigationTitle(detail?.displayTitle ?? outline.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: WenkuTaskKey(value: outline.id, session: auth.sessionIdentity)) {
            await loadDetail()
        }
        .sheet(item: $downloadRequest) { request in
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

    private func header(_ detail: WenkuNovelDetail) -> some View {
        let shape = RoundedRectangle(cornerRadius: NoveliaStyle.radiusLarge, style: .continuous)
        return HStack(alignment: .top, spacing: 16) {
            CoverImage(url: detail.cover.flatMap(URL.init(string:))) {
                RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall, style: .continuous)
                    .fill(NoveliaStyle.brandGreen.opacity(0.14))
                    .overlay(Image(systemName: "book.closed.fill").font(.title).foregroundStyle(NoveliaStyle.brandGreen))
            }
            .frame(width: 118, height: 164)
            .noveliaBookCoverStyle(cornerRadius: NoveliaStyle.radiusSmall, elevated: true)
            VStack(alignment: .leading, spacing: 8) {
                Text(detail.displayTitle)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(NoveliaStyle.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if !detail.authors.isEmpty { metadataSearchLinks(label: "作者", values: detail.authors) }
                if !detail.artists.isEmpty { metadataSearchLinks(label: "画师", values: detail.artists) }
                if !detail.publisher.isNilOrEmpty, let publisher = detail.publisher {
                    metadataSearchLinks(label: "出版社", values: [publisher])
                }
                if !detail.imprint.isNilOrEmpty, let imprint = detail.imprint {
                    metadataSearchValue(label: "文库", value: imprint)
                }
                HStack(spacing: 6) {
                    Text(detail.level)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(NoveliaStyle.brandGreen)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(NoveliaStyle.brandGreen.opacity(0.12), in: Capsule())
                    if !detail.volumes.isEmpty {
                        Text("\(detail.volumes.count) 卷")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(NoveliaStyle.muted)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(NoveliaStyle.muted.opacity(0.12), in: Capsule())
                    }
                }
                Spacer(minLength: 4)
                Button {
                    NoveliaHaptics.light()
                    guard let identity = auth.sessionIdentity else { auth.isLoginPresented = true; return }
                    Task {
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
                } label: {
                    Label(detail.favored == nil ? "收藏文库" : "已收藏", systemImage: detail.favored == nil ? "heart" : "heart.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .foregroundStyle(detail.favored == nil ? .white : NoveliaStyle.brandGreen)
                        .background(detail.favored == nil ? NoveliaStyle.brandGreen : NoveliaStyle.brandGreen.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background {
            ZStack {
                NoveliaStyle.card
                if let url = detail.cover.flatMap(URL.init(string:)) {
                    CoverImage(url: url) { Color.clear }
                        .scaledToFill()
                        .blur(radius: 42)
                        .opacity(0.24)
                        .allowsHitTesting(false)
                }
                Rectangle().fill(.ultraThinMaterial).opacity(0.68)
            }
        }
        .clipShape(shape)
        .overlay(shape.stroke(NoveliaStyle.hairline, lineWidth: 0.75).allowsHitTesting(false))
        .shadow(color: NoveliaStyle.cardShadowColor, radius: 12, x: 0, y: 4)
        // 根视图全局开启文本选择时，选择手势会吞掉作者/出版社搜索链接文字上的点按。
        .textSelection(.disabled)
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
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(NoveliaStyle.muted)
            ForEach(values.indices, id: \.self) { index in
                let value = values[index]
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
    }

    private func volumeCoverGallery(_ volumes: [WenkuVolumeMetadata]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 8) {
                ForEach(Array(volumes.enumerated()), id: \.offset) { item in
                    let volume = item.element
                    CoverImage(url: URL(string: volume.coverHires ?? volume.cover)) {
                        RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall)
                            .fill(NoveliaStyle.brandGreen.opacity(0.1))
                            .overlay {
                                Image(systemName: "book.closed")
                                    .font(.title2)
                                    .foregroundStyle(NoveliaStyle.brandGreen)
                            }
                    }
                    .frame(width: 112, height: 154)
                    .clipShape(RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall))
                    .accessibilityLabel(volume.titleZh ?? volume.title)
                }
            }
        }
        .compatScrollIndicatorsHidden()
    }

    private func relatedWebNovelsSection(_ detail: WenkuNovelDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("相关网络小说").font(.headline)
            ForEach(linkedWebNovels(detail.webIds), id: \.self) { linked in
                BrowseDetailLink(destination: .novel(linked.novel)) {
                    HStack(spacing: 12) {
                        Image(systemName: "globe.asia.australia").font(.title3)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(linked.providerTitle).font(.headline)
                            Text(linked.novelId)
                                .font(.caption)
                                .foregroundStyle(NoveliaStyle.muted)
                                .lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }
                    .padding(14)
                    .background(NoveliaStyle.brandGreen.opacity(0.08), in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func linkedWebNovels(_ webIds: [String]) -> [LinkedWebNovel] {
        webIds.compactMap(LinkedWebNovel.init)
    }

    private func volumesSection(_ detail: WenkuNovelDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("卷与翻译").font(.headline)
                Spacer()
                Text("原文 \(detail.volumeJp.count) 卷 · 译文 \(detail.volumeZh.count) 卷")
                    .font(.caption).foregroundStyle(NoveliaStyle.muted)
            }
            if detail.volumeJp.isEmpty {
                Text("当前没有可下载的原文卷。")
                    .font(.subheadline).foregroundStyle(NoveliaStyle.muted).padding(.vertical, 8)
            }
            ForEach(detail.volumeJp, id: \.volumeId) { volume in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(volume.volumeId).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                            Text("原文章节 (volume.total)").font(.caption).foregroundStyle(NoveliaStyle.muted)
                        }
                        Spacer()
                        if let local = localLibrary.books.first(where: { $0.parentWenkuID == detail.id && $0.volumeID == volume.volumeId }) {
                            BrowseReadingLink(destination: .library(LibraryBook(origin: .wenku(local), fileURL: localLibrary.fileURL(for: local), coverURL: localLibrary.coverFileURL(for: local)))) { Text("阅读本地卷") }
                                .buttonStyle(.bordered).tint(NoveliaStyle.brandGreen)
                        }
                        Button { downloadRequest = WenkuDownloadRequest(detail: detail, volume: volume) } label: {
                            Label("下载 EPUB", systemImage: "arrow.down.to.line")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.bordered).tint(NoveliaStyle.brandGreen)
                    }
                    HStack(spacing: 7) {
                        ForEach(WenkuTranslator.allCases) { translator in
                            Text("\(translator.title) \(volume.count(for: translator))")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(volume.count(for: translator) > 0 ? NoveliaStyle.ink : NoveliaStyle.muted)
                                .padding(.horizontal, 7).padding(.vertical, 4)
                                .background(Color.black.opacity(volume.count(for: translator) > 0 ? 0.07 : 0.035), in: Capsule())
                        }
                    }
                }
                .padding(12).background(NoveliaStyle.card, in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium))
            }
        }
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
    @StateObject private var intake = DownloadedEPUBIntake()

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
                Section("卷") { Text(volume.volumeId); Text("有译文的章节：\(volume.total)") }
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
                        NovelFileTransferProgressView(progress: localLibrary.downloadProgress[downloadKey] ?? .waiting)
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
                            let downloadAPI = api
                            let novelId = detail.id
                            let volumeId = volume.volumeId
                            let selectedMode = mode
                            let selectedTranslator = translator
                            let authors = detail.authors
                            let packagingMode = translationsMode
                            localLibrary.startDownload(
                                key: downloadKey,
                                filename: filename,
                                title: "\(detail.displayTitle) · \(volume.volumeId)",
                                parentWenkuID: detail.id,
                                parentWenkuTitle: detail.displayTitle,
                                volumeID: volume.volumeId,
                                fetch: { destination in
                                    try await downloadAPI.downloadWenkuEPUB(
                                        to: destination,
                                        novelId: novelId,
                                        volumeId: volumeId,
                                        mode: selectedMode,
                                        translator: selectedTranslator,
                                        filenameTranslators: filenameTranslators,
                                        filenameAuthors: authors,
                                        translationsMode: packagingMode
                                    )
                                },
                                prepareForIntake: { url in try await intake.preparedFile(at: url) }
                            )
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
            .downloadedEPUBIntakeAlert(intake)
            .onDisappear {
                intake.detachSheet()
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
