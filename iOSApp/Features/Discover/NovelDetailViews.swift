import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct NovelDetailView: View {
    @EnvironmentObject private var discoverDeps: DiscoverDependencies
    @EnvironmentObject private var readerSettings: ReaderSettings
    @EnvironmentObject private var auth: AccountAuthStore
    @EnvironmentObject private var favorites: FavoritesStore
    @EnvironmentObject private var webNovelDownloads: WebNovelDownloadStore
    let novel: Novel
    @State private var displayNovel: Novel
    @State private var isLoadingDetail = false
    @State private var detailError: String?
    @State private var cachedChapterIDs: Set<String> = []
    @State private var isUsingOfflineCatalog = false
    @State private var cloudLastReadChapterID: String?
    @State private var cloudFolders: [NoveliaCloudFolder] = []
    @State private var showCloudFavoriteOptions = false
    @State private var favoriteError: String?
    @State private var showFavoriteError = false
    /// 读取收藏夹、加入或取消收藏进行中；期间禁用收藏按钮，避免连点重复请求。
    @State private var isUpdatingFavorite = false
    @State private var downloadRequest: Novel?
    @AppStorage private var savedChapterIndex: Int?

    init(novel: Novel) {
        self.novel = novel
        _displayNovel = State(initialValue: novel)
        _savedChapterIndex = AppStorage(ReadingProgressStore.chapterKey(novelID: novel.id))
    }

    @EnvironmentObject private var prefs: ShelfPreferences
    @State private var editCover = false
    @State private var translations = false
    @State private var reversed = false
    @State private var compactTitle = false
    @State private var isSearchingCatalog = false
    @State private var catalogQuery = ""
    @State private var selectedCatalogRange: Int?
    @State private var didSelectCatalogRangeManually = false

    private static let catalogRangeSize = 100

    private var informationCard: some View {
        HStack(alignment: .top, spacing: 16) {
            if prefs.value.covers[novel.id] != nil && !dynamicTypeSize.isAccessibilitySize {
                Button { editCover = true } label: {
                    WebNovelCoverView(novel: displayNovel, width: 94, height: 131, elevated: true)
                }.accessibilityLabel("自定义封面")
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(verbatim: displayNovel.title)
                    .font(.title.bold()).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("novel-detail-title")
                if let original = displayNovel.distinctOriginalTitle {
                    Text(verbatim: original).font(.subheadline).foregroundStyle(.secondary)
                }
                Text(displayNovel.author).font(.subheadline.weight(.medium)).padding(.top, 6)
                HStack {
                    if let count = displayNovel.totalCharacters { Text("\(count.formatted()) 字") }
                    if !displayNovel.chapters.isEmpty { Text("\(displayNovel.chapters.count) 章") }
                    if let type = displayNovel.publicationType { Text(type) }
                }.font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var introduction: some View {
        WorkIntroduction(summary: displayNovel.summary, tags: displayNovel.genres, wenku: false)
    }

    private var quickLinks: some View {
        WorkLinks {
            if let id = displayNovel.wenkuId {
                NavigationLink {
                    WenkuDetailView(outline: WenkuNovelOutline(id: id, title: "正在加载…"))
                } label: { WorkAction("文库版", "books.vertical") }
            }
            if displayNovel.translationChapterCounts != nil {
                Button { translations = true } label: { WorkAction("译源进度", "chart.bar") }
            }
            if let provider = displayNovel.providerId, let id = displayNovel.novelId {
                NavigationLink {
                    NovelCommentsView(title: displayNovel.title, subjectKey: "web-\(provider)-\(id)")
                } label: { WorkAction("评论区", "text.bubble") }
            }
        }
    }

    private var translationPanel: some View {
        CompatNavigationStack {
            List {
                let total = displayNovel.chapters.count
                ForEach(NovelTranslationSource.allCases) { source in
                    let count = displayNovel.translationChapterCounts?[source] ?? 0
                    VStack(alignment: .leading, spacing: 8) {
                        HStack { Text(source.title); Spacer(); Text("\(count) / \(total) 章").foregroundStyle(.secondary) }
                        ProgressView(value: Double(min(count, total)), total: Double(max(1, total)))
                    }.padding(.vertical, 6)
                }
                Text("阅读时可在右上角设置中切换译源。").font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle("译源进度").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { translations = false } } }
        }.compatPresentationDetents(.height(390))
    }

    private var hasPosition: Bool { savedChapterIndex != nil || cloudLastReadChapterID != nil }

    private var continueChapterIndex: Int {
        if let id = cloudLastReadChapterID,
           let index = displayNovel.chapters.firstIndex(where: { $0.id == id }) { return index }
        return max(0, min(savedChapterIndex ?? 0, displayNovel.chapters.count - 1))
    }

    private var availableTranslationSources: [NovelTranslationSource] {
        guard let counts = displayNovel.translationChapterCounts else { return [] }
        return NovelTranslationSource.allCases.filter { (counts[$0] ?? 0) > 0 }
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 18) {
                            if geometry.size.width >= 800 && !dynamicTypeSize.isAccessibilitySize {
                                HStack(alignment: .top, spacing: 28) {
                                    informationCard.frame(width: 300)
                                    introduction.frame(maxWidth: .infinity, alignment: .leading)
                                }
                            } else {
                                informationCard
                                introduction
                            }
                            quickLinks
                        }
                        .padding(.top, 24)
                        .workTitleVisibility($compactTitle)
                        catalogHeader(proxy)
                        catalogStatus
                        chapterList
                    }
                    .padding(.horizontal, 20).padding(.bottom, 20)
                    .frame(maxWidth: geometry.size.width >= 800 ? 1040 : 760)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .workBackdrop(url: prefs.photoURL(novel.id))
                }
                .coordinateSpace(name: "work-scroll")
                .safeAreaInset(edge: .bottom, spacing: 0) { actionBar(proxy) }
            }
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .navigationTitle(compactTitle ? displayNovel.title : "作品详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .compatTopBarTrailing) {
                Button { editCover = true } label: { Image(systemName: "photo") }.accessibilityLabel("自定义封面")
            }
        }
        .compatSheet(isPresented: $editCover) { ShelfEditor(panel: .cover(displayNovel), books: []) }
        .compatSheet(isPresented: $translations) { translationPanel }
        .onValueChange(of: auth.sessionIdentity) { _, _ in
            editCover = false
            cloudLastReadChapterID = nil
            cachedChapterIDs = []
        }
        .task(id: DetailKey(book: novel.id, session: auth.sessionIdentity)) { await loadDetail() }
        .compatSheet(item: $downloadRequest) { requestedNovel in
            WebNovelDownloadSheet(
                novel: requestedNovel,
                availableSources: availableTranslationSources,
                defaults: readerSettings.defaults
            )
        }
        .confirmationDialog("收藏到网页端", isPresented: $showCloudFavoriteOptions, titleVisibility: .visible) {
            ForEach(cloudFolders) { folder in
                Button(folder.title) {
                    guard let identity = auth.sessionIdentity else { return }
                    isUpdatingFavorite = true
                    Task {
                        defer { isUpdatingFavorite = false }
                        guard auth.sessionIdentity == identity else { return }
                        do {
                            try await favorites.add(displayNovel, to: folder, account: identity.account)
                            guard auth.sessionIdentity == identity else { return }
                            displayNovel = displayNovel.settingCloudFavoriteFolder(folder.id)
                        }
                        catch { if auth.sessionIdentity == identity { presentFavoriteError(error) } }
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("选择 Novelia 网页端的收藏夹。")
        }
        .alert("网页收藏同步失败", isPresented: $showFavoriteError) {
            Button("好", role: .cancel) {}
            if auth.username == nil {
                Button("登录") { auth.isLoginPresented = true }
            }
        } message: {
            Text(favoriteError ?? "请稍后重试。")
        }
    }

    private struct DetailKey: Equatable {
        let book: String
        let session: AccountSessionIdentity?
    }

    @MainActor
    private func loadDetail() async {
        let identity = auth.sessionIdentity
        let offlineStore = readerSettings.offlineChapters
        let offlineAccount = auth.offlineAccountScope
        let ids = await offlineStore.cachedChapterIDs(bookID: novel.id, account: offlineAccount)
        guard !Task.isCancelled, identity == auth.sessionIdentity else { return }
        cachedChapterIDs = ids

        guard novel.isRemote, let providerId = novel.providerId, let novelId = novel.novelId else { return }
        let account = auth.username
        let api = discoverDeps.history
        isLoadingDetail = true
        detailError = nil
        defer { if identity == auth.sessionIdentity { isLoadingDetail = false } }
        do {
            let detail = try await api.novelForContinuation(providerId: providerId, novelId: novelId)
            guard !Task.isCancelled, auth.sessionIdentity == identity else { return }
            displayNovel = detail.novel
            cloudLastReadChapterID = detail.lastReadChapterID
            if !didSelectCatalogRangeManually {
                selectedCatalogRange = defaultCatalogRangeStart
            }
            isUsingOfflineCatalog = false
            favorites.updateStatus(from: detail.novel, account: account)
            try? await offlineStore.saveCatalog(detail.novel, account: offlineAccount)
            let chapters = await offlineStore.cachedChapterIDs(bookID: detail.novel.id, account: offlineAccount)
            guard !Task.isCancelled, identity == auth.sessionIdentity else { return }
            cachedChapterIDs = chapters
        } catch {
            let cached = await offlineStore.cachedCatalog(bookID: novel.id, account: offlineAccount)
            guard !Task.isCancelled, identity == auth.sessionIdentity else { return }
            if let cached {
                displayNovel = cached
                let chapters = await offlineStore.cachedChapterIDs(bookID: cached.id, account: offlineAccount)
                guard !Task.isCancelled, identity == auth.sessionIdentity else { return }
                cachedChapterIDs = chapters
                isUsingOfflineCatalog = true
                detailError = nil
            } else if !displayNovel.chapters.isEmpty {
                isUsingOfflineCatalog = true
                detailError = nil
            } else {
                isUsingOfflineCatalog = false
                detailError = error.localizedDescription
            }
        }
    }

    private var isCloudFavorite: Bool {
        favorites.contains(displayNovel) || favorites.folderID(for: displayNovel) != nil
    }

    private var defaultCatalogRangeStart: Int {
        guard hasPosition, displayNovel.chapters.count > 80 else { return 0 }
        return (continueChapterIndex / Self.catalogRangeSize) * Self.catalogRangeSize
    }

    private var catalogRanges: [Int] {
        let total = displayNovel.chapters.count
        guard total > 80 else { return [] }
        let starts = Array(stride(from: 0, to: total, by: Self.catalogRangeSize))
        return reversed ? starts.reversed() : starts
    }

    private var activeCatalogRangeStart: Int {
        let starts = catalogRanges
        guard !starts.isEmpty else { return 0 }
        if let selected = selectedCatalogRange, starts.contains(selected) {
            return selected
        }
        return defaultCatalogRangeStart
    }

    private var visibleChapterEntries: [(index: Int, chapter: NovelChapter)] {
        let all = Array(displayNovel.chapters.enumerated().map { (index: $0.offset, chapter: $0.element) })
        let trimmed = catalogQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let scoped: [(index: Int, chapter: NovelChapter)]
        if !trimmed.isEmpty {
            scoped = all.filter { $0.chapter.title.localizedCaseInsensitiveContains(trimmed) }
        } else if all.count > 80 {
            let start = activeCatalogRangeStart
            let end = min(start + Self.catalogRangeSize, all.count)
            scoped = Array(all[start..<end])
        } else {
            scoped = all
        }
        return reversed ? Array(scoped.reversed()) : scoped
    }

    private func catalogHeader(_ proxy: ScrollViewProxy) -> some View {
        let total = displayNovel.chapters.count
        let trimmed = catalogQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 10) {
            // 标题栏严格保持无框留白单行，避免窄屏下字块套框挤压换行。
            HStack(alignment: .center, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("目录")
                        .font(.title3.bold())
                        .foregroundStyle(NoveliaStyle.ink)
                        .fixedSize()
                    Text("\(total) 章")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(NoveliaStyle.muted)
                        .fixedSize()
                    if !cachedChapterIDs.isEmpty {
                        Text("已缓存 \(cachedChapterIDs.count)")
                            .font(.subheadline.weight(.medium).monospacedDigit())
                            .foregroundStyle(NoveliaStyle.brandGreen)
                            .fixedSize()
                    }
                }
                Spacer(minLength: 6)
                if total > 0 {
                    HStack(spacing: 14) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                isSearchingCatalog.toggle()
                                if !isSearchingCatalog { catalogQuery = "" }
                            }
                        } label: {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(isSearchingCatalog ? NoveliaStyle.brandGreen : NoveliaStyle.muted)
                                .frame(minWidth: 28, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isSearchingCatalog ? "收起章节搜索" : "搜索章节")

                        if hasPosition {
                            Button { locate(proxy) } label: {
                                Image(systemName: "scope")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(NoveliaStyle.ink)
                                    .frame(minWidth: 28, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("定位上次阅读")
                        }

                        Button(reversed ? "倒序 ↓" : "正序 ↑") { reversed.toggle() }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(NoveliaStyle.brandGreen)
                            .fixedSize()
                            .frame(minHeight: 44)
                    }
                }
            }

            if isSearchingCatalog {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14))
                        .foregroundStyle(NoveliaStyle.muted)
                    TextField("搜索全部 \(total) 章…", text: $catalogQuery)
                        .font(.subheadline)
                        .foregroundStyle(NoveliaStyle.ink)
                        .textInputAutocapitalization(.never)
                        .compatAutocorrectionDisabled()
                    if !catalogQuery.isEmpty {
                        Button { catalogQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(NoveliaStyle.muted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除章节搜索")
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                .padding(.bottom, 2)
            } else if total > 80 && trimmed.isEmpty {
                let starts = catalogRanges
                let activeStart = activeCatalogRangeStart
                let currentIndex = hasPosition ? continueChapterIndex : -1
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(starts, id: \.self) { start in
                            let end = min(start + Self.catalogRangeSize, total)
                            let isSelected = start == activeStart
                            let containsCurrent = currentIndex >= start && currentIndex < end
                            Button {
                                didSelectCatalogRangeManually = true
                                withAnimation(.easeInOut(duration: 0.16)) { selectedCatalogRange = start }
                            } label: {
                                HStack(spacing: 5) {
                                    Text("\(start + 1)–\(end)")
                                        .font(.footnote.weight(.medium).monospacedDigit())
                                    if containsCurrent {
                                        Circle()
                                            .fill(isSelected ? Color.white : NoveliaStyle.brandGreen)
                                            .frame(width: 5, height: 5)
                                    }
                                }
                                .foregroundStyle(isSelected ? Color.white : NoveliaStyle.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(isSelected ? NoveliaStyle.brandGreen : NoveliaStyle.card, in: Capsule())
                                .overlay(Capsule().strokeBorder(isSelected ? NoveliaStyle.brandGreen : NoveliaStyle.hairline, lineWidth: 0.75))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 6)
        .overlay(alignment: .bottom) {
            Rectangle().fill(NoveliaStyle.hairline).frame(height: 0.5)
        }
    }

    private func locate(_ proxy: ScrollViewProxy) {
        let index = continueChapterIndex
        guard displayNovel.chapters.indices.contains(index) else { return }
        if !catalogQuery.isEmpty { catalogQuery = "" }
        if displayNovel.chapters.count > 80 {
            selectedCatalogRange = (index / Self.catalogRangeSize) * Self.catalogRangeSize
        }
        let targetID = displayNovel.chapters[index].id
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(targetID, anchor: .center) }
        }
    }

    @ViewBuilder private var catalogStatus: some View {
        if isUsingOfflineCatalog {
            HStack(spacing: 10) {
                Image(systemName: "wifi.slash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.warning)
                Text("当前无法联网，正在使用本地缓存目录（标记绿色图标的章节可离线阅读）。")
                    .font(NoveliaStyle.fontFootnote)
                    .foregroundStyle(NoveliaStyle.muted)
                Spacer(minLength: 6)
                Button("重试") { Task { await loadDetail() } }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.brandGreen)
                    .buttonStyle(.plain)
            }
            .padding(12)
            .noveliaCard(cornerRadius: NoveliaStyle.radiusMedium)
        }

        if isLoadingDetail {
            HStack { Spacer(); ProgressView("加载作品信息…"); Spacer() }
                .padding(.vertical, 16)
        } else if let detailError, !isUsingOfflineCatalog {
            CompatUnavailable {
                Label("作品信息加载失败", systemImage: "wifi.exclamationmark")
            } description: {
                Text(detailError)
            } actions: {
                Button("重试") { Task { await loadDetail() } }
                    .buttonStyle(.borderedProminent)
                    .tint(NoveliaStyle.brandGreen)
            }
        } else if displayNovel.chapters.isEmpty {
            Text("没有可阅读的章节。")
                .font(.system(size: 14))
                .foregroundStyle(NoveliaStyle.muted)
                .padding(.vertical, 12)
        }

    }

    @ViewBuilder private var chapterList: some View {
        // 倒序与百章分段只改变展示顺序和范围，阅读器始终接收原始目录下标。
        let entries = visibleChapterEntries
        let current = hasPosition ? continueChapterIndex : -1
        let trimmed = catalogQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if entries.isEmpty && !trimmed.isEmpty {
            Text("没有匹配“\(trimmed)”的章节")
                .font(.footnote)
                .foregroundStyle(NoveliaStyle.muted)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 28)
        } else {
            ForEach(entries, id: \.chapter.id) { index, chapter in
                let cached = cachedChapterIDs.contains(chapter.id)
                let active = index == current
                BrowseReadingLink(destination: .online(displayNovel, index)) {
                    chapterRowLabel(chapter: chapter, active: active, cached: cached)
                }
                .buttonStyle(.plain)
                .id(chapter.id)
                .disabled(isUsingOfflineCatalog && !cached)
            }
        }
    }

    @ViewBuilder
    private func chapterRowLabel(chapter: NovelChapter, active: Bool, cached: Bool) -> some View {
        if active {
            let anchor = OnlineChapterAnchor.read(readerSettings.defaults, book: displayNovel.id,
                                                  account: auth.offlineAccountScope, chapter: chapter.id)
            let badgeText = anchor.map { "上次读到 · \($0.label)" } ?? "上次读到"
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(chapter.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(NoveliaStyle.brandGreen)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 8) {
                        Text(badgeText)
                            .font(.footnote.weight(.medium).monospacedDigit())
                            .foregroundStyle(NoveliaStyle.brandGreen)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(NoveliaStyle.card, in: RoundedRectangle(cornerRadius: 5))
                        if let date = chapter.formattedUpdateDate {
                            Text(date)
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(NoveliaStyle.muted)
                        }
                    }
                }
                Spacer(minLength: 6)
                if cached {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(NoveliaStyle.brandGreen)
                        .accessibilityLabel("已离线缓存")
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(NoveliaStyle.brandGreen.opacity(0.7))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(minHeight: 58, alignment: .leading)
            .background(NoveliaStyle.brandGreen.opacity(0.11), in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium))
            .overlay(RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium).strokeBorder(NoveliaStyle.brandGreen.opacity(0.25), lineWidth: 1))
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(NoveliaStyle.brandGreen)
                    .frame(width: 3)
                    .padding(.vertical, 10)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        } else {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(chapter.title)
                        .font(.body)
                        .foregroundStyle(NoveliaStyle.ink)
                        .multilineTextAlignment(.leading)
                    if let date = chapter.formattedUpdateDate {
                        Text(date)
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(NoveliaStyle.muted)
                    }
                }
                Spacer(minLength: 8)
                if cached {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(NoveliaStyle.brandGreen)
                        .accessibilityLabel("已离线缓存")
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(NoveliaStyle.muted.opacity(0.45))
                }
            }
            .padding(.vertical, 12)
            .frame(minHeight: 54, alignment: .leading)
            .contentShape(Rectangle())
            // HStack 内的 Divider 会继承水平方向，显式限定为横向细线。
            .overlay(alignment: .bottom) {
                Rectangle().fill(NoveliaStyle.hairline).frame(height: 0.5)
            }
        }
    }

    private func actionBar(_ proxy: ScrollViewProxy) -> some View {
        let progress = webNovelDownloads.progress[displayNovel.id]
        let index = continueChapterIndex
        return VStack(spacing: 4) {
            if let error = webNovelDownloads.errors[displayNovel.id] {
                Text("下载失败：\(error)").font(.caption).foregroundStyle(NoveliaStyle.danger).lineLimit(2)
            }
            if let progress { Text(progress.downloadLabel).font(.caption).lineLimit(1) }
            WorkBar {
                if displayNovel.isRemote {
                    Button(action: favoriteTapped) {
                        WorkTool(isCloudFavorite ? "已收藏" : "收藏", isCloudFavorite ? "heart.fill" : "heart")
                    }.disabled(isLoadingDetail || isUpdatingFavorite)
                    .accessibilityLabel(isCloudFavorite ? "取消网页收藏" : "收藏到网页端")
                    Menu {
                        NavigationLink("离线章节") { OfflineChapterManagementView(novel: displayNovel) }
                        Button(webNovelDownloads.isDownloaded(displayNovel.id) ? "重新下载全书 EPUB / TXT" : "下载全书 EPUB / TXT") {
                            downloadRequest = displayNovel
                        }.disabled(progress != nil || displayNovel.chapters.isEmpty)
                    } label: { WorkTool(progress == nil ? "下载" : "下载中", "arrow.down.to.line") }
                }
                if displayNovel.chapters.indices.contains(index) {
                    let chapter = displayNovel.chapters[index]
                    if isUsingOfflineCatalog && !cachedChapterIDs.contains(chapter.id) {
                        Button {
                            if let first = displayNovel.chapters.first(where: { cachedChapterIDs.contains($0.id) }) {
                                withAnimation { proxy.scrollTo(first.id, anchor: .center) }
                            }
                        } label: {
                            WorkPrimary(cachedChapterIDs.isEmpty ? "暂无离线章节" : "选择离线章节", "目标章节未缓存")
                        }.disabled(cachedChapterIDs.isEmpty)
                    } else {
                        BrowseReadingLink(destination: .online(displayNovel, index)) {
                            let anchor = OnlineChapterAnchor.read(readerSettings.defaults, book: displayNovel.id,
                                account: auth.offlineAccountScope, chapter: chapter.id)
                            return WorkPrimary(hasPosition ? "继续阅读" : "开始阅读",
                                        anchor.map { "\($0.label) · \(chapter.title)" } ?? chapter.title)
                        }
                    }
                } else {
                    WorkPrimary(isLoadingDetail ? "加载中…" : "暂无章节", "").opacity(0.55)
                }
            }
        }.background(.regularMaterial)
    }

    private func favoriteTapped() {
        guard let identity = auth.sessionIdentity else {
            auth.isLoginPresented = true
            return
        }
        guard !isUpdatingFavorite else { return }
        if isCloudFavorite {
            isUpdatingFavorite = true
            Task {
                defer { isUpdatingFavorite = false }
                guard auth.sessionIdentity == identity else { return }
                do {
                    try await favorites.remove(displayNovel, account: identity.account)
                    guard auth.sessionIdentity == identity else { return }
                    displayNovel = displayNovel.settingCloudFavoriteFolder(nil)
                }
                catch { if auth.sessionIdentity == identity { presentFavoriteError(error) } }
            }
            return
        }
        isUpdatingFavorite = true
        Task {
            defer { isUpdatingFavorite = false }
            guard auth.sessionIdentity == identity else { return }
            do {
                let loaded = try await favorites.folders(account: identity.account)
                guard auth.sessionIdentity == identity else { return }
                cloudFolders = loaded
                if cloudFolders.isEmpty {
                    throw NoveliaFavoritesUIError.noFolders
                }
                showCloudFavoriteOptions = true
            } catch {
                if auth.sessionIdentity == identity { presentFavoriteError(error) }
            }
        }
    }

    private func presentFavoriteError(_ error: Error) {
        favoriteError = error.localizedDescription
        showFavoriteError = true
    }
}

private struct WebNovelDownloadSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var downloads: WebNovelDownloadStore
    let novel: Novel
    let availableSources: [NovelTranslationSource]
    private let defaults: UserDefaults

    @State private var storedPreferences: WebNovelDownloadPreferences
    @State private var language: WebNovelDownloadLanguage
    @State private var selectedSources: [NovelTranslationSource]
    @State private var translationsMode: WebNovelTranslationsPackaging
    @State private var fileType: WebNovelGeneratedFileKind
    @State private var chineseFilename: Bool
    @StateObject private var intake = DownloadedEPUBIntake()

    init(novel: Novel, availableSources: [NovelTranslationSource], defaults: UserDefaults = .standard) {
        self.novel = novel
        self.availableSources = availableSources
        self.defaults = defaults
        let saved = WebNovelDownloadPreferences.load(from: defaults)
        _storedPreferences = State(initialValue: saved)
        _language = State(initialValue: saved.resolvedLanguage(availableSources: availableSources))
        _selectedSources = State(initialValue: saved.resolvedTranslations(availableSources: availableSources))
        _translationsMode = State(initialValue: saved.translationsMode)
        _fileType = State(initialValue: saved.fileType)
        _chineseFilename = State(initialValue: saved.filenameLanguage == .chinese)
    }

    private func updatePreferences(_ mutate: (inout WebNovelDownloadPreferences) -> Void) {
        mutate(&storedPreferences)
        storedPreferences.save(to: defaults)
    }

    private var orderedSources: [NovelTranslationSource] {
        selectedSources + availableSources.filter { !selectedSources.contains($0) }
    }

    private var fileRequest: WebNovelFileDownload {
        WebNovelFileDownload(
            mode: language.mode,
            translations: language == .original ? [] : selectedSources,
            translationsMode: translationsMode,
            bilingualOrder: language.order,
            fileType: fileType,
            filenameLanguage: chineseFilename ? .chinese : .japanese
        )
    }

    private var progress: NovelFileTransferProgress? { downloads.progress[novel.id] }
    private var isDownloading: Bool { progress != nil }
    private var didFinish: Bool { downloads.completedNovelIDs.contains(novel.id) && !isDownloading }

    var body: some View {
        CompatNavigationStack {
            Form {
                Section("下载内容") {
                    Text(novel.title).font(.headline)
                    Text("通过 Novelia 官方整本下载接口获取文件，可在“书库”中阅读或导出。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("语言") {
                    Picker("语言", selection: Binding(
                        get: { language },
                        set: { newValue in
                            language = newValue
                            if !availableSources.isEmpty {
                                updatePreferences { $0.language = newValue }
                            }
                        }
                    )) {
                        ForEach(WebNovelDownloadLanguage.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(isDownloading || availableSources.isEmpty)
                    if availableSources.isEmpty {
                        Text("这本书还没有译文，只能下载原文。").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if language != .original {
                    Section("翻译") {
                        Picker("打包方式", selection: Binding(
                            get: { translationsMode },
                            set: { newValue in
                                translationsMode = newValue
                                updatePreferences { $0.translationsMode = newValue }
                            }
                        )) {
                            Text("优先").tag(WebNovelTranslationsPackaging.priority)
                            Text("并列").tag(WebNovelTranslationsPackaging.parallel)
                        }
                        .pickerStyle(.segmented)
                        ForEach(orderedSources) { source in
                            let selected = selectedSources.contains(source)
                            let count = novel.translationChapterCounts?[source] ?? 0
                            HStack(spacing: 8) {
                                Button {
                                    withAnimation {
                                        if selected { selectedSources.removeAll { $0 == source } }
                                        else { selectedSources.append(source) }
                                    }
                                    if !selectedSources.isEmpty {
                                        updatePreferences { $0.translations = selectedSources }
                                    }
                                } label: {
                                    HStack {
                                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(selected ? NoveliaStyle.brandGreen : NoveliaStyle.muted)
                                        Text("\(source.title)（\(count) 章）")
                                            .foregroundStyle(NoveliaStyle.ink)
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if selected, let index = selectedSources.firstIndex(of: source) {
                                    Button {
                                        withAnimation { moveSource(from: index, by: -1) }
                                    } label: {
                                        Image(systemName: "chevron.up")
                                            .frame(width: 28, height: 28)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.borderless)
                                    .disabled(index == 0)
                                    .accessibilityLabel("上移 \(source.title)")
                                    Button {
                                        withAnimation { moveSource(from: index, by: 1) }
                                    } label: {
                                        Image(systemName: "chevron.down")
                                            .frame(width: 28, height: 28)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.borderless)
                                    .disabled(index == selectedSources.count - 1)
                                    .accessibilityLabel("下移 \(source.title)")
                                }
                            }
                        }
                        Text(translationsMode == .parallel
                             ? "并列会按上面的顺序写入每个所选译源。中日是译文在前，日中是原文在前。"
                             : "优先按上面的顺序选用第一个已有译文。中日是译文在前，日中是原文在前。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .disabled(isDownloading)
                }
                Section("文件") {
                    Picker("文件", selection: Binding(
                        get: { fileType },
                        set: { newValue in
                            fileType = newValue
                            updatePreferences { $0.fileType = newValue }
                        }
                    )) {
                        Text("EPUB").tag(WebNovelGeneratedFileKind.epub)
                        Text("TXT").tag(WebNovelGeneratedFileKind.txt)
                    }
                    .pickerStyle(.segmented)
                    Toggle("中文文件名", isOn: Binding(
                        get: { chineseFilename },
                        set: { newValue in
                            chineseFilename = newValue
                            updatePreferences { $0.filenameLanguage = newValue ? .chinese : .japanese }
                        }
                    ))
                    Text("关闭后使用日文标题。官网生成的 EPUB 和 TXT 仍把插图标记写成原文，不嵌入图片。某些 EPUB 阅读器无法正确显示日文段落的浅色字体。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .disabled(isDownloading)
                if let progress {
                    Section("下载进度") {
                        NovelFileTransferProgressView(progress: progress)
                    }
                }
                if let error = downloads.errors[novel.id] {
                    Section { Text("下载失败：\(error)").font(.footnote).foregroundStyle(NoveliaStyle.danger) }
                }
                if didFinish {
                    Section { Label("\(fileType.title) 下载完成，可在“书库”中阅读或导出", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                }
                Section {
                    if isDownloading {
                        Button(role: .destructive) {
                            downloads.cancelDownload(novelID: novel.id)
                        } label: {
                            HStack {
                                Spacer()
                                Text("取消下载")
                                Spacer()
                            }
                        }
                    } else {
                        Button {
                            let request = fileRequest
                            downloads.startDownload(
                                novel,
                                mode: request.mode,
                                translationSource: request.effectiveTranslations.first,
                                file: request,
                                prepareForIntake: { url in
                                    if request.fileType == .txt { return url }
                                    return try await intake.preparedFile(at: url)
                                }
                            )
                        } label: {
                            HStack {
                                Spacer()
                                Text("开始下载")
                                Spacer()
                            }
                        }
                        .disabled(!fileRequest.isValid || (language != .original && availableSources.isEmpty))
                    }
                }
            }
            .downloadedEPUBIntakeAlert(intake)
            .onDisappear {
                intake.detachSheet()
            }
            .navigationTitle("下载全书")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .compatTopBarLeading) { Button("关闭") { dismiss() } }
            }
        }
    }

    private func moveSource(from index: Int, by offset: Int) {
        let target = index + offset
        guard selectedSources.indices.contains(index), selectedSources.indices.contains(target) else { return }
        selectedSources.swapAt(index, target)
        updatePreferences { $0.translations = selectedSources }
    }
}

/// 两类作品共享折叠和屏蔽操作，标签搜索仍进入各自的目录。
struct WorkIntroduction: View {
    @EnvironmentObject private var blocked: BlockedTagsStore
    let summary: String
    let tags: [String]
    let wenku: Bool
    @State private var expanded = false
    @State private var allTags = false
    @State private var summaryOverflow = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !summary.isEmpty {
                let text = Text(summary).font(.body).lineSpacing(5)
                text.lineLimit(expanded ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("novel-detail-introduction")
                    .background {
                        if !expanded {
                            // 以实际换行高度判断，窄屏和大字号下短简介也可能超过三行。
                            GeometryReader { clipped in
                                text.fixedSize(horizontal: false, vertical: true)
                                    .background {
                                        GeometryReader { full in
                                            let overflow = full.size.height > clipped.size.height + 0.5
                                            Color.clear.onAppear { summaryOverflow = overflow }
                                                .onValueChange(of: overflow) { _, value in summaryOverflow = value }
                                        }
                                    }.hidden().accessibilityHidden(true)
                            }
                        }
                    }
            }
            HStack(alignment: .center, spacing: 6) {
                if !tags.isEmpty {
                    tagLinks.frame(maxWidth: .infinity, alignment: .leading)
                    TagBlockingMenu(tags: tags)
                }
                if summaryOverflow || expanded {
                    Spacer(minLength: 0)
                    Button(expanded ? "收起简介" : "展开简介") { expanded.toggle() }
                        .font(.footnote).fixedSize()
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tagLinks: some View {
        VStack(alignment: .leading, spacing: 0) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), alignment: .leading)], alignment: .leading, spacing: 3) {
                ForEach(Array(tags.prefix(allTags ? tags.count : 3)), id: \.self) { tag in
                    NavigationLink {
                        if wenku { WenkuView(initialQuery: tag) } else { TagSearchResultsView(tag: tag) }
                    } label: {
                        Text("# " + tag).font(.footnote).lineLimit(allTags ? nil : 1)
                            .foregroundStyle(blocked.contains(tag) ? NoveliaStyle.muted : NoveliaStyle.brandGreen)
                            .padding(.vertical, 6)
                    }
                    .contextMenu {
                        Button(blocked.contains(tag) ? "解除屏蔽此标签" : "屏蔽此标签") {
                            if blocked.contains(tag) { blocked.remove(tag) } else { blocked.add(tag) }
                        }
                    }
                }
            }
            if tags.count > 3 {
                Button(allTags ? "收起标签" : "+\(tags.count - 3) 个标签") { allTags.toggle() }
                    .font(.footnote)
            }
        }
    }
}
