// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// 选区和打开方式必须同时传给 sheet，避免首次呈现时读到上一次的快捷模式。
struct AnnotationPresentation: Identifiable {
    let draft: ReaderAnnotationStore.Draft
    let quick: Bool
    var id: UUID { draft.id }
}

/// 两个引擎都先生成只读草稿。普通高亮直接提交，写笔记或遇到重叠时交给用户决定。
@MainActor
func annotationEditorTarget(_ draft: ReaderAnnotationStore.Draft, store: ReaderAnnotationStore,
                            edit: Bool, quick: Bool = false) throws -> AnnotationPresentation? {
    if edit || !draft.conflicts.isEmpty || store.drafts.matching(draft) != nil
        || (!draft.editing && draft.value.style == .noteOnly) { return .init(draft: draft, quick: quick) }
    try store.commit(draft, color: draft.value.color, note: draft.value.note, customHex: draft.value.customColorHex)
    return nil
}

struct AnnotationEditorSheet: View {
    @State private var target: ReaderAnnotationStore.Draft
    let store: ReaderAnnotationStore
    @Environment(\.dismiss) private var dismiss
    @State private var style: ReaderAnnotation.MarkStyle
    @State private var quick: Bool
    @State private var color: ReaderAnnotation.Color
    @State private var customHex: String?
    @State private var favoriteColors: [String]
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

    init(target: ReaderAnnotationStore.Draft, store: ReaderAnnotationStore, quick: Bool = false) {
        let saved = store.drafts.matching(target)
        self.store = store
        _target = State(initialValue: saved?.target ?? target)
        _quick = State(initialValue: quick && saved == nil && target.conflicts.isEmpty)
        _style = State(initialValue: saved?.style ?? target.value.style)
        _color = State(initialValue: saved?.color ?? target.value.color)
        _customHex = State(initialValue: saved == nil ? target.value.customColorHex : saved?.customColorHex)
        _favoriteColors = State(initialValue: store.favoriteColors)
        _note = State(initialValue: saved?.note ?? target.value.note)
        _draftStatus = State(initialValue: saved == nil ? "" : "已恢复本机草稿")
    }

    private var dirty: Bool { note != target.value.note || customHex != target.value.customColorHex || color != target.value.color || style != target.value.style }

    var body: some View {
        CompatNavigationStack {
            Group {
                if quick {
                    ScrollView {
                        VStack(spacing: 16) {
                            Text(target.value.quote).font(.subheadline).lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            palette
                            Divider()
                            Button { quick = false } label: {
                                Label(note.isEmpty ? "添加笔记" : "编辑笔记", systemImage: "square.and.pencil")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                        }.padding(.horizontal, 20).padding(.top, 8)
                    }
                } else { editorForm }
            }
            .navigationTitle(target.value.noteScope?.title ?? (quick ? "标注样式" : (target.conflicts.isEmpty ? (target.editing ? "编辑标注" : "添加笔记") : "标注重叠")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { controls }
        }
        .compatPresentationDetents(quick ? .height(paletteHeight) : .large)
        .onValueChange(of: style) { _, _ in schedule() }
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
        .onValueChange(of: customHex) { _, _ in schedule() }
        .onValueChange(of: color) { _, _ in schedule() }
        .onDisappear { if !closing { _ = flush() } }
        .alert(item: $prompt) { action in
            switch action {
            case .replace:
                return Alert(title: Text("替换 \(target.conflicts.count) 条标注？"),
                             message: Text("原标注和附带的笔记将移到本机回收站。"),
                             primaryButton: .destructive(Text("确认替换")) { persist(replace: true) },
                             secondaryButton: .cancel(Text("继续编辑")))
            case .delete:
                return Alert(title: Text(target.value.noteScope == nil ? "删除标注和笔记？" : "删除这条笔记？"),
                             message: Text("可在笔记中心的本机回收站恢复。"),
                             primaryButton: .destructive(Text("移到回收站")) { persist(delete: true) },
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

    private var editorForm: some View {
        Form {
            if let scope = target.value.noteScope {
                Section {
                    Label(target.value.sectionTitle ?? (scope == .book ? "整本书" : "第 \(target.value.chapterIndex + 1) 章"),
                          systemImage: scope == .book ? "book" : "doc.text")
                }
            } else {
                Section {
                    Button { expanded.toggle() } label: {
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 2).fill(selectedTint).frame(width: 3)
                            Text(target.value.quote).font(.subheadline).foregroundColor(Color.primary)
                                .lineLimit(expanded ? nil : 2).multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption)
                        }.fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityLabel(expanded ? "折叠原文" : "展开原文")
                    .accessibilityValue(target.value.quote)
                }
            }
            if !target.conflicts.isEmpty {
                Section {
                    ForEach(target.conflicts) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            Label(item.customColorHex.map { "#" + $0 } ?? item.color.title, systemImage: "highlighter")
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
                    Text("替换会将以上标注和笔记移到本机回收站。可先复制要保留的笔记，或取消并保留原标注。")
                }
            }
            if target.value.noteScope == nil { Section { palette } }
            Section {
                editorTools
                editorContent.frame(minHeight: 170)
            } footer: { status }
        }
    }

    @ToolbarContentBuilder private var controls: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("取消") { if dirty { prompt = .discard } else { discard() } }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button(quick ? "应用" : (target.conflicts.isEmpty ? "保存" : "替换…")) {
                if target.conflicts.isEmpty { persist() } else { prompt = .replace }
            }
        }
        ToolbarItemGroup(placement: .bottomBar) {
            if dirty && !quick {
                Button("保留草稿") { if flush() { close() } }
                Spacer()
            }
            if target.editing {
                Button(target.value.noteScope == nil ? "删除标注" : "删除笔记", role: .destructive) { prompt = .delete }
            }
        }
    }

    private var paletteHeight: CGFloat {
        // 编辑已有标注时底部还有删除工具栏，新增标注不为它留空。
        322 + (target.editing ? 48 : 0) + (customHex == nil ? 0 : 52)
            + (favoriteColors.isEmpty ? 0 : 52) + (style == .noteOnly ? 36 : 0)
    }

    private var selectedTint: Color { customHex.map(AppThemeColor.color(fromHex:)) ?? color.swiftUIColor }

    @ViewBuilder private var customPalette: some View {
        if let hex = customHex {
            HStack(spacing: 12) {
                ColorPicker("自定义颜色", selection: Binding(
                    get: { selectedTint },
                    set: { customHex = AppThemeColor.hex(from: $0) }
                ), supportsOpacity: false).labelsHidden().accessibilityLabel("自定义颜色")
                Text("#" + hex).font(.system(.subheadline, design: .monospaced))
                Spacer()
                let saved = favoriteColors.contains(hex)
                Button {
                    store.toggleFavorite(hex)
                    favoriteColors = store.favoriteColors
                } label: {
                    Label(saved ? "已收藏" : "收藏此颜色", systemImage: saved ? "star.fill" : "star")
                        .font(.subheadline).frame(minHeight: 44)
                }.buttonStyle(.borderless)
                .accessibilityLabel(saved ? "取消收藏此颜色" : "收藏此颜色")
            }.padding(.horizontal, 10).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        }
        if !favoriteColors.isEmpty {
            HStack(spacing: 8) {
                Text("收藏").font(.caption).foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 0) {
                        ForEach(favoriteColors, id: \.self) { hex in
                            Button { customHex = hex } label: {
                                Circle().fill(AppThemeColor.color(fromHex: hex)).frame(width: 26, height: 26)
                                    .overlay(Circle().stroke(Color.secondary.opacity(0.3)))
                                    .padding(3).overlay(Circle().stroke(customHex == hex ? Color.primary : .clear, lineWidth: 1.5))
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel("收藏颜色 #" + hex)
                                .accessibilityAddTraits(customHex == hex ? .isSelected : [])
                        }
                    }
                }.frame(height: 44)
            }
        }
    }

    private var palette: some View {
        VStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(ReaderAnnotation.Color.allCases, id: \.self) { value in
                    Button { customHex = nil; color = value } label: {
                        Circle().fill(value.swiftUIColor).frame(width: 28, height: 28)
                            .overlay {
                                if customHex == nil && color == value {
                                    Image(systemName: "checkmark").font(.caption.bold())
                                        .foregroundColor(value == .yellow ? .black : .white)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel(value.title)
                    .accessibilityAddTraits(customHex == nil && value == color ? .isSelected : [])
                }
                Button { customHex = customHex ?? store.lastCustomHex } label: {
                    Image(systemName: "eyedropper").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.primary).frame(width: 26, height: 26)
                        .background(Circle().stroke(AngularGradient(colors: [.red, .yellow, .green, .blue, .purple, .red], center: .center), lineWidth: 3))
                        .padding(5).overlay(Circle().stroke(customHex == nil ? Color.clear : .primary, lineWidth: 1.5))
                        .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("自定义标记颜色")
                    .accessibilityAddTraits(customHex == nil ? [] : .isSelected)
            }
            customPalette
            HStack(spacing: 4) {
                ForEach(ReaderAnnotation.MarkStyle.allCases, id: \.self) { value in
                    Button {
                        style = value
                        if value == .noteOnly && note.isEmpty { quick = false }
                    } label: {
                        VStack(spacing: 5) {
                            if value == .noteOnly {
                                Image(systemName: "note.text").frame(height: 22)
                            } else {
                                Text("Aa").font(.body.weight(.medium)).frame(width: 32, height: 22)
                                    .background {
                                        let path = Path(value.annotationPath(in: CGRect(x: 0, y: 0, width: 32, height: 22), vertical: false))
                                        if value == .highlight { path.fill(selectedTint.opacity(0.42)) }
                                        else { path.stroke(selectedTint, lineWidth: 1.6) }
                                    }
                            }
                            Text(value.title).font(.caption).lineLimit(1).minimumScaleFactor(0.75)
                        }
                        .frame(maxWidth: .infinity, minHeight: 62)
                        .background(Color.secondary.opacity(style == value ? 0.12 : 0.03), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(style == value ? Color.accentColor : .clear, lineWidth: 1.5))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(value.title)
                        .accessibilityAddTraits(style == value ? .isSelected : [])
                }
            }
            if style == .noteOnly {
                Text("仅保留笔记，可在「摘录与笔记」中查看和编辑。").font(.footnote).foregroundStyle(.secondary)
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
            try store.drafts.save(target, note: note, color: color, style: style, customHex: customHex)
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
            else { try store.commit(target, color: color, note: note, style: style, customHex: customHex, replace: replace) }
            discard()
        } catch {
            _ = flush()
            prompt = .failure(error.localizedDescription)
        }
    }
}

extension ReaderAnnotation {
    var markTint: SwiftUI.Color {
        customColorHex.map(AppThemeColor.color(fromHex:)) ?? color.swiftUIColor
    }
    var markUIColor: UIColor { customColorHex == nil ? color.uiColor : UIColor(markTint) }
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


extension ReaderAnnotation.MarkStyle {
    /// 静态覆盖层与卷页位图共用几何路径。竖排沿字列右侧绘制，点击范围仍是整段文字。
    func annotationPath(in rect: CGRect, vertical: Bool) -> CGPath {
        let path = CGMutablePath()
        if self == .highlight { path.addRect(rect); return path }
        guard self != .noteOnly else { return path }
        let length = vertical ? rect.height : rect.width
        func point(_ distance: CGFloat, _ delta: CGFloat) -> CGPoint {
            vertical ? CGPoint(x: rect.maxX - 1.5 + delta, y: rect.minY + distance)
                     : CGPoint(x: rect.minX + distance, y: rect.maxY - 1.5 + delta)
        }
        path.move(to: point(0, 0))
        if self == .underline { path.addLine(to: point(length, 0)) }
        else {
            var x: CGFloat = 0
            var amplitude: CGFloat = 2
            while x < length {
                let end = min(x + 4, length)
                path.addQuadCurve(to: point(end, 0), control: point((x + end) / 2, amplitude))
                amplitude = -amplitude
                x = end
            }
        }
        return path
    }
}

extension ReaderAnnotation.Color {
    var lineCSS: String {
        switch self {
        case .yellow: "#e9ad00"
        case .green: "#30b558"
        case .blue: "#2484ee"
        case .pink: "#ff416c"
        case .purple: "#af52de"
        }
    }
}

/// 滚动正文按块排版，选区编辑使用完整单元，避免选区被 200 字的显示块截断。
struct ScrollPassageSelection: Identifiable {
    let id = UUID()
    let key: String
    let chapter: Int
    let chapterID: String?
    let title: String
    let text: String
    let offset: Int
    let projection: String
}

private struct PassageTextView: UIViewRepresentable {
    let text: String
    @Binding var selection: NSRange

    class Coordinator: NSObject, UITextViewDelegate {
        var range: Binding<NSRange>
        init(_ range: Binding<NSRange>) { self.range = range }
        func textViewDidChangeSelection(_ textView: UITextView) {
            range.wrappedValue = textView.selectedRange
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator($selection) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 18, left: 15, bottom: 18, right: 15)
        view.text = text
        view.accessibilityIdentifier = "reader-passage-text"
        let initial = selection
        DispatchQueue.main.async {
            view.becomeFirstResponder()
            view.selectedRange = initial
            view.scrollRangeToVisible(initial)
            view.delegate = context.coordinator
        }
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {}
}

struct ScrollPassageSheet: View {
    let source: ScrollPassageSelection
    @EnvironmentObject private var settings: ReaderSettings
    @Environment(\.dismiss) private var dismiss
    @State private var selection: NSRange
    @State private var editor: AnnotationPresentation?
    @State private var errorMessage: String?

    init(source: ScrollPassageSelection) {
        self.source = source
        let text = source.text as NSString
        let start = min(max(0, source.offset), max(0, text.length - 1))
        let paragraph = text.paragraphRange(for: NSRange(location: start, length: 0))
        let end = min(NSMaxRange(paragraph), start + 180)
        let range = text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
        _selection = State(initialValue: range)
    }

    var body: some View {
        CompatNavigationStack {
            VStack(spacing: 0) {
                PassageTextView(text: source.text, selection: $selection)
                Divider()
                Text("拖动选区调整范围 · 已选 \(selection.length) / 500")
                    .font(.caption).foregroundStyle(.secondary).padding(.top, 10)
                HStack {
                    if source.chapterID != nil {
                        Button { save(bookmark: true) } label: { Label("书签", systemImage: "bookmark") }
                    }
                    Button { save(edit: false) } label: { Label("高亮", systemImage: "highlighter") }
                    Button { save(edit: true) } label: { Label("标注与笔记", systemImage: "square.and.pencil") }
                }
                .font(.subheadline).buttonStyle(.bordered).tint(NoveliaStyle.brandGreen)
                .disabled(selection.length == 0).padding(.vertical, 12)
            }
            .navigationTitle(source.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .compatTopBarTrailing) { Button("取消") { dismiss() } } }
        }
        .compatSheet(item: $editor, onDismiss: { dismiss() }) { item in
            AnnotationEditorSheet(target: item.draft, store: settings.annotations, quick: item.quick)
        }
        .alert("选段标注", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private func save(bookmark: Bool = false, edit: Bool = false) {
        let text = source.text as NSString
        guard selection.length > 0, NSMaxRange(selection) <= text.length else { return }
        let raw = text.substring(with: selection)
        let quote = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty else { errorMessage = "请选择正文。"; return }
        let range = text.range(of: quote, options: .literal, range: selection)
        let fraction = Double(range.location) / Double(text.length)
        do {
            if bookmark {
                try settings.bookmarks.add(bookKey: source.key, chapterIndex: source.chapter,
                    progression: fraction, chapterTitle: source.title, snippet: quote, chapterID: source.chapterID)
            } else {
                guard quote.utf16.count <= ReaderAnnotation.maxQuoteLength else {
                    errorMessage = "摘录过长，请缩短选区后再保存。"; return
                }
                let draft = try settings.annotations.prepare(bookKey: source.key, chapterIndex: source.chapter,
                    chapterID: source.chapterID, progression: fraction, range: range, quote: quote,
                    chapterText: source.text, projectionIdentity: source.projection)
                if let target = try annotationEditorTarget(draft, store: settings.annotations, edit: edit) {
                    editor = target
                    return
                }
            }
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}

/// 先按整章解析，再裁到可见块，跨段标记不覆盖段间空白。
struct ScrollPassageMarks {
    var marks: [(NSRange, ReaderAnnotation)] = []
    var select: ((Int) -> Void)?

    func apply(_ value: AttributedString, text: String, offset: Int) -> AttributedString {
        var output = value
        for (range, mark) in marks {
            let part = NSIntersectionRange(range, NSRange(location: offset, length: text.utf16.count))
            guard part.length > 0, let local = Range(NSRange(location: part.location - offset, length: part.length), in: output) else { continue }
            switch mark.style {
            case .highlight: output[local].backgroundColor = mark.markTint.opacity(0.32)
            case .underline: output[local].underlineStyle = Text.LineStyle(pattern: .solid, color: mark.markTint)
            case .wavy: output[local].underlineStyle = Text.LineStyle(pattern: .dot, color: mark.markTint)
            case .noteOnly: break
            }
        }
        return output
    }
}

private struct ScrollPassageKey: EnvironmentKey {
    static let defaultValue = ScrollPassageMarks()
}

extension EnvironmentValues {
    var scrollPassageMarks: ScrollPassageMarks {
        get { self[ScrollPassageKey.self] }
        set { self[ScrollPassageKey.self] = newValue }
    }
}
