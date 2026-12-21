// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// 两个引擎都先生成只读草稿。普通高亮直接提交，写笔记或遇到重叠时交给用户决定。
@MainActor
func annotationEditorTarget(_ draft: ReaderAnnotationStore.Draft, store: ReaderAnnotationStore,
                            edit: Bool) throws -> ReaderAnnotationStore.Draft? {
    if edit || !draft.conflicts.isEmpty || store.drafts.matching(draft) != nil { return draft }
    try store.commit(draft, color: draft.value.color, note: draft.value.note)
    return nil
}

struct AnnotationEditorSheet: View {
    @State private var target: ReaderAnnotationStore.Draft
    let store: ReaderAnnotationStore
    @Environment(\.dismiss) private var dismiss
    @State private var color: ReaderAnnotation.Color
    @State private var note: String
    @State private var prompt: Prompt?
    @Environment(\.scenePhase) private var scenePhase
    @State private var expanded = false
    @State private var fullScreen = false
    @State private var preview = false
    @State private var closing = false
    @State private var pending: Task<Void, Never>?
    @State private var draftStatus: String
    @State private var draftFailed = false

    private enum Prompt: Identifiable {
        case replace, delete, discard, failure(String)
        var id: String { String(describing: self) }
    }

    init(target: ReaderAnnotationStore.Draft, store: ReaderAnnotationStore) {
        let saved = store.drafts.matching(target)
        self.store = store
        _target = State(initialValue: saved?.target ?? target)
        _color = State(initialValue: saved?.color ?? target.value.color)
        _note = State(initialValue: saved?.note ?? target.value.note)
        _draftStatus = State(initialValue: saved == nil ? "" : "已恢复本机草稿")
    }

    private var dirty: Bool { note != target.value.note || color != target.value.color }

    var body: some View {
        CompatNavigationStack {
            Form {
                Section {
                    Button { expanded.toggle() } label: {
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 2).fill(color.swiftUIColor).frame(width: 3)
                            Text(target.value.quote).font(.subheadline).foregroundColor(Color.primary)
                                .lineLimit(expanded ? nil : 2).multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption)
                        }.fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityLabel(expanded ? "折叠原文" : "展开原文")
                    .accessibilityValue(target.value.quote)
                }
                if !target.conflicts.isEmpty {
                    Section {
                        ForEach(target.conflicts) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                Label(item.color.title, systemImage: "highlighter")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(item.quote)
                                if !item.note.isEmpty {
                                    Text("笔记：\(item.note)").font(.subheadline).textSelection(.enabled)
                                }
                            }.padding(.vertical, 4)
                        }
                    } header: {
                        Text("与 \(target.conflicts.count) 条标注重叠")
                    } footer: {
                        Text("替换会删除以上整条标注和笔记。可先复制要保留的笔记，或取消并保留原标注。")
                    }
                }
                Section {
                    Picker("颜色", selection: $color) {
                        ForEach(ReaderAnnotation.Color.allCases, id: \.self) { value in
                            Text(value.title).tag(value)
                        }
                    }
                }
                Section {
                    editorTools
                    editorContent.frame(minHeight: 170)
                } footer: { status }
            }
            .navigationTitle(target.conflicts.isEmpty ? (target.editing ? "编辑标注" : "添加笔记") : "标注重叠")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { if dirty { prompt = .discard } else { discard() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(target.conflicts.isEmpty ? "保存" : "替换…") {
                        if target.conflicts.isEmpty { persist() } else { prompt = .replace }
                    }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    if dirty {
                        Button("保留草稿") { if flush() { close() } }
                        Spacer()
                    }
                    if target.editing {
                        Button("删除标注", role: .destructive) { prompt = .delete }
                    }
                }
            }
        }
        .interactiveDismissDisabled(dirty)
        .fullScreenCover(isPresented: $fullScreen) {
            CompatNavigationStack {
                VStack(spacing: 12) {
                    editorTools
                    Divider()
                    editorContent
                    status
                }.padding(.horizontal).padding(.bottom, 8)
                .navigationTitle("笔记").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { _ = flush(); fullScreen = false }
                    }
                }
            }
            .onValueChange(of: scenePhase) { _, phase in if phase != .active { _ = flush() } }
        }
        .onValueChange(of: scenePhase) { _, phase in if phase != .active { _ = flush() } }
        .onValueChange(of: color) { _, _ in schedule() }
        .onDisappear { if !closing { _ = flush() } }
        .alert(item: $prompt) { action in
            switch action {
            case .replace:
                return Alert(title: Text("替换 \(target.conflicts.count) 条标注？"),
                             message: Text("原标注和附带的笔记将被删除。"),
                             primaryButton: .destructive(Text("确认替换")) { persist(replace: true) },
                             secondaryButton: .cancel(Text("继续编辑")))
            case .delete:
                return Alert(title: Text("删除标注和笔记？"),
                             primaryButton: .destructive(Text("删除")) { persist(delete: true) },
                             secondaryButton: .cancel(Text("取消")))
            case .discard:
                return Alert(title: Text("放弃本次修改？"),
                             primaryButton: .destructive(Text("放弃修改")) { discard() },
                             secondaryButton: .cancel(Text("继续编辑")))
            case .failure(let message):
                return Alert(title: Text("未能保存更改"), message: Text(message), dismissButton: .default(Text("继续编辑")))
            }
        }
    }

    private var editorTools: some View {
        HStack {
            Text(preview ? "Markdown 预览" : "笔记").font(.subheadline.weight(.medium))
            Spacer()
            Button(preview ? "编辑" : "预览") { preview.toggle() }
                .buttonStyle(.borderless)
            if !fullScreen {
                Button { fullScreen = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 44, height: 44)
                }.buttonStyle(.borderless).accessibilityLabel("全屏编辑")
            }
        }.font(.subheadline)
    }

    @ViewBuilder private var editorContent: some View {
        if preview {
            ScrollView {
                Text(markdown).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            TextEditor(text: Binding(get: { note }, set: { note = $0; schedule() }))
                .accessibilityLabel("笔记内容")
        }
    }

    // 保留原始换行，只渲染行内格式，不将渲染结果写回笔记。
    private var markdown: AttributedString {
        if note.isEmpty { return AttributedString("还没有笔记内容") }
        return (try? AttributedString(markdown: note, options: .init(
            interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(note)
    }

    private var status: some View {
        let length = note.utf16.count
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(draftStatus).foregroundColor(draftFailed ? .red : .secondary)
                Spacer()
                Text(verbatim: note.count == length
                     ? "\(length) / \(ReaderAnnotation.maxNoteLength) 字"
                     : "\(note.count) 字 · 已用 \(length)/\(ReaderAnnotation.maxNoteLength)")
                    .monospacedDigit().foregroundColor(length > ReaderAnnotation.maxNoteLength ? .red : .secondary)
            }
            if length > ReaderAnnotation.maxNoteLength {
                Text("已超出保存上限，部分符号占两位。可保留草稿，缩短后再保存。").foregroundColor(.red)
            }
        }.font(.footnote)
    }

    // 输入暂停后合并写入，退后台或主动关闭时立即补存。显式放弃后不能被延迟任务重新写回。
    private func schedule() {
        guard !closing else { return }
        pending?.cancel()
        draftFailed = false
        draftStatus = "正在保存草稿…"
        pending = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
            guard !Task.isCancelled, !closing else { return }
            _ = flush()
        }
    }

    private func flush() -> Bool {
        pending?.cancel()
        guard !closing else { return true }
        do {
            try store.drafts.save(target, note: note, color: color)
            draftFailed = false
            draftStatus = dirty ? "草稿已存本机" : ""
            return true
        } catch {
            draftFailed = true
            draftStatus = "草稿保存失败，请重试"
            return false
        }
    }

    private func close() {
        closing = true
        pending?.cancel()
        dismiss()
    }

    private func discard() {
        pending?.cancel()
        do { try store.drafts.discard(target.id); close() }
        catch { prompt = .failure(error.localizedDescription) }
    }

    private func persist(replace: Bool = false, delete: Bool = false) {
        do {
            if delete { try store.removeUnchanged(target.value) }
            else { try store.commit(target, color: color, note: note, replace: replace) }
            discard()
        } catch {
            _ = flush()
            prompt = .failure(error.localizedDescription)
        }
    }
}

extension ReaderAnnotation.Color {
    var swiftUIColor: Color {
        switch self {
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .pink: .pink
        case .purple: .purple
        }
    }

    var uiColor: UIColor {
        switch self {
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .blue: .systemBlue
        case .pink: .systemPink
        case .purple: .systemPurple
        }
    }
}
