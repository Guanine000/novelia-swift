import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct NovelDetailView: View {
    @EnvironmentObject private var discoverDeps: DiscoverDependencies
    @EnvironmentObject private var readerSettings: ReaderSettings
    @EnvironmentObject private var blocked: BlockedTagsStore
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
    @AppStorage private var savedChapterIndex: Int

    init(novel: Novel) {
        self.novel = novel
        _displayNovel = State(initialValue: novel)
        _savedChapterIndex = AppStorage(wrappedValue: 0, ReadingProgressStore.chapterKey(novelID: novel.id))
    }

    private var informationCard: some View {
        // 信息决定卡片高度，避免长译名、原名和多人署名被压缩截断。
        VStack(alignment: .leading, spacing: 18) {
            Text(verbatim: displayNovel.title)
                .font(.system(.title2, design: .rounded).weight(.bold))
                .foregroundStyle(NoveliaStyle.ink)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("novel-detail-title")

            if let originalTitle = displayNovel.distinctOriginalTitle {
                VStack(alignment: .leading, spacing: 5) {
                    Text("原名")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(NoveliaStyle.muted)
                    Text(verbatim: originalTitle)
                        .font(.subheadline)
                        .foregroundStyle(NoveliaStyle.ink.opacity(0.85))
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "person")
                    .foregroundStyle(NoveliaStyle.brandGreen)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("作者")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(NoveliaStyle.muted)
                    Text(verbatim: displayNovel.author)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(NoveliaStyle.ink)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let totalCharacters = displayNovel.totalCharacters, totalCharacters > 0 {
                HStack(spacing: 8) {
                    Label("\(totalCharacters.formatted()) 字", systemImage: "text.alignleft")
                        .font(.footnote.weight(.medium).monospacedDigit())
                        .foregroundStyle(NoveliaStyle.muted)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(NoveliaStyle.muted.opacity(0.10), in: Capsule())
                    if !displayNovel.chapters.isEmpty {
                        Label("\(displayNovel.chapters.count) 章", systemImage: "list.bullet")
                            .font(.footnote.weight(.medium).monospacedDigit())
                            .foregroundStyle(NoveliaStyle.muted)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(NoveliaStyle.muted.opacity(0.10), in: Capsule())
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background {
            ZStack(alignment: .top) {
                NoveliaStyle.card
                LinearGradient(
                    colors: [NoveliaStyle.accent(for: displayNovel.accent).opacity(0.12), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 88)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: NoveliaStyle.radiusLarge, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: NoveliaStyle.radiusLarge, style: .continuous)
                .stroke(NoveliaStyle.hairline, lineWidth: 0.75)
                .allowsHitTesting(false)
        )
        .shadow(color: NoveliaStyle.cardShadowColor, radius: 10, x: 0, y: 3)
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("作品简介")
                .accessibilityIdentifier("novel-detail-introduction")
                .font(.system(size: 19, weight: .bold, design: .rounded))
            Text(displayNovel.summary)
                .font(.system(size: 15))
                .lineSpacing(5)
                .foregroundStyle(NoveliaStyle.muted)
        }
    }

    private var continueChapterIndex: Int {
        if let cloudLastReadChapterID,
           let cloudIndex = displayNovel.chapters.firstIndex(where: { $0.id == cloudLastReadChapterID }) {
            return cloudIndex
        }
        return min(savedChapterIndex, max(0, displayNovel.chapters.count - 1))
    }

    private var availableTranslationSources: [NovelTranslationSource] {
        guard let counts = displayNovel.translationChapterCounts else { return [] }
        return NovelTranslationSource.allCases.filter { (counts[$0] ?? 0) > 0 }
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if geometry.size.width >= 800 && !dynamicTypeSize.isAccessibilitySize {
                        HStack(alignment: .top, spacing: 28) {
                            informationCard.frame(width: 300)
                            introduction.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        informationCard
                        introduction
                    }

                    if let wenkuId = displayNovel.wenkuId {
                        NavigationLink {
                            WenkuDetailView(outline: WenkuNovelOutline(id: wenkuId, title: "正在加载…"))
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "books.vertical").font(.title3)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("文库版").font(.headline)
                                    Text("查看对应的 Novelia 文库作品")
                                        .font(.caption).foregroundStyle(NoveliaStyle.muted)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption)
                            }
                            .padding(14)
                            .background(NoveliaStyle.brandGreen.opacity(0.08), in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium))
                        }
                        .buttonStyle(.plain)
                    }

                    if let translationCounts = displayNovel.translationChapterCounts {
                        VStack(alignment: .leading, spacing: 11) {
                            Text("译源进度")
                                .font(.system(size: 19, weight: .bold, design: .rounded))
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 220 : 140), spacing: 9)], spacing: 9) {
                                let totalChapters = displayNovel.chapters.count
                                ForEach(NovelTranslationSource.allCases) { source in
                                    let translated = translationCounts[source] ?? 0
                                    let ratio = totalChapters > 0 ? min(1.0, max(0.0, Double(translated) / Double(totalChapters))) : 0
                                    let isComplete = totalChapters > 0 && translated >= totalChapters
                                    VStack(spacing: 6) {
                                        Text(source.title)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(NoveliaStyle.ink)
                                        Text("\(translated) / \(totalChapters) 章")
                                            .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                                            .foregroundStyle(isComplete ? NoveliaStyle.brandGreen : NoveliaStyle.muted)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.8)
                                        GeometryReader { bar in
                                            ZStack(alignment: .leading) {
                                                Capsule()
                                                    .fill(NoveliaStyle.muted.opacity(0.14))
                                                if ratio > 0 {
                                                    Capsule()
                                                        .fill(isComplete ? NoveliaStyle.brandGreen : NoveliaStyle.accent(for: displayNovel.accent))
                                                        .frame(width: max(4, bar.size.width * ratio))
                                                }
                                            }
                                        }
                                        .frame(height: 3.5)
                                        .padding(.horizontal, 14)
                                        .accessibilityHidden(true)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .noveliaCard(cornerRadius: NoveliaStyle.radiusMedium)
                                }
                            }
                            Text("阅读时可在右上角设置中切换译源。")
                                .font(NoveliaStyle.fontFootnote)
                                .foregroundStyle(NoveliaStyle.muted)
                        }
                    }

                    if !displayNovel.genres.isEmpty {
                        VStack(alignment: .leading, spacing: 11) {
                            HStack(spacing: 8) {
                                Text("标签").font(.system(size: 19, weight: .bold, design: .rounded))
                                Text("点击搜索，长按屏蔽")
                                    .font(NoveliaStyle.fontFootnote)
                                    .foregroundStyle(NoveliaStyle.muted)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                Spacer(minLength: 6)
                                TagBlockingMenu(tags: displayNovel.genres)
                            }
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 92), alignment: .leading)],
                                alignment: .leading,
                                spacing: 9
                            ) {
                                ForEach(displayNovel.genres, id: \.self) { tag in
                                    NavigationLink {
                                        TagSearchResultsView(tag: tag)
                                    } label: {
                                        Text(tag)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(blocked.contains(tag) ? NoveliaStyle.muted : NoveliaStyle.accent(for: displayNovel.accent))
                                            .lineLimit(1)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .background(NoveliaStyle.card, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button(blocked.contains(tag) ? "解除屏蔽此标签" : "屏蔽此标签", systemImage: "eye.slash") {
                                            if blocked.contains(tag) { blocked.remove(tag) } else { blocked.add(tag) }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    if !displayNovel.chapters.isEmpty {
                        BrowseReadingLink(destination: .online(displayNovel, continueChapterIndex)) {
                            HStack(spacing: 12) {
                                Image(systemName: "book.fill")
                                    .font(.system(size: 17, weight: .semibold))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("继续阅读")
                                        .font(.system(size: 15, weight: .bold, design: .rounded))
                                    Text(displayNovel.chapters[continueChapterIndex].title)
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1)
                                        .opacity(0.85)
                                }
                                Spacer()
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 13, weight: .bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 17)
                            .padding(.vertical, 14)
                            .background(NoveliaStyle.brandGreen, in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusLarge, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    if displayNovel.isRemote && !displayNovel.chapters.isEmpty {
                        let progress = webNovelDownloads.progress[displayNovel.id]
                        VStack(alignment: .leading, spacing: 8) {
                            Button {
                                downloadRequest = displayNovel
                            } label: {
                                HStack(spacing: 10) {
                                    if progress != nil {
                                        if progress?.fraction == nil { ProgressView().tint(.white) }
                                    } else {
                                        Image(systemName: webNovelDownloads.isDownloaded(displayNovel.id) ? "arrow.clockwise" : "arrow.down.to.line")
                                    }
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(progress == nil
                                             ? (webNovelDownloads.isDownloaded(displayNovel.id) ? "重新下载全书 EPUB" : "下载全书 EPUB")
                                             : (progress?.downloadLabel ?? "正在下载整本小说…"))
                                            .font(.system(size: 15, weight: .bold, design: .rounded))
                                        Text("选择原文、译文或双语 EPUB，下载后可在 App 内阅读")
                                            .font(.system(size: 12, weight: .medium)).opacity(0.82)
                                    }
                                    Spacer()
                                    if let fraction = progress?.fraction {
                                        ProgressView(value: fraction).tint(.white).frame(width: 48)
                                    }
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 17)
                                .padding(.vertical, 14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(NoveliaStyle.accent(for: displayNovel.accent), in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusLarge, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(progress != nil)
                            if let error = webNovelDownloads.errors[displayNovel.id] {
                                Text("下载失败：\(error)")
                                    .font(.footnote).foregroundStyle(NoveliaStyle.danger)
                            }
                        }
                    }

                    if displayNovel.isRemote,
                       let providerId = displayNovel.providerId,
                       let novelId = displayNovel.novelId {
                        NavigationLink {
                            NovelCommentsView(title: displayNovel.title, subjectKey: "web-\(providerId)-\(novelId)")
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "text.bubble")
                                    .font(.system(size: 17, weight: .semibold))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("评论区")
                                        .font(.system(size: 15, weight: .bold, design: .rounded))
                                    Text("查看或参与 Novelia 网页端讨论")
                                        .font(.system(size: 12, weight: .medium))
                                        .opacity(0.82)
                                }
                                Spacer()
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 13, weight: .bold))
                            }
                            .foregroundStyle(NoveliaStyle.ink)
                            .padding(.horizontal, 17)
                            .padding(.vertical, 14)
                            .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
                        }
                        .buttonStyle(.plain)
                    }

                    HStack {
                        Text("章节目录")
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                        Spacer()
                        if !cachedChapterIDs.isEmpty {
                            Text("已缓存 \(cachedChapterIDs.count) / \(displayNovel.chapters.count) 章")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(NoveliaStyle.brandGreen)
                        } else {
                            Text("\(displayNovel.chapters.count) 章")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(NoveliaStyle.muted)
                        }
                    }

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

                    ForEach(Array(displayNovel.chapters.enumerated()), id: \.element.id) { index, chapter in
                        let isCached = cachedChapterIDs.contains(chapter.id)
                        BrowseReadingLink(destination: .online(displayNovel, index)) {
                            HStack(spacing: 13) {
                                Text(String(format: "%02d", index + 1))
                                    .font(.system(size: 13, weight: .bold, design: .rounded))
                                    .foregroundStyle(NoveliaStyle.brandGreen)
                                    .frame(width: 35, height: 35)
                                    .background(NoveliaStyle.brandGreen.opacity(0.09), in: Circle())
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(chapter.title)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(NoveliaStyle.ink)
                                    if let updateDate = chapter.formattedUpdateDate {
                                        Text(updateDate)
                                            .font(.system(size: 12))
                                            .foregroundStyle(NoveliaStyle.muted)
                                    }
                                }
                                Spacer()
                                if isCached {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.system(size: 13))
                                        .foregroundStyle(NoveliaStyle.brandGreen.opacity(0.85))
                                        .accessibilityLabel("已离线缓存")
                                }
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(NoveliaStyle.muted.opacity(0.6))
                            }
                            .padding(13)
                            .noveliaCard(cornerRadius: NoveliaStyle.radiusMedium)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(20)
                .frame(maxWidth: geometry.size.width >= 800 ? 1040 : 760)
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .navigationTitle("作品详情")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: DetailKey(book: novel.id, session: auth.sessionIdentity)) { await loadDetail() }
        .sheet(item: $downloadRequest) { requestedNovel in
            WebNovelDownloadSheet(
                novel: requestedNovel,
                availableSources: availableTranslationSources,
                defaults: readerSettings.defaults
            )
        }
        .modifier(DetailToolbar(offline: offlineItem, favorite: favoriteItem))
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

    private var offlineItem: some ToolbarContent {
        ToolbarItem(placement: .compatTopBarTrailing) {
            NavigationLink("离线章节") {
                OfflineChapterManagementView(novel: displayNovel)
            }
        }
    }

    private var favoriteItem: some ToolbarContent {
        ToolbarItem(placement: .compatTopBarTrailing) {
            Button {
                favoriteTapped()
            } label: {
                Image(systemName: isCloudFavorite ? "heart.fill" : "heart")
                    .foregroundStyle(NoveliaStyle.brandGreen)
            }
            .accessibilityLabel(isCloudFavorite ? "取消网页收藏" : "收藏到网页端")
            .disabled(isLoadingDetail || isUpdatingFavorite)
        }
    }

    // iOS 15 不支持可选 ToolbarContent，系统分支必须放在工具栏构建器外。
    private struct DetailToolbar<Offline: ToolbarContent, Favorite: ToolbarContent>: ViewModifier {
        let offline: Offline
        let favorite: Favorite

        func body(content: Content) -> some View {
            if #available(iOS 26.0, *) {
                content.toolbar {
                    offline
                    ToolbarSpacer(.fixed, placement: .compatTopBarTrailing)
                    favorite
                }
            } else {
                content.toolbar {
                    offline
                    favorite
                }
            }
        }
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
