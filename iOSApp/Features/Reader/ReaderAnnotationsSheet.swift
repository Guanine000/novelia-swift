// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// 一本书的摘录与笔记列表。原生分页与 Readium 共用；点按跳到原文，左滑删除，可导出 Markdown。
struct ReaderAnnotationsSheet: View {
    @ObservedObject var store: ReaderAnnotationStore
    let bookKey: String
    let bookTitle: String
    let chapterTitle: (Int) -> String?
    let onJump: (ReaderAnnotation) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var editAnnotation: ReaderAnnotation?
    @State private var pendingDelete: ReaderAnnotation?
    @State private var removalError: String?
    @State private var resumeDraft: AnnotationDraftLibrary.Entry?

    private var annotations: [ReaderAnnotation] {
        store.annotations(for: bookKey)
    }

    private var groups: [(chapter: Int, items: [ReaderAnnotation])] {
        var result: [(chapter: Int, items: [ReaderAnnotation])] = []
        for annotation in annotations {
            if let last = result.last, last.chapter == annotation.chapterIndex {
                result[result.count - 1].items.append(annotation)
            } else {
                result.append((annotation.chapterIndex, [annotation]))
            }
        }
        return result
    }

    var body: some View {
        CompatNavigationStack {
            Group {
                if annotations.isEmpty && store.drafts.all(for: bookKey).isEmpty {
                    CompatUnavailable {
                        Label("还没有摘录", systemImage: "highlighter")
                    } description: {
                        Text("在分页阅读中选中文字，点「高亮」或「添加笔记」。")
                    } actions: {
                        EmptyView()
                    }
                } else {
                    List {
                        AnnotationDraftRows(library: store.drafts, bookKey: bookKey, selection: $resumeDraft)
                        ForEach(groups, id: \.chapter) { group in
                            Section(chapterTitle(group.chapter) ?? "第 \(group.chapter + 1) 章") {
                                ForEach(group.items) { annotation in
                                    row(annotation)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("摘录与笔记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    if !annotations.isEmpty {
                        CompatShareTextLink(text: markdown) {
                            Label("导出", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
        .sheet(item: $editAnnotation) { annotation in
            AnnotationEditorSheet(target: .init(editing: annotation), store: store)
        }
        .sheet(item: $resumeDraft) { entry in
            AnnotationEditorSheet(target: entry.target, store: store)
        }
        .confirmationDialog("删除这条摘录？", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let annotation = pendingDelete {
                    do { try store.removeUnchanged(annotation) }
                    catch { removalError = error.localizedDescription }
                }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        }
        .alert("未能删除标注", isPresented: Binding(get: { removalError != nil },
                                                 set: { if !$0 { removalError = nil } })) {
            Button("好") { removalError = nil }
        } message: { Text(removalError ?? "") }
    }

    private func row(_ annotation: ReaderAnnotation) -> some View {
        Button {
            dismiss()
            onJump(annotation)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(annotation.color.swiftUIColor)
                    .frame(width: 3)
                VStack(alignment: .leading, spacing: 6) {
                    Text(annotation.quote)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                    if !annotation.note.isEmpty {
                        Text(annotation.note)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                    Text(annotation.style.title).font(.caption2).foregroundStyle(.secondary)
                    Text(annotation.createdAt.formatted(date: .numeric, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            Button { editAnnotation = annotation } label: {
                Label("编辑", systemImage: "pencil")
            }.tint(.accentColor)
            Button(role: .destructive) { pendingDelete = annotation } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private var markdown: String {
        var lines = ["# \(bookTitle)", ""]
        for annotation in annotations {
            lines.append("## \(chapterTitle(annotation.chapterIndex) ?? "第 \(annotation.chapterIndex + 1) 章")")
            lines.append("")
            lines.append("> \(annotation.quote.replacingOccurrences(of: "\n", with: "\n> "))")
            lines.append("")
            if !annotation.note.isEmpty {
                lines.append(annotation.note)
                lines.append("")
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// 统一阅读抽屉内的摘录与笔记页：纸面卡片样式，支持柔光高亮底色、Markdown 导出与左滑删除。
struct ReaderAnnotationsDrawerPane: View {
    @ObservedObject var store: ReaderAnnotationStore
    let bookKey: String
    let bookTitle: String
    let chapterTitle: (Int) -> String?
    let palette: ReaderPaperPalette
    let onJump: (ReaderAnnotation) -> Void
    @State private var editAnnotation: ReaderAnnotation?
    @State private var pendingDelete: ReaderAnnotation?
    @State private var removalError: String?
    @State private var resumeDraft: AnnotationDraftLibrary.Entry?

    private var annotations: [ReaderAnnotation] {
        store.annotations(for: bookKey)
    }

    var body: some View {
        List {
            AnnotationDraftRows(library: store.drafts, bookKey: bookKey, selection: $resumeDraft)
            if annotations.isEmpty && store.drafts.all(for: bookKey).isEmpty {
                CompatUnavailable {
                    Label("还没有摘录", systemImage: "highlighter")
                } description: {
                    Text("在分页阅读中选中文字，点「高亮」或「添加笔记」。")
                } actions: {
                    EmptyView()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            } else if !annotations.isEmpty {
                HStack {
                    Text("共 \(annotations.count) 条高亮与笔记")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(palette.muted)
                    Spacer()
                    CompatShareTextLink(text: markdown) {
                        Text("导出 Markdown")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(palette.brandGreen)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 4)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

                ForEach(annotations) { annotation in
                    cardRow(annotation)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 5)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.plain)
        .compatScrollContentBackgroundHidden()
        .background(palette.paper)
        .sheet(item: $editAnnotation) { annotation in
            AnnotationEditorSheet(target: .init(editing: annotation), store: store)
        }
        .sheet(item: $resumeDraft) { entry in
            AnnotationEditorSheet(target: entry.target, store: store)
        }
        .confirmationDialog("删除这条摘录？", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let annotation = pendingDelete {
                    do { try store.removeUnchanged(annotation) }
                    catch { removalError = error.localizedDescription }
                }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        }
        .alert("未能删除标注", isPresented: Binding(get: { removalError != nil },
                                                 set: { if !$0 { removalError = nil } })) {
            Button("好") { removalError = nil }
        } message: { Text(removalError ?? "") }
    }

    private func cardRow(_ annotation: ReaderAnnotation) -> some View {
        Button {
            onJump(annotation)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(chapterTitle(annotation.chapterIndex) ?? "第 \(annotation.chapterIndex + 1) 章")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(annotation.style.title).font(.caption2).foregroundStyle(.secondary)
                    Text(annotation.createdAt.formatted(date: .numeric, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(palette.muted)
                }
                Text(annotation.quote)
                    .font(.callout)
                    .foregroundStyle(palette.ink)
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(annotation.color.swiftUIColor.opacity(annotation.style == .highlight ? (palette.isDark ? 0.22 : 0.18) : 0),
                                in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall))
                if !annotation.note.isEmpty {
                    Text("笔记：\(annotation.note)")
                        .font(.subheadline)
                        .foregroundStyle(palette.muted)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.card, in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium))
            .overlay(RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium).strokeBorder(palette.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            Button { editAnnotation = annotation } label: {
                Label("编辑", systemImage: "pencil")
            }.tint(.accentColor)
            Button(role: .destructive) { pendingDelete = annotation } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private var markdown: String {
        var lines = ["# \(bookTitle)", ""]
        for annotation in annotations {
            lines.append("## \(chapterTitle(annotation.chapterIndex) ?? "第 \(annotation.chapterIndex + 1) 章")")
            lines.append("")
            lines.append("> \(annotation.quote.replacingOccurrences(of: "\n", with: "\n> "))")
            lines.append("")
            if !annotation.note.isEmpty {
                lines.append(annotation.note)
                lines.append("")
            }
        }
        return lines.joined(separator: "\n")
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
                            Text(entry.target.value.quote).lineLimit(1).font(.subheadline).foregroundStyle(.secondary)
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
