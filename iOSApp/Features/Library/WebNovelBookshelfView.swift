// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// 书库标签顶部的两种书架模式，记住用户上次选择。
enum LibraryShelfMode: String, CaseIterable, Identifiable {
    case local
    case webNovel

    var id: String { rawValue }

    var title: String {
        switch self {
        case .local: "本地书库"
        case .webNovel: "网络小说"
        }
    }
}

/// 书库大标题切换菜单：「本地书库 ⌄」 / 「网络小说 ⌄」，复用系统大标题位置与 34pt 字号。
struct LibraryShelfSwitcherMenu: View {
    @Binding var mode: LibraryShelfMode

    var body: some View {
        Menu {
            ForEach(LibraryShelfMode.allCases) { item in
                Button {
                    guard mode != item else { return }
                    NoveliaHaptics.selection()
                    mode = item
                } label: {
                    if mode == item {
                        Label(item.title, systemImage: "checkmark")
                    } else {
                        Text(item.title)
                    }
                }
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(mode.title)
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(NoveliaStyle.ink)
                Image(systemName: "chevron.down")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(NoveliaStyle.muted)
                    .offset(y: -2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("切换书库视图，当前：\(mode.title)")
        .accessibilityIdentifier("library-shelf-switcher")
    }
}

/// 日系文库腰封风格的封面主题色，按网络小说源一一对应，并兼作自定义封面配色预设（0..5）。
/// 使用 `UIColor` 动态色提供器在浅色与深色/OLED 模式下切换同色相色板，避免深色背景上出现刺眼白块。
struct BunkoCoverTheme {
    let main: Color
    let soft: Color
    let sub: Color
    let ink: Color
    let dot: Color
    let tagInk: Color
    let obiInk: Color
    let border: Color
    let code: String
    let label: String

    private static func dynamic(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(uiColor: UIColor { trait in
            let isDark = trait.userInterfaceStyle == .dark
            let hex = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: alpha
            )
        })
    }

    private static func make(
        lightSoft: UInt32, lightMain: UInt32, lightSub: UInt32, lightInk: UInt32,
        darkSoft: UInt32, darkMain: UInt32, darkSub: UInt32, darkInk: UInt32,
        code: String, label: String
    ) -> BunkoCoverTheme {
        let main = dynamic(light: lightMain, dark: darkMain)
        let soft = dynamic(light: lightSoft, dark: darkSoft)
        let sub = dynamic(light: lightSub, dark: darkSub)
        let ink = dynamic(light: lightInk, dark: darkInk)
        let dot = dynamic(light: lightMain, dark: darkSub, lightAlpha: 0.22, darkAlpha: 0.32)
        let tagInk = dynamic(light: lightMain, dark: darkInk, lightAlpha: 1, darkAlpha: 0.85)
        let obiInk = dynamic(light: 0xFFFFFF, dark: darkInk, lightAlpha: 0.95, darkAlpha: 1)
        let border = dynamic(light: lightMain, dark: 0xFFFFFF, lightAlpha: 0.34, darkAlpha: 0.14)
        return BunkoCoverTheme(
            main: main, soft: soft, sub: sub, ink: ink,
            dot: dot, tagInk: tagInk, obiInk: obiInk, border: border,
            code: code, label: label
        )
    }

    static let all: [BunkoCoverTheme] = [
        // 0: 成为小说家吧 — 晴蓝
        make(
            lightSoft: 0xEBF4FD, lightMain: 0x2E86DE, lightSub: 0x6AB0F3, lightInk: 0x132A42,
            darkSoft:  0x162638, darkMain:  0x255D96, darkSub:  0x3B73A8, darkInk:  0xDDEBF9,
            code: "SYO", label: "SYOSETU"
        ),
        // 1: Kakuyomu — 堇紫
        make(
            lightSoft: 0xF2EEFD, lightMain: 0x7C5CE6, lightSub: 0xB09CF5, lightInk: 0x24194A,
            darkSoft:  0x221C38, darkMain:  0x57419C, darkSub:  0x6D58B0, darkInk:  0xEAE3FC,
            code: "KKY", label: "KAKUYOMU"
        ),
        // 2: Hameln — 翡翠绿
        make(
            lightSoft: 0xE8F8F1, lightMain: 0x22A06B, lightSub: 0x6BD1A4, lightInk: 0x113626,
            darkSoft:  0x142B22, darkMain:  0x1E6E4D, darkSub:  0x338562, darkInk:  0xDAF2E7,
            code: "HML", label: "HAMELN"
        ),
        // 3: Pixiv — 青蓝
        make(
            lightSoft: 0xE6F7FA, lightMain: 0x0097B2, lightSub: 0x5CC8DB, lightInk: 0x0C353D,
            darkSoft:  0x122A30, darkMain:  0x146A7A, darkSub:  0x2B8291, darkInk:  0xD9F0F5,
            code: "PXV", label: "PIXIV"
        ),
        // 4: Novelup — 珊瑚橘
        make(
            lightSoft: 0xFEF0EC, lightMain: 0xEC6E4C, lightSub: 0xF6A68E, lightInk: 0x471D12,
            darkSoft:  0x331F1A, darkMain:  0x9E4B35, darkSub:  0xB36049, darkInk:  0xFBE4DC,
            code: "NUP", label: "NOVELUP"
        ),
        // 5: Alphapolis — 琥珀金
        make(
            lightSoft: 0xFDF5E6, lightMain: 0xE09A24, lightSub: 0xF2C672, lightInk: 0x422C08,
            darkSoft:  0x302614, darkMain:  0x96681B, darkSub:  0xAB7D2E, darkInk:  0xF8EBD1,
            code: "ALP", label: "ALPHAPOLIS"
        ),
    ]

    static func index(forProvider providerId: String?) -> Int? {
        switch providerId?.lowercased() {
        case "syosetu": 0
        case "kakuyomu": 1
        case "hameln": 2
        case "pixiv": 3
        case "novelup": 4
        case "alphapolis": 5
        default: nil
        }
    }

    static func theme(forProvider providerId: String?, fallbackID: String, fallbackAccent: NovelAccent? = nil) -> BunkoCoverTheme {
        if let idx = index(forProvider: providerId) {
            return all[idx]
        }
        if let fallbackAccent {
            switch fallbackAccent {
            case .ocean: return all[0]
            case .plum: return all[1]
            case .moss: return all[2]
            }
        }
        return all[WebNovelBookshelfLogic.stablePaletteIndex(for: fallbackID, count: all.count)]
    }
}

/// 斜切腰封主体与顶部高光带形状，用于纯 SwiftUI 绘制无图片的轻小说文库本封面。
private struct BunkoObiShape: Shape {
    var slantRatio: CGFloat = 0.22

    func path(in rect: CGRect) -> Path {
        let slant = rect.height * slantRatio
        var path = Path()
        path.move(to: CGPoint(x: 0, y: slant))
        path.addLine(to: CGPoint(x: rect.width, y: 0))
        path.addLine(to: CGPoint(x: rect.width, y: rect.height))
        path.addLine(to: CGPoint(x: 0, y: rect.height))
        path.closeSubpath()
        return path
    }
}

private struct BunkoObiHighlightShape: Shape {
    var slantRatio: CGFloat = 0.22
    var bandHeight: CGFloat = 4

    func path(in rect: CGRect) -> Path {
        let slant = rect.height * slantRatio
        var path = Path()
        path.move(to: CGPoint(x: 0, y: slant))
        path.addLine(to: CGPoint(x: rect.width, y: 0))
        path.addLine(to: CGPoint(x: rect.width, y: bandHeight))
        path.addLine(to: CGPoint(x: 0, y: slant + bandHeight))
        path.closeSubpath()
        return path
    }
}

/// 轻小说文库腰封风纯色文字封面（发现页 `BookCover` 与书架/详情 `WebNovelCoverView` 共用）。
struct BunkoCoverArt: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    let author: String
    let theme: BunkoCoverTheme
    let width: CGFloat
    let height: CGFloat

    private var isCompact: Bool { width < 58 }
    private var isLarge: Bool { width >= 92 }

    var body: some View {
        let obiHeight = max(12, min(44, height * 0.24))
        let hPad = max(4, min(13, width * 0.095))
        let topPad = max(4, min(13, height * 0.075))
        let titleSize = max(7.5, min(15, width * 0.115))
        let tagSize = max(5.5, min(9, width * 0.068))
        let authorSize = max(7, min(10.5, width * 0.078))
        let dotColor = theme.dot

        ZStack(alignment: .topLeading) {
            theme.soft

            // 右上角轻量半色调网点，仅在卡片足够大时绘制以免小图显脏；读取 colorScheme 以确保深浅切换即时重绘。
            if width >= 44 {
                Canvas { context, size in
                    let step: CGFloat = width >= 90 ? 6.5 : 5.5
                    let maxRadius = max(size.width * 0.72, size.height * 0.44)
                    let dotR: CGFloat = width >= 90 ? 1.05 : 0.85
                    let origin = CGPoint(x: size.width, y: 0)
                    var y: CGFloat = 2
                    while y < size.height * 0.48 {
                        var x: CGFloat = size.width * 0.24
                        while x < size.width {
                            let dx = x - origin.x
                            let dy = y - origin.y
                            let dist = (dx * dx + dy * dy).squareRoot()
                            let t = max(0, 1 - dist / maxRadius)
                            if t > 0.18 {
                                let rect = CGRect(x: x - dotR, y: y - dotR, width: dotR * 2, height: dotR * 2)
                                context.fill(
                                    Path(ellipseIn: rect),
                                    with: .color(dotColor.opacity(Double(t)))
                                )
                            }
                            x += step
                        }
                        y += step
                    }
                }
                .id(colorScheme)
                .allowsHitTesting(false)
            }

            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: max(3, height * 0.036)) {
                    HStack(spacing: 4) {
                        HStack(spacing: max(2, width * 0.025)) {
                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                .fill(theme.main)
                                .frame(width: isCompact ? 5 : 9, height: isCompact ? 2 : 3)
                            if width >= 42 {
                                Text(isCompact ? theme.code : theme.label)
                                    .font(.system(size: tagSize, weight: .bold))
                                    .tracking(0.4)
                                    .foregroundStyle(theme.tagInk)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                        if !isCompact {
                            Text("✦")
                                .font(.system(size: max(6.5, tagSize)))
                                .foregroundStyle(theme.tagInk.opacity(0.8))
                        }
                    }

                    Text(title)
                        .font(.system(size: titleSize, weight: .bold))
                        .foregroundStyle(theme.ink)
                        .lineLimit(isCompact ? 3 : 4)
                        .multilineTextAlignment(.leading)
                        .minimumScaleFactor(0.72)
                        .lineSpacing(isCompact ? 0.5 : 1.5)
                }
                .padding(.top, topPad)
                .padding(.horizontal, hPad)

                Spacer(minLength: 2)

                ZStack(alignment: .bottomLeading) {
                    BunkoObiShape()
                        .fill(theme.main)
                    BunkoObiHighlightShape(bandHeight: isCompact ? 2 : 4)
                        .fill(theme.sub.opacity(0.65))
                    HStack(alignment: .center, spacing: 4) {
                        if !isCompact, !author.isEmpty {
                            Text(author)
                                .font(.system(size: authorSize, weight: .medium))
                                .foregroundStyle(theme.obiInk)
                                .lineLimit(1)
                        } else {
                            Text("WEB")
                                .font(.system(size: max(5.5, min(7.5, width * 0.095)), weight: .bold, design: .monospaced))
                                .tracking(0.4)
                                .foregroundStyle(theme.obiInk)
                        }
                        Spacer(minLength: 0)
                        if isLarge {
                            Text("LN")
                                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(theme.obiInk.opacity(0.92))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .stroke(theme.obiInk.opacity(0.55), lineWidth: 1)
                                )
                        }
                    }
                    .padding(.horizontal, hPad)
                    .padding(.bottom, max(2.5, obiHeight * 0.17))
                }
                .frame(height: obiHeight)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }
}

/// 网络小说书架封面：有可靠封面 URL 时展示原图，否则使用日系文库腰封风文字封面；
/// 配色优先使用用户自定义预设，其次按源（providerId）固定对应，未知源按作品 ID 稳定哈希。
struct WebNovelCoverView: View {
    @EnvironmentObject private var prefs: ShelfPreferences
    let previewPalette: Int?
    let previewDefault: Bool
    let novelID: String
    let providerId: String?
    let title: String
    let author: String
    var coverURL: URL? = nil
    /// 为 `nil` 时填满父容器（用于封面网格），避免每格嵌套 GeometryReader。
    var width: CGFloat? = 52
    var height: CGFloat? = 72
    var elevated = false

    /// 兼容「自定义封面」页色块选择与既有 `.palette(index)` 存储索引（0..5）。
    static let palettes: [(top: Color, bottom: Color, ink: Color)] = BunkoCoverTheme.all.map {
        (top: $0.main, bottom: $0.sub, ink: $0.ink)
    }

    private var theme: BunkoCoverTheme {
        if let previewPalette, BunkoCoverTheme.all.indices.contains(previewPalette) {
            return BunkoCoverTheme.all[previewPalette]
        }
        if !previewDefault, case let .palette(index) = prefs.value.covers[novelID], BunkoCoverTheme.all.indices.contains(index) {
            return BunkoCoverTheme.all[index]
        }
        return BunkoCoverTheme.theme(forProvider: providerId, fallbackID: novelID)
    }

    private var referenceWidth: CGFloat { width ?? 108 }
    private var referenceHeight: CGFloat { height ?? 150 }

    init(novel: Novel, coverURL: URL? = nil, width: CGFloat? = 52, height: CGFloat? = 72, elevated: Bool = false,
         previewPalette: Int? = nil, previewDefault: Bool = false) {
        self.previewPalette = previewPalette
        self.previewDefault = previewDefault
        self.novelID = novel.id
        self.providerId = novel.providerId
        self.title = novel.title
        self.author = novel.author
        self.coverURL = coverURL
        self.width = width
        self.height = height
        self.elevated = elevated
    }

    var body: some View {
        Group {
            if !previewDefault, previewPalette == nil, let url = prefs.photoURL(novelID) {
                CoverImage(url: url, contentMode: .fill) { textCover }
            } else if let coverURL {
                CoverImage(url: coverURL, contentMode: .fill) { textCover }
            } else {
                textCover
            }
        }
        .frame(width: width, height: height)
        .frame(maxWidth: width == nil ? .infinity : nil, maxHeight: height == nil ? .infinity : nil)
        .noveliaBookCoverStyle(cornerRadius: NoveliaStyle.radiusSmall, elevated: elevated)
        .contentShape(Rectangle())
        .overlay(alignment: .topLeading) {
            if prefs.value.pinned.contains(novelID) && width != 180 {
                Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.white)
                    .padding(4).background(NoveliaStyle.brandGreen, in: Circle())
            }
        }
        .accessibilityHidden(true)
    }

    private var textCover: some View {
        BunkoCoverArt(
            title: title,
            author: author,
            theme: theme,
            width: referenceWidth,
            height: referenceHeight
        )
    }
}

/// 网络小说书架主视图（书库 Tab → 网络小说）：默认打开「收藏」，另有「历史」与「已缓存」。
/// 只消费已注入的 5.1 依赖、账号、收藏、阅读历史与离线缓存，不直接引用 AppServices。
struct WebNovelBookshelfView: View {
    enum SectionTab: String, CaseIterable, Identifiable {
        case favorites
        case history
        case cached

        var id: String { rawValue }
        var title: String {
            switch self {
            case .favorites: "收藏"
            case .history: "历史"
            case .cached: "已缓存"
            }
        }
    }

    private struct DirectReadingTarget: Identifiable, Hashable {
        let id = UUID()
        let novel: Novel
        let chapterIndex: Int
    }

    private struct UncachedResumePrompt: Identifiable {
        let id = UUID()
        let bookID: String
        let bookTitle: String
        let catalog: Novel?
        let targetChapterTitle: String?
        let targetChapterIndex: Int?
        let cachedChapters: [WebNovelCachedChapterSummary]
    }

    @Binding var shelfMode: LibraryShelfMode
    @Environment(\.browseReading) private var browseReading
    @EnvironmentObject private var auth: AccountAuthStore
    @EnvironmentObject private var favorites: FavoritesStore
    @EnvironmentObject private var readingHistory: ReadingHistoryStore
    @EnvironmentObject private var readerSettings: ReaderSettings
    @EnvironmentObject private var libraryDeps: LibraryDependencies
    @EnvironmentObject private var webDAVSync: WebDAVSyncStore
    @EnvironmentObject private var webDownloads: WebNovelDownloadStore
    @EnvironmentObject private var wenkuDownloads: WenkuLocalLibraryStore
    @EnvironmentObject private var downloadQueue: DownloadQueue

    @EnvironmentObject private var prefs: ShelfPreferences
    @State private var panel: ShelfPanel?
    @State private var selectedSection: SectionTab = .favorites
    @State private var selectedFolderID: String? = nil
    @State private var isSearching = false
    @State private var searchQuery = ""
    @State private var showsOfflineManagement = false
    @State private var showsDownloadQueue = false
    @State private var showsFolders = false
    @State private var syncTask: Task<Void, Never>?
    @State private var hasTriggeredSync = false
    @State private var isShowingSyncProgress = false
    /// 网络小说书架的列表 / 封面网格布局，记住上次选择。
    @AppStorage("library.webNovelBooksLayout") private var booksLayout: LibraryBooksLayout = .list

    private let gridColumns = [GridItem(.adaptive(minimum: 96, maximum: 140), spacing: 14)]
    @State private var cachedBooks: [WebNovelCachedBookItem] = []
    @State private var isLoadingCached = false
    @State private var cachedLoadError: String?
    @AppStorage("library.webNovelContinueLimit") private var continueLimit = 5
    @State private var resolvingBookID: String?
    @State private var directReadingTarget: DirectReadingTarget?
    @State private var uncachedPrompt: UncachedResumePrompt?
    @State private var localChaptersSheetBook: WebNovelCachedBookItem?
    @State private var openedDetailNovel: Novel?
    @State private var confirmingClearBook: WebNovelCachedBookItem?
    @State private var confirmsClearHistory = false
    @State private var actionError: String?

    private var accountScope: String { auth.offlineAccountScope }

    private var normalizedSearchQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filtered: Bool { prefs.value.filter != .init() }
    private var searching: Bool { isSearching && !normalizedSearchQuery.isEmpty }

    private func results<T>(_ items: [T], novel: (T) -> Novel) -> [T] {
        prefs.value.results(items, novel: novel, query: isSearching ? normalizedSearchQuery : "",
                            history: historyByID, cache: cachedSummaryByID)
    }

    private var currentBooks: [Novel] {
        switch selectedSection {
        case .favorites: return sortedFavorites
        case .history: return displayedHistory.map(\.novel)
        case .cached: return displayedCachedBooks.map(\.displayNovel)
        }
    }

    private func editorBooks(_ item: ShelfPanel) -> [Novel] {
        switch item {
        case .batch: return currentBooks
        case .filter: return loadedBooks
        case .groups, .cover: return []
        }
    }

    private var loadedBooks: [Novel] {
        favorites.novels + mergedHistory.map(\.novel) + cachedBooks.map(\.displayNovel)
    }

    @ViewBuilder private func localActions(_ novel: Novel) -> some View {
        let pinned = prefs.value.pinned.contains(novel.id)
        Button {
            prefs.edit { data in
                if pinned { data.pinned.remove(novel.id) } else { data.pinned.insert(novel.id) }
            }
        } label: { Label(pinned ? "取消置顶" : "置顶", systemImage: pinned ? "pin.slash" : "pin") }
        Menu {
            ForEach(prefs.value.groups) { group in
                let included = group.members.contains(novel.id)
                Button {
                    prefs.edit { data in
                        guard let i = data.groups.firstIndex(where: { $0.id == group.id }) else { return }
                        if included { data.groups[i].members.remove(novel.id) }
                        else { data.groups[i].members.insert(novel.id) }
                    }
                } label: { Label(group.name, systemImage: included ? "checkmark.circle.fill" : "circle") }
            }
            Button("管理本机分组") { panel = .groups }
        } label: { Label("本机分组", systemImage: "folder") }
        Button { panel = .cover(novel) } label: { Label("自定义封面", systemImage: "photo") }
        Divider()
    }

    private var shelfControls: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Button { panel = .filter } label: {
                    Label(filtered ? "已筛选" : prefs.value.sort.rawValue, systemImage: "line.3.horizontal.decrease.circle")
                }
                if filtered {
                    Button("清除筛选") { prefs.edit { $0.filter = .init() } }
                }
                ForEach(prefs.value.groups) { group in
                    folderChip(title: group.name, isSelected: prefs.value.filter.group == group.id) {
                        prefs.edit { data in
                            data.filter.ungrouped = false
                            data.filter.group = data.filter.group == group.id ? nil : group.id
                        }
                    }
                }
            }.font(.subheadline).padding(.horizontal, 16).frame(minHeight: 40)
        }.frame(maxWidth: 760)
    }

    private var mergedHistory: [WebNovelHistoryEntry] {
        WebNovelBookshelfLogic.mergedHistory(
            cloudItems: readingHistory.items,
            localRecords: readingHistory.localRecords
        )
    }

    private var displayedHistory: [WebNovelHistoryEntry] {
        results(mergedHistory) { $0.novel }
    }

    private var sortedFavorites: [Novel] {
        results(WebNovelBookshelfLogic.sortedFavorites(
            favorites: favorites.novels,
            folderID: selectedFolderID,
            history: mergedHistory
        )) { $0 }
    }

    private var displayedCachedBooks: [WebNovelCachedBookItem] {
        results(cachedBooks) { $0.displayNovel }
    }

    private var cachedCatalogsByID: [String: Novel] {
        var result: [String: Novel] = [:]
        for item in cachedBooks {
            if let catalog = item.catalogSnapshot {
                result[item.id] = catalog
            }
        }
        return result
    }

    private var cachedSummaryByID: [String: WebNovelCachedBookItem] {
        Dictionary(uniqueKeysWithValues: cachedBooks.map { ($0.id, $0) })
    }

    private var continueCandidates: [WebNovelContinueReadingCandidate] {
        WebNovelBookshelfLogic.continueReadingCandidates(
            history: mergedHistory,
            favoriteIDs: Set(favorites.novels.map(\.id)),
            cachedCatalogs: cachedCatalogsByID, limit: continueLimit
        )
    }

    private var historyByID: [String: WebNovelHistoryEntry] {
        Dictionary(uniqueKeysWithValues: mergedHistory.map { ($0.id, $0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isSearching {
                LibraryShelfSwitcherMenu(mode: $shelfMode)
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                    .padding(.bottom, 6)
                    .frame(maxWidth: 760)
                if downloadQueue.hasBannerItems {
                    DownloadQueueBanner(queue: downloadQueue) { showsDownloadQueue = true }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 6)
                        .frame(maxWidth: 760)
                }
            }
            sectionPicker
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 10)
                .frame(maxWidth: 760)

            shelfControls
            if panel == nil, let error = prefs.error {
                offlineInlineBanner(message: error) { prefs.error = nil; prefs.activate(accountScope) }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    switch selectedSection {
                    case .favorites:
                        favoritesContent
                    case .history:
                        historyContent
                    case .cached:
                        cachedContent
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 28)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .refreshable {
                await refreshCurrentSection()
            }
        }
        .compatScrollDismissesKeyboardInteractively()
        .safeAreaInset(edge: .top) {
            if isSearching {
                shelfSearchBar
            }
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        #if targetEnvironment(macCatalyst)
        .navigationTitle("书库")
        #else
        .navigationTitle("")
        #endif
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .compatTopBarLeading) {
                if webDAVSync.isEnabled {
                    Button {
                        if hasTriggeredSync || webDAVSync.isSyncing {
                            isShowingSyncProgress = true
                        } else {
                            hasTriggeredSync = true
                            syncTask = Task { await webDAVSync.sync(web: webDownloads, wenku: wenkuDownloads) }
                        }
                    } label: {
                        if webDAVSync.isSyncing {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                    }
                    .accessibilityLabel(webDAVSync.isSyncing ? "查看同步进度" : "WebDAV 同步")
                }
            }
            ToolbarItemGroup(placement: .compatTopBarTrailing) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isSearching.toggle()
                        if !isSearching { searchQuery = "" }
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .accessibilityLabel("搜索网络小说书架")
                trailingMoreMenu
            }
        }
        .compatNavigationDestination(isPresented: $showsOfflineManagement) {
            OfflineChapterManagementView()
        }
        .compatNavigationDestination(isPresented: $showsDownloadQueue) {
            DownloadQueueView()
        }
        .compatNavigationDestination(item: $directReadingTarget) { target in
            ReaderView(novel: target.novel, startingAt: target.chapterIndex)
        }
        .compatNavigationDestination(item: $openedDetailNovel) { novel in
            NovelDetailView(novel: novel)
        }
        .compatSheet(item: $panel) { item in
            ShelfEditor(panel: item, books: editorBooks(item))
        }
        .compatSheet(isPresented: $showsFolders) {
            CloudFolderEditor(
                folders: favorites.folders,
                create: { try await favorites.createFolder(title: $0, account: auth.username ?? "") },
                rename: { try await favorites.renameFolder(id: $0, title: $1, account: auth.username ?? "") },
                delete: { try await favorites.deleteFolder(id: $0, account: auth.username ?? "") }
            )
        }
        .compatSheet(isPresented: $isShowingSyncProgress) {
            WebDAVSyncProgressPanel(onCancel: {
                syncTask?.cancel()
                webDAVSync.cancelAutomaticSync()
            }) {
                syncTask = Task { await webDAVSync.sync(web: webDownloads, wenku: wenkuDownloads) }
            }
            .compatPresentationDetents(.height(280))
            .compatPresentationDragIndicatorVisible()
        }
        .onValueChange(of: webDAVSync.isEnabled) { _, isEnabled in
            if !isEnabled { syncTask?.cancel() }
        }
        .compatSheet(item: $uncachedPrompt) { prompt in
            UncachedResumeChapterSheet(
                bookTitle: prompt.bookTitle,
                targetChapterTitle: prompt.targetChapterTitle,
                targetChapterIndex: prompt.targetChapterIndex,
                catalog: prompt.catalog,
                cachedChapters: prompt.cachedChapters,
                onSelectCachedChapter: { entry in
                    uncachedPrompt = nil
                    openCachedEntry(bookID: prompt.bookID, bookTitle: prompt.bookTitle, catalog: prompt.catalog, entry: entry)
                },
                onOpenCatalog: { catalog in
                    uncachedPrompt = nil
                    openedDetailNovel = catalog
                }
            )
        }
        .compatSheet(item: $localChaptersSheetBook) { book in
            WebNovelLocalCachedChaptersSheet(
                book: book,
                onSelectChapter: { entry in
                    localChaptersSheetBook = nil
                    openCachedEntry(bookID: book.id, bookTitle: book.title, catalog: book.catalogSnapshot, entry: entry)
                }
            )
        }
        .confirmationDialog(
            "清理《\(confirmingClearBook?.title ?? "")》的离线缓存？",
            isPresented: Binding(
                get: { confirmingClearBook != nil },
                set: { if !$0 { confirmingClearBook = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("清理缓存", role: .destructive) {
                if let target = confirmingClearBook {
                    confirmingClearBook = nil
                    clearBookCache(target)
                }
            }
            Button("取消", role: .cancel) { confirmingClearBook = nil }
        } message: {
            Text("仅移除本书的离线章节和目录快照，不会删除阅读历史、阅读进度或书签。")
        }
        .alert("清空云端阅读历史？", isPresented: $confirmsClearHistory) {
            Button("清空", role: .destructive) {
                guard let identity = auth.sessionIdentity else { return }
                Task {
                    guard auth.sessionIdentity == identity else { return }
                    do { try await readingHistory.clear(account: identity.account) }
                    catch { if auth.sessionIdentity == identity { actionError = error.localizedDescription } }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这会删除当前账号在网页端和本机的网络小说阅读历史，不影响本地书库与离线章节缓存。")
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { actionError != nil },
                set: { if !$0 { actionError = nil } }
            )
        ) {
            Button("好", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .onValueChange(of: auth.sessionIdentity) { _, _ in
            panel = nil
            searchQuery = ""
            cachedBooks = []
            selectedFolderID = nil
            confirmingClearBook = nil
            confirmsClearHistory = false
            uncachedPrompt = nil
            localChaptersSheetBook = nil
            actionError = nil
        }
        .task(id: auth.sessionIdentity) {
            await reloadCachedBooks()
            if auth.username != nil {
                async let favTask: Void = favorites.refreshIfNeeded(account: auth.username)
                async let histTask: Void = readingHistory.refreshIfNeeded(account: auth.username)
                _ = await (favTask, histTask)
            }
        }
        .onValueChange(of: selectedSection) { _, section in
            if section == .cached {
                Task { await reloadCachedBooks() }
            }
        }
        .onAppear {
            Task { await reloadCachedBooks() }
        }
    }

    // MARK: - 顶部分段与工具栏

    private var sectionPicker: some View {
        Picker("网络小说分区", selection: $selectedSection) {
            ForEach(SectionTab.allCases) { section in
                Text(section.title).tag(section)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("web-novel-shelf-section-picker")
    }

    private var shelfSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(NoveliaStyle.muted)
            TextField("搜索书名、原名或作者", text: $searchQuery)
                .font(NoveliaStyle.fontBody)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(NoveliaStyle.muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索词")
            }
            Button("取消") {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isSearching = false
                    searchQuery = ""
                }
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(NoveliaStyle.brandGreen)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusMedium)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 4)
        .background(NoveliaStyle.paper)
    }

    private var trailingMoreMenu: some View {
        Menu {
            Button { panel = .groups } label: { Label("管理本机分组", systemImage: "folder.badge.plus") }
            Button { panel = .batch } label: { Label("批量管理", systemImage: "checkmark.circle") }
            Button { panel = .filter } label: { Label("筛选与排序", systemImage: "line.3.horizontal.decrease.circle") }
            Menu {
                Picker("续读卡片数量", selection: $continueLimit) {
                    Text("隐藏").tag(0)
                    ForEach([1, 3, 5, 8, 10], id: \.self) { count in Text("\(count) 本").tag(count) }
                }
            } label: { Label("续读卡片数量", systemImage: "rectangle.stack") }
            Picker("视图方式", selection: $booksLayout) {
                Label("列表视图", systemImage: "list.bullet").tag(LibraryBooksLayout.list)
                Label("封面网格", systemImage: "square.grid.3x3").tag(LibraryBooksLayout.grid)
            }
            Divider()
            Button {
                Task { await refreshCurrentSection() }
            } label: {
                Label("刷新当前列表", systemImage: "arrow.clockwise")
            }
            if auth.username != nil {
                Button { showsFolders = true } label: {
                    Label("管理收藏夹", systemImage: "folder")
                }
            }
            Button { showsDownloadQueue = true } label: {
                Label(downloadQueue.activeCount > 0 ? "下载队列（\(downloadQueue.activeCount)）" : "下载队列",
                      systemImage: "arrow.down.circle")
            }
            Button { showsOfflineManagement = true } label: {
                Label("离线章节管理", systemImage: "internaldrive")
            }
            Divider()
            if auth.username != nil {
                Button {
                    guard let identity = auth.sessionIdentity else { return }
                    Task {
                        guard auth.sessionIdentity == identity else { return }
                        do { try await readingHistory.setPaused(!readingHistory.isPaused, account: identity.account) }
                        catch { if auth.sessionIdentity == identity { actionError = error.localizedDescription } }
                    }
                } label: {
                    Label(readingHistory.isPaused ? "继续记录阅读历史" : "暂停记录阅读历史",
                          systemImage: readingHistory.isPaused ? "play.circle" : "pause.circle")
                }
                Button(role: .destructive) { confirmsClearHistory = true } label: {
                    Label("清空阅读历史", systemImage: "trash")
                }
            } else {
                Button { auth.isLoginPresented = true } label: {
                    Label("登录 Novelia 账号", systemImage: "person.crop.circle")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("网络小说书架菜单")
    }

    // MARK: - 收藏分区

    @ViewBuilder
    private var favoritesContent: some View {
        if !filtered && !searching && continueLimit > 0 {
            let cards = continueCandidates
            if !cards.isEmpty {
                let cache = cachedSummaryByID
                HStack {
                    Text("继续阅读").font(.headline)
                    Spacer()
                    Text("\(cards.count) 本").font(.caption).foregroundStyle(.secondary)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(cards, id: \.novel.id) { candidate in
                            continueCard(candidate, cached: cache[candidate.novel.id])
                        }
                    }.padding(.vertical, 4)
                }.accessibilityIdentifier("web-novel-continue-strip")
            }
        }

        if favorites.folders.count > 1, auth.username != nil {
            folderFilterBar
        }

        let displayed = sortedFavorites
        let emptyState = WebNovelBookshelfLogic.classifyEmptyState(
            itemCount: displayed.count,
            isLoading: favorites.isLoading,
            requiresLogin: true,
            isLoggedIn: auth.username != nil,
            errorMessage: favorites.errorMessage
        )

        switch emptyState {
        case .none:
            if let error = favorites.errorMessage {
                offlineInlineBanner(message: "当前展示本机已保存收藏（\(error)）") {
                    Task { await favorites.refresh(account: auth.username) }
                }
            }
            if booksLayout == .grid {
                LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 16) {
                    ForEach(displayed) { novel in
                        let readEntry = historyByID[novel.id]
                        let cached = cachedSummaryByID[novel.id]
                        BrowseDetailLink(destination: .novel(novel)) {
                            WebNovelGridCell(
                                novel: novel,
                                subtitle: favoriteSubtitle(novel: novel, history: readEntry),
                                badgeText: cacheBadgeText(for: cached),
                                badgeTone: cached?.isCatalogOnly == true ? .muted : .accent
                            )
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            localActions(novel)
                            Button(role: .destructive) { removeFavorite(novel) } label: {
                                Label("取消收藏", systemImage: "heart.slash")
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            } else {
                ForEach(displayed) { novel in
                    let readEntry = historyByID[novel.id]
                    let cached = cachedSummaryByID[novel.id]
                    BrowseDetailLink(destination: .novel(novel)) {
                        WebNovelShelfRow(
                            novel: novel,
                            subtitle: favoriteSubtitle(novel: novel, history: readEntry),
                            badgeText: cacheBadgeText(for: cached),
                            badgeTone: cached?.isCatalogOnly == true ? .muted : .accent
                        )
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        localActions(novel)
                        Button(role: .destructive) { removeFavorite(novel) } label: {
                            Label("取消收藏", systemImage: "heart.slash")
                        }
                    }
                }
            }
            if favorites.canLoadMore && auth.username != nil {
                if favorites.isLoadingMore {
                    HStack { Spacer(); ProgressView("正在加载更多收藏…"); Spacer() }
                        .padding(.vertical, 8)
                } else {
                    Button("加载更多收藏") { Task { await favorites.loadMore(account: auth.username) } }
                        .font(.system(size: 13, weight: .semibold))
                        .tint(NoveliaStyle.brandGreen)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
        case .loginRequired:
            CompatUnavailable {
                Label("登录后查看网络小说收藏", systemImage: "person.crop.circle.badge.checkmark")
            } description: {
                Text("登录 Novelia 账号后同步网页收藏；未登录时仍可在「已缓存」阅读本机缓存作品。")
            } actions: {
                Button("登录 Novelia 账号") { auth.isLoginPresented = true }
                    .buttonStyle(.borderedProminent)
                    .tint(NoveliaStyle.brandGreen)
            }
            .padding(.vertical, 18)
        case .loading:
            HStack { Spacer(); ProgressView("正在同步网页收藏…"); Spacer() }
                .padding(.vertical, 28)
        case .offlineUnavailable(let message):
            CompatUnavailable {
                Label("断网无法加载收藏", systemImage: "wifi.slash")
            } description: {
                Text("\(message)\n本机暂无已保存的收藏副本，可先切到「已缓存」查看离线作品。")
            } actions: {
                Button("重新加载") { Task { await favorites.refresh(account: auth.username) } }
                    .buttonStyle(.borderedProminent)
                    .tint(NoveliaStyle.brandGreen)
                Button("查看已缓存") { selectedSection = .cached }
                    .buttonStyle(.bordered)
                    .tint(NoveliaStyle.brandGreen)
            }
            .padding(.vertical, 18)
        case .trulyEmpty:
            if searching || filtered {
                Text("已加载的作品中没有匹配结果").foregroundStyle(.secondary).padding(.vertical, 18)
                if favorites.canLoadMore && auth.username != nil {
                    Button("加载更多并继续筛选") { Task { await favorites.loadMore(account: auth.username) } }
                        .disabled(favorites.isLoadingMore)
                }
            } else {
                CompatUnavailable {
                    Label(selectedFolderID == nil ? "暂无收藏作品" : "此收藏夹为空", systemImage: "heart")
                } description: {
                    Text(selectedFolderID == nil ? "在「发现」中收藏网络小说后，会按最近实际阅读时间排在书架上。" : "切换到「全部」或在其他收藏夹中查看。")
                } actions: {
                    if selectedFolderID != nil {
                        Button("查看全部收藏") { selectedFolderID = nil }
                            .buttonStyle(.bordered)
                            .tint(NoveliaStyle.brandGreen)
                    }
                }
                .padding(.vertical, 18)
            }
        }
    }

    private var folderFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                folderChip(title: "全部", isSelected: selectedFolderID == nil) {
                    selectedFolderID = nil
                }
                ForEach(favorites.folders) { folder in
                    folderChip(title: folder.title, isSelected: selectedFolderID == folder.id) {
                        selectedFolderID = folder.id
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func folderChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? .white : NoveliaStyle.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    isSelected ? NoveliaStyle.brandGreen : NoveliaStyle.card,
                    in: Capsule()
                )
                .overlay(
                    Capsule().stroke(isSelected ? Color.clear : NoveliaStyle.hairline, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 历史分区

    @ViewBuilder
    private var historyContent: some View {
        if readingHistory.isPaused && auth.username != nil {
            Label("云端阅读历史上报已暂停，本机实际阅读仍会保留在当前账号下。", systemImage: "pause.circle")
                .font(NoveliaStyle.fontFootnote)
                .foregroundStyle(NoveliaStyle.muted)
        }

        let entries = displayedHistory
        let emptyState = WebNovelBookshelfLogic.classifyEmptyState(
            itemCount: entries.count,
            isLoading: readingHistory.isLoading,
            requiresLogin: false,
            isLoggedIn: auth.username != nil,
            errorMessage: auth.username != nil ? readingHistory.errorMessage : nil
        )

        switch emptyState {
        case .none:
            if let error = readingHistory.errorMessage, auth.username != nil {
                offlineInlineBanner(message: "当前展示本机已保存历史（\(error)）") {
                    Task { await readingHistory.refresh(account: auth.username) }
                }
            }
            if booksLayout == .grid {
                LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 16) {
                    ForEach(entries) { entry in
                        let cached = cachedSummaryByID[entry.id]
                        let isFavorited = favorites.novels.contains { $0.id == entry.id }
                        BrowseDetailLink(destination: .novel(entry.novel)) {
                            WebNovelGridCell(
                                novel: entry.novel,
                                subtitle: historySubtitle(entry: entry),
                                badgeText: cacheBadgeText(for: cached) ?? (isFavorited ? nil : "未收藏"),
                                badgeTone: cached != nil ? (cached?.isCatalogOnly == true ? .muted : .accent) : .muted
                            )
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            localActions(entry.novel)
                            Button(role: .destructive) { deleteHistoryEntry(entry) } label: {
                                Label("删除记录", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            } else {
                ForEach(entries) { entry in
                    let cached = cachedSummaryByID[entry.id]
                    let isFavorited = favorites.novels.contains { $0.id == entry.id }
                    BrowseDetailLink(destination: .novel(entry.novel)) {
                        WebNovelShelfRow(
                            novel: entry.novel,
                            subtitle: historySubtitle(entry: entry),
                            badgeText: cacheBadgeText(for: cached) ?? (isFavorited ? nil : "未收藏"),
                            badgeTone: cached != nil ? (cached?.isCatalogOnly == true ? .muted : .accent) : .muted
                        )
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        localActions(entry.novel)
                        Button(role: .destructive) { deleteHistoryEntry(entry) } label: {
                            Label("删除记录", systemImage: "trash")
                        }
                    }
                }
            }
            if readingHistory.canLoadMore && auth.username != nil {
                if readingHistory.isLoadingMore {
                    HStack { Spacer(); ProgressView("正在加载更多历史…"); Spacer() }
                        .padding(.vertical, 8)
                } else {
                    Button("加载更多历史") { Task { await readingHistory.loadMore(account: auth.username, retry: true) } }
                        .font(.system(size: 13, weight: .semibold))
                        .tint(NoveliaStyle.brandGreen)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
        case .loginRequired:
            EmptyView()
        case .loading:
            HStack { Spacer(); ProgressView("正在加载阅读历史…"); Spacer() }
                .padding(.vertical, 28)
        case .offlineUnavailable(let message):
            CompatUnavailable {
                Label("断网无法加载历史", systemImage: "wifi.slash")
            } description: {
                Text("\(message)\n本机暂无已保存的阅读历史副本。")
            } actions: {
                Button("重新加载") { Task { await readingHistory.refresh(account: auth.username) } }
                    .buttonStyle(.borderedProminent)
                    .tint(NoveliaStyle.brandGreen)
            }
            .padding(.vertical, 18)
        case .trulyEmpty:
            if searching || filtered {
                Text("已加载的作品中没有匹配结果").foregroundStyle(.secondary).padding(.vertical, 18)
                if readingHistory.canLoadMore && auth.username != nil {
                    Button("加载更多并继续筛选") { Task { await readingHistory.loadMore(account: auth.username) } }
                        .disabled(readingHistory.isLoadingMore)
                }
            } else {
                CompatUnavailable {
                    Label("暂无阅读历史", systemImage: "clock")
                } description: {
                    Text(auth.username == nil
                         ? "打开网络小说章节实际阅读后，记录会显示在这里；登录账号还可同步网页端历史。"
                         : "实际读过的网络小说会按最近阅读时间显示在这里，包含未收藏的作品。")
                } actions: {
                    if auth.username == nil {
                        Button("登录 Novelia 账号") { auth.isLoginPresented = true }
                            .buttonStyle(.borderedProminent)
                            .tint(NoveliaStyle.brandGreen)
                    }
                }
                .padding(.vertical, 18)
            }
        }
    }

    // MARK: - 已缓存分区

    @ViewBuilder
    private var cachedContent: some View {
        let displayed = displayedCachedBooks
        let emptyState = WebNovelBookshelfLogic.classifyEmptyState(
            itemCount: displayed.count,
            isLoading: isLoadingCached,
            requiresLogin: false,
            isLoggedIn: auth.username != nil,
            errorMessage: cachedLoadError
        )

        switch emptyState {
        case .none:
            if booksLayout == .grid {
                LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 16) {
                    ForEach(displayed) { book in
                        cachedBookCard(book, isGrid: true)
                    }
                }
                .padding(.vertical, 4)
            } else {
                ForEach(displayed) { book in
                    cachedBookCard(book, isGrid: false)
                }
            }
        case .loading:
            HStack { Spacer(); ProgressView("正在读取本机缓存…"); Spacer() }
                .padding(.vertical, 28)
        case .offlineUnavailable(let message):
            CompatUnavailable {
                Label("读取本机缓存失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("重试") { Task { await reloadCachedBooks() } }
                    .buttonStyle(.borderedProminent)
                    .tint(NoveliaStyle.brandGreen)
            }
            .padding(.vertical, 18)
        case .loginRequired, .trulyEmpty:
            if searching || filtered {
                Text("已加载的作品中没有匹配结果").foregroundStyle(.secondary).padding(.vertical, 18)
            } else {
                CompatUnavailable {
                    Label("暂无已缓存作品", systemImage: "tray")
                } description: {
                    Text("当前账号下还没有本机缓存目录或离线章节。即使未收藏、无阅读历史，缓存后也会直接出现在这里。")
                }
                .padding(.vertical, 18)
            }
        }
    }

    @ViewBuilder
    private func cachedBookCard(_ book: WebNovelCachedBookItem, isGrid: Bool) -> some View {
        let cellContent = Group {
            if isGrid {
                WebNovelGridCell(
                    novel: book.displayNovel,
                    subtitle: cachedBookSubtitle(book),
                    badgeText: cachedBookBadge(book),
                    badgeTone: book.isCatalogOnly ? .muted : .accent
                )
            } else {
                WebNovelShelfRow(
                    novel: book.displayNovel,
                    subtitle: cachedBookSubtitle(book),
                    badgeText: cachedBookBadge(book),
                    badgeTone: book.isCatalogOnly ? .muted : .accent
                )
            }
        }

        if let catalog = book.catalogSnapshot {
            BrowseDetailLink(destination: .novel(catalog)) {
                cellContent
            }
            .buttonStyle(.plain)
            .contextMenu {
                localActions(book.displayNovel)
                if !book.cachedChapters.isEmpty {
                    Button { localChaptersSheetBook = book } label: {
                        Label("查看已缓存章节", systemImage: "list.bullet")
                    }
                }
                Button(role: .destructive) { confirmingClearBook = book } label: {
                    Label("清理本书缓存", systemImage: "trash")
                }
            }
        } else {
            Button {
                localChaptersSheetBook = book
            } label: {
                cellContent
            }
            .buttonStyle(.plain)
            .contextMenu {
                localActions(book.displayNovel)
                Button(role: .destructive) { confirmingClearBook = book } label: {
                    Label("清理本书缓存", systemImage: "trash")
                }
            }
        }
    }

    // MARK: - 辅助展示与操作

    private func offlineInlineBanner(message: String, retry: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(NoveliaStyle.warning)
            Text(message)
                .font(NoveliaStyle.fontCaption)
                .foregroundStyle(NoveliaStyle.muted)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button("重试", action: retry)
                .font(.system(size: 12, weight: .semibold))
                .tint(NoveliaStyle.brandGreen)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusMedium)
    }

    private func favoriteSubtitle(novel: Novel, history: WebNovelHistoryEntry?) -> String {
        if let readAt = history?.lastReadAt {
            if let chapter = history?.chapterTitle, !chapter.isEmpty {
                return "读至 \(chapter) · \(Self.relativeTime(readAt))"
            }
            return "最近阅读 · \(Self.relativeTime(readAt))"
        }
        if let totalCharacters = novel.totalCharacters, totalCharacters > 0 {
            return "未读 · \(totalCharacters.formatted()) 字"
        }
        return "尚未阅读"
    }

    private func historySubtitle(entry: WebNovelHistoryEntry) -> String {
        var parts: [String] = []
        if let chapter = entry.chapterTitle, !chapter.isEmpty {
            parts.append(chapter)
        } else if let idx = entry.chapterIndex {
            parts.append("第 \(idx + 1) 章")
        }
        if let readAt = entry.lastReadAt {
            parts.append(Self.relativeTime(readAt))
        }
        return parts.isEmpty ? entry.novel.author : parts.joined(separator: " · ")
    }

    private func cachedBookSubtitle(_ book: WebNovelCachedBookItem) -> String {
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(book.totalBytes), countStyle: .file)
        if book.isCatalogOnly {
            return "仅缓存目录（\(book.totalCatalogChapterCount) 章）· 正文未下载"
        }
        if book.isChaptersOnly {
            return "已缓存 \(book.cachedChapterCount) 章 · \(sizeText) · 无目录快照"
        }
        if book.totalCatalogChapterCount > 0 {
            return "已缓存 \(book.cachedChapterCount) / \(book.totalCatalogChapterCount) 章 · \(sizeText)"
        }
        return "已缓存 \(book.cachedChapterCount) 章 · \(sizeText)"
    }

    private func cachedBookBadge(_ book: WebNovelCachedBookItem) -> String {
        if book.isCatalogOnly { return "仅目录" }
        if book.isChaptersOnly { return "本机章节" }
        return "\(book.cachedChapterCount) 章离线"
    }

    private func cacheBadgeText(for book: WebNovelCachedBookItem?) -> String? {
        guard let book else { return nil }
        if book.isCatalogOnly { return "仅目录" }
        if book.cachedChapterCount > 0 { return "已缓存 \(book.cachedChapterCount) 章" }
        return nil
    }

    private func refreshCurrentSection() async {
        await reloadCachedBooks()
        switch selectedSection {
        case .favorites:
            await favorites.refresh(account: auth.username)
            if auth.username != nil {
                await readingHistory.refresh(account: auth.username)
            }
        case .history:
            await readingHistory.refresh(account: auth.username)
        case .cached:
            break
        }
    }

    @MainActor
    private func reloadCachedBooks() async {
        let scope = accountScope
        isLoadingCached = true
        cachedLoadError = nil
        defer { if scope == accountScope { isLoadingCached = false } }
        do {
            async let snapshots = readerSettings.offlineChapters.catalogSnapshots(account: scope)
            async let entries = readerSettings.offlineChapters.entries(account: scope)
            let loadedSnapshots = await snapshots
            let loadedEntries = try await entries
            guard scope == accountScope, !Task.isCancelled else { return }
            cachedBooks = WebNovelBookshelfLogic.cachedBooks(snapshots: loadedSnapshots, entries: loadedEntries)
        } catch {
            guard scope == accountScope, !Task.isCancelled else { return }
            cachedLoadError = error.localizedDescription
        }
    }

    private func continueCard(_ candidate: WebNovelContinueReadingCandidate, cached: WebNovelCachedBookItem?) -> some View {
        let target = candidate.targetIndex(in: candidate.novel)
        let chapterID = candidate.chapterID ?? target.map { candidate.novel.chapters[$0].id }
        let anchor = chapterID.flatMap {
            OnlineChapterAnchor.read(readerSettings.defaults, book: candidate.novel.id, account: accountScope, chapter: $0)
        }
        return WebNovelContinueCard(candidate: candidate, anchor: anchor,
            offline: candidate.canResumeOffline(cached), isResolving: resolvingBookID == candidate.novel.id,
            onContinue: { continueReading(candidate) })
            .frame(width: 276)
            .accessibilityIdentifier("web-novel-continue-card-\(candidate.novel.id)")
    }

    private func continueReading(_ candidate: WebNovelContinueReadingCandidate) {
        guard resolvingBookID == nil else { return }
        let scope = accountScope
        let identity = auth.sessionIdentity
        resolvingBookID = candidate.novel.id
        Task {
            defer { resolvingBookID = nil }
            let cachedItem = cachedSummaryByID[candidate.novel.id]
            let catalogSnapshot: Novel?
            if let existing = cachedItem?.catalogSnapshot {
                catalogSnapshot = existing
            } else {
                catalogSnapshot = await readerSettings.offlineChapters.cachedCatalog(bookID: candidate.novel.id, account: scope)
            }
            let cachedChapterIDs = await readerSettings.offlineChapters.cachedChapterIDs(bookID: candidate.novel.id, account: scope)
            let cachedEntries = cachedItem?.cachedChapters ?? []
            guard scope == accountScope, identity == auth.sessionIdentity else { return }

            let offlineResolution = WebNovelBookshelfLogic.resolveOfflineResume(
                candidate: candidate,
                catalog: catalogSnapshot,
                cachedChapterIDs: cachedChapterIDs,
                cachedChapters: cachedEntries
            )

            switch offlineResolution {
            case .openCatalogChapter(let novel, let chapterIndex):
                openReader(novel: novel, chapterIndex: chapterIndex)
                return
            case .openCachedEntry(let novel, let entry):
                openCachedEntry(bookID: novel.id, bookTitle: novel.title, catalog: catalogSnapshot, entry: entry)
                return
            case .uncachedOffline(let catalog, _, let targetIndex, let targetTitle, let cachedChapters):
                // 目标章节未缓存：先尝试联网解析，联网失败时绝不自动跳章或改写进度，交由用户手动选章。
                if let onlineTarget = await resolveOnlineContinue(candidate: candidate, identity: identity, scope: scope) {
                    guard scope == accountScope, identity == auth.sessionIdentity else { return }
                    openReader(novel: onlineTarget.novel, chapterIndex: onlineTarget.chapterIndex)
                    return
                }
                guard scope == accountScope, identity == auth.sessionIdentity else { return }
                uncachedPrompt = UncachedResumePrompt(
                    bookID: candidate.novel.id,
                    bookTitle: candidate.novel.title,
                    catalog: catalog,
                    targetChapterTitle: targetTitle ?? candidate.chapterTitle,
                    targetChapterIndex: targetIndex ?? candidate.chapterIndex,
                    cachedChapters: cachedChapters
                )
            }
        }
    }

    private func resolveOnlineContinue(
        candidate: WebNovelContinueReadingCandidate,
        identity: AccountSessionIdentity?,
        scope: String
    ) async -> (novel: Novel, chapterIndex: Int)? {
        if let cloudItem = candidate.cloudItem, let account = identity?.account {
            if let continuation = try? await readingHistory.continuation(for: cloudItem, account: account) {
                try? await readerSettings.offlineChapters.saveCatalog(continuation.novel, account: scope)
                if let index = candidate.targetIndex(in: continuation.novel) { return (continuation.novel, index) }
                // 纯云端历史要等服务端给出位置，不能把缺失的章节默认为第一章。
                guard candidate.chapterID == nil, candidate.chapterIndex == nil, continuation.didResolveCloudPosition else { return nil }
                return (continuation.novel, continuation.chapterIndex)
            }
        }
        guard let providerId = candidate.novel.providerId, let novelId = candidate.novel.novelId else { return nil }
        guard let fetched = try? await libraryDeps.catalog.novel(providerId: providerId, novelId: novelId),
              !fetched.chapters.isEmpty else { return nil }
        try? await readerSettings.offlineChapters.saveCatalog(fetched, account: scope)
        return candidate.targetIndex(in: fetched).map { (fetched, $0) }
    }

    private func openCachedEntry(
        bookID: String,
        bookTitle: String,
        catalog: Novel?,
        entry: WebNovelCachedChapterSummary
    ) {
        let scope = accountScope
        Task {
            if let catalog,
               let idx = catalog.chapters.firstIndex(where: { $0.id == entry.chapterID }) {
                openReader(novel: catalog, chapterIndex: idx)
                return
            }
            guard let chapter = await readerSettings.offlineChapters.cachedChapter(entryID: entry.entryID, account: scope) else {
                actionError = "无法读取该已缓存章节，请重新缓存后再试。"
                return
            }
            guard scope == accountScope else { return }
            let parts = bookID.split(separator: "/").map(String.init)
            let providerId = parts.count >= 3 && parts[0] == "remote" ? parts[1] : nil
            let novelId = parts.count >= 3 && parts[0] == "remote" ? parts[2...].joined(separator: "/") : nil
            let offlineNovel = Novel(
                id: bookID,
                title: bookTitle,
                author: providerId ?? "本机缓存",
                summary: "当前展示本机已缓存章节正文。",
                genres: [],
                chapters: [chapter],
                accent: .moss,
                providerId: providerId,
                novelId: novelId
            )
            openReader(novel: offlineNovel, chapterIndex: 0)
        }
    }

    private func openReader(novel: Novel, chapterIndex: Int) {
        if let browseReading {
            browseReading(.online(novel, chapterIndex))
        } else {
            directReadingTarget = DirectReadingTarget(novel: novel, chapterIndex: chapterIndex)
        }
    }

    private func removeFavorite(_ novel: Novel) {
        guard let identity = auth.sessionIdentity else { return }
        Task {
            guard auth.sessionIdentity == identity else { return }
            do { try await favorites.remove(novel, account: identity.account) }
            catch { if auth.sessionIdentity == identity { actionError = error.localizedDescription } }
        }
    }

    private func deleteHistoryEntry(_ entry: WebNovelHistoryEntry) {
        let scope = accountScope
        if let cloudItem = entry.cloudItem, let identity = auth.sessionIdentity {
            Task {
                guard auth.sessionIdentity == identity else { return }
                do { try await readingHistory.delete(cloudItem, account: identity.account) }
                catch { if auth.sessionIdentity == identity { actionError = error.localizedDescription } }
            }
        } else {
            readingHistory.deleteLocalRecord(novelID: entry.id, accountScope: scope)
        }
    }

    private func clearBookCache(_ book: WebNovelCachedBookItem) {
        let scope = accountScope
        Task {
            do {
                try await readerSettings.offlineChapters.remove(account: scope, bookID: book.id)
                guard scope == accountScope else { return }
                await reloadCachedBooks()
            } catch {
                guard scope == accountScope else { return }
                actionError = error.localizedDescription
            }
        }
    }

    static func relativeTime(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - 顶部继续阅读横卡

private struct WebNovelContinueCard: View {
    let candidate: WebNovelContinueReadingCandidate
    let anchor: OnlineChapterAnchor?
    let offline: Bool
    let isResolving: Bool
    let onContinue: () -> Void

    private var chapterText: String {
        if let title = candidate.chapterTitle, !title.isEmpty { return title }
        if let index = candidate.chapterIndex { return "第 \(index + 1) 章" }
        return "云端进度"
    }

    private var progressLabel: String? {
        if let anchor { return anchor.label }
        guard let index = candidate.targetIndex(in: candidate.novel) else { return nil }
        return "\(index + 1)/\(candidate.novel.chapters.count) 章"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                BrowseDetailLink(destination: .novel(candidate.novel)) {
                    WebNovelCoverView(novel: candidate.novel, width: 54, height: 76, elevated: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("作品主页《\(candidate.novel.title)》")
                VStack(alignment: .leading, spacing: 5) {
                    Text(candidate.novel.title).font(.headline).lineLimit(1)
                    Text(chapterText).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    HStack(spacing: 6) {
                        if let progressLabel { Text(progressLabel).monospacedDigit().lineLimit(1) }
                        Text(WebNovelBookshelfView.relativeTime(candidate.readAt)).lineLimit(1)
                        if !candidate.isFavorited { Text("未收藏").lineLimit(1) }
                    }.font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            ProgressView(value: anchor?.fraction ?? 0).tint(NoveliaStyle.brandGreen)
                .accessibilityLabel("章内进度")
                .opacity(anchor == nil ? 0 : 1)
                .accessibilityHidden(anchor == nil)
            HStack {
                Label(offline ? "本章可离线" : "需联网", systemImage: offline ? "checkmark.circle.fill" : "wifi")
                    .font(.caption).foregroundStyle(offline ? NoveliaStyle.brandGreen : NoveliaStyle.muted)
                Spacer()
                Button(action: onContinue) {
                    Group {
                        if isResolving { ProgressView().tint(.white) }
                        else { Label("继续", systemImage: "book.fill").font(.subheadline.bold()) }
                    }.frame(minWidth: 84, minHeight: 36)
                        .foregroundStyle(.white).background(NoveliaStyle.brandGreen, in: Capsule())
                }.buttonStyle(.plain)
                    .disabled(isResolving)
                    .accessibilityLabel("继续阅读《\(candidate.novel.title)》")
                    .accessibilityIdentifier("web-novel-continue-button-\(candidate.novel.id)")
            }
        }.padding(12).noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
    }
}

// MARK: - 书架列表行

private struct WebNovelShelfRow: View {
    enum BadgeTone { case accent, muted }

    let novel: Novel
    let subtitle: String
    var badgeText: String? = nil
    var badgeTone: BadgeTone = .accent

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            WebNovelCoverView(novel: novel, width: 48, height: 66)
            VStack(alignment: .leading, spacing: 4) {
                Text(novel.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !novel.author.isEmpty {
                    Text(novel.author)
                        .font(NoveliaStyle.fontFootnote)
                        .foregroundStyle(NoveliaStyle.muted)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text(subtitle)
                        .font(NoveliaStyle.fontCaption)
                        .foregroundStyle(NoveliaStyle.muted.opacity(0.9))
                        .lineLimit(1)
                    if let badgeText {
                        Text(badgeText)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(badgeTone == .accent ? NoveliaStyle.brandGreen : NoveliaStyle.muted)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                (badgeTone == .accent ? NoveliaStyle.brandGreen : NoveliaStyle.muted).opacity(0.12),
                                in: Capsule()
                            )
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(NoveliaStyle.muted.opacity(0.45))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusMedium)
        .contentShape(Rectangle())
    }
}

// MARK: - 封面网格单元

private struct WebNovelGridCell: View {
    let novel: Novel
    let subtitle: String
    var badgeText: String? = nil
    var badgeTone: WebNovelShelfRow.BadgeTone = .accent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 用透明占位锁定 96:134 封面比例，避免封面内文字行数不同撑开高度。
            Color.clear
                .aspectRatio(96.0 / 134.0, contentMode: .fit)
                .overlay {
                    WebNovelCoverView(novel: novel, width: nil, height: nil)
                }
                .overlay(alignment: .topTrailing) {
                    if let badgeText {
                        Text(badgeText)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(
                                (badgeTone == .accent ? NoveliaStyle.brandGreen : Color.black.opacity(0.62)),
                                in: Capsule()
                            )
                            .padding(6)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity)

            Text(novel.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(NoveliaStyle.ink)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(height: 34, alignment: .topLeading)
            Text(subtitle)
                .font(NoveliaStyle.fontMicro)
                .foregroundStyle(NoveliaStyle.muted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
    }
}

// MARK: - 续读章节未缓存提示（不自动跳章、不改写进度）

private struct UncachedResumeChapterSheet: View {
    @Environment(\.dismiss) private var dismiss
    let bookTitle: String
    let targetChapterTitle: String?
    let targetChapterIndex: Int?
    let catalog: Novel?
    let cachedChapters: [WebNovelCachedChapterSummary]
    let onSelectCachedChapter: (WebNovelCachedChapterSummary) -> Void
    let onOpenCatalog: (Novel) -> Void

    private var targetLabel: String {
        if let targetChapterTitle, !targetChapterTitle.isEmpty { return "《\(targetChapterTitle)》" }
        if let targetChapterIndex { return "第 \(targetChapterIndex + 1) 章" }
        return "上次阅读章节"
    }

    var body: some View {
        CompatNavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("续读章节未缓存", systemImage: "wifi.slash")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(NoveliaStyle.warning)
                        Text("《\(bookTitle)》的\(targetLabel)尚未下载到本机，当前无法联网加载。为保护你的阅读进度，不会自动跳转到其他章节。")
                            .font(NoveliaStyle.fontBody)
                            .foregroundStyle(NoveliaStyle.muted)
                    }
                    .padding(.vertical, 4)
                }

                if !cachedChapters.isEmpty {
                    Section("手动选择本机已缓存章节") {
                        ForEach(cachedChapters) { entry in
                            Button {
                                onSelectCachedChapter(entry)
                            } label: {
                                HStack {
                                    Text(entry.title)
                                        .font(NoveliaStyle.fontBody)
                                        .foregroundStyle(NoveliaStyle.ink)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(entry.bytes), countStyle: .file))
                                        .font(NoveliaStyle.fontCaption)
                                        .foregroundStyle(NoveliaStyle.muted)
                                }
                            }
                        }
                    }
                } else {
                    Section {
                        Text("本书目前没有已下载的离线章节正文。")
                            .font(NoveliaStyle.fontBody)
                            .foregroundStyle(NoveliaStyle.muted)
                    }
                }

                if let catalog {
                    Section {
                        Button("查看已缓存目录") {
                            onOpenCatalog(catalog)
                        }
                        .foregroundStyle(NoveliaStyle.brandGreen)
                    }
                }
            }
            .navigationTitle("无法离线续读")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 无目录快照时的本机已缓存章节列表

private struct WebNovelLocalCachedChaptersSheet: View {
    @Environment(\.dismiss) private var dismiss
    let book: WebNovelCachedBookItem
    let onSelectChapter: (WebNovelCachedChapterSummary) -> Void

    var body: some View {
        CompatNavigationStack {
            List {
                Section {
                    Text("当前仅保存了本机章节正文，没有完整目录快照。选择以下已缓存章节即可离线阅读。")
                        .font(NoveliaStyle.fontFootnote)
                        .foregroundStyle(NoveliaStyle.muted)
                }
                Section("本机已缓存章节（\(book.cachedChapters.count) 章）") {
                    ForEach(book.cachedChapters) { entry in
                        Button {
                            onSelectChapter(entry)
                        } label: {
                            HStack {
                                Text(entry.title)
                                    .font(NoveliaStyle.fontBody)
                                    .foregroundStyle(NoveliaStyle.ink)
                                    .lineLimit(2)
                                Spacer(minLength: 8)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(entry.bytes), countStyle: .file))
                                    .font(NoveliaStyle.fontCaption)
                                    .monospacedDigit()
                                    .foregroundStyle(NoveliaStyle.muted)
                            }
                        }
                    }
                }
            }
            .navigationTitle(book.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
