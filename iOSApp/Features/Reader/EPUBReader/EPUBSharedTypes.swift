import CoreText
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
#if canImport(NoveliaIOSCore)
import NoveliaIOSCore
#endif

// 阅读样式与导入字体。Readium 与原生分页共用，且不依赖 YueduCoreText。
// iOS 15 目标不编译原生分页源文件，因此这两类放在独立文件里，两个 App 目标都编译。

/// 阅读器自己的排版偏好；字体名称来自设备当前可用的 UIFont 字体族。
/// 分页阅读正文对齐方式；nil 或 `.bookDefault` 保留书籍原有排版。
enum EPUBTextAlignmentOption: String, CaseIterable, Identifiable, Codable {
    case bookDefault
    case justified
    case left

    var id: String { rawValue }
    var title: String {
        switch self {
        case .bookDefault: "沿用书籍"
        case .justified: "两端对齐"
        case .left: "左对齐"
        }
    }
}

/// 分页阅读排版方向；nil 或 `.bookDefault` 跟随书籍声明（无声明时横排）。
/// 仅原生分页引擎（YueduCoreText）支持竖排分页；Readium 引擎忽略此选项。
enum EPUBWritingDirectionOption: String, CaseIterable, Identifiable, Codable {
    case bookDefault
    case horizontal
    case verticalRTL

    var id: String { rawValue }
    var title: String {
        switch self {
        case .bookDefault: "跟随书籍"
        case .horizontal: "横排"
        case .verticalRTL: "竖排"
        }
    }
}

/// 分页阅读器的排版样式；同时由默认引擎（YueduCoreText）与 Readium 消费。
/// 字段按旧存储键兼容持久化，新增字段一律使用可缺省值。
struct EPUBReaderStyle: Codable, Equatable {
    var doublePage: Bool? = false
    /// nil 或 `.bookDefault` 跟随书籍声明（原生分页）；可手动切换横排或竖排。
    var writingDirection: EPUBWritingDirectionOption? = nil
    /// 竖排模式下自动优化标点与排版（弯引号转直角引号、叙述缩进一格、对话顶格、两位数字与双标点纵中横）。
    var verticalTypographyOptimization: Bool? = nil
    var isVerticalTypographyOptimizationEnabled: Bool { verticalTypographyOptimization == true }
    var fontSize: CGFloat = 21
    var fontFamily: String? = nil
    var lineSpacing: CGFloat = 0
    var paragraphSpacing: CGFloat = 0
    /// nil 保留书籍原样；0、1、2 等值覆盖段落首行缩进（em）。
    var firstLineIndentEm: CGFloat? = nil
    /// nil 或 `.bookDefault` 沿用书籍默认对齐；可切换两端对齐或左对齐。
    var textAlignment: EPUBTextAlignmentOption? = nil
    /// nil 或 <= 0 使用引擎默认字间距；正值表示额外字间距（pt）。
    var letterSpacing: CGFloat? = nil
    var topMargin: CGFloat = 64
    var bottomMargin: CGFloat = 72
    var leftMargin: CGFloat = 20
    var rightMargin: CGFloat = 20

    var contentInsets: UIEdgeInsets {
        UIEdgeInsets(top: topMargin, left: leftMargin, bottom: bottomMargin, right: rightMargin)
    }

    /// 阅读器隐藏系统状态栏后，iPad 的顶部 safeArea.top 会归零（而底部仍保留约 20pt 主屏幕指示条安全区），
    /// 导致阅读空间顶端紧贴顶栏、明显高于底端留白；在 iPad 上补齐顶部基准安全区以保持上下留白平衡。
    static func effectiveTopSafeArea(_ safeAreaTop: CGFloat,
                                     idiom: UIUserInterfaceIdiom = UIDevice.current.userInterfaceIdiom) -> CGFloat {
        idiom == .pad ? max(safeAreaTop, 28) : safeAreaTop
    }

    func effectiveContentInsets(safeAreaTop: CGFloat = 0,
                                idiom: UIUserInterfaceIdiom = UIDevice.current.userInterfaceIdiom) -> UIEdgeInsets {
        let extraTop = Self.effectiveTopSafeArea(safeAreaTop, idiom: idiom) - safeAreaTop
        return UIEdgeInsets(top: topMargin + extraTop, left: leftMargin, bottom: bottomMargin, right: rightMargin)
    }

    var readerCSS: String? {
        readerCSS(for: .init())
    }

    /// 结合本书文字投影生成阅读器覆盖样式。开启简繁转换且未手动指定字体时，
    /// 用目标地区默认字体压过书内硬编码的日文／繁体字体，避免同码位异体字错形。
    func readerCSS(for projection: ReadingTextProjection) -> String? {
        var rules: [String] = []
        if let effectiveFont = fontFamily ?? projection.preferredCJKFontFamily {
            let escaped = effectiveFont.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
            rules.append("body, p, div, span, li, blockquote, h1, h2, h3, h4, h5, h6 { font-family: '\(escaped)' !important; }")
        }
        if let firstLineIndentEm {
            rules.append("p { text-indent: \(firstLineIndentEm)em !important; }")
        }
        if let alignment = textAlignment, alignment != .bookDefault {
            let value = alignment == .justified ? "justify" : "left"
            rules.append("p { text-align: \(value) !important; }")
        }
        return rules.isEmpty ? nil : rules.joined(separator: "\n")
    }
}

@MainActor
enum EPUBLocalFonts {
    struct ImportedFont: Identifiable {
        let url: URL
        let family: String
        var id: URL { url }
        var format: String { url.pathExtension.uppercased() }
    }

    private static var directory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EPUBReaderFonts", isDirectory: true)
    }

    static func registerSavedFonts() {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil) else { return }
        for file in files where ["ttf", "otf", "ttc"].contains(file.pathExtension.lowercased()) {
            CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
        }
    }

    static func importFont(from sourceURL: URL) throws -> String {
        let access = sourceURL.startAccessingSecurityScopedResource()
        defer { if access { sourceURL.stopAccessingSecurityScopedResource() } }
        guard ["ttf", "otf", "ttc"].contains(sourceURL.pathExtension.lowercased()) else {
            throw FontImportError.unsupportedFormat
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(sourceURL.pathExtension.lowercased())
        try FileManager.default.copyItem(at: sourceURL, to: destination)
        let registered = CTFontManagerRegisterFontsForURL(destination as CFURL, .process, nil)
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(destination as CFURL) as? [CTFontDescriptor],
              let family = descriptors.compactMap({ CTFontDescriptorCopyAttribute($0, kCTFontFamilyNameAttribute) as? String }).first else {
            try? FileManager.default.removeItem(at: destination)
            throw FontImportError.registrationFailed
        }
        guard registered || UIFont.familyNames.contains(family) else {
            try? FileManager.default.removeItem(at: destination)
            throw FontImportError.registrationFailed
        }
        let hash = try FileContentHash.sha256(destination)
        recordSync(SyncedImportedFont(hash: hash, format: destination.pathExtension, deleted: false, updatedAt: Date()))
        return family
    }

    static func importedFonts() -> [ImportedFont] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil) else { return [] }
        return files.compactMap { file in
            guard ["ttf", "otf", "ttc"].contains(file.pathExtension.lowercased()),
                  let descriptors = CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor],
                  let family = descriptors.compactMap({
                      CTFontDescriptorCopyAttribute($0, kCTFontFamilyNameAttribute) as? String
                  }).first else { return nil }
            return ImportedFont(url: file, family: family)
        }.sorted { $0.family.localizedStandardCompare($1.family) == .orderedAscending }
    }

    static func deleteFont(_ font: ImportedFont) throws {
        guard font.url.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL else {
            throw FontImportError.invalidLocation
        }
        let hash = try FileContentHash.sha256(font.url)
        CTFontManagerUnregisterFontsForURL(font.url as CFURL, .process, nil)
        try FileManager.default.removeItem(at: font.url)
        recordSync(SyncedImportedFont(hash: hash, format: font.url.pathExtension, deleted: true, updatedAt: Date()))
    }

    static func syncSnapshot() throws -> [String: SyncedImportedFont] {
        var records = syncRecords()
        for font in importedFonts() {
            let hash = try FileContentHash.sha256(font.url)
            if records[hash] == nil { records[hash] = SyncedImportedFont(hash: hash, format: font.url.pathExtension, deleted: false, updatedAt: .distantPast) }
        }
        return records
    }
    static func syncFiles() throws -> [String: URL] {
        var files: [String: URL] = [:]
        for font in importedFonts() { files[try FileContentHash.sha256(font.url)] = font.url }
        return files
    }
    private static func syncRecords() -> [String: SyncedImportedFont] {
        UserDefaults.standard.data(forKey: SettingsKey.importedFontSync).flatMap { try? JSONDecoder().decode([String: SyncedImportedFont].self, from: $0) } ?? [:]
    }
    private static func recordSync(_ record: SyncedImportedFont) {
        var records = syncRecords(); records[record.hash] = record
        if let data = try? JSONEncoder().encode(records) { UserDefaults.standard.set(data, forKey: SettingsKey.importedFontSync) }
    }
    static func applySync(_ records: [String: SyncedImportedFont], files: [String: URL]) throws {
        for (hash, record) in records {
            if let local = syncRecords()[hash], local.updatedAt > record.updatedAt { continue }
            let matches = try importedFonts().filter { try FileContentHash.sha256($0.url) == hash }
            if record.deleted {
                for font in matches { try deleteFont(font) }
            } else if matches.isEmpty {
                guard ["ttf", "otf", "ttc"].contains(record.format), let file = files[hash] else { throw CocoaError(.fileReadCorruptFile) }
                let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(record.format)
                try FileManager.default.copyItem(at: file, to: temporary)
                defer { try? FileManager.default.removeItem(at: temporary) }
                _ = try importFont(from: temporary)
            }
            recordSync(record)
        }
        NotificationCenter.default.post(name: Notification.Name("NoveliaImportedFontsChanged"), object: nil)
    }

    private enum FontImportError: LocalizedError {
        case unsupportedFormat, registrationFailed, invalidLocation
        var errorDescription: String? {
            switch self {
            case .unsupportedFormat: "请选择 TTF、OTF 或 TTC 字体文件。"
            case .registrationFailed: "无法注册该字体文件，请确认文件完整且格式受 iOS 支持。"
            case .invalidLocation: "只能删除本应用导入的字体。"
            }
        }
    }
}

/// 注释浮层的正文。原生分页与 Readium 共用，不依赖 YueduCoreText。
/// `anchor` 为注释标记在窗口坐标系中的矩形；无法取得时为 nil，气泡退回屏幕中上部显示。
struct EPUBNote: Identifiable, Equatable {
    let id = UUID()
    let text: String
    var anchor: CGRect? = nil
}

/// 贴近注释标记的深色气泡，替代原来的半屏 sheet。原生分页与 Readium 共用，两个 App 目标都编译。
/// 气泡优先显示在标记上方，空间不足时移到下方；长注释在限定高度内滚动。点按背景、Esc 或 ⌘W 关闭。
struct EPUBNotePopover: View {
    let note: EPUBNote
    let onDismiss: () -> Void
    @State private var textSize: CGSize = .zero
    @State private var appeared = false

    private static let margin: CGFloat = 16
    private static let gap: CGFloat = 8
    private static let arrowSize = CGSize(width: 14, height: 7)
    private static let padding = EdgeInsets(top: 11, leading: 14, bottom: 11, trailing: 14)

    var body: some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .global)
            let layout = layout(in: frame)
            ZStack(alignment: .topLeading) {
                Color.black.opacity(appeared ? 0.28 : 0)
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture(perform: onDismiss)
                    .accessibilityLabel("关闭注释")
                    .accessibilityAddTraits(.isButton)
                // 只用于测量正文在最大宽度下的自然尺寸。
                Text(note.text)
                    .font(.system(size: 15))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(GeometryReader { Color.clear.preference(key: NoteTextSizeKey.self, value: $0.size) })
                    .frame(width: layout.maxTextWidth, alignment: .leading)
                    .hidden()
                    .accessibilityHidden(true)
                bubble(layout)
                    .position(x: layout.center.x, y: layout.center.y)
                    .opacity(textSize == .zero ? 0 : (appeared ? 1 : 0))
                    .scaleEffect(appeared ? 1 : 0.94, anchor: layout.placedAbove ? .bottom : .top)
            }
            .onPreferenceChange(NoteTextSizeKey.self) { textSize = $0 }
        }
        .background(closeShortcuts)
        .onAppear { withAnimation(.easeOut(duration: 0.16)) { appeared = true } }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onDismiss)
    }

    private struct Layout {
        var maxTextWidth: CGFloat
        var textHeight: CGFloat
        var scrolls: Bool
        var bubbleSize: CGSize
        var center: CGPoint
        var placedAbove: Bool
        /// 箭头尖端相对气泡左缘的横向位置；无锚点时为 nil，不画箭头。
        var arrowX: CGFloat?
    }

    /// `frame` 为安全区内的全局矩形；锚点同为窗口坐标，换算后再决定气泡位置。
    private func layout(in frame: CGRect) -> Layout {
        let width = frame.width, height = frame.height
        let maxBubbleWidth = min(width - Self.margin * 2, 560)
        let maxTextWidth = max(40, maxBubbleWidth - Self.padding.leading - Self.padding.trailing)
        let maxTextHeight = max(80, min(height * 0.45, 420) - Self.padding.top - Self.padding.bottom)
        let textHeight = min(textSize.height, maxTextHeight)
        let bubble = CGSize(width: min(textSize.width, maxTextWidth) + Self.padding.leading + Self.padding.trailing,
                            height: textHeight + Self.padding.top + Self.padding.bottom)
        let top = Self.margin, bottom = height - Self.margin
        // 锚点换算为本视图坐标；不在可见范围内时视为无锚点。
        let anchor = note.anchor.map { $0.offsetBy(dx: -frame.minX, dy: -frame.minY) }
            .flatMap { CGRect(x: 0, y: 0, width: width, height: height).intersects($0) ? $0 : nil }
        guard let anchor else {
            return Layout(maxTextWidth: maxTextWidth, textHeight: textHeight, scrolls: textSize.height > maxTextHeight,
                          bubbleSize: bubble, center: CGPoint(x: width / 2, y: max(top + bubble.height / 2, height * 0.38)),
                          placedAbove: true, arrowX: nil)
        }
        let spaceAbove = anchor.minY - top, spaceBelow = bottom - anchor.maxY
        let above = spaceAbove >= bubble.height + Self.gap + Self.arrowSize.height || spaceAbove >= spaceBelow
        let offset = Self.gap + Self.arrowSize.height + bubble.height / 2
        var centerY = above ? anchor.minY - offset : anchor.maxY + offset
        centerY = min(max(centerY, top + bubble.height / 2), bottom - bubble.height / 2)
        let minX = Self.margin + bubble.width / 2, maxX = width - Self.margin - bubble.width / 2
        let centerX = min(max(anchor.midX, minX), max(minX, maxX))
        let arrowX = min(max(anchor.midX - (centerX - bubble.width / 2), 18), bubble.width - 18)
        return Layout(maxTextWidth: maxTextWidth, textHeight: textHeight, scrolls: textSize.height > maxTextHeight,
                      bubbleSize: bubble, center: CGPoint(x: centerX, y: centerY), placedAbove: above, arrowX: arrowX)
    }

    @ViewBuilder private func bubble(_ layout: Layout) -> some View {
        let text = Text(note.text)
            .font(.system(size: 15))
            .lineSpacing(3)
            .foregroundColor(.white)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: max(0, layout.bubbleSize.width - Self.padding.leading - Self.padding.trailing), alignment: .leading)
            .textSelection(.enabled)
        Group {
            if layout.scrolls {
                ScrollView { text }.frame(height: layout.textHeight)
            } else {
                text
            }
        }
        .padding(Self.padding)
        .frame(width: layout.bubbleSize.width, height: layout.bubbleSize.height)
        .background(
            NoteBubbleShape(cornerRadius: 14, arrowX: layout.arrowX, arrowSize: Self.arrowSize, pointsDown: layout.placedAbove)
                .fill(Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
                    ? UIColor(white: 0.25, alpha: 0.97) : UIColor(white: 0.17, alpha: 0.95) }))
                .shadow(color: .black.opacity(0.22), radius: 12, x: 0, y: 4)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("注释：\(note.text)")
    }

    /// 气泡不是 sheet，需要自行响应 Esc 与 ⌘W，避免后方阅读页接管关闭快捷键。
    private var closeShortcuts: some View {
        ZStack {
            Button("关闭注释", action: onDismiss).keyboardShortcut(.cancelAction)
            Button("关闭注释", action: onDismiss).keyboardShortcut("w", modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}

private struct NoteTextSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// 圆角矩形加指向注释标记的小箭头；箭头位于气泡外侧，不占用正文布局。
private struct NoteBubbleShape: Shape {
    let cornerRadius: CGFloat
    let arrowX: CGFloat?
    let arrowSize: CGSize
    let pointsDown: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path(roundedRect: rect, cornerRadius: cornerRadius, style: .continuous)
        guard let arrowX else { return path }
        let half = arrowSize.width / 2
        let x = min(max(arrowX, cornerRadius + half), rect.width - cornerRadius - half)
        if pointsDown {
            path.move(to: CGPoint(x: x - half, y: rect.maxY - 0.5))
            path.addLine(to: CGPoint(x: x, y: rect.maxY + arrowSize.height))
            path.addLine(to: CGPoint(x: x + half, y: rect.maxY - 0.5))
        } else {
            path.move(to: CGPoint(x: x - half, y: rect.minY + 0.5))
            path.addLine(to: CGPoint(x: x, y: rect.minY - arrowSize.height))
            path.addLine(to: CGPoint(x: x + half, y: rect.minY + 0.5))
        }
        path.closeSubpath()
        return path
    }
}

/// 分页阅读器显示的生成章节（TXT / 在线小说），代替 EPUB 文件。
struct PagedTextBook {
    let source: any EPUBChapterSource
    let startUnit: Int
    let startOffset: Int?
    /// （单元序号，单元文本中的 UTF-16 偏移量），每次翻页后报告。
    let onPosition: (Int, Int?) -> Void
    /// TXT 的 Readium Locator 独立保存，身份包含内容哈希及分章规则。
    var readiumIdentity: String? = nil
    var positionUpdatedAt: Date? = nil
    /// 书签与书内搜索使用的身份（本地 TXT 为 `txt:<文件哈希>`）；在线小说使用 online:<小说ID>，搜索通过本机缓存回调提供。
    var bookmarkKey: String? = nil
    var preferenceKey: String? = nil
    var onlineNovel: Novel? = nil
    var searchChapterText: ((Int) async throws -> String)? = nil
    /// 目录字数（本地 TXT）；在线小说为 nil，不显示字数。
    var tocWordCounts: (@Sendable () async -> ReaderTOCWordCounts)? = nil
    var adjustTXTChapters: (() -> Void)? = nil
    /// 仅本地 TXT 提供；在线文本不提供，避免为预测请求正文。
    var localRecapBook: TXTParsedBook? = nil
    var localTimeMetrics: (@Sendable (ReadingTextProjection) async throws -> ReadingTimeMetrics)? = nil
}


/// UIFont 列出的字体族包含系统字体以及已安装且对本 App 可见的设备字体。
struct EPUBFontPicker: View {
    @Binding var selection: String?
    var onDeleteImportedFamily: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var families: [String] {
        UIFont.familyNames.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .filter { query.isEmpty || $0.localizedStandardContains(query) }
    }

    var body: some View {
        List {
            NavigationLink {
                EPUBImportedFontsView(selection: $selection,
                                           onDeleteImportedFamily: onDeleteImportedFamily)
            } label: {
                HStack(spacing: 12) {
                    MeIconBadge(systemImage: "square.and.arrow.down", tint: NoveliaStyle.brandGreen)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("管理导入的字体")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(NoveliaStyle.ink)
                        Text("导入 TTF / OTF / TTC 自定义字体")
                            .font(NoveliaStyle.fontCaption)
                            .foregroundStyle(NoveliaStyle.muted)
                    }
                }
            }
            .listRowBackground(NoveliaStyle.card)
            Button {
                selection = nil
                dismiss()
            } label: {
                HStack {
                    Text("书籍默认")
                        .foregroundStyle(NoveliaStyle.ink)
                    Spacer()
                    if selection == nil {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(NoveliaStyle.brandGreen)
                    }
                }
            }
            .listRowBackground(NoveliaStyle.card)
            ForEach(families, id: \.self) { family in
                let fontName = UIFont.fontNames(forFamilyName: family).first ?? family
                Button {
                    selection = family
                    dismiss()
                } label: {
                    HStack(spacing: 10) {
                        Text(family)
                            .font(.custom(fontName, size: 16))
                            .foregroundStyle(NoveliaStyle.ink)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text("永和九年 Aa")
                            .font(.custom(fontName, size: 13))
                            .foregroundStyle(NoveliaStyle.muted)
                            .lineLimit(1)
                        if selection == family {
                            Image(systemName: "checkmark")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(NoveliaStyle.brandGreen)
                        }
                    }
                }
                .listRowBackground(NoveliaStyle.card)
            }
        }
        .compatScrollContentBackgroundHidden()
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .compatNavigationBarPaperBackground(NoveliaStyle.paper)
        .navigationTitle("本机字体")
        .searchable(text: $query, prompt: "搜索字体")
    }
}

private struct EPUBImportedFontsView: View {
    @Binding var selection: String?
    var onDeleteImportedFamily: (String) -> Void
    @State private var fonts: [EPUBLocalFonts.ImportedFont] = []
    @State private var isImportingFont = false
    @State private var importError: String?
    @State private var importedFamily: String?
    @State private var fontToDelete: EPUBLocalFonts.ImportedFont?

    var body: some View {
        List {
            Button {
                isImportingFont = true
            } label: {
                HStack(spacing: 12) {
                    MeIconBadge(systemImage: "plus", tint: NoveliaStyle.brandGreen)
                    Text("从“文件”导入字体")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(NoveliaStyle.ink)
                }
            }
            .listRowBackground(NoveliaStyle.card)
            if let importedFamily {
                Text("已导入并选中：\(importedFamily)。返回阅读设置后点击“应用”生效。")
                    .font(.footnote)
                    .foregroundStyle(NoveliaStyle.muted)
                    .listRowBackground(NoveliaStyle.card)
            }
            if fonts.isEmpty {
                CompatUnavailable("尚未导入字体", systemImage: "textformat",
                                       description: Text("支持从“文件”导入 TTF、OTF、TTC 字体。"))
                    .listRowBackground(NoveliaStyle.card)
            } else {
                ForEach(fonts) { font in
                    HStack {
                        Button {
                            selection = font.family
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(font.family)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(NoveliaStyle.ink)
                                    Text(font.format)
                                        .font(NoveliaStyle.fontCaption)
                                        .foregroundStyle(NoveliaStyle.muted)
                                }
                                Spacer()
                                if selection == font.family {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(NoveliaStyle.brandGreen)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        Button(role: .destructive) {
                            fontToDelete = font
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(NoveliaStyle.danger)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("删除 \(font.family)")
                    }
                    .listRowBackground(NoveliaStyle.card)
                    .swipeActions {
                        Button("删除", role: .destructive) { fontToDelete = font }
                    }
                }
            }
        }
        .compatScrollContentBackgroundHidden()
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .compatNavigationBarPaperBackground(NoveliaStyle.paper)
        .navigationTitle("导入的字体")
        .onAppear { reload() }
        .compatSheet(isPresented: $isImportingFont) {
            EPUBFilePicker(contentTypes: [.item]) { urls in
                isImportingFont = false
                guard let url = urls.first else { return }
                do {
                    let family = try EPUBLocalFonts.importFont(from: url)
                    selection = family
                    importedFamily = family
                    reload()
                } catch {
                    importError = error.localizedDescription
                }
            }
        }
        .alert("字体导入失败", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("好", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "")
        }
        .confirmationDialog("删除导入的字体？", isPresented: Binding(
            get: { fontToDelete != nil },
            set: { if !$0 { fontToDelete = nil } }
        ), titleVisibility: .visible) {
            Button("删除字体文件", role: .destructive) {
                if let fontToDelete { delete(fontToDelete) }
                fontToDelete = nil
            }
            Button("取消", role: .cancel) { fontToDelete = nil }
        } message: {
            Text("删除后如需再次使用，请重新导入字体文件。")
        }
    }

    private func reload() {
        fonts = EPUBLocalFonts.importedFonts()
    }

    private func delete(_ font: EPUBLocalFonts.ImportedFont) {
        do {
            try EPUBLocalFonts.deleteFont(font)
            if selection == font.family { selection = nil }
            onDeleteImportedFamily(font.family)
            if importedFamily == font.family { importedFamily = nil }
            reload()
        } catch {
            importError = error.localizedDescription
        }
    }
}

// MARK: - 文件选择（UIKit 文档选择器：iCloud 按需下载可靠，任意文件可选）

struct EPUBFilePicker: UIViewControllerRepresentable {
    var contentTypes: [UTType] = [.data]
    var allowsMultipleSelection = false
    var onPick: ([URL]) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // copy 导入模式：系统把所选文件复制进应用沙箱后回调，
        // 不受 open 模式的 UTI 启用规则与 iCloud 占位文件影响，条目总能点选。
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = allowsMultipleSelection
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
    }
}

// MARK: - 打开入口（注入样例书或指定 EPUB；以全屏页方式呈现）

struct EPUBReaderHost: View {
    @EnvironmentObject private var settings: ReaderSettings
    @State private var preferenceID: String?
    let initialURL: URL?
    var statisticsID: String? = nil
    var statisticsTitle: String? = nil
    var webContext: WebNovelEPUBContext? = nil
    var onReachedEnd: (() -> Void)? = nil
    var accessory: AnyView? = nil
    @State private var resolvedURL: URL?
    /// 偏好保留原值，是否能进入原生分页由当前系统和构建共同决定。
    #if !NOVELIA_READIUM_ONLY
    @AppStorage(SettingsKey.readerEPUBReadium) private var prefersReadium = false
    #endif

    private func descriptor(for url: URL) -> ReadingBook {
        ReadingBook(id: statisticsID ?? "epub:\(url.lastPathComponent)",
                    title: statisticsTitle ?? url.deletingPathExtension().lastPathComponent, kind: .epub)
    }

    /// 调试：Debug 构建中 `-prototypeBookPath <路径>` 直接打开指定 EPUB（自动化/真机排查用）。
    private var debugBookURL: URL? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-prototypeBookPath"),
              index + 1 < arguments.count else { return nil }
        return URL(fileURLWithPath: arguments[index + 1])
        #else
        return nil
        #endif
    }

    var body: some View {
        Group {
            if let resolvedURL {
                #if NOVELIA_READIUM_ONLY
                ReadiumEPUBReaderView(bookURL: resolvedURL, accessory: accessory, statisticsBook: descriptor(for: resolvedURL), webContext: webContext, onReachedEnd: onReachedEnd)
                #else
                if #available(iOS 17, *),
                   ReaderEnginePolicy.current.engine(for: .epub, paged: true, prefersReadium: prefersReadium) == .native {
                    EPUBReaderView(bookURL: resolvedURL, accessory: accessory, statisticsBook: descriptor(for: resolvedURL), webContext: webContext, onReachedEnd: onReachedEnd)
                } else {
                    ReadiumEPUBReaderView(bookURL: resolvedURL, accessory: accessory, statisticsBook: descriptor(for: resolvedURL), webContext: webContext, onReachedEnd: onReachedEnd)
                }
                #endif
            } else {
                ProgressView("准备样例书…")
            }
        }
        .onDisappear { if let preferenceID { settings.deactivateBook(preferenceID) } }
        .task {
            if resolvedURL == nil {
                if let debugBookURL {
                    resolvedURL = debugBookURL
                } else if let initialURL {
                    let id: String
                    if let webKey = webContext?.bookKey {
                        id = webKey
                    } else {
                        let hash = try? await Task.detached(priority: .userInitiated) {
                            try FileContentHash.cachedSHA256(initialURL)
                        }.value
                        id = hash.map { "epub:\($0)" } ?? "file:\(initialURL.lastPathComponent)"
                    }
                    settings.activateBook(id); preferenceID = id
                    resolvedURL = initialURL
                } else {
                    #if DEBUG
                    resolvedURL = try? await EPUBSampleBook.sampleURL()
                    #endif
                }
            }
        }
    }
}
