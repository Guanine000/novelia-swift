import SwiftUI

/// 两种分页引擎共用的“书签／搜索”面板。引擎只提供章节数、章节标题、章节纯文本与跳转，
/// 书签列表来自同一个 `ReaderBookmarkStore`，搜索由 `BookTextSearch` 在本机逐章完成。
struct ReaderBookmarksSearchSheet: View {
    enum Tab: String, CaseIterable, Identifiable {
        case bookmarks = "书签"
        case search = "搜索"
        var id: String { rawValue }
    }

    @ObservedObject var store: ReaderBookmarkStore
    let bookKey: String
    let chapterCount: Int
    let chapterTitle: (Int) -> String?
    let chapterText: (Int) async throws -> String
    let onJump: (Int, Double) -> Void
    var legacyBookKey: String? = nil
    var chapterIDAtIndex: (Int) -> String? = { _ in nil }
    var resolveChapter: ((ReaderBookmark) -> Int?)? = nil
    var scopeDescription: String? = nil
    var onSearchHit: ((BookTextSearch.Hit) -> Void)? = nil
    @State var tab: Tab = .bookmarks
    @Environment(\.dismiss) private var dismiss
    @State private var saveError: String?
    @State private var query = ""
    @FocusState private var isSearchFocused: Bool
    @State private var hits: [BookTextSearch.Hit] = []
    @State private var searchedQuery: String?
    @State private var searchedChapters = 0
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        CompatNavigationStack {
            VStack(spacing: 0) {
                switch tab {
                case .bookmarks: bookmarkList
                case .search: searchPane
                }
            }
            .navigationTitle(tab.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .compatTopBarTrailing) { Button("关闭") { dismiss() } }
            }
        }
        .compatPresentationDetents(.medium, .large)
        .onDisappear { searchTask?.cancel() }
        .alert("书签保存失败", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("好", role: .cancel) { saveError = nil }
        } message: { Text(saveError ?? "") }
    }

    // MARK: 书签

    private var bookmarkList: some View {
        let legacy = legacyBookKey.map { store.bookmarks(for: $0).filter { chapterIDAtIndex($0.chapterIndex) == nil } } ?? []
        let bookmarks = (store.bookmarks(for: bookKey) + legacy).sorted {
            let lhs = resolveChapter?($0) ?? ($0.chapterID == nil ? $0.chapterIndex : Int.max)
            let rhs = resolveChapter?($1) ?? ($1.chapterID == nil ? $1.chapterIndex : Int.max)
            return (lhs, $0.chapterProgression) < (rhs, $1.chapterProgression)
        }
        return List {
            if bookmarks.isEmpty {
                CompatUnavailable("还没有书签", systemImage: "bookmark",
                                       description: Text("分页时下拉正文，滚动时在章首下拉，即可添加书签。"))
                    .listRowBackground(Color.clear)
            }
            ForEach(bookmarks) { bookmark in
                Button {
                    if let index = resolveChapter?(bookmark) ?? (bookmark.chapterID == nil ? bookmark.chapterIndex : nil) {
                        jump(index, bookmark.chapterProgression)
                    } else { saveError = "本机尚未包含或核对这个章节，请在章节同步与更新中核对或更新 EPUB。" }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(bookmark.chapterTitle ?? chapterTitle(bookmark.chapterIndex) ?? "第 \(bookmark.chapterIndex + 1) 章")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        if bookmark.chapterID != nil, resolveChapter?(bookmark) == nil {
                            Text("本机章节未下载或未核对").font(.caption).foregroundStyle(NoveliaStyle.warning)
                        }
                        if !bookmark.snippet.isEmpty {
                            Text(bookmark.snippet)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Text(bookmark.createdAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .swipeActions {
                    Button("删除", role: .destructive) {
                        do { try store.remove(bookmark.id) } catch { saveError = "未能保存删除操作，请重试。" }
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    // MARK: 搜索

    private var searchPane: some View {
        VStack(spacing: 0) {
            if let scopeDescription { Text(scopeDescription).font(.footnote).foregroundStyle(.secondary).padding(.horizontal) }
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索本书内容", text: $query)
                    .textInputAutocapitalization(.never)
                    .compatAutocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($isSearchFocused)
                    .onSubmit(startSearch)
                Button("查找", action: startSearch)
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || searchTask != nil)
                if searchTask != nil {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(10)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal)
            List {
                if let searchedQuery {
                    Section {
                        ForEach(hits) { hit in
                            hitRow(hit)
                        }
                    } header: {
                        Text(summary(for: searchedQuery))
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if searchedQuery != nil, hits.isEmpty, searchTask == nil {
                    CompatSearchUnavailable(text: searchedQuery ?? "")
                }
            }
        }
    }

    private func summary(for text: String) -> String {
        if searchTask != nil { return "正在搜索“\(text)”… \(searchedChapters)/\(chapterCount) 章" }
        let limited = hits.count >= BookTextSearch.maxHits ? "（只显示前 \(BookTextSearch.maxHits) 条）" : ""
        return "找到 \(hits.count) 处\(limited)"
    }

    private func hitRow(_ hit: BookTextSearch.Hit) -> some View {
        Button {
            if let onSearchHit { onSearchHit(hit); dismiss() } else { jump(hit.chapterIndex, hit.progression) }
        } label: {
        VStack(alignment: .leading, spacing: 4) {
            Text(chapterTitle(hit.chapterIndex) ?? "第 \(hit.chapterIndex + 1) 章")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            (Text(hit.before) + Text(hit.match).bold().foregroundColor(.accentColor) + Text(hit.after))
                .font(.footnote)
                .foregroundStyle(.primary)
                .lineLimit(3)
        }
        }
        .buttonStyle(.plain)
    }

    private func startSearch() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        isSearchFocused = false
        searchTask?.cancel()
        hits = []
        searchedQuery = text
        searchedChapters = 0
        searchTask = Task {
            let found = await BookTextSearch.search(query: text, chapterCount: chapterCount,
                                                    chapterText: chapterText) { done in searchedChapters = done }
            guard !Task.isCancelled else { return }
            hits = found
            searchTask = nil
        }
    }

    private func jump(_ chapter: Int, _ progression: Double) {
        onJump(chapter, progression)
        dismiss()
    }
}

/// 在线书签沿用原有章节 ID，目录重排后仍能跳回对应章节。
struct OnlineBookmarkList: View {
    let novel: Novel
    let jump: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage private var json: String

    init(novel: Novel, jump: @escaping (Int) -> Void) {
        self.novel = novel
        self.jump = jump
        _json = AppStorage(wrappedValue: "[]", SettingsKey.bookmarks(novelID: novel.id))
    }

    var body: some View {
        let ids = (try? JSONDecoder().decode(Set<String>.self, from: Data(json.utf8))) ?? []
        let indices = novel.chapters.indices.filter { ids.contains(novel.chapters[$0].id) }
        CompatNavigationStack {
            List {
                if indices.isEmpty { Text("还没有书签。分页时下拉正文，滚动时在章首下拉即可添加。").foregroundStyle(.secondary) }
                ForEach(indices, id: \.self) { index in
                    Button(novel.chapters[index].title) { jump(index); dismiss() }
                }
                .onDelete { offsets in
                    let removed = offsets.map { novel.chapters[indices[$0]].id }
                    if let data = try? JSONEncoder().encode(ids.subtracting(removed).sorted()) {
                        json = String(decoding: data, as: UTF8.self)
                    }
                }
            }
            .navigationTitle("书签").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .compatTopBarTrailing) { Button("关闭") { dismiss() } } }
        }
    }
}

/// 下拉只添加，已有书签时不删除。滚动阅读需额外判断正文是否已经到顶。
struct ReaderPullBookmark: ViewModifier {
    @EnvironmentObject private var settings: ReaderSettings
    var online: Novel? = nil
    var key: String?
    var page: (chapter: Int, range: Range<Double>)?
    var title: String?
    var chapterID: String? = nil
    var atTop: Bool = true
    var snippet: () async -> String
    @State private var message: String?
    @State private var startedAtTop: Bool?

    func body(content: Content) -> some View {
        content.simultaneousGesture(DragGesture(minimumDistance: 12)
            .onChanged { _ in if startedAtTop == nil { startedAtTop = atTop } }
            .onEnded { value in
                defer { startedAtTop = nil }
                guard startedAtTop == true, atTop, value.translation.height > 88,
                      value.translation.height > abs(value.translation.width) * 2, let page else { return }
                save(page)
            })
            .overlay(alignment: .top) {
                if let message {
                    Text(message).font(.subheadline).padding(12).background(.regularMaterial, in: Capsule())
                        .padding(.top, 64).allowsHitTesting(false)
                        .task(id: message) {
                            try? await Task.sleep(nanoseconds: 1500000000)
                            if !Task.isCancelled { self.message = nil }
                        }
                }
            }
    }

    private func save(_ point: (chapter: Int, range: Range<Double>)) {
        if let online {
            guard online.chapters.indices.contains(point.chapter) else { return }
            let name = SettingsKey.bookmarks(novelID: online.id)
            let json = settings.defaults.string(forKey: name) ?? "[]"
            guard var ids = try? JSONDecoder().decode(Set<String>.self, from: Data(json.utf8)) else { message = "书签读取失败"; return }
            guard ids.insert(online.chapters[point.chapter].id).inserted else { message = "已有书签"; return }
            guard let data = try? JSONEncoder().encode(ids.sorted()) else { message = "书签保存失败"; return }
            settings.defaults.set(String(decoding: data, as: UTF8.self), forKey: name)
            message = "已添加书签"
            return
        }
        guard let key else { return }
        if settings.bookmarks.bookmarks(for: key).contains(where: { mark in
            (chapterID.map { mark.chapterID == $0 } ?? (mark.chapterIndex == point.chapter))
                && (point.range.contains(mark.chapterProgression) || mark.chapterProgression == point.range.lowerBound)
        }) { message = "已有书签"; return }
        Task {
            let text = await snippet()
            do {
                _ = try settings.bookmarks.add(bookKey: key, chapterIndex: point.chapter, progression: point.range.lowerBound,
                                               chapterTitle: title, snippet: text, chapterID: chapterID)
                message = "已添加书签"
            } catch { message = "书签保存失败" }
        }
    }
}

struct ReaderChapterTop: PreferenceKey {
    static var defaultValue: CGFloat { -.infinity }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// 「阅读样式」面板末尾的「标记问题」：遇到跳页等异常时点一下，在诊断日志中写入标记与当前位置，
/// 之后从“我的 → 导出应用日志”分享时即可定位问题发生的时刻。日志不含书名或正文。
/// 面板打开期间阅读位置不变，记录的仍是打开面板前所在的页。
struct ReaderIssueMarkSection: View {
    let mark: () -> Void
    @State private var isShowingConfirmation = false

    var body: some View {
        Section {
            Button("标记问题", systemImage: "exclamationmark.bubble") {
                mark()
                isShowingConfirmation = true
            }
        } footer: {
            Text("遇到跳页、漏字等问题时点一下，会在诊断日志中记录此刻的阅读位置；之后可在“我的 → 导出应用日志”中分享。")
        }
        .alert("已标记", isPresented: $isShowingConfirmation) {
            Button("好", role: .cancel) {}
        } message: {
            Text("已在诊断日志中记录此刻的阅读位置。可在“我的 → 导出应用日志”中分享日志，并说明遇到的问题。")
        }
    }
}
