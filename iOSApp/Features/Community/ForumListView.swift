import Combine
import Foundation
import SwiftUI
import UIKit
import WebKit

struct ForumView: View {
    @EnvironmentObject private var communityDeps: CommunityDependencies
    var initialCategory: String = ""
    var initialQuery: String = ""
    var body: some View {
        ForumContentView(
            initialCategory: initialCategory,
            initialQuery: initialQuery,
            api: communityDeps.forum,
            session: communityDeps.forumAccount,
            history: communityDeps.forumHistory
        )
    }
}

private struct ForumContentView: View {
    @Environment(\.browseSelection) private var browseSelection
    @Environment(\.browseSelectedID) private var browseSelectedID
    @EnvironmentObject private var auth: ForumAuthStore
    @StateObject private var store: ForumStore
    @State private var isConfirmingLogout = false
    @State private var isPresentingCompose = false
    @State private var isShowingStrikes = false
    @State private var isShowingBrowseHistory = false
    @State private var isSearching: Bool
    @State private var autoFocusSearch: Bool
    @State private var searchFocusRequest = 0
    @State private var openedPostID: Int64?
    private let forumAPI: any ForumService
    private let history: ForumBrowseHistoryStore

    init(initialCategory: String, initialQuery: String, api: any ForumService, session: any AccountSessionProviding, history: ForumBrowseHistoryStore) {
        forumAPI = api
        self.history = history
        let store = ForumStore(api: api, session: session)
        store.selectedCategory = initialCategory
        store.query = initialQuery
        _store = StateObject(wrappedValue: store)
        let hasInitialQuery = !initialQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        _isSearching = State(initialValue: hasInitialQuery)
        _autoFocusSearch = State(initialValue: !hasInitialQuery)
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if isSearching {
                    LibrarySearchField(
                        query: $store.query,
                        prompt: store.source == .all ? "搜索论坛帖子" : "在本页按标题筛选",
                        focusRequest: searchFocusRequest,
                        autoFocus: autoFocusSearch,
                        isLoading: store.source == .all && store.isLoadingPosts,
                        onSubmit: { submitSearch(using: proxy) },
                        onCancel: { closeSearch(using: proxy) }
                    )
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(NoveliaStyle.paper)
                }
                ForumCategoryBar(categories: store.categories, selectedCategory: store.selectedCategory,
                                 isVisible: store.source == .all) { category in
                    Task { await store.selectCategory(category.slug) }
                }
                if store.source != .all || !store.filterTags.isEmpty {
                    ForumAuxiliaryBar(
                        sourceTitle: store.source != .all ? store.source.title : nil,
                        onClearSource: { Task { await store.selectSource(.all) } },
                        tags: store.filterTags,
                        selectedTagID: store.selectedTagID,
                        onSelectTag: { tagID in
                            store.selectedTagID = tagID
                            Task { await store.loadPosts(page: 0) }
                        }
                    )
                }
                List {
                    Color.clear
                        .frame(height: 1)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .id("forum-post-list-top")

                    if (store.isLoadingCategories && store.categories.isEmpty) || (store.isLoadingPosts && visiblePosts.isEmpty) {
                        ForEach(0..<4, id: \.self) { _ in
                            NoveliaListSkeletonCard(showsCover: false)
                                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                        }
                    }

                    if store.categories.isEmpty, !store.isLoadingCategories, let error = store.errorMessage {
                        CompatUnavailable {
                            Label("论坛暂时无法访问", systemImage: "wifi.exclamationmark")
                        } description: {
                            Text(error)
                        } actions: {
                            Button("重试") { Task { await store.refresh() } }
                                .buttonStyle(.borderedProminent).tint(NoveliaStyle.brandGreen)
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    } else if visiblePosts.isEmpty, !store.isLoadingPosts, store.errorMessage == nil {
                        CompatUnavailable(emptyStateTitle, systemImage: emptyStateSystemImage,
                                          description: Text(emptyStateDescription))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }

                    if filtersCurrentPageOnly {
                        Label("“我的帖子”和“收藏”不支持服务器搜索，只在本页按标题筛选。", systemImage: "info.circle")
                            .font(.footnote)
                            .foregroundStyle(NoveliaStyle.muted)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }

                    ForEach(visiblePosts) { post in
                        let destination = BrowseDestination.forumPost(post.id)
                        Button {
                            if let browseSelection {
                                browseSelection(destination)
                            } else {
                                openedPostID = post.id
                            }
                        } label: {
                            ForumPostCard(post: post, category: store.categories.first { $0.id == post.categoryId },
                                          isSelected: browseSelectedID == destination.id)
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        .accessibilityAddTraits(browseSelectedID == destination.id ? .isSelected : [])
                        .id(destination.id)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }

                    if store.page > 0 || store.hasNextPage || store.isLoadingPosts {
                        ForumPaginationBar(
                            page: store.page,
                            pageCount: store.pageCount,
                            total: store.total,
                            hasPrevious: store.page > 0,
                            hasNext: store.hasNextPage,
                            isLoading: store.isLoadingPosts,
                            onSelectPage: { target in loadPage(target, using: proxy) }
                        )
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 14, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                    if let error = store.errorMessage, !store.categories.isEmpty {
                        Text(error).font(.footnote).foregroundStyle(NoveliaStyle.danger)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
                .listStyle(.plain)
                .compatScrollContentBackgroundHidden()
                .compatScrollDismissesKeyboardInteractively()
                .background(NoveliaStyle.paper)
                .refreshable { await store.refresh() }
            }
            .background(NoveliaStyle.paper.ignoresSafeArea())
            .pageKeyboardActions(browseKeyboardActions(
                destinations: visiblePosts.map { .forumPost($0.id) },
                selectedID: browseSelectedID,
                select: browseSelection,
                read: nil,
                search: {
                    withAnimation { proxy.scrollTo("forum-post-list-top", anchor: .top) }
                    openSearch()
                },
                scrollTo: { id in withAnimation { proxy.scrollTo(id, anchor: .center) } }
            ) + [.command("n", "发布新帖", action: { isPresentingCompose = true })])
            .compatNavigationDestination(isPresented: $isShowingStrikes) {
                ForumStrikesView(api: forumAPI, isLoggedIn: auth.username != nil)
            }
            .compatNavigationDestination(isPresented: $isShowingBrowseHistory) {
                ForumBrowseHistoryView(history: history, categories: store.categories)
            }
            .compatNavigationDestination(isPresented: $isPresentingCompose) {
                ForumComposeView(categories: store.categories, initialCategorySlug: store.selectedCategory)
            }
            .compatNavigationDestination(item: $openedPostID) { postID in
                ForumPostDetailView(postID: postID)
            }
            .navigationTitle("社区")
            // 搜索时切换大标题会让导航栏保留原触控高度，遮住搜索框和清除按钮。
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 两侧各放两个操作，给窄屏的内联标题留出对称间距。
                ToolbarItemGroup(placement: .compatTopBarLeading) {
                    Menu {
                        Button("全部帖子", systemImage: "text.bubble") { Task { await store.selectSource(.all) } }
                        Button("浏览记录", systemImage: "clock.arrow.circlepath") {
                            isShowingBrowseHistory = true
                        }
                        Button("我的帖子", systemImage: "person.text.rectangle") {
                            guard auth.username != nil else { auth.isLoginPresented = true; return }
                            Task { await store.selectSource(.myPosts) }
                        }
                        Button("处罚记录", systemImage: "exclamationmark.shield") {
                            guard auth.username != nil else { auth.isLoginPresented = true; return }
                            isShowingStrikes = true
                        }
                        Button("云端收藏", systemImage: "bookmark") {
                            guard auth.username != nil else { auth.isLoginPresented = true; return }
                            Task { await store.selectSource(.favorites) }
                        }
                        if auth.username != nil {
                            Button("退出登录", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                                isConfirmingLogout = true
                            }
                        } else {
                            Button("登录 Novelia", systemImage: "person.crop.circle.badge.plus") { auth.isLoginPresented = true }
                        }
                    } label: {
                        Label(auth.username ?? "我的", systemImage: "person.crop.circle")
                            .labelStyle(.iconOnly)
                    }

                    Button {
                        if isSearching { closeSearch(using: proxy) } else { openSearch() }
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .accessibilityLabel("搜索帖子")
                }
                ToolbarItemGroup(placement: .compatTopBarTrailing) {
                    Menu {
                        ForEach(ForumSort.allCases) { option in
                            Button {
                                store.sort = option
                                Task { await store.loadPosts(page: 0) }
                            } label: {
                                if store.sort == option { Label(option.title, systemImage: "checkmark") }
                                else { Text(option.title) }
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                    .accessibilityLabel("排序：\(store.sort.title)")

                    NavigationLink {
                        ForumComposeView(categories: store.categories, initialCategorySlug: store.selectedCategory)
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("发布新帖")
                }
            }
            .confirmationDialog("退出登录？", isPresented: $isConfirmingLogout, titleVisibility: .visible) {
                Button("退出登录", role: .destructive) {
                    auth.logout()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("小说与论坛使用同一账号，会一起退出。")
            }
            .onValueChange(of: auth.sessionIdentity) { _, _ in
                store.accountDidChange()
                Task { await store.refresh() }
            }
            .onValueChange(of: store.query) { _, newValue in
                guard newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                guard store.source == .all, !store.activeServerQuery.isEmpty else { return }
                Task {
                    if await store.clearSearch() {
                        scrollToTop(using: proxy)
                    }
                }
            }
            .task { if store.categories.isEmpty { await store.refresh() } }
            .compatSheet(isPresented: $auth.isLoginPresented) {
                ForumLoginSheet(auth: auth)
            }
            .overlay {
                if let error = store.errorMessage {
                    ForumErrorOverlay(
                        message: error,
                        onDismiss: { store.clearError() },
                        onRetry: { Task { await store.refresh() } }
                    )
                }
            }
        }
    }

    private func openSearch() {
        autoFocusSearch = true
        withAnimation { isSearching = true }
        searchFocusRequest += 1
    }

    private func submitSearch(using proxy: ScrollViewProxy) {
        Task {
            await store.submitSearch()
            scrollToTop(using: proxy)
        }
    }

    private func closeSearch(using proxy: ScrollViewProxy) {
        withAnimation { isSearching = false }
        Task {
            if await store.clearSearch() {
                scrollToTop(using: proxy)
            }
        }
    }

    private func loadPage(_ page: Int, using proxy: ScrollViewProxy) {
        Task {
            await store.loadPosts(page: page)
            scrollToTop(using: proxy)
        }
    }

    private func scrollToTop(using proxy: ScrollViewProxy) {
        Task {
            await Task.yield()
            withAnimation(.easeInOut(duration: 0.25)) {
                proxy.scrollTo("forum-post-list-top", anchor: .top)
            }
        }
    }

    private var emptyStateTitle: String {
        if filtersCurrentPageOnly { return "本页没有匹配的帖子" }
        if !store.activeServerQuery.isEmpty { return "没有找到匹配的帖子" }
        return "这里还没有帖子"
    }

    private var emptyStateSystemImage: String {
        if filtersCurrentPageOnly || !store.activeServerQuery.isEmpty { return "magnifyingglass" }
        return "bubble.left.and.bubble.right"
    }

    private var emptyStateDescription: String {
        if filtersCurrentPageOnly { return "可翻页查看其他页的帖子。" }
        if !store.activeServerQuery.isEmpty { return "尝试更换关键词或切换分类。" }
        return "切换分类或下拉刷新。"
    }

    /// “我的帖子”和“收藏”的接口不接受搜索词，只能在已取回的本页中筛选标题。
    private var filtersCurrentPageOnly: Bool {
        store.source != .all && !store.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var visiblePosts: [ForumPost] {
        guard filtersCurrentPageOnly else { return store.posts }
        let term = store.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.posts.filter { $0.title.localizedCaseInsensitiveContains(term) }
    }
}

private extension ForumFeedSource {
    var title: String {
        switch self {
        case .all: "全部帖子"
        case .favorites: "云端收藏"
        case .myPosts: "我的帖子"
        }
    }
}

/// 帖子列表行：作者首字母微头像 + 清晰标题层级 + 轻话题标签 + 互动计数，置顶帖带柔和左侧强调条。
private struct ForumPostCard: View {
    let post: ForumPost
    let category: ForumCategory?
    var isSelected = false

    private var isPinned: Bool { post.pinOrder != nil }

    private var avatarTint: Color {
        let palette: [Color] = [
            NoveliaStyle.brandGreen,
            Color(red: 0.27, green: 0.52, blue: 0.66),
            Color(red: 0.47, green: 0.35, blue: 0.58),
            Color(red: 0.72, green: 0.46, blue: 0.26),
            Color(red: 0.33, green: 0.55, blue: 0.52)
        ]
        var hash = 0
        for scalar in post.authorUsername.unicodeScalars {
            hash = (hash &* 31) &+ Int(scalar.value)
        }
        return palette[abs(hash) % palette.count]
    }

    private var authorInitial: String {
        let trimmed = post.authorUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.first.map { String($0).uppercased() } ?? "?"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(avatarTint.opacity(0.16))
                    Text(authorInitial)
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(avatarTint)
                }
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)

                Text(post.authorUsername)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(NoveliaStyle.ink.opacity(0.85))
                    .lineLimit(1)

                Text("·")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(NoveliaStyle.muted.opacity(0.5))

                Text(post.createdAt.forumDisplayDate)
                    .font(NoveliaStyle.fontCaption)
                    .foregroundStyle(NoveliaStyle.muted)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if isPinned {
                    HStack(spacing: 3) {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9, weight: .bold))
                        Text("置顶")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(NoveliaStyle.brandGreen)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(NoveliaStyle.brandGreen.opacity(0.13), in: Capsule())
                }

                if let title = category?.title, !title.isEmpty {
                    Text(title)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(NoveliaStyle.muted)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(NoveliaStyle.paper, in: Capsule())
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(post.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.ink)
                    .lineSpacing(3)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if post.commentsLocked {
                    Image(systemName: "lock.fill")
                        .font(NoveliaStyle.fontMicro)
                        .foregroundStyle(NoveliaStyle.muted)
                        .accessibilityLabel("已锁定评论")
                }
            }

            if !post.tags.isEmpty {
                HStack(spacing: 8) {
                    ForEach(post.tags.prefix(4)) { tag in
                        Text("#\(tag.name)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(NoveliaStyle.brandGreen.opacity(0.85))
                            .lineLimit(1)
                    }
                    if post.tags.count > 4 {
                        Text("+\(post.tags.count - 4)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(NoveliaStyle.muted)
                    }
                }
            }

            HStack(spacing: 14) {
                HStack(spacing: 4) {
                    Image(systemName: "bubble.right")
                        .font(.system(size: 11, weight: .medium))
                    Text("\(post.commentsCount)")
                        .font(.system(size: 12, weight: post.commentsCount > 0 ? .semibold : .regular, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundStyle(post.commentsCount > 0 ? NoveliaStyle.ink.opacity(0.75) : NoveliaStyle.muted)

                HStack(spacing: 4) {
                    Image(systemName: "eye")
                        .font(.system(size: 11, weight: .medium))
                    Text("\(post.viewsCount)")
                        .font(.system(size: 12, weight: .regular, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundStyle(NoveliaStyle.muted)

                Spacer(minLength: 6)

                if post.favorited {
                    HStack(spacing: 3) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 11))
                        Text("已收藏")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(NoveliaStyle.brandGreen)
                    .accessibilityLabel("已收藏")
                }
            }
            .padding(.top, 1)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) {
            if isPinned {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(NoveliaStyle.brandGreen)
                    .frame(width: 3)
                    .padding(.vertical, 14)
                    .padding(.leading, 4)
                    .allowsHitTesting(false)
            }
        }
        .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge, isSelected: isSelected)
    }
}

/// 轻量下划线式分类栏：放在 List 上方的普通布局中，避免动态安全区插入带来的跳动。
private struct ForumCategoryBar: View {
    let categories: [ForumCategory]
    let selectedCategory: String
    let isVisible: Bool
    let onSelect: (ForumCategory) -> Void

    private var isShown: Bool { isVisible && !categories.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 20) {
                    ForEach(categories) { category in
                        let isSelected = selectedCategory == category.slug
                        Button {
                            NoveliaHaptics.selection()
                            onSelect(category)
                        } label: {
                            VStack(spacing: 7) {
                                Text(category.title)
                                    .font(.system(size: 14, weight: isSelected ? .bold : .medium))
                                    .foregroundStyle(isSelected ? NoveliaStyle.ink : NoveliaStyle.muted)
                                Capsule()
                                    .fill(isSelected ? NoveliaStyle.brandGreen : Color.clear)
                                    .frame(width: 22, height: 2.5)
                            }
                            .padding(.top, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 18)
            }
            Rectangle()
                .fill(NoveliaStyle.hairline)
                .frame(height: 0.75)
        }
        .frame(height: isShown ? 42 : 0)
        .clipped()
        .background(NoveliaStyle.paper)
        .allowsHitTesting(isShown)
        .accessibilityHidden(!isShown)
    }
}

/// 将「我的帖子／云端收藏」来源提示与标签筛选合并为紧凑的一行，减少顶部堆叠高度。
private struct ForumAuxiliaryBar: View {
    let sourceTitle: String?
    let onClearSource: () -> Void
    let tags: [ForumTag]
    let selectedTagID: Int64?
    let onSelectTag: (Int64?) -> Void

    private var selectedTagName: String {
        tags.first { $0.id == selectedTagID }?.name ?? "全部标签"
    }

    private var isFilteringTag: Bool { selectedTagID != nil }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let sourceTitle {
                    HStack(spacing: 6) {
                        Image(systemName: "line.3.horizontal.decrease.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text(sourceTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        Button(action: onClearSource) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("回到全部帖子")
                    }
                    .foregroundStyle(NoveliaStyle.brandGreen)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(NoveliaStyle.brandGreen.opacity(0.12), in: Capsule())
                }

                if !tags.isEmpty {
                    Menu {
                        Button("全部标签") { onSelectTag(nil) }
                        ForEach(tags) { tag in
                            Button {
                                onSelectTag(tag.id)
                            } label: {
                                if tag.id == selectedTagID { Label(tag.name, systemImage: "checkmark") }
                                else { Text(tag.name) }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "tag")
                                .font(.system(size: 11, weight: .semibold))
                            Text(selectedTagName)
                                .font(.system(size: 12, weight: .semibold))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .foregroundStyle(isFilteringTag ? NoveliaStyle.brandGreen : NoveliaStyle.ink)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(isFilteringTag ? NoveliaStyle.brandGreen.opacity(0.12) : NoveliaStyle.card, in: Capsule())
                        .overlay(
                            Capsule().stroke(
                                isFilteringTag ? NoveliaStyle.brandGreen.opacity(0.35) : NoveliaStyle.hairline,
                                lineWidth: 0.75
                            )
                        )
                    }
                    .accessibilityIdentifier("forum-tag-filter")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(NoveliaStyle.paper)
    }
}

/// 翻页栏：胶囊底座承载上下页与当前页码，支持点击页码或行内输入页数跳转（0-based 页码与 1-based 展示自动换算）。
private struct ForumPaginationBar: View {
    let page: Int
    let pageCount: Int
    let total: Int64
    let hasPrevious: Bool
    let hasNext: Bool
    let isLoading: Bool
    let onSelectPage: (Int) -> Void

    @State private var inlineJumpText = ""
    @State private var alertJumpText = ""
    @State private var showsJumpAlert = false
    @FocusState private var inlineJumpFocused: Bool

    private var currentDisplayPage: Int { page + 1 }
    private var effectivePageCount: Int { max(currentDisplayPage, pageCount) }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Spacer(minLength: 0)
                HStack(spacing: 14) {
                    roundButton("chevron.left", label: "上一页", enabled: hasPrevious && !isLoading) {
                        NoveliaHaptics.selection()
                        onSelectPage(max(0, page - 1))
                    }

                    Group {
                        if isLoading {
                            ProgressView()
                                .controlSize(.small)
                                .frame(minWidth: 120)
                        } else {
                            Button {
                                alertJumpText = ""
                                showsJumpAlert = true
                            } label: {
                                VStack(spacing: 1) {
                                    Text("第 \(currentDisplayPage) / \(effectivePageCount) 页")
                                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(NoveliaStyle.ink)
                                    Text("共 \(total) 帖")
                                        .font(NoveliaStyle.fontMicro)
                                        .monospacedDigit()
                                        .foregroundStyle(NoveliaStyle.muted)
                                }
                                .frame(minWidth: 120)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(effectivePageCount <= 1)
                            .accessibilityLabel("第 \(currentDisplayPage) 页，共 \(effectivePageCount) 页，点按跳转到指定页")
                        }
                    }

                    roundButton("chevron.right", label: "下一页", enabled: hasNext && !isLoading) {
                        NoveliaHaptics.selection()
                        onSelectPage(page + 1)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(NoveliaStyle.card, in: Capsule())
                .overlay(Capsule().stroke(NoveliaStyle.hairline, lineWidth: 0.75))
                Spacer(minLength: 0)
            }

            if effectivePageCount > 1 {
                HStack(spacing: 8) {
                    Text("跳至")
                    TextField("\(currentDisplayPage)", text: $inlineJumpText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .monospacedDigit()
                        .focused($inlineJumpFocused)
                        .frame(width: 60, height: 30)
                        .noveliaCard(cornerRadius: NoveliaStyle.radiusSmall)
                        .onSubmit { submitInlineJump() }
                        .accessibilityLabel("页码")
                    Text("/ \(effectivePageCount) 页")
                    Button("跳转") { submitInlineJump() }
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .foregroundStyle(canJumpInline ? .white : NoveliaStyle.muted.opacity(0.6))
                        .background(
                            canJumpInline ? NoveliaStyle.brandGreen : NoveliaStyle.card,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(canJumpInline ? Color.clear : NoveliaStyle.hairline, lineWidth: 0.75)
                        )
                        .buttonStyle(.plain)
                        .disabled(!canJumpInline || isLoading)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(NoveliaStyle.muted)
                .compatKeyboardJumpToolbar(isPresented: inlineJumpFocused, action: submitInlineJump)
            }
        }
        .disabled(isLoading)
        .alert("跳转到页码", isPresented: $showsJumpAlert) {
            TextField("1–\(effectivePageCount)", text: $alertJumpText)
                .keyboardType(.numberPad)
            Button("跳转") { jump(to: alertJumpText) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("共 \(effectivePageCount) 页")
        }
    }

    private var canJumpInline: Bool {
        Int(inlineJumpText.trimmingCharacters(in: .whitespaces)) != nil
    }

    private func submitInlineJump() {
        jump(to: inlineJumpText)
        inlineJumpText = ""
        inlineJumpFocused = false
    }

    private func jump(to text: String) {
        guard let number = Int(text.trimmingCharacters(in: .whitespaces)) else { return }
        let clamped = min(max(1, number), effectivePageCount)
        guard clamped != currentDisplayPage else { return }
        NoveliaHaptics.selection()
        onSelectPage(clamped - 1)
    }

    private func roundButton(_ symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(enabled ? NoveliaStyle.ink : NoveliaStyle.muted.opacity(0.35))
                .frame(width: 34, height: 34)
                .background(enabled ? NoveliaStyle.paper : Color.clear, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

struct ForumErrorOverlay: View {
    let message: String
    let onDismiss: () -> Void
    var onRetry: (() -> Void)? = nil
    @State private var didCopy = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.38)
                .ignoresSafeArea()
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 14) {
                Label("论坛遇到问题", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(NoveliaStyle.danger)

                ScrollView {
                    Text(message)
                        .font(.system(.subheadline, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 190)

                HStack(spacing: 10) {
                    Button {
                        UIPasteboard.general.string = message
                        didCopy = true
                    } label: {
                        Label(didCopy ? "已复制" : "复制错误信息", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.bordered)

                    Spacer(minLength: 0)

                    if let onRetry {
                        Button("重试", action: onRetry)
                            .buttonStyle(.borderedProminent)
                            .tint(NoveliaStyle.brandGreen)
                    }
                    Button("关闭", action: onDismiss)
                        .buttonStyle(.borderedProminent)
                        .tint(NoveliaStyle.ink)
                }
                .font(.footnote.weight(.semibold))
            }
            .padding(20)
            .frame(maxWidth: 360)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(NoveliaStyle.muted.opacity(0.22), lineWidth: 1))
            .shadow(color: .black.opacity(0.18), radius: 24, y: 10)
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity)
        .zIndex(100)
    }
}

struct ForumStrikesView: View {
    let api: any ForumService
    var isLoggedIn: Bool = false
    @EnvironmentObject private var forumAuth: ForumAuthStore
    @State private var page = 0
    @State private var result: ForumStrikePage?
    @State private var errorMessage: String?
    @State private var isLoading = false
    @State private var readMessage: String?

    private var effectiveLoggedIn: Bool { forumAuth.username != nil || isLoggedIn }
    private var totalPages: Int {
        guard let total = result?.total, total > 0 else { return 1 }
        return Int((total + 19) / 20)
    }

    var body: some View {
        Group {
            if !effectiveLoggedIn {
                CompatUnavailable {
                    Label("登录后查看处罚记录", systemImage: "exclamationmark.shield")
                } description: {
                    Text("使用论坛账号查看处罚原因、依据、扣分与撤销状态。")
                } actions: {
                    Button("登录论坛账号") { forumAuth.isLoginPresented = true }
                        .buttonStyle(.borderedProminent)
                        .tint(NoveliaStyle.brandGreen)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isLoading && result == nil {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(0..<3, id: \.self) { _ in
                            NoveliaListSkeletonCard(showsCover: false)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                }
            } else if let errorMessage, result == nil {
                CompatUnavailable {
                    Label("无法加载处罚记录", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                        .tint(NoveliaStyle.brandGreen)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            Color.clear.frame(height: 0).id("strikes-top")
                            if let readMessage {
                            HStack(spacing: 10) {
                                Image(systemName: "bell.badge.fill")
                                    .foregroundStyle(NoveliaStyle.warning)
                                Text(readMessage)
                                    .font(NoveliaStyle.fontFootnote)
                                    .foregroundStyle(NoveliaStyle.ink)
                                Spacer()
                                Button("刷新") { Task { await load() } }
                                    .font(.system(size: 12, weight: .semibold))
                                    .tint(NoveliaStyle.brandGreen)
                            }
                            .padding(12)
                            .noveliaCard(cornerRadius: NoveliaStyle.radiusMedium)
                        }

                        if let errorMessage, result != nil {
                            HStack(spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(NoveliaStyle.warning)
                                Text(errorMessage)
                                    .font(NoveliaStyle.fontFootnote)
                                    .foregroundStyle(NoveliaStyle.ink)
                                Spacer()
                                Button("重试") { Task { await load() } }
                                    .font(.system(size: 12, weight: .semibold))
                                    .tint(NoveliaStyle.brandGreen)
                            }
                            .padding(12)
                            .noveliaCard(cornerRadius: NoveliaStyle.radiusMedium)
                        }

                        if let loaded = result {
                            if loaded.items.isEmpty && loaded.total == 0 {
                                emptyCard
                            } else {
                                summaryCard(for: loaded)
                                ForEach(loaded.items) { strike in
                                    strikeCard(strike)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                    }
                    .refreshable { await load() }
                    .onValueChange(of: page) { _, _ in
                        proxy.scrollTo("strikes-top", anchor: .top)
                    }
                }
            }
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            if let total = result?.total, total > 20 {
                HStack(spacing: 12) {
                    Button {
                        page = max(0, page - 1)
                    } label: {
                        Label("上一页", systemImage: "chevron.left")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(minHeight: 36)
                            .padding(.horizontal, 10)
                    }
                    .disabled(page == 0 || isLoading)
                    Spacer()
                    Text("第 \(page + 1) / \(totalPages) 页 · 共 \(total) 条")
                        .font(NoveliaStyle.fontFootnote)
                        .monospacedDigit()
                        .foregroundStyle(NoveliaStyle.muted)
                    Spacer()
                    Button {
                        page += 1
                    } label: {
                        HStack(spacing: 4) {
                            Text("下一页")
                            Image(systemName: "chevron.right")
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .frame(minHeight: 36)
                        .padding(.horizontal, 10)
                    }
                    .disabled(isLoading || Int64(page + 1) * 20 >= total)
                }
                .tint(NoveliaStyle.brandGreen)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)
            }
        }
        .navigationTitle("处罚记录")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(effectiveLoggedIn)-\(page)") { await load() }
    }

    private var emptyCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.shield.fill")
                .font(.system(size: 38))
                .foregroundStyle(Color.blue)
            Text("账号状态良好")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(NoveliaStyle.ink)
            Text("你的账号目前没有处罚记录，请继续遵守社区规范。")
                .font(NoveliaStyle.fontFootnote)
                .foregroundStyle(NoveliaStyle.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 20)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
    }

    private func summaryCard(for loaded: ForumStrikePage) -> some View {
        let activeItems = loaded.items.filter { $0.revokedAt == nil }
        let activePoints = activeItems.reduce(0) { $0 + $1.point }
        let hasActive = !activeItems.isEmpty
        let accent = hasActive ? NoveliaStyle.warning : Color.blue
        return HStack(spacing: 12) {
            MeIconBadge(systemImage: hasActive ? "exclamationmark.shield.fill" : "checkmark.shield.fill", tint: accent)
            VStack(alignment: .leading, spacing: 3) {
                Text("共 \(loaded.total) 条处罚记录")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.ink)
                Text(hasActive
                     ? "本页生效中 \(activeItems.count) 条（合计 \(activePoints) 分）"
                     : "本页记录均已撤销")
                    .font(NoveliaStyle.fontCaption)
                    .foregroundStyle(NoveliaStyle.muted)
            }
            Spacer()
            if isLoading {
                ProgressView().controlSize(.small)
            }
        }
        .padding(14)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
    }

    private func strikeCard(_ strike: ForumStrike) -> some View {
        let isActive = strike.revokedAt == nil
        let statusTint = isActive ? NoveliaStyle.danger : NoveliaStyle.muted
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(isActive ? "生效中" : "已撤销")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(statusTint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(statusTint.opacity(0.13), in: Capsule())

                Text(strike.point > 0 ? "扣 \(strike.point) 分" : "\(strike.point) 分")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(isActive && strike.point > 0 ? NoveliaStyle.warning : NoveliaStyle.muted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background((isActive && strike.point > 0 ? NoveliaStyle.warning : NoveliaStyle.muted).opacity(0.12), in: Capsule())

                Spacer(minLength: 8)

                Text(Self.formattedTimestamp(strike.createdAt))
                    .font(NoveliaStyle.fontMicro)
                    .monospacedDigit()
                    .foregroundStyle(NoveliaStyle.muted)
            }

            Text(strike.reason.isEmpty ? "未填写处罚原因" : strike.reason)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isActive ? NoveliaStyle.ink : NoveliaStyle.muted)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Text("处罚依据")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.muted)
                Text(strike.evidence.isEmpty ? "未提供处罚依据" : strike.evidence)
                    .font(NoveliaStyle.fontBody)
                    .foregroundStyle(strike.evidence.isEmpty ? NoveliaStyle.muted : NoveliaStyle.ink)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(NoveliaStyle.paper.opacity(0.75), in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall, style: .continuous)
                    .stroke(NoveliaStyle.hairline, lineWidth: 0.5)
            )

            if let revoked = strike.revokedAt {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.uturn.backward.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.blue)
                    Text("已于 \(Self.formattedTimestamp(revoked)) 撤销")
                        .font(NoveliaStyle.fontCaption)
                        .foregroundStyle(NoveliaStyle.muted)
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
    }

    private static func formattedTimestamp(_ value: String) -> String {
        guard let date = NovelCommentModeration.createdDate(from: value) else { return value }
        return date.formatted(date: .numeric, time: .shortened)
    }

    private func load() async {
        guard effectiveLoggedIn else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let loaded = try await api.accountStrikes(page: page)
            result = loaded
            errorMessage = nil
            if let latest = loaded.latestStrikeId {
                let state = try await api.markAccountStrikesRead(throughID: latest)
                readMessage = state.hasUnread ? "还有新处罚记录，请刷新查看。" : nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 社区本地浏览记录页：展示本机最近浏览的帖子（最多 200 条），支持筛选、单条移除与一键清空。
private struct ForumBrowseHistoryView: View {
    @Environment(\.browseSelection) private var browseSelection
    @Environment(\.browseSelectedID) private var browseSelectedID
    @ObservedObject var history: ForumBrowseHistoryStore
    let categories: [ForumCategory]

    @State private var query = ""
    @State private var openedPostID: Int64?
    @State private var isConfirmingClear = false

    private static let visitedFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private var filteredItems: [ForumBrowseHistoryItem] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return history.items }
        return history.items.filter {
            $0.title.localizedCaseInsensitiveContains(term)
                || $0.authorUsername.localizedCaseInsensitiveContains(term)
                || $0.tags.contains { $0.name.localizedCaseInsensitiveContains(term) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !history.items.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(NoveliaStyle.muted)
                    TextField("按标题、作者或标签筛选", text: $query)
                        .font(.system(size: 14))
                        .foregroundStyle(NoveliaStyle.ink)
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(NoveliaStyle.muted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空筛选")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .noveliaCard(cornerRadius: NoveliaStyle.radiusMedium)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 6)
            }

            List {
                if history.items.isEmpty {
                    CompatUnavailable(
                        "还没有浏览记录",
                        systemImage: "clock",
                        description: Text("打开过的社区帖子会自动保存在本机，最多保留 \(ForumBrowseHistoryCodec.maxEntries) 条。")
                    )
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else if filteredItems.isEmpty {
                    CompatUnavailable(
                        "没有匹配的记录",
                        systemImage: "magnifyingglass",
                        description: Text("尝试更换关键词或清空筛选。")
                    )
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else {
                    ForEach(filteredItems) { item in
                        let destination = BrowseDestination.forumPost(item.id)
                        Button {
                            if let browseSelection {
                                browseSelection(destination)
                            } else {
                                openedPostID = item.id
                            }
                        } label: {
                            historyCard(item, isSelected: browseSelectedID == destination.id)
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        .contextMenu {
                            Button("移除此条记录", systemImage: "trash", role: .destructive) {
                                history.remove(id: item.id)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                history.remove(id: item.id)
                            } label: {
                                Label("移除", systemImage: "trash")
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.plain)
            .compatScrollContentBackgroundHidden()
            .compatScrollDismissesKeyboardInteractively()
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .navigationTitle("浏览记录")
        .navigationBarTitleDisplayMode(.inline)
        .compatNavigationDestination(item: $openedPostID) { postID in
            ForumPostDetailView(postID: postID)
        }
        .toolbar {
            ToolbarItem(placement: .compatTopBarTrailing) {
                if !history.items.isEmpty {
                    Button("清空", role: .destructive) {
                        isConfirmingClear = true
                    }
                }
            }
        }
        .alert("清空全部浏览记录？", isPresented: $isConfirmingClear) {
            Button("清空", role: .destructive) { history.clear() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清除本机的社区帖子浏览记录，不影响账号云端数据。")
        }
    }

    private func historyCard(_ item: ForumBrowseHistoryItem, isSelected: Bool) -> some View {
        let category = categories.first { $0.id == item.categoryId }
        let initial = item.authorUsername.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? "?"
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(NoveliaStyle.brandGreen.opacity(0.14))
                    Text(initial)
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(NoveliaStyle.brandGreen)
                }
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)

                Text(item.authorUsername)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(NoveliaStyle.ink.opacity(0.85))
                    .lineLimit(1)

                Spacer(minLength: 6)

                if let title = category?.title, !title.isEmpty {
                    Text(title)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(NoveliaStyle.muted)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(NoveliaStyle.paper, in: Capsule())
                }

                Menu {
                    Button("移除此条记录", systemImage: "trash", role: .destructive) {
                        history.remove(id: item.id)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(NoveliaStyle.muted)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("更多操作")
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(item.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.ink)
                    .lineSpacing(3)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if item.commentsLocked {
                    Image(systemName: "lock.fill")
                        .font(NoveliaStyle.fontMicro)
                        .foregroundStyle(NoveliaStyle.muted)
                        .accessibilityLabel("已锁定评论")
                }
            }

            if !item.tags.isEmpty {
                HStack(spacing: 8) {
                    ForEach(item.tags.prefix(4)) { tag in
                        Text("#\(tag.name)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(NoveliaStyle.brandGreen)
                    }
                }
            }

            HStack(spacing: 14) {
                Label("\(item.viewsCount)", systemImage: "eye")
                Label("\(item.commentsCount)", systemImage: "bubble.right")
                Spacer(minLength: 8)
                Text("浏览于 \(Self.visitedFormatter.string(from: item.visitedAt))")
                    .font(NoveliaStyle.fontCaption.monospacedDigit())
            }
            .font(NoveliaStyle.fontCaption)
            .foregroundStyle(NoveliaStyle.muted)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge, isSelected: isSelected)
    }
}
