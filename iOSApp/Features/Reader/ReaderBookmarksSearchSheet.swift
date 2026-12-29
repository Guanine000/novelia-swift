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

    @Environment(\.dynamicTypeSize) private var typeSize

    // 初始面板只容纳输入和范围提示，提交后为结果列表留出空间。
    private var initialHeight: CompatDetent {
        guard #available(iOS 16, *), tab == .search, searchedQuery == nil, typeSize <= .xxLarge else { return .medium }
        return .height(scopeDescription == nil ? 124 : 162)
    }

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
        .compatPresentationDetents(initialHeight, .large)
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
                                       description: Text("分页时下拉正文，滚动时在章首下拉，即可添加或删除书签。"))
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
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").font(.subheadline).foregroundStyle(.secondary)
                    TextField("搜索本书内容", text: $query)
                        .font(.callout)
                        .textInputAutocapitalization(.never)
                        .compatAutocorrectionDisabled()
                        .submitLabel(.search)
                        .focused($isSearchFocused)
                        .onSubmit(startSearch)
                    if searchTask != nil { ProgressView().controlSize(.small) }
                }
                .padding(.horizontal, 11)
                .frame(minHeight: 36)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .onTapGesture { isSearchFocused = true }
                Button("查找", action: startSearch)
                    .font(.callout.weight(.medium))
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || searchTask != nil)
            }
            .padding(.horizontal, 18)
            if let scopeDescription {
                Text(scopeDescription).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22).padding(.vertical, 5)
            }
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
extension Novel {
    var passageKey: String { "online:" + id }

    func passageChapter(_ index: Int) -> String? {
        chapters.indices.contains(index) ? chapters[index].id : nil
    }
}

struct OnlineBookmarkList: View {
    let novel: Novel
    let jump: (ReaderPassage) -> Void
    @EnvironmentObject private var settings: ReaderSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        CompatNavigationStack {
            OnlineBookmarksDrawerPane(novel: novel, palette: ReaderPaperPalette(isDark: false), store: settings.bookmarks) { index in
                jump(index)
                dismiss()
            }
            .navigationTitle("书签").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .compatTopBarTrailing) { Button("关闭") { dismiss() } } }
        }
    }
}

/// 统一阅读抽屉内的在线章节书签页：纸面卡片样式，同时保留旧章节书签和带引文的段落书签。
struct OnlineBookmarksDrawerPane: View {
    let novel: Novel
    let palette: ReaderPaperPalette
    let onJump: (ReaderPassage) -> Void
    @ObservedObject var store: ReaderBookmarkStore
    @State private var errorMessage: String?
    @AppStorage private var json: String

    init(novel: Novel, palette: ReaderPaperPalette, store: ReaderBookmarkStore, onJump: @escaping (ReaderPassage) -> Void) {
        self.store = store
        self.novel = novel
        self.palette = palette
        self.onJump = onJump
        _json = AppStorage(wrappedValue: "[]", SettingsKey.bookmarks(novelID: novel.id))
    }

    var body: some View {
        let ids = (try? JSONDecoder().decode(Set<String>.self, from: Data(json.utf8))) ?? []
        let indices = novel.chapters.indices.filter { ids.contains(novel.chapters[$0].id) }
        let marks = store.bookmarks(for: novel.passageKey)
        List {
            if indices.isEmpty && marks.isEmpty {
                CompatUnavailable("还没有书签", systemImage: "bookmark",
                                  description: Text("分页时下拉正文，滚动时在章首下拉，即可添加书签。"))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                Text("下拉添加书签，选段可定位到段落 · 左滑删除")
                    .font(.caption)
                    .foregroundStyle(palette.muted)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 4)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)

                ForEach(marks) { mark in
                    let index = novel.chapters.firstIndex { $0.id == mark.chapterID }
                    Button {
                        guard let index else { errorMessage = "当前目录中找不到原章节，已保留书签快照。"; return }
                        onJump(ReaderPassage(chapter: index, bookmark: mark))
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(index.map { novel.chapters[$0].title } ?? mark.chapterTitle ?? "章节不可用")
                                    .font(.callout.weight(.semibold)).foregroundStyle(palette.brandGreen)
                                Spacer()
                                Text(FractionText.percent(mark.chapterProgression)).font(.caption.monospacedDigit())
                            }
                            if !mark.snippet.isEmpty { Text(mark.snippet).font(.subheadline).lineLimit(3) }
                        }
                        .multilineTextAlignment(.leading).padding(12)
                        .background(palette.card, in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium))
                    }
                    .buttonStyle(.plain).listRowBackground(Color.clear).listRowSeparator(.hidden)
                    .swipeActions {
                        Button("删除", role: .destructive) {
                            do { try store.remove(mark.id) } catch { errorMessage = error.localizedDescription }
                        }
                    }
                }
                ForEach(indices, id: \.self) { index in
                    let chapter = novel.chapters[index]
                    Button {
                        onJump(ReaderPassage(chapter: index, bookmark: nil))
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(chapter.title)
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(palette.brandGreen)
                                    .multilineTextAlignment(.leading)
                                if let date = chapter.formattedUpdateDate {
                                    Text(date)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(palette.muted)
                                }
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(palette.muted)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.card, in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium))
                        .overlay(RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium).strokeBorder(palette.hairline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 5)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .swipeActions {
                        Button("删除", role: .destructive) {
                            if let data = try? JSONEncoder().encode(ids.subtracting([chapter.id]).sorted()) {
                                json = String(decoding: data, as: UTF8.self)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .compatScrollContentBackgroundHidden()
        .background(palette.paper)
        .alert("书签", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }
}

/// 统一阅读抽屉内的本地书签页：纸面卡片样式，复用同一个 `ReaderBookmarkStore`。
struct ReaderBookmarksDrawerPane: View {
    @ObservedObject var store: ReaderBookmarkStore
    let bookKey: String
    let chapterTitle: (Int) -> String?
    let palette: ReaderPaperPalette
    var legacyBookKey: String? = nil
    var chapterIDAtIndex: (Int) -> String? = { _ in nil }
    var resolveChapter: ((ReaderBookmark) -> Int?)? = nil
    let onJump: (Int, Double) -> Void
    @State private var saveError: String?

    var body: some View {
        let legacy = legacyBookKey.map { store.bookmarks(for: $0).filter { chapterIDAtIndex($0.chapterIndex) == nil } } ?? []
        let bookmarks = (store.bookmarks(for: bookKey) + legacy).sorted {
            let lhs = resolveChapter?($0) ?? ($0.chapterID == nil ? $0.chapterIndex : Int.max)
            let rhs = resolveChapter?($1) ?? ($1.chapterID == nil ? $1.chapterIndex : Int.max)
            return (lhs, $0.chapterProgression) < (rhs, $1.chapterProgression)
        }
        return List {
            if bookmarks.isEmpty {
                CompatUnavailable("还没有书签", systemImage: "bookmark",
                                  description: Text("分页时下拉正文，滚动时在章首下拉，即可添加或删除书签。"))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                Text("下拉正文或章首即可添加或删除书签 · 左滑删除")
                    .font(.caption)
                    .foregroundStyle(palette.muted)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 4)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)

                ForEach(bookmarks) { bookmark in
                    let resolvedIndex = resolveChapter?(bookmark) ?? (bookmark.chapterID == nil ? bookmark.chapterIndex : nil)
                    Button {
                        if let index = resolvedIndex {
                            onJump(index, bookmark.chapterProgression)
                        } else {
                            saveError = "本机尚未包含或核对这个章节，请在章节同步与更新中核对或更新 EPUB。"
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text(bookmark.chapterTitle ?? chapterTitle(bookmark.chapterIndex) ?? "第 \(bookmark.chapterIndex + 1) 章")
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(palette.brandGreen)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(FractionText.percent(bookmark.chapterProgression))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(palette.muted)
                            }
                            if bookmark.chapterID != nil, resolvedIndex == nil {
                                Text("本机章节未下载或未核对")
                                    .font(.footnote)
                                    .foregroundStyle(NoveliaStyle.warning)
                            }
                            if !bookmark.snippet.isEmpty {
                                Text(bookmark.snippet)
                                    .font(.subheadline)
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            Text(bookmark.createdAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(palette.muted)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.card, in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium))
                        .overlay(RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium).strokeBorder(palette.hairline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 5)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .swipeActions {
                        Button("删除", role: .destructive) {
                            do { try store.remove(bookmark.id) } catch { saveError = "未能保存删除操作，请重试。" }
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .compatScrollContentBackgroundHidden()
        .background(palette.paper)
        .alert("书签保存失败", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("好", role: .cancel) { saveError = nil }
        } message: { Text(saveError ?? "") }
    }
}

/// 当前页无书签时下拉添加，已有书签时下拉删除；滚动阅读需额外判断正文是否已经到顶。
/// 同时在右上角显示微信读书风格的书签丝带（分页引擎自带时传 `showsRibbon: false`），并在下拉过程中给出实时状态提示。
struct ReaderPullBookmark: ViewModifier {
    private static let pullThreshold: CGFloat = 88

    /// 下拉目标页：写入与删除、已有书签判定都以它为准。
    struct BookmarkTarget {
        var chapter: Int
        var range: Range<Double>
        var chapterID: String?
        /// 目标页对应的书籍身份键（网络小说已核对章节与旧哈希记录使用不同键）；nil 时沿用 `key`。
        var key: String? = nil
    }

    @EnvironmentObject private var settings: ReaderSettings
    var key: String?
    var page: (chapter: Int, range: Range<Double>)?
    var title: String?
    var chapterID: String? = nil
    var atTop: Bool = true
    var chromeVisible: Bool = false
    /// 分页引擎已把书签丝带直接画在页面/纸面快照上时传 false，避免重复叠加或翻页滞后。
    var showsRibbon: Bool = true
    /// 正文存在文字选区或正在调整选区手柄时返回 true，防止向下拖动选柄误触发下拉书签。
    var isPullBlocked: () -> Bool = { false }
    /// 实时解析屏幕实际显示的页。引擎的位置回报可能滞后于屏幕上的页（如 Readium 翻页动画结束后才回报新进度），
    /// 因此提供时以下拉开始瞬间的实时页为准确认已有书签、冻结下拉目标；未提供时退回 `page` / `chapterID`。
    var resolveLiveTarget: (() -> BookmarkTarget?)? = nil
    var snippet: () async -> String
    @State private var message: String?
    @State private var startedAtTop: Bool?
    /// 下拉开始瞬间冻结的目标页：写入与删除都用它，避免手势期间位置回报抖动使写入页与查询页不一致。
    @State private var pullTarget: BookmarkTarget?
    @State private var pullOffset: CGFloat = 0
    @State private var crossedThreshold = false
    @State private var bookmarksRevision = 0

    /// 下拉开始瞬间解析目标页：优先实时页，其次传入的 `page` / `chapterID`。
    private func liveTarget() -> BookmarkTarget? {
        if let resolved = resolveLiveTarget?() { return resolved }
        guard let page else { return nil }
        return BookmarkTarget(chapter: page.chapter, range: page.range, chapterID: chapterID)
    }

    private var activeTarget: BookmarkTarget? {
        pullTarget ?? liveTarget()
    }

    private var currentPageHasBookmark: Bool {
        guard let target = activeTarget else { return false }
        _ = bookmarksRevision
        guard let key = target.key ?? key else { return false }
        return settings.bookmarks.hasBookmark(for: key, chapter: target.chapter, chapterID: target.chapterID, in: target.range)
    }

    func body(content: Content) -> some View {
        let hasBookmark = currentPageHasBookmark
        content.simultaneousGesture(DragGesture(minimumDistance: 12)
            .onChanged { value in
                if isPullBlocked() {
                    startedAtTop = false
                    pullTarget = nil
                    if pullOffset != 0 { pullOffset = 0 }
                    if crossedThreshold { crossedThreshold = false }
                    return
                }
                if startedAtTop == nil {
                    startedAtTop = atTop
                    pullTarget = liveTarget()
                }
                guard startedAtTop == true, atTop, pullTarget != nil,
                      value.translation.height > 14,
                      value.translation.height > abs(value.translation.width) * 1.5 else {
                    if pullOffset != 0 { pullOffset = 0 }
                    if crossedThreshold { crossedThreshold = false }
                    return
                }
                pullOffset = value.translation.height
                if value.translation.height >= Self.pullThreshold {
                    if !crossedThreshold {
                        crossedThreshold = true
                        NoveliaHaptics.selection()
                    }
                } else if crossedThreshold {
                    crossedThreshold = false
                }
            }
            .onEnded { value in
                let shouldToggle = !isPullBlocked()
                    && startedAtTop == true && atTop
                    && value.translation.height > Self.pullThreshold
                    && value.translation.height > abs(value.translation.width) * 2
                startedAtTop = nil
                let target = pullTarget ?? liveTarget()
                pullTarget = nil
                pullOffset = 0
                crossedThreshold = false
                guard shouldToggle, let target else { return }
                toggle(target)
            })
            .overlay(alignment: .topTrailing) {
                if showsRibbon {
                    ReaderBookmarkRibbonOverlay(
                        store: settings.bookmarks,
                        key: key,
                        page: activeTarget.map { (chapter: $0.chapter, range: $0.range) },
                        chapterID: activeTarget?.chapterID,
                        chromeVisible: chromeVisible
                    )
                }
            }
            .overlay(alignment: .top) {
                if pullOffset > 0 {
                    let reached = pullOffset >= Self.pullThreshold
                    let (symbol, label, tint): (String, String, Color) = hasBookmark
                        ? (reached ? "bookmark.slash.fill" : "bookmark.fill",
                           reached ? "松手删除书签" : "下拉删除书签",
                           reached ? NoveliaStyle.danger : NoveliaStyle.brandGreen)
                        : (reached ? "bookmark.fill" : "bookmark",
                           reached ? "松手添加书签" : "下拉添加书签",
                           reached ? NoveliaStyle.brandGreen : .secondary)
                    HStack(spacing: 6) {
                        Image(systemName: symbol)
                            .foregroundStyle(tint)
                        Text(label)
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, (chromeVisible ? 64 : 16) + min(pullOffset - 14, 42) * 0.45)
                    .allowsHitTesting(false)
                } else if let message {
                    Text(message).font(.subheadline).padding(12).background(.regularMaterial, in: Capsule())
                        .padding(.top, chromeVisible ? 64 : 16).allowsHitTesting(false)
                        .task(id: message) {
                            try? await Task.sleep(nanoseconds: 1500000000)
                            if !Task.isCancelled { self.message = nil }
                        }
                }
            }
            .onReceive(settings.bookmarks.objectWillChange) { _ in
                bookmarksRevision &+= 1
            }
    }

    private func toggle(_ raw: BookmarkTarget) {
        let point = (chapter: raw.chapter, range: raw.range)
        guard let key = raw.key ?? key else { return }
        let existing = settings.bookmarks.matchingBookmarks(for: key, chapter: point.chapter, chapterID: raw.chapterID, in: point.range)
        if !existing.isEmpty {
            do {
                try settings.bookmarks.remove(existing.map(\.id))
                message = "已删除书签"
            } catch { message = "书签删除失败" }
            return
        }
        Task {
            let text = await snippet()
            do {
                _ = try settings.bookmarks.add(bookKey: key, chapterIndex: point.chapter, progression: point.range.lowerBound,
                                               chapterTitle: title, snippet: text, chapterID: raw.chapterID)
                message = "已添加书签"
            } catch { message = "书签保存失败" }
        }
    }
}

/// 微信读书风格的右上角燕尾书签丝带几何与 UIKit 绘制辅助（SwiftUI 浮层与卷页/平移纸面共用）。
enum ReaderBookmarkRibbonMetrics {
    static let width: CGFloat = 18
    static let height: CGFloat = 28
    static let trailingInset: CGFloat = 20

    static func rect(containerWidth: CGFloat, topY: CGFloat) -> CGRect {
        CGRect(x: max(0, containerWidth - trailingInset - width), y: topY, width: width, height: height)
    }

    static func cgPath(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        let notchDepth = min(rect.height * 0.24, rect.width * 0.36)
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - notchDepth))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }

    static func draw(in context: CGContext, containerWidth: CGFloat, topY: CGFloat, color: UIColor) {
        let frame = rect(containerWidth: containerWidth, topY: topY)
        let path = cgPath(in: frame)
        context.saveGState()
        context.addPath(path)
        context.setFillColor(color.cgColor)
        context.fillPath()
        context.addPath(path)
        context.setStrokeColor(UIColor.white.withAlphaComponent(0.28).cgColor)
        context.setLineWidth(0.5)
        context.strokePath()
        context.restoreGState()
    }
}

/// 微信读书风格的右上角燕尾书签丝带形状（顶部平直、底部居中 V 形缺口）。
private struct ReaderBookmarkRibbonShape: Shape {
    func path(in rect: CGRect) -> Path {
        Path(ReaderBookmarkRibbonMetrics.cgPath(in: rect))
    }
}

/// 独立观察 `ReaderBookmarkStore`，让增删/同步后右上角丝带即时显隐。
private struct ReaderBookmarkRibbonOverlay: View {
    @ObservedObject var store: ReaderBookmarkStore
    let key: String?
    let page: (chapter: Int, range: Range<Double>)?
    let chapterID: String?
    let chromeVisible: Bool

    private var isBookmarked: Bool {
        guard let page else { return false }
        guard let key else { return false }
        return store.hasBookmark(for: key, chapter: page.chapter, chapterID: chapterID, in: page.range)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if isBookmarked {
                ReaderBookmarkRibbonShape()
                    .fill(NoveliaStyle.brandGreen)
                    .overlay(
                        ReaderBookmarkRibbonShape()
                            .stroke(Color.white.opacity(0.28), lineWidth: 0.5)
                    )
                    .frame(width: ReaderBookmarkRibbonMetrics.width, height: ReaderBookmarkRibbonMetrics.height)
                    .padding(.trailing, ReaderBookmarkRibbonMetrics.trailingInset)
                    .padding(.top, chromeVisible ? 48 : 0)
                    .accessibilityLabel("当前页已添加书签")
                    .accessibilityIdentifier("reader-bookmark-indicator")
            }
        }
        .animation(.easeInOut(duration: 0.18), value: chromeVisible)
        .allowsHitTesting(false)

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
        VStack(alignment: .leading, spacing: 10) {
            MeCardSection(title: "问题排查") {
                Button {
                    NoveliaHaptics.light()
                    mark()
                    isShowingConfirmation = true
                } label: {
                    MeNavigationRow(
                        title: "标记问题",
                        subtitle: "记录此刻的阅读位置到诊断日志",
                        systemImage: "exclamationmark.bubble",
                        iconTint: NoveliaStyle.warning,
                        showsChevron: false
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("标记问题")
            }
            MeSectionFooter(text: "遇到跳页、漏字等问题时点一下，会在诊断日志中记录此刻的阅读位置；之后可在“我的 → 导出应用日志”中分享。")
        }
        .alert("已标记", isPresented: $isShowingConfirmation) {
            Button("好", role: .cancel) {}
        } message: {
            Text("已在诊断日志中记录此刻的阅读位置。可在“我的 → 导出应用日志”中分享日志，并说明遇到的问题。")
        }
    }
}
