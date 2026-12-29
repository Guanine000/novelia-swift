// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit

/// 独立页面与阅读抽屉共用同一份列表和筛选规则。
struct ReaderAnnotationsSheet: View {
    @ObservedObject var store: ReaderAnnotationStore
    let bookKey: String
    let bookTitle: String
    let chapterTitle: (Int) -> String?
    let onJump: (ReaderAnnotation) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        CompatNavigationStack {
            ReaderAnnotationsDrawerPane(store: store, bookKey: bookKey, bookTitle: bookTitle,
                chapterTitle: chapterTitle, palette: .init(isDark: scheme == .dark)) { item in
                dismiss()
                onJump(item)
            }
            .navigationTitle("摘录与笔记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
        }
    }
}

struct ReaderAnnotationsDrawerPane: View {
    @ObservedObject var store: ReaderAnnotationStore
    let bookKey: String
    let bookTitle: String
    let chapterTitle: (Int) -> String?
    let palette: ReaderPaperPalette
    var currentChapter: Int? = nil
    var chapterID: (Int) -> String? = { _ in nil }
    var onlineNovel: Novel? = nil
    let onJump: (ReaderAnnotation) -> Void
    @State private var editor: ReaderAnnotationStore.Draft?
    @State private var pendingDelete: ReaderAnnotation?
    @State private var actionError: String?
    @State private var resumeDraft: AnnotationDraftLibrary.Entry?
    @State private var query = AnnotationQuery()
    @State private var copied: UUID?
    @FocusState private var searching: Bool

    var body: some View {
        let all = store.annotations(for: bookKey)
        let rows = query.results(in: all)
        VStack(spacing: 0) {
            controls(all, rows)
            Divider()
            List {
                if !query.restricted {
                    AnnotationDraftRows(library: store.drafts, bookKey: bookKey, selection: $resumeDraft)
                }
                if rows.isEmpty && (query.restricted || store.drafts.all(for: bookKey).isEmpty) {
                    emptyState.listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                ForEach(rows) { item in
                    card(item)
                        .padding(.horizontal, 14).padding(.vertical, 5)
                        .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .compatScrollContentBackgroundHidden()
        }
        .background(palette.paper)
        .tint(palette.brandGreen)
        .onValueChange(of: bookKey) { _, _ in query = AnnotationQuery() }
        .onValueChange(of: editor) { old, new in
            // 从筛选列表新建时，仅在条件挡住新笔记或草稿时清除，取消编辑不影响筛选。
            guard new == nil, let old, !old.editing, query.restricted else { return }
            if let item = store.annotation(id: old.id) {
                if query.results(in: [item]).isEmpty { resetFilters() }
            } else if store.drafts.matching(old) != nil { resetFilters() }
        }
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if !Task.isCancelled { copied = nil }
        }
        .compatSheet(item: $editor) { target in
            AnnotationEditorSheet(target: target, store: store)
        }
        .compatSheet(item: $resumeDraft) { entry in
            AnnotationEditorSheet(target: entry.target, store: store)
        }
        .confirmationDialog("删除这条记录？", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let annotation = pendingDelete {
                    do { try store.removeUnchanged(annotation) }
                    catch { actionError = error.localizedDescription }
                }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        }
        .alert("未能更新标注", isPresented: Binding(get: { actionError != nil },
                                                 set: { if !$0 { actionError = nil } })) {
            Button("好") { actionError = nil }
        } message: { Text(actionError ?? "") }
    }

    private var emptyState: some View {
        CompatUnavailable {
            Label(query.restricted ? "没有匹配的记录" : "还没有摘录或笔记", systemImage: query.restricted ? "magnifyingglass" : "highlighter")
        } description: {
            Text(query.restricted ? "换个关键词，或调整筛选条件。" : "点「写笔记」记录感想，也可以在正文选中文字添加摘录。")
        } actions: {
            if query.restricted { Button("显示全部") { resetFilters() } }
        }.frame(maxWidth: .infinity).padding(.vertical, 22)
    }

    private func resetFilters() {
        searching = false
        query = AnnotationQuery(order: query.order)
    }

    private func controls(_ all: [ReaderAnnotation], _ rows: [ReaderAnnotation]) -> some View {
        VStack(spacing: 4) {
            if !all.isEmpty || query.restricted {
                searchBar(all)
            }
            HStack(spacing: 8) {
                Menu {
                    if let index = currentChapter {
                        Button { compose(index) } label: { Label("章节笔记", systemImage: "doc.text") }
                    }
                    Button { compose(nil) } label: { Label("整书笔记", systemImage: "book") }
                } label: { Label("写笔记", systemImage: "square.and.pencil") }
                Spacer(minLength: 0)
                if !all.isEmpty {
                    sorting
                }
                if !rows.isEmpty {
                    CompatShareTextLink(text: AnnotationQuery.markdown(rows, book: bookTitle, chapter: chapterTitle)) {
                        Label(query.restricted ? "导出结果" : "导出 Markdown", systemImage: "square.and.arrow.up")
                    }.padding(.leading, 6)
                }
            }.font(.footnote).lineLimit(1).minimumScaleFactor(0.76).frame(minHeight: 40)
            if query.restricted {
                HStack {
                    Text("匹配 \(rows.count) / \(all.count) 条").font(.caption).foregroundStyle(palette.muted)
                    Spacer()
                    if !rows.isEmpty { Button("清除条件") { resetFilters() }.font(.caption) }
                }
            }
            chips
        }.padding(.horizontal, 14).padding(.vertical, 6)
    }

    private func compose(_ chapter: Int?) {
        do {
            editor = try store.prepareNote(bookKey: bookKey, chapter: chapter,
                                           chapterID: chapter.flatMap(chapterID), title: chapter.flatMap(chapterTitle))
        } catch { actionError = error.localizedDescription }
    }

    private func searchBar(_ all: [ReaderAnnotation]) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(palette.muted)
                TextField("搜索摘录或笔记", text: $query.keyword)
                    .focused($searching).submitLabel(.search).onSubmit { searching = false }
                    .foregroundStyle(palette.ink).disableAutocorrection(true)
                if !query.keyword.isEmpty {
                    Button { query.keyword = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("清空搜索")
                }
            }.padding(.horizontal, 12).frame(minHeight: 42)
                .background(palette.searchFill, in: RoundedRectangle(cornerRadius: 12))
            if searching {
                Button("完成") { searching = false }
            } else {
                filterMenu(all)
            }
        }
    }

    private var sorting: some View {
        Menu {
            Picker("排序方式", selection: $query.order) {
                ForEach(AnnotationQuery.Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
        } label: {
            Label(query.order.rawValue, systemImage: "arrow.up.arrow.down")
        }.accessibilityLabel("排序方式")
    }

    @ViewBuilder private var chips: some View {
        if query.hasFilters {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if query.kind != .all { chip(query.kind.rawValue) { query.kind = .all } }
                    if query.favoritesOnly { chip("已收藏") { query.favoritesOnly = false } }
                    if query.notes != .all { chip(query.notes.rawValue) { query.notes = .all } }
                    if let style = query.style { chip(style.title) { query.style = nil } }
                    if let key = query.ink { chip(ReaderAnnotation.Color(rawValue: key)?.title ?? key) { query.ink = nil } }
                }
            }.padding(.bottom, 5)
        }
    }

    private func chip(_ name: String, remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            HStack(spacing: 5) { Text(name); Image(systemName: "xmark").font(.caption2) }
                .font(.footnote).padding(.horizontal, 10).frame(minHeight: 32)
                .background(palette.chipFill, in: Capsule())
        }.accessibilityLabel("移除筛选 \(name)")
    }

    private func filterMenu(_ all: [ReaderAnnotation]) -> some View {
        let colors = Set(all.filter { $0.noteScope == nil }.map(\.inkKey)).sorted()
        return Menu {
            Toggle("只看收藏", isOn: $query.favoritesOnly)
            Menu("记录类型") {
                Picker("记录类型", selection: $query.kind) {
                    ForEach(AnnotationQuery.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
            Picker("笔记", selection: $query.notes) {
                ForEach(AnnotationQuery.NoteFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Menu("标记颜色") {
                Picker("标记颜色", selection: $query.ink) {
                    Text("全部颜色").tag(nil as String?)
                    ForEach(colors, id: \.self) { key in
                        Text(ReaderAnnotation.Color(rawValue: key)?.title ?? key).tag(Optional(key))
                    }
                }
            }
            Menu("标注样式") {
                Picker("标注样式", selection: $query.style) {
                    Text("全部样式").tag(nil as ReaderAnnotation.MarkStyle?)
                    ForEach(ReaderAnnotation.MarkStyle.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
            }
            if query.hasFilters {
                Button("重置筛选") { query = AnnotationQuery(keyword: query.keyword, order: query.order) }
            }
        } label: {
            Image(systemName: query.hasFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .font(.title2).frame(width: 42, height: 44).background(palette.chipFill, in: RoundedRectangle(cornerRadius: 12))
        }.accessibilityLabel("筛选摘录")
    }

    private func chapterLabel(_ item: ReaderAnnotation) -> String {
        if item.noteScope == .book { return "整书笔记" }
        if let onlineNovel, let id = item.chapterID {
            return onlineNovel.chapters.first(where: { $0.id == id })?.title ?? "章节不可用 · 已保留快照"
        }
        return item.sectionTitle ?? chapterTitle(item.chapterIndex) ?? "第 \(item.chapterIndex + 1) 章"
    }

    private func card(_ item: ReaderAnnotation) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if let scope = item.noteScope {
                    Image(systemName: scope == .book ? "book" : "doc.text").foregroundStyle(palette.brandGreen)
                } else {
                    Circle().fill(item.markTint).frame(width: 9, height: 9).overlay(Circle().stroke(palette.hairline))
                }
                Text(chapterLabel(item))
                    .font(.subheadline.weight(.medium)).lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    do { try store.toggleFavorite(item) } catch { actionError = error.localizedDescription }
                } label: {
                    Image(systemName: item.isFavorite ? "star.fill" : "star")
                        .foregroundStyle(item.isFavorite ? palette.brandGreen : palette.muted)
                        .frame(width: 40, height: 44).contentShape(Rectangle())
                }.accessibilityLabel((item.isFavorite ? "取消收藏" : "收藏") + (item.noteScope == nil ? "摘录" : "笔记"))
                Menu {
                    Button { editor = .init(editing: item) } label: { Label("编辑", systemImage: "pencil") }
                    if item.noteScope == nil {
                        Button { copy(item.quote, id: item.id) } label: { Label("复制摘录", systemImage: "doc.on.doc") }
                    }
                    if item.hasNote {
                        Button { copy(item.note, id: item.id) } label: { Label("复制笔记", systemImage: "note.text") }
                    }
                    Button(role: .destructive) { pendingDelete = item } label: { Label("删除", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(palette.muted).frame(width: 36, height: 44).contentShape(Rectangle())
                }.accessibilityLabel(item.noteScope == nil ? "摘录操作" : "笔记操作")
            }
            Button {
                searching = false
                if item.noteScope == nil { onJump(item) } else { editor = .init(editing: item) }
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    if item.noteScope == nil {
                        Text(verbatim: item.quote).font(.callout).lineLimit(4)
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(item.markTint.opacity(item.style == .highlight ? (palette.isDark ? 0.22 : 0.14) : 0),
                                        in: RoundedRectangle(cornerRadius: 8))
                    }
                    if item.hasNote {
                        Text(verbatim: item.note).font(.subheadline).lineLimit(3)
                    }
                    HStack {
                        Text(item.noteScope == .book ? "点击编辑" : (item.noteScope?.title ?? item.style.title))
                        Spacer()
                        if copied == item.id { Label("已复制", systemImage: "checkmark") }
                        else { Text(item.createdAt.formatted(date: .numeric, time: .shortened)) }
                    }.font(.caption).foregroundStyle(palette.muted)
                }.multilineTextAlignment(.leading).contentShape(Rectangle())
            }.padding(.bottom, 12)
        }
        .buttonStyle(.plain).foregroundStyle(palette.ink).padding(.horizontal, 12)
        .background(palette.card, in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium))
        .overlay(RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium).strokeBorder(palette.hairline))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button { editor = .init(editing: item) } label: { Label("编辑", systemImage: "pencil") }.tint(palette.brandGreen)
            Button(role: .destructive) { pendingDelete = item } label: { Label("删除", systemImage: "trash") }
        }
    }

    private func copy(_ text: String, id: UUID) {
        UIPasteboard.general.string = text
        copied = id
    }
}

/// 草稿只在所属书籍的列表中提供续写入口，不参与正式摘录的计数和导出。
private struct AnnotationDraftRows: View {
    @ObservedObject var library: AnnotationDraftLibrary
    let bookKey: String
    @Binding var selection: AnnotationDraftLibrary.Entry?

    var body: some View {
        let entries = library.all(for: bookKey)
        if !entries.isEmpty {
            Section("本机草稿") {
                ForEach(entries) { entry in
                    Button { selection = entry } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label("继续编辑", systemImage: "square.and.pencil")
                                Spacer()
                                Text(entry.modified, style: .relative).foregroundStyle(.secondary)
                            }.font(.footnote)
                            Text(entry.target.value.sectionTitle ?? entry.target.value.noteScope?.title ?? entry.target.value.quote).lineLimit(1).font(.subheadline).foregroundStyle(.secondary)
                            if !entry.note.isEmpty {
                                Text(verbatim: entry.note).lineLimit(2).foregroundStyle(.primary)
                            }
                        }.multilineTextAlignment(.leading).padding(.vertical, 4)
                    }
                }
            }
        }
    }
}

// MARK: - 跨书笔记中心

/// 请求随本次阅读导航传递。阅读器重排、重新出现、切换引擎时不应再次跳转。
final class NoteOpening {
    let note: ReaderAnnotation
    private(set) var consumed = false
    init(_ note: ReaderAnnotation) { self.note = note }
    func take() -> ReaderAnnotation? {
        guard !consumed else { return nil }
        consumed = true
        return note.noteScope == .book ? nil : note
    }
}

private struct NoteOpeningKey: EnvironmentKey { static let defaultValue: NoteOpening? = nil }
extension EnvironmentValues {
    var noteOpening: NoteOpening? {
        get { self[NoteOpeningKey.self] }
        set { self[NoteOpeningKey.self] = newValue }
    }
}

/// 在阅读器已有章节信息时记录显示名，列表滚动时无需反复打开 EPUB 或解析 TXT。
struct NoteSourceCapture: ViewModifier {
    let store: ReaderAnnotationStore
    let key: String?
    var legacy: String? = nil
    let title: String
    let chapter: (ReaderAnnotation) -> String?

    func body(content: Content) -> some View {
        content.background {
            if let key {
                Color.clear.frame(width: 0, height: 0)
                    .onReceive(store.$records) { records in
                        let rows = records.values.filter { $0.bookKey == key || $0.bookKey == legacy }
                        store.rememberSources(rows, title: title, chapter: chapter)
                    }.id(key)
            }
        }
    }
}

private struct NoteSource {
    var book: LibraryBook?
    var novel: Novel?
    var resumeChapter = 0
    let title: String
    let kind: String

    func index(_ note: ReaderAnnotation) -> Int? {
        guard let novel, !novel.chapters.isEmpty else { return nil }
        if note.noteScope == .book {
            let saved = resumeChapter
            return novel.chapters.indices.contains(saved) ? saved : 0
        }
        guard let id = note.chapterID else { return nil }
        return novel.chapters.firstIndex { $0.id == id }
    }

    func reason(_ note: ReaderAnnotation) -> String? {
        if let book {
            if book.isCloudOnly { return "请先从书库下载原书，再返回阅读。" }
            if !FileManager.default.fileExists(atPath: book.fileURL.path) { return "本机文件缺失，已保留笔记快照。" }
            return nil
        }
        if novel == nil { return "暂未找到原书或本机目录，仍可查看和收藏这条记录。" }
        return index(note) == nil ? "原章节已不在目录中，已保留笔记快照。" : nil
    }
}

struct NoteCenterView: View {
    @ObservedObject var store: ReaderAnnotationStore
    @EnvironmentObject private var library: LibraryStateStore
    @EnvironmentObject private var web: WebNovelDownloadStore
    @EnvironmentObject private var wenku: WenkuLocalLibraryStore
    @EnvironmentObject private var cloud: CloudBookStore
    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var auth: AccountAuthStore
    @State private var catalogs: [String: Novel] = [:]
    @State private var chapterTitles: [String: [String: String]] = [:]
    @State private var account = ""
    @State private var tab = "全部"
    @State private var query = NoteCenterQuery()
    @State private var selected: UUID?
    @State private var failure: String?
    @State private var picking = false

    private func sources(_ items: [ReaderAnnotation]) -> [String: NoteSource] {
        var map: [String: NoteSource] = [:]
        for book in library.books(web: web, wenku: wenku, cloud: cloud) {
            let type: String
            switch book.origin {
            case .webNovel: type = "网络下载"
            case .wenku(let record): type = record.parentWenkuID != nil ? "文库" : (record.sourceWebNovel == nil ? "本地导入" : "网络下载")
            }
            for key in library.annotationStorageKeys(for: book) where map[key]?.book?.isCloudOnly != false {
                map[key] = NoteSource(book: book, title: book.title, kind: type)
            }
        }
        for item in items where map[item.bookKey] == nil {
            let novel = account == auth.offlineAccountScope ? catalogs[item.bookKey] : nil
            let label = store.sourceLabels[item.id.uuidString]
            let resume = novel.map { settings.defaults.integer(forKey: ReadingProgressStore.chapterKey(novelID: $0.id)) } ?? 0
            map[item.bookKey] = NoteSource(novel: novel, resumeChapter: resume, title: novel?.title ?? label?.book ?? "未找到原书",
                                          kind: novel != nil ? "在线" : "原书缺失")
        }
        return map
    }

    var body: some View {
        let items = store.records.values.filter { !$0.isDeleted }
        let map = sources(items)
        let chapters = Dictionary(uniqueKeysWithValues: items.map { item in
            (item.id, chapter(item, map[item.bookKey]))
        })
        let rows = query.results(items, titles: map.mapValues(\.title), chapters: chapters, sources: map.mapValues(\.kind))
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索书名、章节、原文或笔记", text: $query.filter.keyword)
                        .font(.subheadline).submitLabel(.search).compatAutocorrectionDisabled()
                    if !query.filter.keyword.isEmpty {
                        Button { query.filter.keyword = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .accessibilityLabel("清空搜索")
                    }
                }.padding(.horizontal, 12).frame(minHeight: 40).background(NoveliaStyle.card, in: RoundedRectangle(cornerRadius: 12))
                Button { picking = true } label: {
                    Image(systemName: query.source != nil || filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .font(.title2).frame(width: 44, height: 44)
                }.accessibilityLabel("筛选笔记")
            }.padding(.horizontal, 16)
            Picker("笔记分类", selection: $tab) {
                ForEach(["全部", "书籍", "收藏"], id: \.self) { Text($0).tag($0) }
            }.pickerStyle(.segmented).padding(.horizontal, 16)
            .onValueChange(of: tab) { _, value in
                query.filter.favoritesOnly = value == "收藏"
                query.bookKey = nil
            }
            HStack {
                if let key = query.bookKey {
                    Button { query.bookKey = nil } label: {
                        Label(map[key]?.title ?? "全部书籍", systemImage: "chevron.left").lineLimit(1)
                    }
                }
                if tab == "书籍" && query.bookKey == nil {
                    Text("\(Set(rows.map(\.bookKey)).count) 本 · \(rows.count) 条").foregroundStyle(.secondary)
                } else { Text("\(rows.count) 条").foregroundStyle(.secondary) }
                Spacer()
                Menu {
                    Picker("排序", selection: $query.order) {
                        ForEach(NoteCenterQuery.Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                } label: { Label(query.order.rawValue, systemImage: "arrow.up.arrow.down") }
            }.font(.subheadline).padding(.horizontal, 18).frame(minHeight: 32)
            if rows.isEmpty {
                Spacer()
                Image(systemName: "note.text").font(.largeTitle).foregroundStyle(.secondary)
                Text(items.isEmpty ? "还没有摘录或笔记" : "没有匹配的笔记").font(.headline)
                if items.isEmpty { Text("阅读时保存的摘录和笔记会显示在这里。").font(.footnote).foregroundStyle(.secondary) }
                else { Button("查看全部") { tab = "全部"; query = NoteCenterQuery() } }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if tab == "书籍" && query.bookKey == nil {
                            bookGroups(rows, map)
                        } else {
                            ForEach(rows) { row in
                                if let source = map[row.bookKey] {
                                    NoteCenterCard(item: row, source: source, chapter: chapters[row.id] ?? "",
                                        full: false, open: { selected = row.id }, star: { toggle(row) })
                                }
                            }
                        }
                    }.padding(.horizontal, 16).padding(.bottom, 24)
                }
            }
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .navigationTitle("笔记中心").navigationBarTitleDisplayMode(.inline)
        .compatToolbar(.hidden, for: .tabBar)
        .compatNavigationDestination(item: $selected) { id in
            if let item = store.annotation(id: id), let source = map[item.bookKey] {
                NoteCenterDetail(store: store, id: id, source: source, chapter: chapters[id] ?? "")
            } else { Text("这条笔记已删除") }
        }
        .compatSheet(isPresented: $picking) {
            NoteCenterFilters(query: $query, colors: Set(items.filter { $0.noteScope == nil }.map(\.inkKey)).sorted())
        }
        .task(id: "\(auth.offlineAccountScope)|\(web.isReady)|\(wenku.isReady)") {
            let scope = auth.offlineAccountScope
            // 从「我的」冷启动时书库标签可能尚未出现，此处只请求已有书库实例补齐身份。
            let books = library.books(web: web, wenku: wenku, cloud: cloud)
            if web.isReady && wenku.isReady && books.contains(where: { !$0.isCloudOnly && library.hashByBook[$0.key] == nil }) {
                await library.refreshHashes(for: books)
            }
            var novels = [String: Novel]()
            for key in Set(items.map(\.bookKey)) where key.hasPrefix("online:") && novels[key] == nil {
                guard !Task.isCancelled else { return }
                novels[key] = await settings.offlineChapters.cachedCatalog(bookID: String(key.dropFirst(7)), account: scope)
            }
            guard !Task.isCancelled else { return }
            // 仅加载有笔记的作品目录。标题按章节 ID 建索引，避免搜索每个字符都遍历长目录。
            chapterTitles = novels.mapValues { novel in
                Dictionary(novel.chapters.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
            }
            account = scope; catalogs = novels
        }
        .alert("收藏失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private var filtered: Bool {
        var filter = query.filter
        filter.favoritesOnly = false
        return filter.hasFilters
    }

    private func chapter(_ item: ReaderAnnotation, _ source: NoteSource?) -> String {
        if item.noteScope == .book { return "整书笔记" }
        if source?.novel != nil, let id = item.chapterID, let title = chapterTitles[item.bookKey]?[id] { return title }
        return item.sectionTitle ?? store.sourceLabels[item.id.uuidString]?.chapter ?? "第 \(item.chapterIndex + 1) 章"
    }

    private func toggle(_ item: ReaderAnnotation) {
        do { try store.toggleFavorite(item) } catch { failure = error.localizedDescription }
    }

    private func bookGroups(_ rows: [ReaderAnnotation], _ sources: [String: NoteSource]) -> some View {
        let groups = Dictionary(grouping: rows, by: \.bookKey)
        var seen = Set<String>()
        let keys = rows.map(\.bookKey).filter { seen.insert($0).inserted }
        return ForEach(keys, id: \.self) { key in
            if let source = sources[key] {
                Button { query.bookKey = key } label: {
                    HStack(spacing: 12) {
                        NoteSourceCover(source: source)
                        VStack(alignment: .leading) {
                            Text(source.title).font(.headline).lineLimit(2)
                            Text(source.kind).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(groups[key]?.count ?? 0) 条").foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption)
                    }.padding(14).background(NoveliaStyle.card, in: RoundedRectangle(cornerRadius: 16))
                }.buttonStyle(.plain).accessibilityIdentifier("note-center-book")
            }
        }
    }
}

private struct NoteSourceCover: View {
    let source: NoteSource
    var body: some View {
        Group {
            if let book = source.book { LibraryCoverView(book: book, width: 34, height: 46) }
            else if let novel = source.novel { BookCover(novel: novel, width: 34, height: 46) }
            else { Image(systemName: "book.closed").foregroundStyle(.secondary) }
        }.frame(width: 34, height: 46).accessibilityHidden(true)
    }
}

private struct NoteCenterCard: View {
    let item: ReaderAnnotation
    let source: NoteSource
    let chapter: String
    let full: Bool
    let open: () -> Void
    let star: () -> Void

    private var text: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                NoteSourceCover(source: source)
                VStack(alignment: .leading, spacing: 3) {
                    Text(source.title).font(.subheadline.weight(.semibold)).lineLimit(full ? nil : 1)
                    Text(source.kind + " · " + chapter).font(.caption).foregroundStyle(.secondary).lineLimit(full ? nil : 1)
                }
                Spacer(minLength: 42)
            }
            if item.noteScope == nil {
                Text(item.quote).font(.body).lineSpacing(4).lineLimit(full ? nil : 4)
                    .padding(.leading, 12).overlay(alignment: .leading) {
                        Capsule().fill(item.markTint).frame(width: 3)
                    }
            }
            if item.hasNote {
                Text(item.note).font(.callout).lineSpacing(3).lineLimit(full ? nil : 3)
                    .foregroundStyle(item.noteScope == nil ? Color.secondary : Color.primary)
            }
            HStack {
                Text(item.noteScope == .book ? "笔记" : (item.noteScope?.title ?? (item.hasNote ? "摘录与笔记" : "摘录")))
                Spacer()
                Text(item.updatedAt, style: .date)
            }.font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if full { text.textSelection(.enabled) }
            else {
                Button(action: open) { text }.buttonStyle(.plain).accessibilityIdentifier("note-center-row")
            }
            Button(action: star) {
                Image(systemName: item.isFavorite ? "star.fill" : "star")
                    .foregroundStyle(item.isFavorite ? Color.orange : Color.secondary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(item.isFavorite ? "取消收藏" : "收藏")
        }
        .padding(16).background(NoveliaStyle.card, in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct NoteCenterDetail: View {
    @ObservedObject var store: ReaderAnnotationStore
    let id: UUID
    let source: NoteSource
    let chapter: String
    @State private var failure: String?

    var body: some View {
        ScrollView {
            if let note = store.annotation(id: id) {
                VStack(spacing: 16) {
                    NoteCenterCard(item: note, source: source, chapter: chapter, full: true, open: {}) {
                        do { try store.toggleFavorite(note) } catch { failure = error.localizedDescription }
                    }
                    if let failure { Text(failure).foregroundStyle(.red) }
                    if let reason = source.reason(note) {
                        Label(reason, systemImage: "info.circle").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        NavigationLink {
                            NoteReadingDestination(note: note, source: source)
                        } label: {
                            Label(note.noteScope == .book ? "打开书籍" : note.noteScope == .chapter ? "打开章节" : "回到原文",
                                  systemImage: "book").font(.headline).frame(maxWidth: .infinity, minHeight: 46)
                        }.buttonStyle(.borderedProminent).accessibilityIdentifier("note-center-read")
                    }
                }.padding(16)
            } else { Text("这条笔记已删除") }
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .navigationTitle("笔记详情").navigationBarTitleDisplayMode(.inline)
        .compatToolbar(.hidden, for: .tabBar)
    }
}

private struct NoteReadingDestination: View {
    let note: ReaderAnnotation
    let source: NoteSource
    @State private var opening: NoteOpening

    init(note: ReaderAnnotation, source: NoteSource) {
        self.note = note
        self.source = source
        _opening = State(initialValue: NoteOpening(note))
    }

    var body: some View {
        Group {
            if let book = source.book { LibraryReaderDestination(book: book) }
            else if let novel = source.novel, let index = source.index(note) {
                ReaderView(novel: novel, startingAt: index)
            }
        }.environment(\.noteOpening, opening)
    }
}

private struct NoteCenterFilters: View {
    @Binding var query: NoteCenterQuery
    let colors: [String]
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        CompatNavigationStack {
            Form {
                Section {
                    Picker("类型", selection: $query.filter.kind) {
                        ForEach(AnnotationQuery.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("来源", selection: $query.source) {
                        Text("全部来源").tag(nil as String?)
                        ForEach(["在线", "网络下载", "文库", "本地导入", "原书缺失"], id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    Picker("笔记", selection: $query.filter.notes) {
                        ForEach(AnnotationQuery.NoteFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
                Section("摘录标记") {
                    Picker("颜色", selection: $query.filter.ink) {
                        Text("全部颜色").tag(nil as String?)
                        ForEach(colors, id: \.self) { key in
                            Text(ReaderAnnotation.Color(rawValue: key)?.title ?? key).tag(Optional(key))
                        }
                    }
                    Picker("样式", selection: $query.filter.style) {
                        Text("全部样式").tag(nil as ReaderAnnotation.MarkStyle?)
                        ForEach(ReaderAnnotation.MarkStyle.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                    }
                }
            }
            .navigationTitle("筛选笔记").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("重置") {
                        query.source = nil
                        query.filter = AnnotationQuery(keyword: query.filter.keyword, favoritesOnly: query.filter.favoritesOnly)
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }.compatPresentationDetents(.medium, .large)
    }
}
