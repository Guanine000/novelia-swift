// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// 两个引擎都先生成只读草稿。普通高亮直接提交，写笔记或遇到重叠时交给用户决定。
@MainActor
func annotationEditorTarget(_ draft: ReaderAnnotationStore.Draft, store: ReaderAnnotationStore,
                            edit: Bool) throws -> ReaderAnnotationStore.Draft? {
    if edit || !draft.conflicts.isEmpty { return draft }
    try store.commit(draft, color: draft.value.color, note: draft.value.note)
    return nil
}

struct AnnotationEditorSheet: View {
    let target: ReaderAnnotationStore.Draft
    let store: ReaderAnnotationStore
    @Environment(\.dismiss) private var dismiss
    @State private var color: ReaderAnnotation.Color
    @State private var note: String
    @State private var prompt: Prompt?

    private enum Prompt: Identifiable {
        case replace, delete, discard, failure(String)
        var id: String { String(describing: self) }
    }

    init(target: ReaderAnnotationStore.Draft, store: ReaderAnnotationStore) {
        self.target = target
        self.store = store
        _color = State(initialValue: target.value.color)
        _note = State(initialValue: target.value.note)
    }

    private var dirty: Bool { note != target.value.note || color != target.value.color }

    var body: some View {
        CompatNavigationStack {
            Form {
                Section("选中原文") { Text(target.value.quote) }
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
                Section("笔记") {
                    TextEditor(text: $note).frame(minHeight: 120).accessibilityLabel("笔记内容")
                }
            }
            .navigationTitle(target.conflicts.isEmpty ? (target.editing ? "编辑标注" : "添加笔记") : "标注重叠")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { if dirty { prompt = .discard } else { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(target.conflicts.isEmpty ? "保存" : "替换…") {
                        if target.conflicts.isEmpty { persist() } else { prompt = .replace }
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    if target.editing {
                        Button("删除标注", role: .destructive) { prompt = .delete }
                    }
                }
            }
        }
        .interactiveDismissDisabled(dirty)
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
                             primaryButton: .destructive(Text("放弃修改")) { dismiss() },
                             secondaryButton: .cancel(Text("继续编辑")))
            case .failure(let message):
                return Alert(title: Text("未能保存更改"), message: Text(message), dismissButton: .default(Text("继续编辑")))
            }
        }
    }

    private func persist(replace: Bool = false, delete: Bool = false) {
        do {
            if delete { try store.removeUnchanged(target.value) }
            else { try store.commit(target, color: color, note: note, replace: replace) }
            dismiss()
        } catch {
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
