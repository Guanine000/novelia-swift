import SwiftUI

/// 阅读页共用的显示选项与外观组件：底栏位置口径、目录诊断开关。
/// 这里只放展示层内容，不参与排版、进度、书签或搜索计算。

/// 分页阅读器点按动作结果。
enum ReaderTapAction: Equatable {
    case previous
    case next
    case menu
}

/// 分页阅读器的点击翻页热区预设；本机保存，默认保持原有左/中/右三分。
enum ReaderTapZoneMode: String, CaseIterable, Identifiable {
    case standard
    case oneHandRight
    case oneHandLeft
    case swipeOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: "标准（左上一页 / 中菜单 / 右下一页）"
        case .oneHandRight: "单手右手（右下翻页 / 左上回退）"
        case .oneHandLeft: "单手左手（左下翻页 / 右上回退）"
        case .swipeOnly: "仅滑动翻页（点击呼出菜单）"
        }
    }

    static var current: ReaderTapZoneMode {
        let raw = UserDefaults.standard.string(forKey: SettingsKey.readerTapZoneMode)
        return raw.flatMap(ReaderTapZoneMode.init(rawValue:)) ?? .standard
    }

    /// 根据点按坐标、视口尺寸与阅读方向（竖排 RTL 为 true）解析对应动作。
    func action(at point: CGPoint, in size: CGSize, isRightToLeft: Bool) -> ReaderTapAction {
        guard size.width > 0, size.height > 0 else { return .menu }
        let nx = point.x / size.width
        let ny = point.y / size.height
        switch self {
        case .swipeOnly:
            return .menu
        case .standard:
            if nx > 1.0 / 3.0 && nx < 2.0 / 3.0 { return .menu }
            let rightEdge = nx >= 2.0 / 3.0
            return (rightEdge != isRightToLeft) ? .next : .previous
        case .oneHandRight:
            // 中上呼出菜单，左上上一页，其余区域（右侧与下半屏）全部翻下一页。
            if ny < 0.34 {
                if nx < 0.34 { return .previous }
                if nx < 0.68 { return .menu }
                return .next
            }
            if nx >= 0.34 && nx <= 0.66 && ny < 0.56 { return .menu }
            return .next
        case .oneHandLeft:
            // 中上呼出菜单，右上上一页，其余区域（左侧与下半屏）全部翻下一页。
            if ny < 0.34 {
                if nx > 0.66 { return .previous }
                if nx > 0.32 { return .menu }
                return .next
            }
            if nx >= 0.34 && nx <= 0.66 && ny < 0.56 { return .menu }
            return .next
        }
    }
}

/// 底栏位置信息的口径。按顺序点击循环。
enum ReaderPositionStyle: String, CaseIterable, Identifiable {
    case chapterPage
    case chapterProgress
    case bookProgress

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chapterPage: "章节页码"
        case .chapterProgress: "本章进度"
        case .bookProgress: "全书进度"
        }
    }
}

/// 阅读页底栏的位置文字：点击在几种口径之间循环，选择按设备记住。
/// 两种分页引擎共用，各引擎只负责给出每种口径的文字。
struct ReaderPositionLabel: View {
    let texts: [ReaderPositionStyle: String]

    @AppStorage("reader.positionStyle") private var storedStyle = ReaderPositionStyle.chapterPage.rawValue

    private var style: ReaderPositionStyle {
        ReaderPositionStyle(rawValue: storedStyle) ?? .chapterPage
    }

    var body: some View {
        let text = texts[style] ?? texts.values.first ?? ""
        Button {
            NoveliaHaptics.selection()
            storedStyle = Self.next(after: style).rawValue
        } label: {
            Text(text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("reader-position-label")
        .hoverEffect(.highlight)
        .accessibilityLabel("阅读位置：\(text)")
        .accessibilityHint("轻点切换为\(Self.next(after: style).title)")
    }

    private static func next(after style: ReaderPositionStyle) -> ReaderPositionStyle {
        guard let index = ReaderPositionStyle.allCases.firstIndex(of: style) else { return .chapterPage }
        return ReaderPositionStyle.allCases[(index + 1) % ReaderPositionStyle.allCases.count]
    }
}

/// 阅读页底栏的进度拖动条：细轨道加小圆点，拖动中放大；两个分页引擎共用。
/// 系统滑杆自 iOS 26 起使用大尺寸旋钮，与 11pt 的位置文字不成比例，这里自行绘制。
/// 拖动语义与原 Slider 一致：开始时回调 editing，移动中更新 value，松手才真正跳转。
struct ReaderScrubber: View {
    @Binding var value: Double
    let onEditingChanged: (Bool) -> Void

    @State private var isDragging = false

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let fraction = min(1, max(0, value))
            let thumbSize: CGFloat = isDragging ? 16 : 10
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.25))
                    .frame(height: 4)
                Capsule()
                    .fill(NoveliaStyle.brandGreen)
                    .frame(width: width * fraction, height: 4)
                Circle()
                    .fill(Color.white)
                    .frame(width: thumbSize, height: thumbSize)
                    .shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5)
                    .offset(x: width * fraction - thumbSize / 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        guard width > 0 else { return }
                        value = min(1, max(0, gesture.location.x / width))
                    }
                    .onEnded { _ in
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
        }
        .frame(height: 28)
        .animation(.easeInOut(duration: 0.12), value: isDragging)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("reader-progress")
        .accessibilityLabel("阅读进度")
        .accessibilityValue("\(Int(min(1, max(0, value)) * 100))%")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: scrub(by: 0.05)
            case .decrement: scrub(by: -0.05)
            @unknown default: break
            }
        }
    }

    /// VoiceOver 调节走完整的一次拖动：先进入编辑态，再提交跳转。
    private func scrub(by delta: Double) {
        onEditingChanged(true)
        value = min(1, max(0, value + delta))
        onEditingChanged(false)
    }
}

/// 只在工具栏内覆盖外观，正文引擎仍能读到真实的系统外观，切回跟随系统时不会沿用手选值。
private struct ReaderBarAppearance: ViewModifier {
    @EnvironmentObject private var settings: ReaderSettings
    @Environment(\.colorScheme) private var system

    func body(content: Content) -> some View {
        content.environment(\.colorScheme, settings.appearance.preferredColorScheme ?? system)
    }
}

/// 两个分页引擎共用的返回、书籍信息与书内搜索入口。
struct ReaderTopBarShell<TitleTrailer: View>: View {
    @Environment(\.dismiss) private var dismiss
    let bookTitle: String
    let chapterTitle: String
    let search: () -> Void
    @ViewBuilder var titleTrailer: TitleTrailer

    var body: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.title3)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("返回")
            .hoverEffect(.highlight)
            ReaderBookTitle(title: bookTitle, chapter: chapterTitle) { titleTrailer }
                .frame(maxWidth: .infinity)
            ReaderSearchButton(inNavigationBar: false, search: search)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 10)
        .frame(height: 48)
        .background {
            Rectangle().fill(.ultraThinMaterial)
                .ignoresSafeArea(edges: .top)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(NoveliaStyle.hairline).frame(height: 0.5)
        }
        .modifier(ReaderBarAppearance())
    }
}

/// 两个分页引擎共用的阅读页底栏容器：进度区、电量/百分比/时间状态行与显隐背景。
/// 工具栏隐藏时仍保留百分比；原生引擎隐藏时垫页面纸色，Readium 保持透明。
struct ReaderBottomBarShell<Content: View>: View {
    let showChrome: Bool
    let batteryLevel: Double
    /// 工具栏隐藏时仍显示的全书百分比；nil 表示不显示。
    let hiddenPercentText: String?
    /// 工具栏隐藏时的底色；nil 保持透明。
    var hiddenBackground: Color? = nil
    /// 工具栏显示时把材质铺到屏幕最下缘，覆盖底部安全区，避免底栏与屏幕底边之间留下未覆盖空白。
    var coversBottomSafeArea = true
    var readingTime: AnyView? = nil
    @ViewBuilder var content: Content

    @AppStorage(SettingsKey.readerFooterShowsBattery) private var showsBattery = true
    @AppStorage(SettingsKey.readerFooterShowsTime) private var showsTime = true
    @AppStorage(SettingsKey.readerFooterShowsProgress) private var showsProgress = true

    private var showsHiddenStatusRow: Bool {
        showsBattery || showsTime || (showsProgress && hiddenPercentText != nil) || readingTime != nil
    }

    var body: some View {
        let displaysStatusRow = showChrome || showsHiddenStatusRow
        VStack(spacing: 8) {
            if showChrome {
                content
                    .transition(.opacity)
            }
            if displaysStatusRow {
                HStack {
                    if showChrome || showsBattery {
                        Text(batteryLevel >= 0 ? "电量 \(Int((batteryLevel * 100).rounded()))%" : "电量 —")
                    }
                    Spacer()
                    if let readingTime { readingTime }
                    // 工具栏隐藏时按偏好保留进度百分比，兼顾沉浸阅读与位置感知。
                    if !showChrome, showsProgress, let hiddenPercentText {
                        Text(hiddenPercentText)
                    }
                    if showChrome || showsTime {
                        TimelineView(.periodic(from: .now, by: 60)) { context in
                            Text(context.date, format: .dateTime.hour().minute())
                        }
                    }
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, showChrome ? 8 : (displaysStatusRow ? 4 : 0))
        .padding(.bottom, displaysStatusRow ? 10 : 0)
        .background {
            if showChrome {
                Rectangle().fill(.ultraThinMaterial)
                    .overlay(alignment: .top) {
                        Rectangle().fill(NoveliaStyle.hairline).frame(height: 0.5)
                    }
                    .ignoresSafeArea(edges: coversBottomSafeArea ? .bottom : [])
            } else if displaysStatusRow, let hiddenBackground {
                hiddenBackground.opacity(0.92)
            }
        }
        .modifier(ReaderBarAppearance())
        .animation(.easeInOut(duration: 0.18), value: showChrome)
    }
}

/// 两个分页引擎共用的「位置、进度拖动条与百分比」一行；文字口径与可用状态由引擎给出。
struct ReaderPositionRow: View {
    let positionTexts: [ReaderPositionStyle: String]
    /// 拖动预览文字；nil 表示不在拖动中。
    let previewText: String?
    @Binding var value: Double
    let onEditingChanged: (Bool) -> Void
    let percentText: String
    let scrubDisabled: Bool

    var body: some View {
        VStack(spacing: 4) {
            if let previewText {
                Text(previewText)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.thinMaterial, in: Capsule())
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            // 位置、进度与翻页都收在一行；上一页／下一页交给手势与 VoiceOver 动作。
            HStack(spacing: 10) {
                ReaderPositionLabel(texts: positionTexts)
                ReaderScrubber(value: $value, onEditingChanged: onEditingChanged)
                    .disabled(scrubDisabled)
                Text(percentText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 36, alignment: .trailing)
            }
        }
    }
}

/// 阅读页调试信息开关。默认关闭；打开后目录显示解析诊断说明与 spine 编号。
enum ReaderDebugOptions {
    static let showsTOCDiagnosticsKey = "reader.showTOCDiagnostics"
}

/// 「屏幕常亮」：阅读期间阻止自动锁屏。开关记忆在本机（默认关闭），
/// 只在阅读器前台持有；退出阅读器由各阅读面在 onDisappear 统一恢复。
enum ReaderKeepScreenOn {
    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: SettingsKey.readerKeepScreenOn)
    }

    static func apply(_ enabled: Bool) {
        UIApplication.shared.isIdleTimerDisabled = enabled
    }

    /// 进入阅读面时按存储值生效。
    static func activate() {
        apply(isEnabled)
    }

    /// 离开阅读面时一律恢复系统默认。
    static func deactivate() {
        apply(false)
    }
}

/// 阅读菜单里的「屏幕常亮」开关项；各阅读面菜单共用。
struct ReaderKeepScreenOnMenuItem: View {
    @AppStorage(SettingsKey.readerKeepScreenOn) private var isEnabled = false

    var body: some View {
        Button {
            isEnabled.toggle()
            ReaderKeepScreenOn.apply(isEnabled)
        } label: {
            Label("屏幕常亮", systemImage: isEnabled ? "checkmark" : "sun.max")
        }
        .accessibilityLabel(isEnabled ? "屏幕常亮已开启" : "屏幕常亮已关闭")
    }
}

/// 阅读抽屉统一使用的纸面配色（浅色跟随 `AppPaperStyle` 四种界面底色预设：浅灰／米白／羊皮纸／淡豆沙绿，深色随 OLED 偏好切换）。
struct ReaderPaperPalette {
    let isDark: Bool
    let paper: Color
    let card: Color
    let ink: Color
    let muted: Color
    let hairline: Color
    let chipFill: Color
    let searchFill: Color
    let fabFill: Color
    let brandGreen: Color
    let brandGreenBorder: Color
    /// 目录专用语义色：目录和四个分类共用同一纸面，只有当前章使用品牌色填充与文字。
    /// 浅/深色值按目录阅读层级取定，不从系统 secondary 继承（系统次级色在浅色纸面上过淡）。
    let tocTitleInk: Color
    let tocChapterInk: Color
    let tocSecondaryInk: Color
    let tocCurrentInk: Color
    let tocCurrentFill: Color
    let tocSeparator: Color

    // 直接读取与 App 相同的主题配置。accentColor 在视图树外解析会退回系统蓝。
    // 在实际选中底色上校验文字对比度，极浅/极深的自选色沿原色向黑或白收敛。
    private static func readableAccent(_ accent: Color, paper: Color, dark: Bool) -> Color {
        func rgb(_ color: Color) -> [Double] {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
            return [Double(r), Double(g), Double(b)]
        }
        func luminance(_ channels: [Double]) -> Double {
            let linear = channels.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        let base = rgb(accent)
        let opacity = dark ? 0.16 : 0.08
        let background = luminance(zip(rgb(paper), base).map { $0 * (1 - opacity) + $1 * opacity })
        for step in 0...20 {
            let amount = Double(step) / 20
            let channels = base.map { $0 * (1 - amount) + (dark ? amount : 0) }
            let ink = luminance(channels)
            let contrast = (max(ink, background) + 0.05) / (min(ink, background) + 0.05)
            if contrast >= 4.6 {
                return Color(.sRGB, red: channels[0], green: channels[1], blue: channels[2])
            }
        }
        return dark ? .white : .black
    }

    init(isDark: Bool) {
        self.isDark = isDark
        let accent = AppThemeColor.color(
            for: UserDefaults.standard.string(forKey: SettingsKey.appThemeColor) ?? "novelia",
            customHex: UserDefaults.standard.string(forKey: SettingsKey.appThemeCustomHex) ?? "559775")
        if isDark {
            let isOLED = UserDefaults.standard.bool(forKey: SettingsKey.appDarkOLED)
            let resolvedPaper = isOLED ? Color.black : Color(red: 0.098, green: 0.098, blue: 0.110)
            paper = resolvedPaper
            card = isOLED ? Color(red: 0.09, green: 0.09, blue: 0.10) : Color(red: 0.149, green: 0.149, blue: 0.161)
            ink = Color(white: 0.92)
            muted = Color(red: 0.627, green: 0.627, blue: 0.651)
            hairline = Color.white.opacity(0.09)
            chipFill = Color.white.opacity(0.06)
            searchFill = Color.white.opacity(0.055)
            fabFill = resolvedPaper
            brandGreenBorder = accent.opacity(0.28)
            tocTitleInk = Color(red: 0.918, green: 0.922, blue: 0.929)
            tocChapterInk = Color(red: 0.784, green: 0.796, blue: 0.820)
            tocSecondaryInk = Color(red: 0.565, green: 0.584, blue: 0.620)
            tocCurrentInk = Self.readableAccent(accent, paper: resolvedPaper, dark: isDark)
            brandGreen = tocCurrentInk
            tocCurrentFill = accent.opacity(0.16)
            tocSeparator = Color.white.opacity(0.08)
        } else {
            let preset = AppPaperStyle.from(storedValue: UserDefaults.standard.string(forKey: SettingsKey.appPaperStyle))
            let resolvedPaper = preset.swatchColor
            paper = resolvedPaper
            card = .white
            ink = Color(red: 0.149, green: 0.169, blue: 0.200)
            muted = Color(red: 0.478, green: 0.490, blue: 0.522)
            hairline = Color.black.opacity(0.06)
            chipFill = Color.black.opacity(0.03)
            searchFill = Color.black.opacity(0.03)
            fabFill = resolvedPaper
            brandGreenBorder = accent.opacity(0.22)
            tocTitleInk = Color(red: 0.145, green: 0.165, blue: 0.196)
            tocChapterInk = Color(red: 0.267, green: 0.290, blue: 0.329)
            tocSecondaryInk = Color(red: 0.388, green: 0.412, blue: 0.451)
            tocCurrentInk = Self.readableAccent(accent, paper: resolvedPaper, dark: isDark)
            brandGreen = tocCurrentInk
            tocCurrentFill = accent.opacity(0.08)
            tocSeparator = Color.black.opacity(0.06)
        }
    }
}

/// 目录中的一行：EPUB、TXT、在线小说共用。
/// 分卷只靠字重和细线建立层级；普通章节用主可读墨色，字数与辅助信息更轻。
/// 当前章是唯一有明显强调背景的行：淡品牌色底 + 绿色文字 + 3pt 竖条，不再叠圆点。
struct ReaderTOCRow: View {
    let title: String
    let level: Int
    var subtitle: String? = nil
    /// 右对齐或换行的元数据（例如单章字数 `"3.4k 字"` 或分组统计 `"6章 · 2.4 万字"`）。
    var trailingText: String? = nil
    /// 在线章节是否已离线缓存。
    var isCached = false
    let isCurrent: Bool
    var hasChildren = false
    var isExpanded = false
    var filtering = false
    var availableWidth: CGFloat = 360
    @Environment(\.dynamicTypeSize) private var typeSize
    var palette: ReaderPaperPalette = ReaderPaperPalette(isDark: false)
    /// 分卷标题上方的低对比分隔线；列表第一项不再与顶部细线重复。
    var showsTopDivider = true
    var toggle: () -> Void = {}
    let select: () -> Void

    /// 副标题：本章字数在前，其他说明在后。
    static func subtitle(wordCount: String?, detail: String?) -> String? {
        let parts = [wordCount, detail].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        if hasChildren {
            groupRow
        } else {
            chapterRow
        }
    }

    private var indent: CGFloat {
        let depth = CGFloat(min(max(level, 0), 4))
        if level == 0 && !hasChildren { return 16 }
        return min(76, 44 + depth * (typeSize.isAccessibilitySize ? 6 : 10))
    }

    /// 标题优先。窄屏、深层长标题和大字号将统计信息换到下一行。
    private var stackMetadata: Bool {
        guard let trailingText else { return false }
        if typeSize >= .xxLarge { return true }
        let remaining = availableWidth - indent - 40 - CGFloat(trailingText.count) * 11
        return remaining < 120 || CGFloat(title.prefix(32).count) * 16 > remaining * 2
    }

    private var disclosure: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(palette.tocSecondaryInk)
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    @ViewBuilder private var metadata: some View {
        if let trailingText {
            Text(trailingText)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(palette.tocSecondaryInk)
                .lineLimit(stackMetadata ? nil : 1)
                .fixedSize(horizontal: !stackMetadata, vertical: true)
        }
    }

    private var groupRow: some View {
        return HStack(spacing: 0) {
            if filtering {
                // 搜索强制显示匹配项和祖先，不允许改动正常浏览时的折叠状态。
                disclosure.accessibilityHidden(true)
            } else {
                Button(action: toggle) { disclosure }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(isExpanded ? "折叠\(title)" : "展开\(title)")
            }
            Button(action: select) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(resolvedTitleColor)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                            .multilineTextAlignment(.leading)
                        if stackMetadata { metadata }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if !stackMetadata { metadata }
                }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
            .accessibilityValue(isCurrent ? "当前章节" : "")
        }
        .padding(.leading, indent - 44)
        .padding(.trailing, 16)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .background(isCurrent ? palette.tocCurrentFill : Color.clear)
        .overlay(alignment: .leading) {
            if isCurrent {
                Capsule()
                    .fill(palette.brandGreen)
                    .frame(width: 3, height: 22)
                    .padding(.leading, 5)
            }
        }
        .overlay(alignment: .top) {
            if showsTopDivider {
                Rectangle().fill(palette.tocSeparator).frame(height: 0.5)
            }
        }
    }

    /// 所有层级和阅读历史共用标题颜色，只有当前阅读位置使用强调色。
    private var resolvedTitleColor: Color { isCurrent ? palette.tocCurrentInk : palette.tocTitleInk }

    private var chapterRow: some View {
        return Button(action: select) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.callout.weight(isCurrent ? .medium : .regular))
                        .foregroundStyle(resolvedTitleColor)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(palette.tocSecondaryInk)
                            .lineLimit(1)
                    }
                    if stackMetadata { metadata }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if isCached {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.brandGreen)
                        .accessibilityLabel("已离线缓存")
                }
                if !stackMetadata { metadata }
            }
            .padding(.leading, indent)
            .padding(.trailing, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            .contentShape(Rectangle())
            .background(isCurrent ? palette.tocCurrentFill : Color.clear)
            .overlay(alignment: .leading) {
                if isCurrent {
                    Capsule()
                        .fill(palette.brandGreen)
                        .frame(width: 3, height: 22)
                        .padding(.leading, 5)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityValue(isCurrent ? "当前章节" : "")
    }
}

/// 统一目录面板的一行数据（EPUB / Readium / TXT / 在线小说共用）。
struct ReaderTOCDrawerItem: Identifiable {
    let id: AnyHashable
    let originalIndex: Int
    let title: String
    let level: Int
    var subtitle: String? = nil
    var trailingText: String? = nil
    var isCached = false
    var isCurrent = false
    var hasChildren = false
}

/// 只观察当前章对应的 UIKit 行。List 会预加载并复用屏外单元格，出现事件不能代表整行可见。
/// 折叠或倒序后，旧行的移除通知不能覆盖新行的测量结果。
private final class TOCVisibility: ObservableObject {
    @Published private(set) var fullyVisible = false
    weak var active: UIView?

    func update(_ view: UIView, visible: Bool?) {
        if let visible {
            active = view
            if fullyVisible != visible { fullyVisible = visible }
        } else if active === view {
            active = nil
            if fullyVisible { fullyVisible = false }
        }
    }
}

private struct TOCCurrentRowProbe: UIViewRepresentable {
    let visibility: TOCVisibility

    final class Probe: UIView {
        weak var state: TOCVisibility?
        private weak var scroll: UIScrollView?
        private var observations: [NSKeyValueObservation] = []
        private var scheduled = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            observations.removeAll()
            scroll = nil
            if window != nil {
                var parent = superview
                while let view = parent {
                    if let list = view as? UIScrollView {
                        scroll = list
                        observations = [
                            list.observe(\.bounds) { [weak self] _, _ in self?.measureSoon() },
                            list.observe(\.contentSize) { [weak self] _, _ in self?.measureSoon() }
                        ]
                        break
                    }
                    parent = view.superview
                }
            }
            measureSoon()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            measureSoon()
        }

        func measureSoon() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [self] in
                scheduled = false
                guard let scroll, window != nil, !bounds.isEmpty else {
                    state?.update(self, visible: nil)
                    return
                }
                let frame = convert(bounds, to: scroll)
                let viewport = scroll.bounds.inset(by: scroll.adjustedContentInset)
                state?.update(self, visible: frame.minY >= viewport.minY - 0.5 && frame.maxY <= viewport.maxY + 0.5)
            }
        }
    }

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.state = visibility
        return view
    }

    func updateUIView(_ view: Probe, context: Context) { view.measureSoon() }

    static func dismantleUIView(_ view: Probe, coordinator: ()) {
        // List 可能释放视图而不再发送可见性变化。延迟到本轮更新完成，并检查是否已有新行接管。
        DispatchQueue.main.async { view.state?.update(view, visible: nil) }
    }
}

/// 统一纸面目录页：顶部紧凑概览 + 正倒序/一键展开折叠 + 内联筛选框 + 无框纸面列表 + 右下角悬浮定位胶囊。
/// 列表保持 List 的惰性回收与可靠的 ScrollViewReader 定位，同时归零默认最小行高避免空行留白。
struct ReaderTOCPane<Header: View>: View {
    let items: [ReaderTOCDrawerItem]
    let levels: [Int]
    let totalChapterCount: Int
    var totalWords: Int? = nil
    var cachedCount = 0
    let currentScrollID: AnyHashable?
    let currentEntryIndex: Int?
    let palette: ReaderPaperPalette
    var emptyTitle = "没有目录"
    var emptyDescription = "本书未提供目录。"
    @Binding var expanded: Set<Int>
    let onSelect: (Int) -> Void
    @ViewBuilder var headerContent: () -> Header

    @State private var query = ""
    @State private var isReversed = false
    @State private var didLocateOnOpen = false
    private var hasGroups: Bool { levels.contains { $0 > 0 } }
    private var groupIndices: Set<Int> {
        let flags = TOCOutline.hasChildren(levels: levels)
        return Set(levels.indices.filter { flags[$0] })
    }
    private var allGroupsExpanded: Bool {
        let groups = groupIndices
        return !groups.isEmpty && groups.isSubset(of: expanded)
    }

    private var summaryText: String {
        var parts = ["共 \(totalChapterCount) 章"]
        if let totalWords { parts.append("全书 \(BookWordCount.format(totalWords))") }
        if cachedCount > 0 { parts.append("已缓存 \(cachedCount)") }
        return parts.joined(separator: " · ")
    }

    private var displayedIndices: [Int] {
        let titles = items.map(\.title)
        return TOCOutline.displayIndices(titles: titles, levels: levels, expanded: expanded, query: query, reversed: isReversed)
    }

    @StateObject private var visibility = TOCVisibility()

    var body: some View {
        // 折叠和筛选会让 List 暂时缓存离场行；数据中已经隐藏时不依赖旧行的位置。
        let visible = displayedIndices
        let included = currentEntryIndex.map { visible.contains($0) } ?? false
        let showsLocateButton = currentScrollID != nil && (!included || !visibility.fullyVisible)
        VStack(spacing: 0) {
            if !items.isEmpty {
                filterHeader
            }
            GeometryReader { viewport in
                ScrollViewReader { proxy in
                    List {
                        headerContent()
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)

                        if items.isEmpty {
                            CompatUnavailable(emptyTitle, systemImage: "list.bullet.rectangle", description: Text(emptyDescription))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 32)
                                .listRowInsets(EdgeInsets())
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        } else {
                            let filtering = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            if visible.isEmpty {
                                Text("没有匹配“\(query.trimmingCharacters(in: .whitespacesAndNewlines))”的章节")
                                    .font(.footnote)
                                    .foregroundStyle(palette.tocSecondaryInk)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .padding(.vertical, 36)
                                    .listRowInsets(EdgeInsets())
                                    .listRowSeparator(.hidden)
                                    .listRowBackground(Color.clear)
                            } else {
                                ForEach(visible, id: \.self) { index in
                                    let item = items[index]
                                    ReaderTOCRow(
                                        title: item.title,
                                        level: item.level,
                                        subtitle: item.subtitle,
                                        trailingText: item.trailingText,
                                        isCached: item.isCached,
                                        isCurrent: item.isCurrent,
                                        hasChildren: item.hasChildren,
                                        isExpanded: filtering || expanded.contains(index),
                                        filtering: filtering,
                                        availableWidth: viewport.size.width,
                                        palette: palette,
                                        showsTopDivider: index != visible.first,
                                        toggle: {
                                            withAnimation(.easeInOut(duration: 0.2)) {
                                                if expanded.contains(index) { expanded.remove(index) } else { expanded.insert(index) }
                                            }
                                        },
                                        select: { onSelect(item.originalIndex) }
                                    )
                                    .background {
                                        if item.id == currentScrollID {
                                            TOCCurrentRowProbe(visibility: visibility)
                                        }
                                    }
                                    .id(item.id)
                                    .listRowInsets(EdgeInsets())
                                    .listRowSeparator(.hidden)
                                    .listRowBackground(Color.clear)
                                }
                            }
                        }

                        // 末尾为悬浮定位按钮留出滚动余量，最后一条目录也能滚到按钮上方。
                        Color.clear
                            .frame(height: 72)
                            .allowsHitTesting(false)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                    // 倒序时从新顺序的第一行开始，避免 List 在原地移动多级变高行时短暂重叠。
                    .id(isReversed)
                    .listStyle(.plain)
                    // 空诊断头或 List 的默认最小行高不应在搜索框下制造一行留白；行自身的 minHeight 负责触控高度。
                    .environment(\.defaultMinListRowHeight, 0)
                    .compatScrollContentBackgroundHidden()
                    .background(palette.paper)
                    .compatScrollDismissesKeyboardInteractively()
                    .overlay(alignment: .bottomTrailing) {
                        if showsLocateButton {
                            Button {
                                locateCurrent(proxy, animated: true)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "scope")
                                        .font(.system(size: 12, weight: .medium))
                                    Text("当前章")
                                        .font(.footnote.weight(.medium))
                                }
                                .foregroundStyle(palette.brandGreen)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 32)
                                .background(palette.fabFill, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.brandGreenBorder, lineWidth: 0.75))
                                .shadow(color: Color.black.opacity(palette.isDark ? 0.20 : 0.06), radius: 4, y: 1.5)
                                .padding(.vertical, 6)
                                .padding(.horizontal, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("定位当前章")
                            .padding(.trailing, 8)
                            .padding(.bottom, 6)
                            .transition(.opacity)
                        }
                    }
                    .onAppear {
                        guard !didLocateOnOpen else { return }
                        didLocateOnOpen = true
                        locateCurrent(proxy, animated: false)
                    }
                }
            }
        }
        .background(palette.paper.ignoresSafeArea())
    }

    private var filterHeader: some View {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text(summaryText)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(palette.tocSecondaryInk)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    isReversed.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 11, weight: .semibold))
                        Text(isReversed ? "倒序" : "正序")
                            .font(.footnote.weight(.medium))
                    }
                    .foregroundStyle(palette.tocChapterInk)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 34)
                    .background(palette.chipFill, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isReversed ? "切换为正序" : "切换为倒序")

                if hasGroups && trimmed.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            expanded = allGroupsExpanded ? [] : groupIndices
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                            Text(allGroupsExpanded ? "折叠" : "展开")
                                .font(.footnote.weight(.medium))
                        }
                        .foregroundStyle(palette.tocChapterInk)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 34)
                        .background(palette.chipFill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(allGroupsExpanded ? "全部折叠" : "全部展开")
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14))
                    .foregroundStyle(palette.tocSecondaryInk)
                TextField("筛选章节或卷名…", text: $query)
                    .font(.subheadline)
                    .foregroundStyle(palette.tocChapterInk)
                    .textInputAutocapitalization(.never)
                    .compatAutocorrectionDisabled()
                    .accessibilityIdentifier("toc-search-field")
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(palette.tocSecondaryInk)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除筛选")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 38)
            .background(palette.searchFill, in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 9)
        .background(palette.paper)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.tocSeparator).frame(height: 0.5)
        }
    }

    private func locateCurrent(_ proxy: ScrollViewProxy, animated: Bool) {
        if !query.isEmpty { query = "" }
        if let currentEntryIndex {
            expanded.formUnion(TOCOutline.ancestors(of: currentEntryIndex, levels: levels))
        }
        guard let target = currentScrollID else { return }
        scrollToCurrent(proxy, target: target, animated: animated)
    }

    /// List 在展开分组后的首轮布局里还没有当前行；下一轮再对齐一次，避免首次打开或搜索后定位失效。
    private func scrollToCurrent(_ proxy: ScrollViewProxy, target: AnyHashable, animated: Bool) {
        let apply = {
            if animated {
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(target, anchor: .center)
                }
            } else {
                proxy.scrollTo(target, anchor: .center)
            }
        }
        DispatchQueue.main.async {
            apply()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: apply)
        }
    }

}

/// 阅读器统一纸面抽屉：微信读书式左侧全高滑出面板；顶部显示书名与关闭按钮，
/// 下方全宽绿下划线标签条整合目录、书签、摘录与插图，右侧露出压暗正文区供点按收起。
struct ReaderUnifiedDrawer<Contents: View, Bookmarks: View, Annotations: View, Images: View>: View {
    var bookTitle: String = ""
    let tabs: [ReaderTOCTab]
    @Binding var selection: ReaderTOCTab
    var tabCounts: [ReaderTOCTab: Int] = [:]
    let palette: ReaderPaperPalette
    let onClose: () -> Void
    @ViewBuilder var contents: () -> Contents
    @ViewBuilder var bookmarks: () -> Bookmarks
    @ViewBuilder var annotations: () -> Annotations
    @ViewBuilder var images: () -> Images

    private var activeTab: ReaderTOCTab {
        tabs.contains(selection) ? selection : (tabs.first ?? .contents)
    }

    private var headerTitle: String {
        let trimmed = bookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? activeTab.navigationTitle : trimmed
    }

    var body: some View {
        CompatNavigationStack {
            VStack(spacing: 0) {
                tabBar
                Group {
                    switch activeTab {
                    case .contents:
                        contents()
                    case .bookmarks:
                        bookmarks()
                    case .annotations:
                        annotations()
                    case .images:
                        images()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(palette.paper.ignoresSafeArea())
            .navigationTitle(activeTab.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .compatNavigationBarPaperBackground(palette.paper)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(headerTitle)
                        .font(.headline)
                        .foregroundStyle(palette.tocTitleInk)
                        .lineLimit(1)
                }
                ToolbarItem(placement: .compatTopBarTrailing) {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.tocChapterInk)
                            .frame(width: 30, height: 30)
                            .background(palette.chipFill, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭")
                }
            }
        }
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .keyboardClose(onClose)
        .onAppear {
            if !tabs.contains(selection), let first = tabs.first {
                selection = first
            }
        }
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(tabs) { tab in
                let isSelected = activeTab == tab
                let count = tabCounts[tab] ?? 0
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { selection = tab }
                } label: {
                    HStack(spacing: 4) {
                        Text(tab.tabTitle)
                            .font(.callout.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? palette.tocTitleInk : palette.tocChapterInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        if count > 0 && tab != .contents {
                            Text("\(count)")
                                .font(.footnote.weight(.medium).monospacedDigit())
                                .foregroundStyle(isSelected ? palette.brandGreen : palette.tocSecondaryInk)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                    .overlay(alignment: .bottom) {
                        if isSelected {
                            Capsule()
                                .fill(palette.brandGreen)
                                .frame(width: 24, height: 3)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.tabTitle)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 8)
        .background(palette.paper)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.tocSeparator).frame(height: 0.5)
        }
    }
}

extension View {
    /// 以微信读书式左侧全高滑出抽屉呈现目录/书签/摘录/插图，保留右侧压暗正文区供点按收起。
    func readerSideDrawer<DrawerContent: View>(
        isPresented: Binding<Bool>,
        isDark: Bool,
        @ViewBuilder content: @escaping () -> DrawerContent
    ) -> some View {
        modifier(ReaderSideDrawerModifier(isPresented: isPresented, isDark: isDark, drawerContent: content))
    }
}

/// 通过透明全屏层承载左侧全高抽屉，完整保留外层全部 `@EnvironmentObject` 与 SwiftUI 环境值，
/// 同时允许内部继续弹出全屏插图查看器、删除确认框与系统提示。
private struct ReaderSideDrawerModifier<DrawerContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    let isDark: Bool
    let drawerContent: () -> DrawerContent

    @State private var coverPresented = false
    @State private var drawerVisible = false
    @State private var dragOffset: CGFloat = 0
    @State private var dismissWorkItem: DispatchWorkItem?

    func body(content: Content) -> some View {
        content
            .onValueChange(of: isPresented, initial: true) { _, presented in
                if presented {
                    openDrawer()
                } else if coverPresented {
                    closeDrawer()
                }
            }
            .fullScreenCover(isPresented: $coverPresented) {
                GeometryReader { proxy in
                    let totalWidth = proxy.size.width
                    let drawerWidth = totalWidth >= 600
                        ? min(round(totalWidth * 0.46), 420)
                        : min(round(totalWidth * 0.85), 390)
                    let baseOffset = drawerVisible ? 0 : -drawerWidth
                    let clampedDrag = min(0, dragOffset)
                    ZStack(alignment: .leading) {
                        Color.black
                            .opacity(drawerVisible ? (isDark ? 0.50 : 0.34) : 0)
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture { requestClose() }
                            .gesture(
                                DragGesture(minimumDistance: 16)
                                    .onChanged { value in
                                        guard value.translation.width < 0,
                                              abs(value.translation.width) > abs(value.translation.height) else { return }
                                        dragOffset = value.translation.width
                                    }
                                    .onEnded { value in
                                        let shouldClose = value.translation.width < -60 || value.predictedEndTranslation.width < -140
                                        if shouldClose {
                                            requestClose()
                                        } else {
                                            withAnimation(.easeOut(duration: 0.16)) { dragOffset = 0 }
                                        }
                                    }
                            )
                            .accessibilityLabel("关闭目录")
                            .accessibilityAddTraits(.isButton)

                        drawerContent()
                            .frame(width: drawerWidth)
                            .frame(maxHeight: .infinity)
                            .overlay(alignment: .trailing) {
                                Rectangle()
                                    .fill(isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.08))
                                    .frame(width: 0.5)
                                    .ignoresSafeArea()
                            }
                            .shadow(color: Color.black.opacity(isDark ? 0.42 : 0.18), radius: 16, x: 4, y: 0)
                            .offset(x: baseOffset + clampedDrag)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .background(ReaderTransparentCoverBackground())
                    .accessibilityAddTraits(.isModal)
                }
                .compatPresentationBackground(.clear)
                .onAppear {
                    dragOffset = 0
                    withAnimation(.easeOut(duration: 0.24)) {
                        drawerVisible = true
                    }
                }
            }
    }

    private func openDrawer() {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        dragOffset = 0
        if !coverPresented {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                coverPresented = true
            }
        } else if !drawerVisible {
            withAnimation(.easeOut(duration: 0.24)) {
                drawerVisible = true
            }
        }
    }

    private func requestClose() {
        if isPresented {
            isPresented = false
        } else {
            closeDrawer()
        }
    }

    private func closeDrawer() {
        dismissWorkItem?.cancel()
        withAnimation(.easeIn(duration: 0.18)) {
            drawerVisible = false
            dragOffset = 0
        }
        let item = DispatchWorkItem {
            guard !isPresented else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                coverPresented = false
            }
        }
        dismissWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.19, execute: item)
    }
}

/// iOS 15–16.3 下清理 `fullScreenCover` 宿主视图的不透明背景；iOS 16.4+ 同时配合 `.presentationBackground(.clear)`。
private struct ReaderTransparentCoverBackground: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = TransparentHostProbeView()
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        (uiView as? TransparentHostProbeView)?.clearAncestors()
    }

    private final class TransparentHostProbeView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            clearAncestors()
        }

        func clearAncestors() {
            var cursor: UIView? = superview
            var depth = 0
            while let current = cursor, depth < 4 {
                current.backgroundColor = .clear
                cursor = current.superview
                depth += 1
            }
        }
    }
}

/// 两种分页引擎共用的阅读设置面板：草稿样式由调用方持有，点击「应用」时回传到当前引擎。
/// 面板本身不访问任何排版模型，只负责展示与草稿编辑；主题、亮度与背景仍然即时生效。
struct ReaderStyleSheet: View {
    @EnvironmentObject private var settings: ReaderSettings
    @Environment(\.colorScheme) private var systemColorScheme
    @AppStorage(SettingsKey.appPaperStyle) private var appPaperStyleRaw = AppPaperStyle.gray.rawValue
    @AppStorage(SettingsKey.appDarkOLED) private var appDarkOLED = false
    @Binding var draftStyle: EPUBReaderStyle
    /// 当前已生效的排版样式；传入后可在实时预览栏提示草稿是否有待应用修改。
    var appliedStyle: EPUBReaderStyle? = nil
    /// 当前引擎能否立即重排：排版进行中禁用「应用」，避免并发触发两套布局。
    let canApply: Bool
    let onApply: () -> Void
    let onClose: () -> Void
    /// 删除自定义字体后，若当前样式仍引用它则回退到书籍默认字体。
    let onDeletedFont: (String) -> Void
    let onMarkIssue: () -> Void
    var online = false
    var hasLocalMetrics = false
    var supportsTextMode = false
    var supportsNativePageTurn = false
    var supportsReadiumPageTurn = false
    @State private var screenBrightness: Double = Double(UIScreen.main.brightness)
    @AppStorage(SettingsKey.readerTapZoneMode) private var tapZoneModeRaw = ReaderTapZoneMode.standard.rawValue
    @AppStorage(SettingsKey.readerFooterShowsBattery) private var footerShowsBattery = true
    @AppStorage(SettingsKey.readerFooterShowsTime) private var footerShowsTime = true
    @AppStorage(SettingsKey.readerFooterShowsProgress) private var footerShowsProgress = true

    private var effectiveColorScheme: ColorScheme {
        settings.appearance.preferredColorScheme ?? systemColorScheme
    }

    private var effectiveIsDark: Bool {
        effectiveColorScheme == .dark
    }

    private var currentTapZoneMode: ReaderTapZoneMode {
        ReaderTapZoneMode(rawValue: tapZoneModeRaw) ?? .standard
    }

    private var currentWritingDirection: EPUBWritingDirectionOption {
        draftStyle.writingDirection ?? .bookDefault
    }

    private var currentTextAlignment: EPUBTextAlignmentOption {
        draftStyle.textAlignment ?? .bookDefault
    }

    private var currentFirstLineIndent: Int {
        Int(draftStyle.firstLineIndentEm ?? -1)
    }

    private var firstLineIndentLabel: String {
        switch currentFirstLineIndent {
        case ..<0: "沿用书籍"
        case 0: "无"
        default: "\(currentFirstLineIndent) 字宽"
        }
    }

    private var marginSummary: String {
        "\(Int(draftStyle.topMargin)) · \(Int(draftStyle.bottomMargin)) · \(Int(draftStyle.leftMargin)) · \(Int(draftStyle.rightMargin))"
    }

    var body: some View {
        CompatNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    themeCard
                    ReaderBookStyleScopeSection {
                        draftStyle = settings.defaults.data(forKey: settings.styleStorageKey).flatMap { try? JSONDecoder().decode(EPUBReaderStyle.self, from: $0) } ?? EPUBReaderStyle()
                        draftStyle.fontSize = CGFloat(settings.fontSize)
                    }
                    typographyCard
                    paragraphAndMarginCard
                    paginationCard
                    ReaderExtraSettings(online: online, localMetrics: hasLocalMetrics, supportsTextMode: supportsTextMode)
                    ReaderIssueMarkSection { onMarkIssue() }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 28)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .background(NoveliaStyle.paper.ignoresSafeArea())
            .compatNavigationBarPaperBackground(NoveliaStyle.paper)
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 按钮放导航栏，避免 sheet 底部再铺一条与表单不同色的操作条。
                ToolbarItem(placement: .compatTopBarLeading) {
                    Button("关闭") { onClose() }
                }
                ToolbarItem(placement: .compatTopBarTrailing) {
                    Button("应用") { onApply() }
                        .font(.body.weight(.semibold))
                        .disabled(!canApply)
                }
            }
        }
        .id("\(appPaperStyleRaw)-\(appDarkOLED)")
        .preferredColorScheme(settings.appearance.preferredColorScheme)
        .compatPresentationDetents(.medium, .large)
        .compatPresentationDragIndicatorVisible()
        // 不透明纸色底：半透明 sheet 在滚动时要持续重算背后内容的模糊，容易掉帧。
        .compatPresentationBackground(NoveliaStyle.paper)
    }

    private var themeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            MeCardSection(title: "主题与背景") {
                ReaderBrightnessRow(screenBrightness: $screenBrightness)
                MeRowDivider()
                HStack(spacing: 10) {
                    ForEach(ReaderAppearance.allCases) { option in
                        ReaderThemeSwatch(option: option,
                                          isSelected: settings.appearanceRaw == option.rawValue) {
                            NoveliaHaptics.selection()
                            settings.appearanceRaw = option.rawValue
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                MeRowDivider()
                NavigationLink {
                    ReaderBackgroundSettingsView()
                } label: {
                    MeNavigationRow(
                        title: "阅读背景",
                        subtitle: "自定义浅色／深色底色或背景图片",
                        systemImage: "paintbrush",
                        iconTint: .teal
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("阅读背景")
            }
            MeSectionFooter(text: "亮度、主题与背景即时生效；字体、字号和排版调整点击“应用”后保存。")
        }
    }

    private var typographyCard: some View {
        MeCardSection(title: "字体与字号") {
            ReaderDraftTypographyPreview(
                draftStyle: draftStyle,
                appliedStyle: appliedStyle,
                isDark: effectiveIsDark,
                effectiveColorScheme: effectiveColorScheme
            )
            .padding(12)

            MeRowDivider()

            HStack(spacing: 12) {
                MeIconBadge(systemImage: "textformat.size", tint: NoveliaStyle.brandGreen)
                Text("字号")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(NoveliaStyle.ink)
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    Button {
                        NoveliaHaptics.selection()
                        draftStyle.fontSize = max(12, draftStyle.fontSize - 1)
                    } label: {
                        Text("A−")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(draftStyle.fontSize <= 12 ? NoveliaStyle.muted.opacity(0.45) : NoveliaStyle.ink)
                            .frame(minWidth: 44, minHeight: 34)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(draftStyle.fontSize <= 12)
                    .accessibilityLabel("缩小字号")

                    Text("\(Int(draftStyle.fontSize)) pt")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(NoveliaStyle.brandGreen)
                        .frame(minWidth: 48)
                        .padding(.vertical, 6)
                        .background(NoveliaStyle.brandGreen.opacity(0.12), in: Capsule())
                        .accessibilityLabel("字号 \(Int(draftStyle.fontSize)) 点")

                    Button {
                        NoveliaHaptics.selection()
                        draftStyle.fontSize = min(36, draftStyle.fontSize + 1)
                    } label: {
                        Text("A+")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(draftStyle.fontSize >= 36 ? NoveliaStyle.muted.opacity(0.45) : NoveliaStyle.ink)
                            .frame(minWidth: 44, minHeight: 34)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(draftStyle.fontSize >= 36)
                    .accessibilityLabel("放大字号")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            MeRowDivider()

            NavigationLink {
                EPUBFontPicker(selection: $draftStyle.fontFamily) { deletedFamily in
                    onDeletedFont(deletedFamily)
                }
            } label: {
                MeNavigationRow(
                    title: "字体选择",
                    value: draftStyle.fontFamily ?? "书籍默认",
                    valueHighlighted: draftStyle.fontFamily != nil,
                    systemImage: "character",
                    iconTint: .indigo
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("字体选择")
        }
    }

    private var paragraphAndMarginCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            MeCardSection(title: "段落与边距") {
                ReaderSettingMenuRow(
                    title: "对齐方式",
                    valueText: currentTextAlignment.title,
                    valueHighlighted: currentTextAlignment != .bookDefault,
                    systemImage: "text.alignleft",
                    iconTint: .blue
                ) {
                    Picker("对齐方式", selection: Binding(
                        get: { currentTextAlignment },
                        set: { draftStyle.textAlignment = $0 == .bookDefault ? nil : $0 }
                    )) {
                        ForEach(EPUBTextAlignmentOption.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                }

                MeRowDivider()

                ReaderSettingMenuRow(
                    title: "首行缩进",
                    valueText: firstLineIndentLabel,
                    valueHighlighted: currentFirstLineIndent >= 0,
                    systemImage: "increase.indent",
                    iconTint: .indigo
                ) {
                    Picker("首行缩进", selection: Binding(
                        get: { currentFirstLineIndent },
                        set: { draftStyle.firstLineIndentEm = $0 < 0 ? nil : CGFloat($0) }
                    )) {
                        Text("沿用书籍").tag(-1)
                        Text("无").tag(0)
                        ForEach(1...4, id: \.self) { value in
                            Text("\(value) 字宽").tag(value)
                        }
                    }
                }

                MeRowDivider()

                VStack(spacing: 10) {
                    ReaderSettingSliderRow(label: "字间距", icon: "character.textbox", value: Binding(
                        get: { draftStyle.letterSpacing ?? 0 },
                        set: { draftStyle.letterSpacing = $0 > 0.05 ? $0 : nil }
                    ), range: 0...4)
                    ReaderSettingSliderRow(label: "行间距", icon: "arrow.up.and.down.text.horizontal", value: $draftStyle.lineSpacing, range: 0...24)
                    ReaderSettingSliderRow(label: "段落间距", icon: "rectangle.split.1x2", value: $draftStyle.paragraphSpacing, range: 0...40)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                MeRowDivider()

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("页面边距")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(NoveliaStyle.muted)
                        Spacer()
                        Text(marginSummary)
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(NoveliaStyle.muted)
                    }
                    ReaderSettingSliderRow(label: "上", icon: "arrow.up.to.line", value: $draftStyle.topMargin, range: 0...120)
                    ReaderSettingSliderRow(label: "下", icon: "arrow.down.to.line", value: $draftStyle.bottomMargin, range: 0...120)
                    ReaderSettingSliderRow(label: "左", icon: "arrow.left.to.line", value: $draftStyle.leftMargin, range: 0...80)
                    ReaderSettingSliderRow(label: "右", icon: "arrow.right.to.line", value: $draftStyle.rightMargin, range: 0...80)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                MeRowDivider()

                Button {
                    NoveliaHaptics.light()
                    draftStyle = EPUBReaderStyle()
                } label: {
                    HStack(spacing: 12) {
                        MeIconBadge(systemImage: "arrow.counterclockwise", tint: NoveliaStyle.muted)
                        Text("恢复默认样式")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(NoveliaStyle.ink)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            MeSectionFooter(text: "字体、字号、段落与边距点击右上角“应用”后重新分页并按当前章比例恢复位置；保持默认则沿用书籍原排版。")
        }
    }

    private var paginationCard: some View {
        MeCardSection(title: "分页") {
            if supportsNativePageTurn {
                ReaderSettingMenuRow(
                    title: "翻页动画",
                    subtitle: "即时生效，仅用于原生分页",
                    valueText: settings.nativePageCurlEnabled ? "仿真翻页" : "跟手平移",
                    valueHighlighted: settings.nativePageCurlEnabled,
                    systemImage: "doc.on.doc",
                    iconTint: NoveliaStyle.brandGreen,
                    accessibilityID: "reader-native-page-turn"
                ) {
                    Picker("翻页动画", selection: $settings.nativePageCurlEnabled) {
                        Text("跟手平移").tag(false)
                        Text("仿真翻页").tag(true)
                    }
                }
                MeRowDivider()
                ReaderSettingMenuRow(
                    title: "排版方向",
                    subtitle: "「跟随书籍」按原版式选择横竖排，点击“应用”生效；不支持竖排的章节自动回退横排",
                    valueText: currentWritingDirection.title,
                    valueHighlighted: currentWritingDirection != .bookDefault,
                    systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                    iconTint: .purple,
                    accessibilityID: "reader-writing-direction"
                ) {
                    Picker("排版方向", selection: Binding(
                        get: { currentWritingDirection },
                        set: { draftStyle.writingDirection = $0 == .bookDefault ? nil : $0 }
                    )) {
                        ForEach(EPUBWritingDirectionOption.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                }
                if currentWritingDirection != .horizontal {
                    MeRowDivider()
                    ReaderSettingToggleRow(
                        title: "竖排标点与排版优化",
                        subtitle: "仅竖排生效：弯引号转「」『』、叙述缩进一格、对话顶格、两位数字与双标点纵中横；不改原书与进度",
                        systemImage: "textformat.abc.dottedunderline",
                        iconTint: .orange,
                        isOn: Binding(
                            get: { draftStyle.isVerticalTypographyOptimizationEnabled },
                            set: { draftStyle.verticalTypographyOptimization = $0 ? true : nil }
                        ),
                        accessibilityID: "reader-vertical-typography-optimization"
                    )
                }
                MeRowDivider()
            } else if supportsReadiumPageTurn {
                ReaderSettingMenuRow(
                    title: "翻页动画",
                    subtitle: "即时生效；朗读会话期间保持实时滑动",
                    valueText: settings.readiumPageCurlEnabled ? "仿真翻页" : "跟手平移",
                    valueHighlighted: settings.readiumPageCurlEnabled,
                    systemImage: "doc.on.doc",
                    iconTint: NoveliaStyle.brandGreen,
                    accessibilityID: "reader-readium-page-turn"
                ) {
                    Picker("翻页动画", selection: $settings.readiumPageCurlEnabled) {
                        Text("跟手平移").tag(false)
                        Text("仿真翻页").tag(true)
                    }
                }
                MeRowDivider()
            } else {
                // 仅 Readium 引擎且当前书不可用时提示（竖排书被 Readium 强制滚动，仿真翻页无法准备）。
                HStack(spacing: 12) {
                    MeIconBadge(systemImage: "info.circle", tint: NoveliaStyle.muted)
                    Text("本书为竖排排版，仿真翻页不可用，始终使用跟手平移。")
                        .font(NoveliaStyle.fontCaption)
                        .foregroundStyle(NoveliaStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .accessibilityIdentifier("reader-readium-page-turn-unavailable")
                MeRowDivider()
            }

            ReaderSettingToggleRow(
                title: "双页模式",
                subtitle: "横屏或 iPad 上每次并排显示两页，点击“应用”生效；章末不足两页保留空白页",
                systemImage: "book.pages",
                iconTint: .blue,
                isOn: Binding(get: { draftStyle.doublePage == true }, set: { draftStyle.doublePage = $0 })
            )

            MeRowDivider()

            ReaderSettingMenuRow(
                title: "点击翻页热区",
                valueText: currentTapZoneMode.title,
                valueHighlighted: currentTapZoneMode != .standard,
                systemImage: "hand.tap",
                iconTint: .teal
            ) {
                Picker("点击翻页热区", selection: $tapZoneModeRaw) {
                    ForEach(ReaderTapZoneMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
            }

            MeRowDivider()

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    MeIconBadge(systemImage: "menubar.dock.rectangle", tint: NoveliaStyle.muted)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("沉浸底栏显示")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(NoveliaStyle.ink)
                        Text("隐藏顶栏时在页底保留的状态信息")
                            .font(NoveliaStyle.fontCaption)
                            .foregroundStyle(NoveliaStyle.muted)
                    }
                    Spacer()
                }
                HStack(spacing: 8) {
                    ReaderFooterChipToggle(
                        title: "电量",
                        systemImage: "battery.75",
                        accessibilityLabel: "隐藏顶栏时显示电量",
                        isOn: $footerShowsBattery
                    )
                    ReaderFooterChipToggle(
                        title: "时间",
                        systemImage: "clock",
                        accessibilityLabel: "隐藏顶栏时显示时间",
                        isOn: $footerShowsTime
                    )
                    ReaderFooterChipToggle(
                        title: "阅读进度",
                        systemImage: "percent",
                        accessibilityLabel: "隐藏顶栏时显示阅读百分比",
                        isOn: $footerShowsProgress
                    )
                }
                .padding(.leading, 40)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }
}

/// 亮度调节行：分页与滚动阅读设置共用，保持在「主题与背景」卡片顶部。
private struct ReaderBrightnessRow: View {
    @Binding var screenBrightness: Double

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sun.min")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(NoveliaStyle.muted)
                .accessibilityHidden(true)
            Slider(value: $screenBrightness, in: 0.05...1.0)
                .tint(NoveliaStyle.brandGreen)
                .onValueChange(of: screenBrightness) { _, value in
                    UIScreen.main.brightness = CGFloat(value)
                }
                .accessibilityLabel("屏幕亮度")
                .accessibilityValue("\(Int((screenBrightness * 100).rounded()))%")
            Image(systemName: "sun.max.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(NoveliaStyle.muted)
                .accessibilityHidden(true)
            Text("\(Int((screenBrightness * 100).rounded()))%")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(NoveliaStyle.muted)
                .frame(minWidth: 38)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.05), in: Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

/// 开关行：`subtitle` 独立放在 `Toggle` 外下方，确保 `app.switches[title]` 精确匹配标题且右侧坐标能命中开关滑块。
struct ReaderSettingToggleRow: View {
    let title: String
    var subtitle: String? = nil
    let systemImage: String
    let iconTint: Color
    @Binding var isOn: Bool
    var accessibilityID: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                MeIconBadge(systemImage: systemImage, tint: iconTint)
                if let accessibilityID {
                    Toggle(title, isOn: $isOn)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(NoveliaStyle.ink)
                        .tint(NoveliaStyle.brandGreen)
                        .accessibilityIdentifier(accessibilityID)
                } else {
                    Toggle(title, isOn: $isOn)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(NoveliaStyle.ink)
                        .tint(NoveliaStyle.brandGreen)
                }
            }
            if let subtitle {
                Text(subtitle)
                    .font(NoveliaStyle.fontCaption)
                    .foregroundStyle(NoveliaStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 40)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

private struct ReaderMenuPillLabel: View {
    let text: String
    var highlighted: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            Text(text)
                .font(.system(size: 13, weight: highlighted ? .semibold : .medium))
                .foregroundStyle(highlighted ? NoveliaStyle.brandGreen : NoveliaStyle.ink)
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(highlighted ? NoveliaStyle.brandGreen.opacity(0.85) : NoveliaStyle.muted.opacity(0.75))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            highlighted ? NoveliaStyle.brandGreen.opacity(0.12) : Color.primary.opacity(0.05),
            in: Capsule()
        )
        .contentShape(Capsule())
    }
}

/// 胶囊菜单选择器行：触发器无障碍标签含标题与当前值，避免与弹出菜单内的选项按钮同名冲突。
private struct ReaderSettingMenuRow<MenuContent: View>: View {
    let title: String
    var subtitle: String? = nil
    let valueText: String
    var valueHighlighted: Bool = false
    let systemImage: String
    let iconTint: Color
    var accessibilityID: String? = nil
    @ViewBuilder let menuContent: () -> MenuContent

    var body: some View {
        HStack(spacing: 12) {
            MeIconBadge(systemImage: systemImage, tint: iconTint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(NoveliaStyle.ink)
                if let subtitle {
                    Text(subtitle)
                        .font(NoveliaStyle.fontCaption)
                        .foregroundStyle(NoveliaStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            menuControl
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var menuControl: some View {
        let control = Menu {
            menuContent()
        } label: {
            ReaderMenuPillLabel(text: valueText, highlighted: valueHighlighted)
        }
        .accessibilityLabel("\(title)，\(valueText)")
        if let accessibilityID {
            control.accessibilityIdentifier(accessibilityID)
        } else {
            control
        }
    }
}

private struct ReaderSettingSliderRow: View {
    let label: String
    var icon: String? = nil
    @Binding var value: CGFloat
    let range: ClosedRange<CGFloat>

    var body: some View {
        HStack(spacing: 8) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(NoveliaStyle.muted)
                    .frame(width: 15)
                    .accessibilityHidden(true)
            }
            Text(label)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(NoveliaStyle.ink)
                .frame(width: icon == nil ? 58 : 56, alignment: .leading)
            Slider(value: $value, in: range, step: 1)
                .tint(NoveliaStyle.brandGreen)
                .accessibilityLabel(label)
                .accessibilityValue("\(Int(value))")
            Text("\(Int(value))")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(NoveliaStyle.ink)
                .frame(minWidth: 34)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.05), in: Capsule())
        }
    }
}

private struct ReaderFooterChipToggle: View {
    let title: String
    let systemImage: String
    let accessibilityLabel: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            NoveliaHaptics.selection()
            isOn.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: isOn ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isOn ? NoveliaStyle.brandGreen : NoveliaStyle.muted)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(
                isOn ? NoveliaStyle.brandGreen.opacity(0.13) : Color.primary.opacity(0.05),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isOn ? NoveliaStyle.brandGreen.opacity(0.45) : Color.clear,
                        lineWidth: 1
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// 分页排版实时预览框：叠在真实阅读底色与背景图上，实时反映草稿字体、字号、间距与缩进。
private struct ReaderDraftTypographyPreview: View {
    @EnvironmentObject private var settings: ReaderSettings
    let draftStyle: EPUBReaderStyle
    let appliedStyle: EPUBReaderStyle?
    let isDark: Bool
    let effectiveColorScheme: ColorScheme

    private var hasPendingChanges: Bool {
        guard let appliedStyle else { return false }
        return draftStyle != appliedStyle
    }

    private var previewFont: Font {
        let size = min(max(draftStyle.fontSize, 12), 30)
        if let family = draftStyle.fontFamily {
            let fontName = UIFont.fontNames(forFamilyName: family).first ?? family
            return .custom(fontName, size: size)
        }
        return .system(size: size, weight: .regular, design: .serif)
    }

    private var previewIndent: String {
        String(repeating: "\u{3000}", count: max(0, Int(draftStyle.firstLineIndentEm ?? 2)))
    }

    private var summaryTags: [String] {
        var tags: [String] = []
        if (draftStyle.writingDirection ?? .bookDefault) == .verticalRTL {
            tags.append("竖排")
        }
        if draftStyle.doublePage == true {
            tags.append("双页")
        }
        if let alignment = draftStyle.textAlignment, alignment != .bookDefault {
            tags.append(alignment.title)
        }
        return tags
    }

    private var previewTextColor: Color {
        settings.appearance.primaryText(system: effectiveColorScheme)
    }

    var body: some View {
        let lineSpacing = max(0, draftStyle.lineSpacing > 0 ? draftStyle.lineSpacing : draftStyle.fontSize * 0.35)
        let paragraphSpacing = max(6, draftStyle.paragraphSpacing > 0 ? draftStyle.paragraphSpacing : 8)
        let letterSpacing = draftStyle.letterSpacing ?? 0
        let shape = RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium, style: .continuous)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("排版预览")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(previewTextColor.opacity(0.55))
                ForEach(summaryTags, id: \.self) { tag in
                    Text(tag)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(previewTextColor.opacity(0.70))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(previewTextColor.opacity(0.08), in: Capsule())
                }
                Spacer()
                if hasPendingChanges {
                    Text("待应用")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(NoveliaStyle.brandGreen)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(NoveliaStyle.brandGreen.opacity(0.14), in: Capsule())
                }
            }

            VStack(alignment: .leading, spacing: paragraphSpacing) {
                Text("\(previewIndent)晨光穿过长廊，纸页间散发着淡淡的墨香。")
                    .font(previewFont)
                    .compatTracking(letterSpacing)
                    .lineSpacing(lineSpacing)
                    .foregroundStyle(previewTextColor)
                    .lineLimit(2)
                Text("\(previewIndent)风声掠过屋檐，远处传来轻缓的翻书声。")
                    .font(previewFont)
                    .compatTracking(letterSpacing)
                    .lineSpacing(lineSpacing)
                    .foregroundStyle(previewTextColor)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            ReaderBackgroundView(dark: isDark, fallback: settings.appearance.background(system: effectiveColorScheme))
        )
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(NoveliaStyle.hairline, lineWidth: 0.75)
        )
    }
}

/// 进度百分比文本：底栏位置与拖动预览共用，统一取整与夹取写法。
enum FractionText {
    static func percent(_ fraction: Double) -> String {
        let clamped = min(max(fraction, 0), 1)
        return "\(Int((clamped * 100).rounded()))%"
    }
}

/// 阅读主题色块：用该主题真实的背景与正文色做预览，点按即时切换。
/// 「跟随系统」用浅深对角渐变表示会随系统变化。
private struct ReaderThemeSwatch: View {
    let option: ReaderAppearance
    let isSelected: Bool
    let action: () -> Void

    private var previewScheme: ColorScheme {
        option.preferredColorScheme ?? .light
    }

    private var previewBackground: AnyShapeStyle {
        if option == .system {
            return AnyShapeStyle(LinearGradient(
                colors: [option.background(system: .light), option.background(system: .dark)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ))
        }
        return AnyShapeStyle(option.background(system: previewScheme))
    }

    private var previewText: Color {
        option.primaryText(system: option == .system ? .light : previewScheme)
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium, style: .continuous)
                        .fill(previewBackground)
                    VStack(spacing: 4) {
                        Text("Aa")
                            .font(.system(size: 17, weight: .semibold, design: .serif))
                            .foregroundStyle(previewText)
                        VStack(spacing: 2.5) {
                            Capsule()
                                .fill(previewText.opacity(0.24))
                                .frame(width: 28, height: 2)
                            Capsule()
                                .fill(previewText.opacity(0.16))
                                .frame(width: 18, height: 2)
                        }
                    }
                }
                .frame(height: 50)
                .overlay {
                    RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium, style: .continuous)
                        .strokeBorder(isSelected ? NoveliaStyle.brandGreen : NoveliaStyle.hairline,
                                      lineWidth: isSelected ? 2 : 1)
                }
                .overlay(alignment: .topTrailing) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.white, NoveliaStyle.brandGreen)
                            .padding(4)
                    }
                }
                Text(option.title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? NoveliaStyle.brandGreen : NoveliaStyle.muted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 两种分页引擎和滚动阅读共用操作名称；页移动仍由各阅读器原有方法执行。
func readerKeyboardActions(search: @escaping () -> Void, contents: @escaping () -> Void,
                           settings: @escaping () -> Void, close: @escaping () -> Void) -> [PageKeyAction] {
    [.command("f", "书内搜索", action: search), .command("t", "章节目录", action: contents),
     .command(",", "阅读设置", action: settings)] + PageKeyAction.close(close)
}

/// 阅读器进阶快捷键（书签、摘录、朗读、切章、字号调节），排在翻页与基础快捷键之后。
func readerExtendedKeyboardActions(
    bookmarks: (() -> Void)? = nil,
    annotations: (() -> Void)? = nil,
    speech: (() -> Void)? = nil,
    previousChapter: (() -> Void)? = nil,
    nextChapter: (() -> Void)? = nil,
    decreaseFontSize: (() -> Void)? = nil,
    increaseFontSize: (() -> Void)? = nil
) -> [PageKeyAction] {
    var actions: [PageKeyAction] = []
    if let bookmarks { actions.append(.command("b", "书签", action: bookmarks)) }
    if let annotations { actions.append(.command("i", "摘录与笔记", action: annotations)) }
    if let speech { actions.append(.command("l", "朗读", action: speech)) }
    if let previousChapter { actions.append(.command("[", "上一章", action: previousChapter)) }
    if let nextChapter { actions.append(.command("]", "下一章", action: nextChapter)) }
    if let decreaseFontSize { actions.append(.command("-", "缩小字号", action: decreaseFontSize)) }
    if let increaseFontSize { actions.append(.command("=", "增大字号", action: increaseFontSize)) }
    return actions
}

/// 滚动模式菜单内的即时样式操作也可从键盘打开；复用同一 ReaderSettings，不创建第二套偏好。
struct ScrollReaderKeyboardSettings: View {
    var online = false
    @EnvironmentObject private var settings: ReaderSettings
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.appPaperStyle) private var appPaperStyleRaw = AppPaperStyle.gray.rawValue
    @AppStorage(SettingsKey.appDarkOLED) private var appDarkOLED = false
    @State private var screenBrightness: Double = Double(UIScreen.main.brightness)

    var body: some View {
        CompatNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    MeCardSection(title: "主题与背景") {
                        ReaderBrightnessRow(screenBrightness: $screenBrightness)
                        MeRowDivider()
                        HStack(spacing: 10) {
                            ForEach(ReaderAppearance.allCases) { option in
                                ReaderThemeSwatch(option: option,
                                                  isSelected: settings.appearanceRaw == option.rawValue) {
                                    NoveliaHaptics.selection()
                                    settings.appearanceRaw = option.rawValue
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        MeRowDivider()
                        NavigationLink {
                            ReaderBackgroundSettingsView()
                        } label: {
                            MeNavigationRow(
                                title: "阅读背景",
                                subtitle: "自定义浅色／深色底色或背景图片",
                                systemImage: "paintbrush",
                                iconTint: .teal
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("阅读背景")
                    }

                    MeCardSection(title: "文字大小") {
                        VStack(spacing: 10) {
                            HStack(spacing: 12) {
                                Button {
                                    NoveliaHaptics.selection()
                                    settings.fontSize = max(ReaderSettings.fontRange.lowerBound, settings.fontSize - 1)
                                } label: {
                                    Text("A−")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(settings.fontSize <= ReaderSettings.fontRange.lowerBound ? NoveliaStyle.muted.opacity(0.45) : NoveliaStyle.ink)
                                        .frame(minWidth: 52, minHeight: 38)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .disabled(settings.fontSize <= ReaderSettings.fontRange.lowerBound)
                                .accessibilityLabel("缩小字号")
                                .hoverEffect(.highlight)

                                Spacer()

                                Text("字号 \(Int(settings.fontSize))")
                                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(NoveliaStyle.brandGreen)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 6)
                                    .background(NoveliaStyle.brandGreen.opacity(0.12), in: Capsule())
                                    .accessibilityIdentifier("scroll-reader-font-size")

                                Spacer()

                                Button {
                                    NoveliaHaptics.selection()
                                    settings.fontSize = min(ReaderSettings.fontRange.upperBound, settings.fontSize + 1)
                                } label: {
                                    Text("A+")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(settings.fontSize >= ReaderSettings.fontRange.upperBound ? NoveliaStyle.muted.opacity(0.45) : NoveliaStyle.ink)
                                        .frame(minWidth: 52, minHeight: 38)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .disabled(settings.fontSize >= ReaderSettings.fontRange.upperBound)
                                .accessibilityLabel("增大字号")
                                .hoverEffect(.highlight)
                            }
                            Slider(value: $settings.fontSize, in: ReaderSettings.fontRange, step: 1)
                                .tint(NoveliaStyle.brandGreen)
                                .accessibilityLabel("正文字号")
                                .accessibilityValue("\(Int(settings.fontSize)) 点")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }

                    ReaderBookStyleScopeSection()

                    ReaderExtraSettings(online: online, localMetrics: !online)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 28)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .background(NoveliaStyle.paper.ignoresSafeArea())
            .compatNavigationBarPaperBackground(NoveliaStyle.paper)
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .compatTopBarTrailing) { Button("完成") { dismiss() } } }
        }
        .id("\(appPaperStyleRaw)-\(appDarkOLED)")
        .preferredColorScheme(settings.appearance.preferredColorScheme)
        .compatPresentationDetents(.medium, .large)
        .compatPresentationDragIndicatorVisible()
        .compatPresentationBackground(NoveliaStyle.paper)
        .keyboardDismissible()
    }
}

/// 全窗口阅读由展示层提供关闭动作；普通压栈阅读继续使用所在页面的 dismiss。
private struct ReaderCloseActionKey: EnvironmentKey { static let defaultValue: (() -> Void)? = nil }
extension EnvironmentValues {
    var readerCloseAction: (() -> Void)? {
        get { self[ReaderCloseActionKey.self] }
        set { self[ReaderCloseActionKey.self] = newValue }
    }
}

/// 复用阅读菜单，只有一条记录时保持原来的单步返回入口。
struct ReaderHistoryActions: View {
    let backCount: Int
    let canForward: Bool
    let travel: (ReadingJumpDirection) -> Void

    var body: some View {
        if backCount > 0 {
            Button { travel(.back) } label: {
                Label(backCount == 1 && !canForward ? "回到刚才阅读处" : "后退", systemImage: "arrow.uturn.backward")
            }
        }
        if canForward {
            Button { travel(.forward) } label: {
                Label("前进", systemImage: "arrow.forward")
            }
        }
        if backCount > 1 {
            Button { travel(.origin) } label: {
                Label("回到最初阅读处", systemImage: "arrow.uturn.backward.circle")
            }
        }
    }
}

/// 显示时间只控制快捷入口，超时仍能从阅读菜单返回。跳转标识让连续选章重新计时。
struct ReaderTOCReturnButton: View {
    @Binding var jumpID: UUID?
    let action: () -> Void

    var body: some View {
        if let jumpID {
            HStack(spacing: 0) {
                Button {
                    self.jumpID = nil
                    action()
                } label: {
                    Label("回到原位", systemImage: "arrow.uturn.backward")
                        .font(.subheadline.weight(.semibold))
                        .padding(.leading, 16).padding(.trailing, 10)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                Divider().frame(height: 15)
                Button { self.jumpID = nil } label: {
                    Image(systemName: "xmark").font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary).frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("收起返回提示")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.08), radius: 5, y: 2)
            .padding(.horizontal, 16).padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .task(id: jumpID) {
                do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
                if self.jumpID == jumpID { self.jumpID = nil }
            }
        }
    }
}


private extension ReaderShortcut {
    var title: String {
        switch self {
        case .contents: return "目录"
        case .bookmarks: return "书签"
        case .speech: return "朗读"
        case .settings: return "设置"
        case .autoRead: return "自动阅读"
        case .notes: return "摘录"
        case .question: return "书内问答"
        case .characters: return "人物关系"
        case .timeline: return "时间线"
        case .images: return "插图"
        }
    }
    var fullTitle: String {
        switch self {
        case .notes: return "摘录与笔记"
        case .images: return "插图画廊"
        case .timeline: return "章节摘要与时间线"
        case .characters: return "人物关系图谱"
        default: return title
        }
    }
    var icon: String {
        switch self {
        case .contents: return "list.bullet"
        case .bookmarks: return "bookmark"
        case .speech: return "speaker.wave.2"
        case .settings: return "slider.horizontal.3"
        case .autoRead: return "play.circle"
        case .notes: return "note.text"
        case .question: return "text.bubble"
        case .characters: return "person.2"
        case .timeline: return "clock.arrow.circlepath"
        case .images: return "photo.on.rectangle.angled"
        }
    }
}

private struct ReaderToolLabel: View {
    let title: String
    let icon: String
    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 19)).frame(height: 22)
            Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity, minHeight: 52)
        .contentShape(Rectangle())
    }
}

/// 在线作品直接沿用阅读器当前的详情快照，不为打开信息面板再次请求正文。
private struct ReaderOnlineNovelKey: EnvironmentKey { static let defaultValue: Novel? = nil }
extension EnvironmentValues {
    var readerOnlineNovel: Novel? {
        get { self[ReaderOnlineNovelKey.self] }
        set { self[ReaderOnlineNovelKey.self] = newValue }
    }
}

struct ReaderBookTitle<Badge: View>: View {
    let title: String
    let chapter: String
    @ViewBuilder var badge: Badge
    @Environment(\.readerOnlineNovel) private var novel
    @Environment(\.libraryReaderContext) private var library
    @State private var showingInfo = false

    var body: some View {
        Button { showingInfo = true } label: {
            VStack(spacing: 1) {
                HStack(spacing: 5) {
                    Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    badge
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                if !chapter.isEmpty {
                    Text(chapter).font(NoveliaStyle.fontMicro).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("书籍信息，\(title)")
        .accessibilityValue(chapter)
        .accessibilityIdentifier("reader-book-info")
        .compatSheet(isPresented: $showingInfo) {
            if let library {
                LibraryBookDetailView(book: library.book, readerChapter: chapter)
            } else {
                ReaderBookInfoSheet(title: title, chapter: chapter, novel: novel)
                    .compatPresentationDetents(.height(570), .large)
            }
        }
    }
}

private struct ReaderBookInfoSheet: View {
    let title: String
    let chapter: String
    let novel: Novel?
    @Environment(\.dismiss) private var dismiss
    @State private var expanded = false

    var body: some View {
        CompatNavigationStack {
            List {
                Section {
                    HStack(alignment: .center, spacing: 16) {
                        if let novel { BookCover(novel: novel, width: 82, height: 112) }
                        VStack(alignment: .leading, spacing: 7) {
                            Text(title).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                            if let novel {
                                if !novel.author.isEmpty { Text(novel.author).foregroundStyle(.secondary) }
                                Text("共 \(novel.chapters.count) 章").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }.padding(.vertical, 6)
                    if !chapter.isEmpty { CompatLabeledContent("当前章节", value: chapter) }
                }
                if let novel {
                    Section("内容简介") {
                        let summary = novel.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                        let canExpand = summary.count > 80 || summary.contains("\n")
                        Text(summary.isEmpty ? "暂无简介" : summary)
                            .lineSpacing(5).lineLimit(expanded || !canExpand ? nil : 5)
                        if canExpand {
                            Button(expanded ? "收起" : "展开全文") { expanded.toggle() }
                        }
                    }
                    Section {
                        NavigationLink { NovelDetailView(novel: novel) } label: {
                            Label("书籍主页", systemImage: "book.closed")
                        }
                        NavigationLink { OfflineChapterManagementView(novel: novel) } label: {
                            Label("离线章节", systemImage: "arrow.down.circle")
                        }
                    }
                }
            }
            .navigationTitle("书籍信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

struct ReaderSearchButton: View {
    var inNavigationBar = true
    let search: () -> Void
    var body: some View {
        Button(action: search) {
            // 系统导航栏自带点击边距，只有分页的自绘顶栏需要补齐点击区。
            let icon = Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium))
            if inNavigationBar { icon }
            else { icon.frame(width: 44, height: 44).contentShape(Rectangle()) }
        }
        .accessibilityLabel("书内搜索")
    }
}

private struct ReaderToolbarEditor: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.readerShortcuts) private var saved = ""
    @State private var draft = ReaderShortcut.defaults
    @State private var selected = 1
    private var adding: Bool { selected == draft.count }
    // 顶栏弹出的 sheet 在部分系统上会丢失阅读器的 accentColor。
    @AppStorage(SettingsKey.appThemeColor) private var theme = AppThemeColor.novelia.rawValue
    @AppStorage(SettingsKey.appThemeCustomHex) private var customHex = "559775"
    private var tint: Color { AppThemeColor.color(for: theme, customHex: customHex) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("取消") { dismiss() }.frame(minWidth: 44, minHeight: 44)
                Spacer()
                Text("自定义工具栏").font(.headline)
                Spacer()
                Button("完成") {
                    saved = draft.map(\.rawValue).joined(separator: ",")
                    dismiss()
                }.font(.headline).frame(minWidth: 44, minHeight: 44)
            }.padding(.horizontal, 16).padding(.top, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack { Text("底部快捷操作"); Spacer(); Text("\(draft.count) / 4") }
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        ForEach(0..<4, id: \.self) { index in
                            let tool = index < draft.count ? draft[index] : nil
                            Button { selected = index } label: {
                                ReaderToolLabel(title: tool?.title ?? "添加", icon: tool?.icon ?? "plus")
                                    .padding(.vertical, 6)
                                    .foregroundStyle(selected == index ? tint : Color.primary)
                                    .background(selected == index ? tint.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
                                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected == index ? tint : Color.clear, lineWidth: 1.5))
                            }
                            .accessibilityLabel(tool?.title ?? "添加")
                            .accessibilityIdentifier("reader-slot-\(index)")
                            .accessibilityAddTraits(selected == index ? .isSelected : [])
                        }
                    }.padding(5).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                    HStack(spacing: 8) {
                        moveButton("左移", "arrow.left", disabled: adding || selected == 0) {
                            draft.swapAt(selected, selected - 1); selected -= 1
                        }
                        moveButton("右移", "arrow.right", disabled: selected >= draft.count - 1) {
                            draft.swapAt(selected, selected + 1); selected += 1
                        }
                        moveButton("移除", "minus", disabled: draft.count == 3) {
                            draft.remove(at: selected); selected = min(selected, draft.count - 1)
                        }
                    }
                    Text(adding ? "添加到工具栏" : "将「\(draft[selected].title)」替换为")
                        .font(.subheadline).foregroundStyle(.secondary).padding(.top, 6)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                        ForEach(ReaderShortcut.allCases.filter { !draft.contains($0) }, id: \.self) { item in
                            Button {
                                if adding { draft.append(item) } else { draft[selected] = item }
                            } label: {
                                ReaderToolLabel(title: item.title, icon: item.icon).padding(.vertical, 5)
                                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                            }.accessibilityLabel(item.title).accessibilityIdentifier("reader-add-" + item.rawValue)
                        }
                    }
                    Text("其余操作收进「更多」。当前书籍不支持的快捷操作会保留位置并置灰。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button { draft = ReaderShortcut.defaults; selected = 1 } label: {
                        Label("恢复默认", systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity, minHeight: 44)
                    }.foregroundStyle(tint)
                }.buttonStyle(.plain).padding(16)
            }
        }
        .tint(tint)
        .onAppear { draft = ReaderShortcut.layout(saved) }
        .compatPresentationDetents(.height(510), .large)
    }

    private func moveButton(_ name: String, _ icon: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(name, systemImage: icon).font(.subheadline).frame(maxWidth: .infinity, minHeight: 44)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        }.disabled(disabled).accessibilityLabel(name)
    }
}

/// 各阅读器提供已有动作与专属菜单，底栏只负责分配位置，不创建新的阅读状态。
struct ReaderActionBar<Extra: View>: View {
    @AppStorage(SettingsKey.readerShortcuts) private var saved = ""
    @Environment(\.timelineAction) private var timeline
    @Environment(\.readerGraphAction) private var graph
    @State private var editing = false
    @State private var unavailable: ReaderShortcut?
    let actions: [ReaderShortcut: () -> Void]
    @ViewBuilder var extra: Extra

    private func action(_ item: ReaderShortcut) -> (() -> Void)? {
        switch item {
        case .timeline: return timeline
        case .characters: return graph
        default: return actions[item]
        }
    }

    var body: some View {
        let layout = ReaderShortcut.layout(saved)
        HStack(spacing: 0) {
            ForEach(layout, id: \.self) { item in
                let perform = action(item)
                Button {
                    if let perform { perform() } else { unavailable = item }
                } label: {
                    ReaderToolLabel(title: item.title, icon: item.icon).opacity(perform == nil ? 0.4 : 1)
                }
                .accessibilityLabel(item.fullTitle)
                .accessibilityHint(perform == nil ? "当前不可用，点按查看原因" : "")
            }
            Menu {
                ForEach(ReaderShortcut.allCases.filter { !layout.contains($0) }, id: \.self) { item in
                    if let perform = action(item) {
                        Button(action: perform) { Label(item.fullTitle, systemImage: item.icon) }
                    }
                }
                Divider()
                extra
                Divider()
                Button { editing = true } label: { Label("自定义工具栏", systemImage: "square.and.pencil") }
            } label: {
                ReaderToolLabel(title: "更多", icon: "ellipsis.circle")
            }
            .accessibilityLabel("更多")
            .accessibilityIdentifier("阅读菜单")
        }
        .buttonStyle(.plain)
        .compatSheet(isPresented: $editing) { ReaderToolbarEditor() }
        .alert(item: $unavailable) { item in
            Alert(title: Text(item.fullTitle), message: Text(reason(item)), dismissButton: .default(Text("知道了")))
        }
    }

    private func reason(_ item: ReaderShortcut) -> String {
        switch item {
        case .images: return "当前阅读模式没有可用的插图画廊。"
        case .characters, .timeline: return "请从书库打开支持此功能的本地书籍。"
        case .question: return "正文尚未准备好，请稍后再试。"
        default: return "当前书籍暂不支持此操作。"
        }
    }
}

private struct ReaderExtraSettings: View {
    @EnvironmentObject private var settings: ReaderSettings
    let online: Bool
    let localMetrics: Bool
    var supportsTextMode = true
    @State private var editing = false
    @State private var editingToolbar = false
    @AppStorage(SettingsKey.readerKeepScreenOn) private var keepScreenOn = false
    @AppStorage(SettingsKey.readerMode) private var mode = ReaderMode.bilingual.rawValue
    @AppStorage(SettingsKey.readerBilingualOrder) private var order = ReaderBilingualOrder.originalFirst.rawValue
    @AppStorage(SettingsKey.readerTranslationSource) private var source = NovelTranslationSource.gpt.rawValue
    @AppStorage(SettingsKey.readerFoldIllustrations) private var fold = false

    private var currentMode: ReaderMode { ReaderMode(rawValue: mode) ?? .bilingual }
    private var currentOrder: ReaderBilingualOrder { ReaderBilingualOrder(rawValue: order) ?? .originalFirst }
    private var currentSource: NovelTranslationSource { NovelTranslationSource(rawValue: source) ?? .gpt }

    private var hasCustomProjection: Bool {
        settings.projection.chinese != .original || (settings.projection.enabled && !settings.projection.replacements.isEmpty)
    }

    private var projectionBadge: String? {
        var parts: [String] = []
        if settings.projection.chinese != .original { parts.append(settings.projection.chinese.title) }
        if settings.projection.enabled, !settings.projection.replacements.isEmpty {
            parts.append("\(settings.projection.replacements.count) 条替换")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var recapPromptLabel: String {
        let days = settings.recaps.promptAfterDays
        return days == 0 ? "不自动询问" : "\(days) 天后"
    }

    var body: some View {
        MeCardSection(title: "阅读偏好") {
            Button { editingToolbar = true } label: {
                MeNavigationRow(title: "自定义工具栏", subtitle: "选择常用操作和排列顺序",
                                systemImage: "square.and.pencil", iconTint: NoveliaStyle.brandGreen)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("自定义工具栏")
            .compatSheet(isPresented: $editingToolbar) { ReaderToolbarEditor() }
            MeRowDivider()

            Button {
                editing = true
            } label: {
                MeNavigationRow(
                    title: "本书文字处理",
                    subtitle: "简繁转换与自定义词条替换",
                    value: projectionBadge,
                    valueHighlighted: hasCustomProjection,
                    systemImage: "character.textbox",
                    iconTint: .blue
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("本书文字处理")
            .compatSheet(isPresented: $editing) { ReaderBookPreferencesView() }

            if supportsTextMode {
                MeRowDivider()
                ReaderSettingToggleRow(
                    title: "分页阅读",
                    systemImage: "book.pages",
                    iconTint: .indigo,
                    isOn: $settings.pagedTextReading
                )
            }

            MeRowDivider()

            ReaderSettingToggleRow(
                title: "屏幕常亮",
                subtitle: "阅读期间阻止自动锁屏",
                systemImage: "sun.max",
                iconTint: .orange,
                isOn: Binding(
                    get: { keepScreenOn },
                    set: {
                        keepScreenOn = $0
                        ReaderKeepScreenOn.apply($0)
                    }
                )
            )

            if localMetrics {
                MeRowDivider()
                remainingTimeRow
                MeRowDivider()
                ReaderSettingMenuRow(
                    title: "久未阅读时询问回顾",
                    valueText: recapPromptLabel,
                    valueHighlighted: settings.recaps.promptAfterDays > 0,
                    systemImage: "clock.arrow.circlepath",
                    iconTint: .purple
                ) {
                    Picker("久未阅读时询问回顾", selection: Binding(
                        get: { settings.recaps.promptAfterDays }, set: { settings.recaps.promptAfterDays = $0 }
                    )) {
                        Text("不自动询问").tag(0)
                        ForEach([3, 7, 14, 30], id: \.self) { Text("\($0) 天后").tag($0) }
                    }
                }
            }
        }

        if online {
            MeCardSection(title: "在线内容") {
                ReaderSettingMenuRow(
                    title: "显示内容",
                    valueText: currentMode.title,
                    systemImage: "doc.text",
                    iconTint: .blue
                ) {
                    Picker("显示内容", selection: $mode) {
                        ForEach(ReaderMode.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                }
                MeRowDivider()
                ReaderSettingMenuRow(
                    title: "双语排列",
                    valueText: currentOrder.title,
                    systemImage: "arrow.up.arrow.down",
                    iconTint: .teal
                ) {
                    Picker("双语排列", selection: $order) {
                        ForEach(ReaderBilingualOrder.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                }
                MeRowDivider()
                ReaderSettingMenuRow(
                    title: "译文来源",
                    valueText: currentSource.title,
                    systemImage: "globe",
                    iconTint: .indigo
                ) {
                    Picker("译文来源", selection: $source) {
                        ForEach(NovelTranslationSource.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                }
                MeRowDivider()
                ReaderSettingToggleRow(
                    title: "折叠插图",
                    systemImage: "photo.on.rectangle.angled",
                    iconTint: .orange,
                    isOn: $fold
                )
            }
        }
    }

    private var remainingTimeRow: some View {
        let store = settings.remainingTime
        return HStack(spacing: 12) {
            MeIconBadge(systemImage: "hourglass", tint: .teal)
            VStack(alignment: .leading, spacing: 2) {
                Text("剩余阅读时间")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(NoveliaStyle.ink)
                Text("估算本章与本卷剩余阅读时长")
                    .font(NoveliaStyle.fontCaption)
                    .foregroundStyle(NoveliaStyle.muted)
            }
            Spacer(minLength: 8)
            Menu {
                Toggle("显示剩余时间", isOn: Binding(
                    get: { store.preferences.isEnabled },
                    set: { store.preferences.isEnabled = $0 }
                ))
                Toggle("学习我的默读速度", isOn: Binding(
                    get: { store.preferences.learnsSpeed },
                    set: { store.preferences.learnsSpeed = $0 }
                ))
                Toggle("使用手动速度", isOn: Binding(
                    get: { store.preferences.usesManualSpeed },
                    set: { store.preferences.usesManualSpeed = $0 }
                ))
                Picker("阅读语言", selection: Binding(
                    get: { store.preferences.language },
                    set: { store.preferences.language = $0 }
                )) {
                    ForEach(ReadingSpeedLanguage.allCases) { Text($0.title).tag($0) }
                }
                Menu("手动速度：\(Int(store.preferences.manualSpeed)) 字/词每分钟") {
                    ForEach([100, 200, 300, 400, 500, 600, 800, 1_000], id: \.self) { speed in
                        Button("\(speed) 字/词每分钟") { store.preferences.manualSpeed = Double(speed) }
                    }
                }
                Button("清除已学习的速度", role: .destructive) { store.clearLearning() }
            } label: {
                ReaderMenuPillLabel(
                    text: store.preferences.isEnabled ? "已开启" : "已关闭",
                    highlighted: store.preferences.isEnabled
                )
            }
            .accessibilityLabel("剩余阅读时间，\(store.preferences.isEnabled ? "已开启" : "已关闭")")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

// MARK: - 自动阅读

/// 每次打开阅读器独立持有。只记忆速度、间隔和时长，退出或切换引擎不会自行重启。
@MainActor
final class ReaderAutoSession: ObservableObject {
    enum Phase { case idle, running, paused }
    enum Step { case moved, waiting, finished }
    @Published var showingOptions = false
    @Published private(set) var phase: Phase = .idle
    weak var scrollView: UIScrollView?
    var turnNative: (() -> Bool)?
    private var remaining: TimeInterval?
    private var started: TimeInterval = 0
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func start(minutes: Int) {
        remaining = minutes > 0 ? Double(minutes) * 60 : nil
        resume()
    }
    func resume() {
        bottomSince = nil
        fraction = 0
        holdUntil = 0
        started = now
        phase = .running
    }
    func pause() {
        guard phase == .running else { return }
        if let remaining { self.remaining = max(0, remaining - (now - started)) }
        phase = .paused
    }
    func stop() {
        remaining = nil
        phase = .idle
    }

    /// 分页按完整间隔触发一次，滚动按实际经过时间计算位移。挂起期间不累积翻页请求。
    func run(scroll: Bool, speed: Double, interval: Double, speech: SpeechPlaybackController,
             step: @MainActor (CGFloat) -> Step) async {
        var last = now
        var due = last + (scroll ? 0.35 : interval)
        var waitingSince: TimeInterval?
        while !Task.isCancelled && phase == .running {
            let time = now
            if speech.isActive || UIApplication.shared.applicationState != .active { pause(); return }
            if let remaining, time - started >= remaining { stop(); return }
            if time >= due {
                let delta = min(0.08, max(0, time - last))
                switch step(CGFloat(speed * delta)) {
                case .finished: stop(); return
                case .waiting:
                    if waitingSince == nil { waitingSince = time }
                    if time - (waitingSince ?? time) >= 20 { pause(); return }
                    due = time + 0.25
                case .moved:
                    waitingSince = nil
                    due = time + (scroll ? 0 : interval)
                }
            }
            last = time
            do { try await Task.sleep(nanoseconds: scroll ? 16_666_667 : 100_000_000) }
            catch { return }
        }
    }

    private var fraction: CGFloat = 0
    private var bottomSince: TimeInterval?
    private var previousChapter: Int?
    private var holdUntil: TimeInterval = 0
    func advanceScroll(_ distance: CGFloat, chapter: Int, ready: Bool, onMove: () -> Void,
                       atBottom: () -> Bool) -> Step {
        if previousChapter != chapter {
            previousChapter = chapter
            bottomSince = nil
            fraction = 0
            holdUntil = now + 0.45
        }
        guard ready, now >= holdUntil, let view = scrollView, view.window != nil,
              view.bounds.height > 0, view.contentSize.height > 0 else { return .waiting }
        if view.isTracking || view.isDragging || view.isDecelerating { pause(); return .waiting }
        let end = max(-view.adjustedContentInset.top, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
        let y = view.contentOffset.y
        if y >= end - 0.5 {
            // 给章末最后一屏留出阅读时间，也让延迟排版有机会更新内容高度。
            if bottomSince == nil { bottomSince = now }
            guard now - (bottomSince ?? now) >= 2 else { return .waiting }
            bottomSince = nil
            holdUntil = now + 0.5
            return atBottom() ? .moved : .finished
        }
        bottomSince = nil
        onMove()
        let target = min(end, y + distance + fraction)
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: target), animated: false)
        // UIScrollView 按物理像素取整，累积不足一个像素的位移以支持慢速阅读。
        fraction = max(-1, min(1, target - view.contentOffset.y))
        return .moved
    }
}

/// 从正文内部找到所属滚动视图，避免误滚目录、引文弹窗或其他阅读器。
struct ReaderAutoScrollProbe: UIViewRepresentable {
    let session: ReaderAutoSession
    final class Probe: UIView {
        weak var session: ReaderAutoSession?
        override func didMoveToWindow() { super.didMoveToWindow(); bind() }
        func bind() {
            guard window != nil else { return }
            var node = superview
            while let current = node {
                if let scroll = current as? UIScrollView { session?.scrollView = scroll; return }
                node = current.superview
            }
        }
    }
    func makeUIView(context: Context) -> Probe { let v = Probe(); v.session = session; return v }
    func updateUIView(_ view: Probe, context: Context) { view.session = session; view.bind() }
}

/// 被动观察触摸起点。始终拒绝识别，保留原来的点击、选字、翻页和下拉书签手势。
private struct ReaderAutoTouchProbe: UIViewRepresentable {
    let session: ReaderAutoSession
    final class Probe: UIView, UIGestureRecognizerDelegate {
        weak var session: ReaderAutoSession?
        private let observer = UITapGestureRecognizer()
        override func didMoveToWindow() {
            super.didMoveToWindow()
            observer.view?.removeGestureRecognizer(observer)
            observer.delegate = self
            window?.addGestureRecognizer(observer)
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            session?.pause()
            return false
        }
    }
    func makeUIView(context: Context) -> Probe { let v = Probe(); v.session = session; return v }
    func updateUIView(_ view: Probe, context: Context) {}
    static func dismantleUIView(_ view: Probe, coordinator: ()) { view.session = nil }
}

struct ReaderAutoModifier: ViewModifier {
    @ObservedObject var session: ReaderAutoSession
    @ObservedObject var speech: SpeechPlaybackController
    let scroll: Bool
    let blocked: Bool
    let step: @MainActor (CGFloat) -> ReaderAutoSession.Step
    @Environment(\.scenePhase) private var scene
    @AppStorage(SettingsKey.autoReadSpeed) private var speed = 30.0
    @AppStorage(SettingsKey.autoReadInterval) private var interval = 15.0
    @AppStorage(SettingsKey.autoReadMinutes) private var minutes = 0
    @State private var startAfterDismiss = false

    func body(content: Content) -> some View {
        content
            .background {
                if session.phase == .running { ReaderAutoTouchProbe(session: session).allowsHitTesting(false) }
            }
            .overlay(alignment: .bottomTrailing) {
                if session.phase != .idle && !blocked {
                    HStack(spacing: 0) {
                        if session.phase == .running {
                            Button { session.pause() } label: { Image(systemName: "pause.fill").frame(width: 44, height: 44) }
                                .accessibilityLabel("暂停自动阅读")
                        } else {
                            Button { session.resume() } label: { Image(systemName: "play.fill").frame(width: 44, height: 44) }
                                .accessibilityLabel("继续自动阅读").disabled(speech.isActive)
                            Button { session.showingOptions = true } label: { Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44) }
                                .accessibilityLabel("自动阅读设置")
                            Button { session.stop() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                                .accessibilityLabel("结束自动阅读")
                        }
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.brandGreen)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
                    .padding(.trailing, 16).padding(.bottom, 78)
                }
            }
            .compatSheet(isPresented: $session.showingOptions, onDismiss: {
                defer { startAfterDismiss = false }
                guard startAfterDismiss, !blocked, scene == .active, !speech.isActive else { return }
                session.start(minutes: minutes)
            }) { options }
            .task(id: session.phase) {
                guard session.phase == .running else { return }
                await session.run(scroll: scroll, speed: speed, interval: interval, speech: speech, step: step)
            }
            .onValueChange(of: blocked || speech.isActive || scene != .active) { _, inactive in
                if inactive { startAfterDismiss = false; session.pause() }
            }
            .onDisappear { startAfterDismiss = false; session.stop() }
    }

    private var options: some View {
        ScrollView { optionsContent.padding(22) }
            .tint(NoveliaStyle.brandGreen)
            .compatPresentationDetents(.height(360), .large)
    }

    private var optionsContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("自动阅读").font(.title2.bold())
                Spacer()
                Button { session.showingOptions = false } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                }.accessibilityLabel("关闭")
            }
            HStack {
                Label(scroll ? "滚动速度" : "翻页间隔", systemImage: scroll ? "scroll" : "timer")
                Spacer()
                Text(scroll ? "每秒 \(Int(speed)) 点" : "每页 \(Int(interval)) 秒").monospacedDigit()
            }
            if scroll {
                Slider(value: $speed, in: 5...120, step: 5).accessibilityLabel("滚动速度")
            } else {
                Slider(value: $interval, in: 3...90, step: 1).accessibilityLabel("翻页间隔")
            }
            HStack {
                Label("定时停止", systemImage: "moon.zzz")
                Spacer()
                Picker("定时停止", selection: $minutes) {
                    Text("不限时").tag(0)
                    ForEach([5, 10, 15, 30, 45, 60, 90], id: \.self) { Text("\($0) 分钟").tag($0) }
                }.labelsHidden().pickerStyle(.menu)
            }
            Text(speech.isActive ? "请先结束朗读，再开始自动阅读。" : "自动衔接下一章。触摸屏幕或切到后台会暂停，点播放按钮继续。")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button {
                startAfterDismiss = true
                session.showingOptions = false
            } label: {
                Label("开始自动阅读", systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8)
            }.buttonStyle(.borderedProminent).disabled(speech.isActive)
        }
    }
}
