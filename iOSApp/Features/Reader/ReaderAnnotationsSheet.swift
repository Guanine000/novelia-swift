// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit
import ReadiumZIPFoundation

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
    @State private var tagRequest: NoteTagRequest?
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
        .compatSheet(item: $tagRequest) { NoteTagEditor(store: store, request: $0) }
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
                    Button { tagRequest = NoteTagRequest(rows: [item]) } label: { Label("编辑标签", systemImage: "tag") }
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
                    if !item.tags.isEmpty {
                        NoteTagText(item: item).lineLimit(2)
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
    @State private var selecting = false
    @State private var selection: [UUID: ReaderAnnotation] = [:]
    @State private var tagRequest: NoteTagRequest?
    @State private var managing: TagSelection?
    @State private var review: NoteReviewDeck?
    @State private var exporting: NoteExportRequest?
    @State private var cachedRows: [ReaderAnnotation] = []
    @State private var applied: SearchKey?
    @State private var generation = 0
    @State private var onlineKeys = Set<String>()
    @State private var snapshot = CenterSnapshot()

    // 选择和弹窗更新不应重读书库或重新排序。数据源变化时单独刷新只读快照。
    private struct CenterSnapshot {
        var items: [ReaderAnnotation] = []
        var map: [String: NoteSource] = [:]
        var chapters: [UUID: String] = [:]
    }
    private struct CatalogKey: Equatable {
        let scope: String
        let keys: Set<String>
    }
    private struct SearchKey: Equatable {
        let query: NoteCenterQuery
        let generation: Int
    }
    private func refreshSnapshot() {
        let items = store.records.values.filter { !$0.isDeleted }
        onlineKeys = Set(items.lazy.map(\.bookKey).filter { $0.hasPrefix("online:") })
        let map = sources(items)
        let chapters = Dictionary(uniqueKeysWithValues: items.map { ($0.id, chapter($0, map[$0.bookKey])) })
        snapshot = CenterSnapshot(items: items, map: map, chapters: chapters)
        generation &+= 1
    }

    private func search(_ key: SearchKey) async {
        if applied == key { return }
        let data = snapshot
        if !key.query.filter.trimmed.isEmpty && data.items.count > 300 {
            do { try await Task.sleep(nanoseconds: 160_000_000) } catch { return }
        }
        let items = data.items, titles = data.map.mapValues(\.title)
        let chapters = data.chapters, kinds = data.map.mapValues(\.kind)
        let work = Task.detached(priority: .userInitiated) {
            key.query.results(items, titles: titles, chapters: chapters, sources: kinds)
        }
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled, key.generation == generation, key.query == query else { return }
        cachedRows = result
        applied = key
    }

    private func reviewNext(_ rows: [ReaderAnnotation]) {
        var deck = review ?? NoteReviewDeck()
        if deck.next(in: rows.map(\.id)) != nil { review = deck }
    }

    private func exportSelection() {
        let rows = cachedRows.filter { selection[$0.id] != nil }
        guard !rows.isEmpty, rows.count == selection.count,
              rows.allSatisfy({ store.annotation(id: $0.id) == selection[$0.id] }) else {
            failure = "部分笔记已变更，请重新选择后导出。"
            return
        }
        exporting = NoteExportRequest(rows: rows, titles: snapshot.map.mapValues(\.title), chapters: snapshot.chapters)
    }


    private struct TagSelection: Identifiable {
        let id: String
        let rows: [ReaderAnnotation]
    }
    private var grouping: Bool {
        (tab == "书籍" && query.bookKey == nil) || (tab == "标签" && query.tag == nil)
    }

    private func finishSelection() {
        selecting = false
        selection.removeAll()
    }

    private func choose(_ item: ReaderAnnotation) {
        if selection.removeValue(forKey: item.id) == nil { selection[item.id] = item }
    }

    private func batchFavorite(_ value: Bool) {
        do {
            try store.organize(Array(selection.values), favorite: value)
            finishSelection()
        } catch { failure = error.localizedDescription }
    }

    private struct NoteBatchLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            VStack(spacing: 4) {
                configuration.icon.font(.body)
                configuration.title.font(.caption)
            }
        }
    }

    private struct NoteBatchButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.labelStyle(NoteBatchLabelStyle()).foregroundStyle(NoveliaStyle.brandGreen).frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle()).opacity(configuration.isPressed ? 0.55 : 1)
        }
    }

    private var batchControls: some View {
        HStack(spacing: 2) {
            Button { tagRequest = NoteTagRequest(rows: Array(selection.values), batch: true) } label: {
                Label("加标签", systemImage: "tag")
            }
            Divider().frame(height: 22)
            Button { tagRequest = NoteTagRequest(rows: Array(selection.values), remove: true, batch: true) } label: {
                Label("移除标签", systemImage: "tag.slash")
            }.disabled(!selection.values.contains { !$0.tags.isEmpty })
            Divider().frame(height: 22)
            Menu {
                Button("批量收藏") { batchFavorite(true) }
                Button("取消收藏") { batchFavorite(false) }
            } label: { Label("收藏", systemImage: "star") }
            .accessibilityLabel("批量收藏菜单")
            Divider().frame(height: 22)
            Button(action: exportSelection) { Label("导出", systemImage: "square.and.arrow.up") }
                .accessibilityLabel("导出 Markdown")
        }
        .font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
        .buttonStyle(NoteBatchButtonStyle())
        .tint(NoveliaStyle.brandGreen)
        .disabled(selection.isEmpty).frame(maxWidth: .infinity, minHeight: 54)
        .background(.regularMaterial)
    }

    private func tagGroups(_ rows: [ReaderAnnotation]) -> some View {
        let counts = rows.flatMap(\.tags).reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        return Group {
            if counts.isEmpty {
                Text("暂无标签。打开笔记详情或选择多条笔记即可添加。")
                    .font(.subheadline).foregroundStyle(.secondary).padding()
            }
            ForEach(counts.keys.sorted(), id: \.self) { label in
                HStack(spacing: 8) {
                    Button { query.tag = label } label: {
                        HStack {
                            Image(systemName: "number").foregroundStyle(NoveliaStyle.brandGreen)
                            Text(label).font(.body.weight(.medium)).lineLimit(2)
                            Spacer()
                            Text("\(counts[label] ?? 0) 条").font(.subheadline).foregroundStyle(.secondary)
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.accessibilityLabel(label)
                    Button {
                        // 筛选只影响计数，管理标签始终作用于所有书籍。
                        managing = TagSelection(id: label, rows: store.records.values.filter { !$0.isDeleted && $0.tags.contains(label) })
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("管理标签，" + label)
                }.buttonStyle(.plain).padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 5)
                    .background(NoveliaStyle.card, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }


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
                                          kind: item.bookKey.hasPrefix("online:") ? "在线" : "原书缺失")
        }
        return map
    }

    var body: some View {
        let key = SearchKey(query: query, generation: generation)
        return centerContent
            .onAppear { refreshSnapshot() }
            .onReceive(store.$records.dropFirst()) { _ in
                // @Published 在赋值前发送，下一次主线程调度才能读取新记录。
                Task { @MainActor in refreshSnapshot() }
            }
            .onReceive(library.$hashByBook.dropFirst()) { _ in Task { @MainActor in refreshSnapshot() } }
            .onReceive(web.$books.dropFirst()) { _ in Task { @MainActor in refreshSnapshot() } }
            .onReceive(wenku.$books.dropFirst()) { _ in Task { @MainActor in refreshSnapshot() } }
            .onReceive(cloud.objectWillChange) { _ in Task { @MainActor in refreshSnapshot() } }
            .task(id: key) { await search(key) }
            .compatSheet(item: $exporting) { NoteExportPreview(request: $0) }
            .compatNavigationDestination(isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } })) {
                if let id = review?.current, let note = store.annotation(id: id), let source = snapshot.map[note.bookKey] {
                    NoteCenterDetail(store: store, id: id, source: source, chapter: snapshot.chapters[id] ?? "",
                        next: { reviewNext(cachedRows) },
                        canAdvance: applied == key && cachedRows.contains { $0.id != id })
                        .id(id)
                } else { Text("这条笔记已删除") }
            }
    }

    @ViewBuilder private var centerContent: some View {
        let items = snapshot.items
        let map = snapshot.map
        let chapters = snapshot.chapters
        let rows = cachedRows
        let ready = applied == SearchKey(query: query, generation: generation)
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索书名、章节、原文、笔记或标签", text: $query.filter.keyword)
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
            .disabled(selecting)
            Picker("笔记分类", selection: $tab) {
                ForEach(["全部", "书籍", "标签", "收藏"], id: \.self) { Text($0).tag($0) }
            }.pickerStyle(.segmented).padding(.horizontal, 16)
            .disabled(selecting)
            .onValueChange(of: tab) { _, value in
                query.tag = nil
                query.filter.favoritesOnly = value == "收藏"
                query.bookKey = nil
            }
            HStack {
                if selecting {
                    Button(selection.count == rows.count ? "取消全选" : "全选") {
                        selection = selection.count == rows.count ? [:] : Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
                    }
                    Spacer()
                    Text("已选 \(selection.count) 条")
                } else {
                    if let label = query.tag {
                        Button { query.tag = nil } label: { Label(label, systemImage: "chevron.left").lineLimit(1) }
                    }
                    if let key = query.bookKey {
                        Button { query.bookKey = nil } label: {
                            Label(map[key]?.title ?? "全部书籍", systemImage: "chevron.left").lineLimit(1)
                        }
                    }
                    if tab == "标签" && query.tag == nil {
                        Text("\(Set(rows.flatMap(\.tags)).count) 个标签").foregroundStyle(.secondary)
                    } else if tab == "书籍" && query.bookKey == nil {
                        Text("\(Set(rows.map(\.bookKey)).count) 本 · \(rows.count) 条").foregroundStyle(.secondary)
                    } else { Text("\(rows.count) 条").foregroundStyle(.secondary) }
                    Spacer()
                    if tab != "标签" || query.tag != nil {
                        Menu {
                            Picker("排序", selection: $query.order) {
                                ForEach(NoteCenterQuery.Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }
                        } label: { Label(query.order.rawValue, systemImage: "arrow.up.arrow.down") }
                    }
                }
            }.font(.subheadline).padding(.horizontal, 18).frame(minHeight: 32)
            if !ready && !selecting && (cachedRows.isEmpty || applied?.query != query) {
                Spacer()
                ProgressView()
                Spacer()
            } else if rows.isEmpty {
                Spacer()
                Image(systemName: "note.text").font(.largeTitle).foregroundStyle(.secondary)
                Text(items.isEmpty ? "还没有摘录或笔记" : "没有匹配的笔记").font(.headline)
                if items.isEmpty { Text("阅读时保存的摘录和笔记会显示在这里。").font(.footnote).foregroundStyle(.secondary) }
                else { Button("查看全部") { finishSelection(); tab = "全部"; query = NoteCenterQuery() } }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if tab == "书籍" && query.bookKey == nil {
                            bookGroups(rows, map)
                        } else if tab == "标签" && query.tag == nil {
                            tagGroups(rows)
                        } else {
                            ForEach(rows) { row in
                                if let source = map[row.bookKey] {
                                    NoteCenterCard(item: row, source: source, chapter: chapters[row.id] ?? "",
                                        full: false, checked: selecting ? selection[row.id] != nil : nil,
                                        open: { if selecting { choose(row) } else { selected = row.id } },
                                        star: { if selecting { choose(row) } else { toggle(row) } })
                                }
                            }
                        }
                    }.padding(.horizontal, 16).padding(.bottom, 24)
                }
            }
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { if selecting { batchControls.disabled(!ready) } }
        .toolbar {
            ToolbarItem(placement: .compatTopBarTrailing) {
                if selecting { Button("取消") { finishSelection() } }
                else if !grouping && !rows.isEmpty && ready {
                    HStack(spacing: 2) {
                        Button { reviewNext(rows) } label: {
                            Image(systemName: "shuffle").frame(minWidth: 36, minHeight: 44)
                        }.accessibilityLabel("随机回顾")
                        Button("选择") { selecting = true }
                    }
                }
            }
        }
        .compatSheet(item: $tagRequest) { request in
            NoteTagEditor(store: store, request: request) {
                finishSelection()
                if let tag = query.tag, !store.records.values.contains(where: { !$0.isDeleted && $0.tags.contains(tag) }) {
                    query.tag = nil
                }
            }
        }
        .compatSheet(item: $managing) { NoteTagManager(store: store, label: $0.id, rows: $0.rows) }
        .navigationTitle("笔记中心").navigationBarTitleDisplayMode(.inline)
        .compatToolbar(.hidden, for: .tabBar)
        .compatNavigationDestination(item: $selected) { id in
            if let item = store.annotation(id: id), let source = map[item.bookKey] {
                NoteCenterDetail(store: store, id: id, source: source, chapter: chapters[id] ?? "")
            } else { Text("这条笔记已删除") }
        }
        .compatSheet(isPresented: $picking) {
            NoteCenterFilters(query: $query, tags: Set(items.flatMap(\.tags)).sorted(), colors: Set(items.filter { $0.noteScope == nil }.map(\.inkKey)).sorted())
        }
        .task(id: "\(auth.offlineAccountScope)|\(web.isReady)|\(wenku.isReady)") {
            // 从「我的」冷启动时书库标签可能尚未出现，此处只请求已有书库实例补齐身份。
            let books = library.books(web: web, wenku: wenku, cloud: cloud)
            if web.isReady && wenku.isReady && books.contains(where: { !$0.isCloudOnly && library.hashByBook[$0.key] == nil }) {
                await library.refreshHashes(for: books)
            }
            guard !Task.isCancelled else { return }
            refreshSnapshot()
        }
        // 首次进入时列表快照可能还未建立。使用实际笔记身份集合驱动加载，避免捕获空列表。
        .task(id: CatalogKey(scope: auth.offlineAccountScope, keys: onlineKeys)) {
            let scope = auth.offlineAccountScope
            var novels = [String: Novel]()
            for key in onlineKeys {
                guard !Task.isCancelled else { return }
                novels[key] = await settings.offlineChapters.cachedCatalog(bookID: String(key.dropFirst(7)), account: scope)
            }
            guard !Task.isCancelled else { return }
            // 仅加载有笔记的作品目录。标题按章节 ID 建索引，避免搜索每个字符都遍历长目录。
            chapterTitles = novels.mapValues { novel in
                Dictionary(novel.chapters.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
            }
            account = scope; catalogs = novels
            refreshSnapshot()
        }
        .onValueChange(of: selecting ? rows.map(\.id) : []) { _, ids in
            // 若同步改变当前结果，不对已消失的条目执行批量操作。
            if selecting {
                let visible = Set(ids)
                selection = selection.filter { visible.contains($0.key) }
            }
        }
        .alert("未能更新笔记", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private var filtered: Bool {
        var filter = query.filter
        filter.favoritesOnly = false
        return query.tag != nil || filter.hasFilters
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
    var checked: Bool? = nil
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
            if !item.tags.isEmpty {
                NoteTagText(item: item).lineLimit(full ? nil : 2)
            }
            HStack {
                Text(item.noteScope == .book ? "笔记" : (item.noteScope?.title ?? (item.hasNote ? "摘录与笔记" : "摘录")))
                Spacer()
                Text(item.organizedAt, style: .date)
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
                Image(systemName: checked.map { $0 ? "checkmark.circle.fill" : "circle" } ?? (item.isFavorite ? "star.fill" : "star"))
                    .foregroundStyle(checked.map { $0 ? NoveliaStyle.brandGreen : Color.secondary } ?? (item.isFavorite ? Color.orange : Color.secondary))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(checked.map { $0 ? "取消选择" : "选择笔记" } ?? (item.isFavorite ? "取消收藏" : "收藏"))
        }
        .padding(16).background(NoveliaStyle.card, in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct NoteCenterDetail: View {
    @ObservedObject var store: ReaderAnnotationStore
    @State private var tagRequest: NoteTagRequest?
    let id: UUID
    let source: NoteSource
    let chapter: String
    var next: (() -> Void)? = nil
    var canAdvance = false
    @State private var failure: String?

    var body: some View {
        ScrollView {
            if let note = store.annotation(id: id) {
                VStack(spacing: 16) {
                    NoteCenterCard(item: note, source: source, chapter: chapter, full: true, open: {}) {
                        do { try store.toggleFavorite(note) } catch { failure = error.localizedDescription }
                    }
                    Button { tagRequest = NoteTagRequest(rows: [note]) } label: {
                        Label("编辑标签", systemImage: "tag").frame(maxWidth: .infinity, minHeight: 44)
                    }.background(NoveliaStyle.card, in: RoundedRectangle(cornerRadius: 14))
                    if let next {
                        Button(action: next) {
                            Label(canAdvance ? "换一条" : "没有其他匹配的笔记", systemImage: "shuffle")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }.disabled(!canAdvance)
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
        .compatSheet(item: $tagRequest) { NoteTagEditor(store: store, request: $0) }
        .navigationTitle(next == nil ? "笔记详情" : "随机回顾").navigationBarTitleDisplayMode(.inline)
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
    let tags: [String]
    let colors: [String]
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        CompatNavigationStack {
            Form {
                Section {
                    Picker("类型", selection: $query.filter.kind) {
                        ForEach(AnnotationQuery.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if !tags.isEmpty || query.tag != nil {
                        Picker("标签", selection: $query.tag) {
                            Text("全部标签").tag(nil as String?)
                            ForEach(tags, id: \.self) { Text($0).tag(Optional($0)) }
                        }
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
                        query.tag = nil
                        query.source = nil
                        query.filter = AnnotationQuery(keyword: query.filter.keyword, favoritesOnly: query.filter.favoritesOnly)
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }.compatPresentationDetents(.medium, .large)
    }
}

// MARK: - 笔记标签

private struct NoteTagText: View {
    let item: ReaderAnnotation
    var body: some View {
        Text(verbatim: item.tags.map { "#" + $0 }.joined(separator: "　"))
            .font(.footnote.weight(.medium)).foregroundStyle(NoveliaStyle.brandGreen)
    }
}

private struct NoteTagRequest: Identifiable {
    let id = UUID()
    let rows: [ReaderAnnotation]
    var remove = false
    var batch = false
}

/// 同一面板用于单条编辑和批量增减。批量操作仅改变勾选的标签，不会覆盖各条原有的不同标签。
private struct NoteTagEditor: View {
    @ObservedObject var store: ReaderAnnotationStore
    let request: NoteTagRequest
    var completed: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var selected: Set<String>
    @State private var created = Set<String>()
    @State private var failure: String?

    init(store: ReaderAnnotationStore, request: NoteTagRequest, completed: @escaping () -> Void = {}) {
        self.store = store
        self.request = request
        self.completed = completed
        _selected = State(initialValue: request.batch ? [] : Set(request.rows.first?.tags ?? []))
    }

    private var available: [String] {
        let notes = request.remove ? request.rows : Array(store.records.values)
        return Set(notes.filter { !$0.isDeleted }.flatMap(\.tags)).union(created).sorted()
    }

    private func add() {
        guard let label = ReaderAnnotation.tagName(name) else {
            failure = ReaderAnnotationStore.NoteTagError.invalid.localizedDescription
            return
        }
        created.insert(label)
        selected.insert(label)
        name = ""
    }

    private func save() {
        if !request.remove && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let label = ReaderAnnotation.tagName(name) else {
                failure = ReaderAnnotationStore.NoteTagError.invalid.localizedDescription
                return
            }
            selected.insert(label)
        }
        let previous = Set(request.rows.first?.tags ?? [])
        let removing = request.batch ? (request.remove ? selected : []) : previous.subtracting(selected)
        do {
            try store.organize(request.rows, adding: request.remove ? [] : selected, removing: removing)
            completed()
            dismiss()
        } catch { failure = error.localizedDescription }
    }

    var body: some View {
        CompatNavigationStack {
            List {
                if !request.remove {
                    Section {
                        HStack {
                            Image(systemName: "number").foregroundStyle(NoveliaStyle.brandGreen)
                            TextField("新标签", text: $name).submitLabel(.done).onSubmit(add)
                            Button("添加", action: add).buttonStyle(.borderless)
                                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
                Section(request.batch ? "已选 \(request.rows.count) 条笔记" : "选择标签") {
                    if available.isEmpty {
                        Text(request.remove ? "所选笔记没有标签" : "输入标签名称，保存后即可在其他笔记中使用。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    ForEach(available, id: \.self) { label in
                        Button {
                            if !selected.insert(label).inserted { selected.remove(label) }
                        } label: {
                            HStack {
                                Text("# " + label).foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: selected.contains(label) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected.contains(label) ? NoveliaStyle.brandGreen : Color.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(label)
                            .accessibilityAddTraits(selected.contains(label) ? .isSelected : [])
                    }
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            .navigationTitle(request.batch ? (request.remove ? "批量移除标签" : "批量添加标签") : "编辑标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(request.batch && selected.isEmpty && (request.remove || name.isEmpty))
                }
            }
        }.compatPresentationDetents(.medium, .large)
    }
}

private struct NoteTagManager: View {
    @ObservedObject var store: ReaderAnnotationStore
    let label: String
    let rows: [ReaderAnnotation]
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var deleting = false
    @State private var choosingTarget = false
    @State private var merging = false
    @State private var failure: String?

    private var target: String? { ReaderAnnotation.tagName(name) }
    private var otherTags: [String] {
        Set(store.records.values.filter { !$0.isDeleted }.flatMap(\.tags)).subtracting([label]).sorted()
    }
    private func apply(_ replacement: String?) {
        do {
            try store.renameTag(label, to: replacement, expected: rows)
            dismiss()
        } catch { failure = error.localizedDescription }
    }

    var body: some View {
        CompatNavigationStack {
            Form {
                Section("重命名「\(label)」") {
                    TextField("新名称", text: $name)
                    Button("保存名称") {
                        guard let target else { failure = ReaderAnnotationStore.NoteTagError.invalid.localizedDescription; return }
                        if otherTags.contains(target) { merging = true } else { apply(target) }
                    }.disabled(name.isEmpty || target == label)
                }
                if !otherTags.isEmpty {
                    Button { choosingTarget.toggle() } label: {
                        HStack {
                            Label("合并到其他标签", systemImage: "arrow.triangle.merge")
                            Spacer()
                            Image(systemName: choosingTarget ? "chevron.up" : "chevron.down").font(.caption)
                        }
                    }.accessibilityLabel("合并到其他标签")
                    if choosingTarget {
                        ForEach(otherTags, id: \.self) { value in
                            Button { name = value; merging = true } label: {
                                Label(value, systemImage: "number").foregroundStyle(.primary)
                            }.accessibilityIdentifier("tag-target-" + value)
                        }
                    }
                }
                Section {
                    Button("删除标签", role: .destructive) { deleting = true }
                } footer: { Text("涉及 \(rows.count) 条笔记。删除标签会保留摘录和笔记正文。") }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            .navigationTitle("管理标签").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .alert("删除「\(label)」？", isPresented: $deleting) {
                Button("取消", role: .cancel) {}
                Button("确认删除", role: .destructive) { apply(nil) }
            } message: { Text("从 \(rows.count) 条笔记中移除标签，笔记内容不会被删除。") }
            .alert("合并到「\(target ?? "")」？", isPresented: $merging) {
                Button("取消", role: .cancel) {}
                Button("确认合并") { if let target { apply(target) } }
            } message: { Text("将 \(rows.count) 条笔记的「\(label)」替换为目标标签，已有的相同标签只保留一个。") }
        }.compatPresentationDetents(.medium, .large)
    }
}

// MARK: - 批量导出

/// 只在用户点导出后生成快照，预览、复制和文件均取自同一批选择。
private struct NoteExportRequest: Identifiable, Sendable {
    let id = UUID()
    let rows: [ReaderAnnotation]
    let titles: [String: String]
    let chapters: [UUID: String]
}

private struct NoteExportPreview: View {
    let request: NoteExportRequest
    @Environment(\.dismiss) private var dismiss
    @State private var split = false
    @State private var document: NoteMarkdownExport?
    @State private var url: URL?
    @State private var preview = ""
    @State private var failure: String?
    @State private var copied = false

    var body: some View {
        CompatNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Picker("文件格式", selection: $split) {
                        Text("合并为 Markdown").tag(false)
                        Text("分书打包 ZIP").tag(true)
                    }.pickerStyle(.segmented)
                    if let document {
                        Text("\(document.books.count) 本书 · \(document.count) 条记录")
                            .font(.subheadline).foregroundStyle(.secondary)
                        if split {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                ForEach(document.books, id: \.filename) { book in
                                    Label(book.filename, systemImage: "doc.text").lineLimit(2)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14).background(NoveliaStyle.card, in: RoundedRectangle(cornerRadius: 14))
                        } else {
                            Text(verbatim: preview).font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled).lineSpacing(4).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16).background(NoveliaStyle.card, in: RoundedRectangle(cornerRadius: 14))
                        }
                    }
                    if let failure { Text(failure).foregroundStyle(.red) }
                    else if url == nil { ProgressView("正在生成文件…").frame(maxWidth: .infinity) }
                }.padding(16)
            }
            .background(NoveliaStyle.paper.ignoresSafeArea())
            .navigationTitle("导出笔记").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                if let url, url.pathExtension == (split ? "zip" : "md") {
                    HStack(spacing: 14) {
                        if !split {
                            Button {
                                Task {
                                    do {
                                        let text = try await Task.detached { try String(contentsOf: url, encoding: .utf8) }.value
                                        guard self.url == url, !split else { return }
                                        UIPasteboard.general.string = text
                                        copied = true
                                    } catch {
                                        if self.url == url { failure = "复制失败：" + error.localizedDescription }
                                    }
                                }
                            } label: { Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc") }
                        }
                        CompatShareLink(item: url) {
                            Label("分享或存储文件", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity, minHeight: 36)
                        }.buttonStyle(.borderedProminent)
                    }.padding(.horizontal, 18).padding(.vertical, 10).background(.regularMaterial)
                }
            }
        }
        .compatPresentationDetents(split ? .height(360) : .height(640), .large)
        .task(id: split) { await prepare(split) }
        .onDisappear { cleanup() }
    }

    private func cleanup() {
        if let url { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        url = nil
    }

    private func prepare(_ zip: Bool) async {
        cleanup()
        failure = nil
        copied = false
        let request = request
        let prepared = document
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NoteExport-" + UUID().uuidString)
        let task = Task.detached(priority: .userInitiated) { () throws -> (NoteMarkdownExport, String, URL) in
            let export = prepared ?? NoteMarkdownExport(request.rows, titles: request.titles, chapters: request.chapters)
            try Task.checkCancellation()
            let file = directory.appendingPathComponent(zip ? "阅读笔记.zip" : "阅读笔记.md")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var excerpt = ""
            if zip {
                let archive = try await Archive(url: file, accessMode: .create)
                for book in export.books {
                    try Task.checkCancellation()
                    let bytes = Data(book.text.utf8)
                    try await archive.addEntry(with: book.filename, type: .file,
                        uncompressedSize: Int64(bytes.count), compressionMethod: .deflate) { position, size in
                        let start = Int(position)
                        return bytes.subdata(in: start..<min(bytes.count, start + size))
                    }
                }
            } else {
                let text = export.combined
                try text.write(to: file, atomically: true, encoding: .utf8)
                // 限制界面排版量，复制和分享始终使用完整文件。
                excerpt = String(text.prefix(4000))
                if excerpt.utf8.count < text.utf8.count { excerpt += "\n\n… 仅预览前 4000 字，文件包含全部内容。" }
            }
            return (export, excerpt, file)
        }
        do {
            let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try Task.checkCancellation()
            document = result.0
            preview = result.1
            url = result.2
        } catch {
            try? FileManager.default.removeItem(at: directory)
            if !Task.isCancelled { failure = "生成文件失败：" + error.localizedDescription }
        }
    }
}
