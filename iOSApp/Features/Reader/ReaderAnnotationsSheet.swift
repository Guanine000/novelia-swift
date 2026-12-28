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
