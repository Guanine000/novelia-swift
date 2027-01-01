import SwiftUI
import OSLog
import UIKit
import UniformTypeIdentifiers
import ImageIO

@main
struct NoveliaApp: App {
    @StateObject private var services: AppServices

    init() {
        // 开发 API 选择集中在启动组装，功能页面只消费已注入的服务。
        #if DEBUG
        let chosen = ProcessInfo.processInfo.arguments.contains("-architectureValidation")
            ? AppServices.architectureValidation() : AppServices.novelia(configuration: .production)
        _services = StateObject(wrappedValue: chosen)
        #else
        _services = StateObject(wrappedValue: AppServices.novelia(configuration: .production))
        #endif
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        // 同时写入跨启动诊断记录，导出时以此分隔各次启动。
        ShareableLogger(category: "lifecycle").notice("Application launched, version \(version) (\(build))")
        // 简繁修正表约 77 KB，在后台解析一次，避免打开第一章时同步读取资源。
        DispatchQueue.global(qos: .utility).async { ChineseConversionTable.warmUp() }
    }

    var body: some Scene {
        WindowGroup {
            RootView(services: services)
                .textSelection(.enabled)
                #if DEBUG
                .modifier(ArchitectureBrowseViewport())
                #endif
                .overlay(alignment: .topTrailing) {
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-architectureValidation") {
                        ArchitectureValidationIndicator()
                        KeyboardValidationIndicator()
                    }
                    #endif
                }
        }
        .commands { PageKeyboardCommands() }
    }
}

enum AppThemeColor: String, CaseIterable, Identifiable {
    case novelia
    case ocean
    case plum
    case rose
    case amber
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .novelia: "Novelia 绿"
        case .ocean: "海洋蓝"
        case .plum: "柔和紫"
        case .rose: "莓果红"
        case .amber: "琥珀棕"
        case .custom: "自定义"
        }
    }

    var color: Color {
        switch self {
        case .novelia: Color(red: 85 / 255, green: 151 / 255, blue: 117 / 255)
        case .ocean: Color(red: 48 / 255, green: 112 / 255, blue: 153 / 255)
        case .plum: Color(red: 112 / 255, green: 77 / 255, blue: 151 / 255)
        case .rose: Color(red: 176 / 255, green: 70 / 255, blue: 92 / 255)
        case .amber: Color(red: 145 / 255, green: 96 / 255, blue: 31 / 255)
        case .custom: AppThemeColor.novelia.color
        }
    }

    static func color(for rawValue: String, customHex: String) -> Color {
        guard let theme = AppThemeColor(rawValue: rawValue) else { return AppThemeColor.novelia.color }
        return theme == .custom ? color(fromHex: customHex) : theme.color
    }

    static func color(fromHex hex: String) -> Color {
        let normalized = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard normalized.count == 6, let value = UInt64(normalized, radix: 16) else {
            return AppThemeColor.novelia.color
        }
        return Color(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255,
            opacity: 1
        )
    }

    static func hex(from color: Color) -> String {
        let uiColor = UIColor(color)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return "559775"
        }
        // 系统取色器可返回广色域分量，限制到 sRGB 字节，确保主题和标注都写入六位 RGB。
        return String(
            format: "%02X%02X%02X",
            Int((min(1, max(0, red)) * 255).rounded()),
            Int((min(1, max(0, green)) * 255).rounded()),
            Int((min(1, max(0, blue)) * 255).rounded())
        )
    }
}

/// 界面底色预设：只调整浅色模式的纸面底色，深色模式保持现有近黑配色。
/// 卡片保持白色，与各档纸面都能保持层次；选择保存在本机，不参与同步。
enum AppPaperStyle: String, CaseIterable, Identifiable {
    case gray
    case cream
    case parchment
    case sage

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gray: "浅灰（默认）"
        case .cream: "米白"
        case .parchment: "羊皮纸"
        case .sage: "淡豆沙绿"
        }
    }

    /// 紧凑短名，用于横向纸面色卡预览。
    var shortTitle: String {
        switch self {
        case .gray: "浅灰"
        case .cream: "米白"
        case .parchment: "羊皮纸"
        case .sage: "豆沙绿"
        }
    }

    /// 浅色模式的页面底色。
    var lightPaper: UIColor {
        switch self {
        case .gray: UIColor(red: 0.949, green: 0.949, blue: 0.965, alpha: 1)
        case .cream: UIColor(red: 0.98, green: 0.97, blue: 0.94, alpha: 1)
        case .parchment: UIColor(red: 0.955, green: 0.925, blue: 0.865, alpha: 1)
        case .sage: UIColor(red: 0.925, green: 0.955, blue: 0.935, alpha: 1)
        }
    }

    /// 选择器里的色卡颜色（浅色纸面）。
    var swatchColor: Color {
        Color(lightPaper)
    }

    static func from(storedValue: String?) -> AppPaperStyle {
        storedValue.flatMap(AppPaperStyle.init(rawValue:)) ?? .gray
    }
}

enum NoveliaStyle {
    static var brandGreen: Color { .accentColor }

    /// 主文字色（深色下近白）。
    static var ink: Color {
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(white: 0.92, alpha: 1)
                : UIColor(red: 0.15, green: 0.17, blue: 0.20, alpha: 1)
        })
    }

    /// 次要文字色（深色下提亮）。
    static var muted: Color {
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(white: 0.65, alpha: 1)
                : UIColor(red: 0.48, green: 0.49, blue: 0.52, alpha: 1)
        })
    }

    /// 页面底色（浅色=按「我的 → 界面」的界面底色预设，深色=近黑或纯黑 OLED）。
    static var paper: Color {
        Color(uiColor: UIColor { trait in
            guard trait.userInterfaceStyle == .dark else {
                return AppPaperStyle.from(storedValue: UserDefaults.standard.string(forKey: SettingsKey.appPaperStyle)).lightPaper
            }
            return UserDefaults.standard.bool(forKey: SettingsKey.appDarkOLED)
                ? .black
                : UIColor(red: 0.10, green: 0.10, blue: 0.11, alpha: 1)
        })
    }

    /// 卡片/列表行底色（浅色=白，深色=深灰或 OLED 极暗灰）；与两档纸面都能保持层次。
    static var card: Color {
        Color(uiColor: UIColor { trait in
            guard trait.userInterfaceStyle == .dark else { return .white }
            return UserDefaults.standard.bool(forKey: SettingsKey.appDarkOLED)
                ? UIColor(red: 0.09, green: 0.09, blue: 0.10, alpha: 1)
                : UIColor(red: 0.17, green: 0.17, blue: 0.18, alpha: 1)
        })
    }

    static func accent(for value: NovelAccent) -> Color {
        switch value {
        case .plum: Color(red: 0.47, green: 0.35, blue: 0.58)
        case .ocean: Color(red: 0.27, green: 0.52, blue: 0.66)
        case .moss: Color(red: 0.36, green: 0.52, blue: 0.40)
        }
    }

    // MARK: 设计 token

    /// 圆角三档：小用于行内胶囊与缩略图，中用于卡片与输入框，大用于大面板。
    /// 新代码一律取这三档；既有孤值（7、13–15、17–24）待逐处确认后再收敛，不盲改。
    static let radiusSmall: CGFloat = 8
    static let radiusMedium: CGFloat = 12
    static let radiusLarge: CGFloat = 16

    /// 错误/破坏性操作的语义色，当前与系统 `.red` 一致；调整主题时只改这里。
    static let danger = Color.red
    /// 需要注意但尚未失败的状态（如云端文件缺失、自动同步不可靠提示）。
    static let warning = Color.orange

    /// 常用四档系统字号。名称只表示档位不强制语义；带 `weight`/`design` 的
    /// 组合（如等宽进度文字）继续手写，等出现稳定模式再考虑收进 token。
    static let fontMicro = Font.system(size: 10)
    static let fontCaption = Font.system(size: 11)
    static let fontFootnote = Font.system(size: 12)
    static let fontBody = Font.system(size: 13)

    /// 极细描边色：浅色纸面下勾勒卡片边缘，深色下柔和分隔层次。
    static var hairline: Color {
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(white: 1, alpha: 0.09)
                : UIColor(white: 0, alpha: 0.06)
        })
    }

    /// 轻弥散投影色：浅色下提供纸面浮起感，深色下收弱避免发灰。
    static var cardShadowColor: Color {
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(white: 0, alpha: 0.24)
                : UIColor(white: 0, alpha: 0.05)
        })
    }
}

/// 轻量触觉反馈，统一用于书签、主题切换、筛选与翻页微交互。
@MainActor
enum NoveliaHaptics {
    static func light() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
    }

    static func selection() {
        let generator = UISelectionFeedbackGenerator()
        generator.selectionChanged()
    }
}

extension View {
    /// 统一纸面卡片样式：连续曲率圆角 + 极细描边（列表滚动中不加离屏投影，避免掉帧）。
    func noveliaCard(cornerRadius: CGFloat = NoveliaStyle.radiusLarge, isSelected: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .background(NoveliaStyle.card, in: shape)
            .overlay(
                shape.stroke(
                    isSelected ? NoveliaStyle.brandGreen : NoveliaStyle.hairline,
                    lineWidth: isSelected ? 2 : 0.75
                )
                .allowsHitTesting(false)
            )
    }

    /// 实体书封面质感：左侧书脊微高光与压痕 + 0.5pt 内描边；仅非滚动头图（`elevated: true`）叠加单层轻投影。
    @ViewBuilder
    func noveliaBookCoverStyle(cornerRadius: CGFloat = NoveliaStyle.radiusSmall, elevated: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let styled = self
            .overlay(alignment: .leading) {
                LinearGradient(
                    colors: [.white.opacity(0.24), .black.opacity(0.12), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 4)
                .allowsHitTesting(false)
            }
            .clipShape(shape)
            .overlay(
                shape.stroke(Color.primary.opacity(0.10), lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
        if elevated {
            styled.shadow(color: .black.opacity(0.14), radius: 6, x: 0, y: 3)
        } else {
            styled
        }
    }
}

/// 轻量首屏加载骨架条：低频呼吸动画、无离屏投影，兼容 iOS 15+。
struct NoveliaSkeletonBlock: View {
    var width: CGFloat? = nil
    var height: CGFloat = 14
    var cornerRadius: CGFloat = NoveliaStyle.radiusSmall
    @State private var isDimmed = false

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(NoveliaStyle.muted.opacity(isDimmed ? 0.10 : 0.20))
            .frame(maxWidth: width == nil ? .infinity : width, alignment: .leading)
            .frame(height: height)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true)) {
                    isDimmed = true
                }
            }
            .accessibilityHidden(true)
    }
}

/// 轻量纸面列表骨架卡：用于发现、文库、论坛首屏加载，减少空白跳动。
struct NoveliaListSkeletonCard: View {
    var showsCover = true

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            if showsCover {
                NoveliaSkeletonBlock(width: 68, height: 94, cornerRadius: NoveliaStyle.radiusSmall)
            }
            VStack(alignment: .leading, spacing: 9) {
                NoveliaSkeletonBlock(height: 16)
                NoveliaSkeletonBlock(width: 150, height: 12)
                NoveliaSkeletonBlock(height: 12)
                NoveliaSkeletonBlock(width: 110, height: 11)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
        .accessibilityHidden(true)
    }
}

/// 统一挂载 RootView 持有的全部环境对象与主题色（不含副作用修饰符）。
/// 供 RootView 及 Mac Catalyst 的 `NavigationSplitView` 详情列 / 全窗口阅读器复用，
/// 避免 SwiftUI 8 子托管控制器内弹出 `.sheet` 时丢失 `@EnvironmentObject`。
struct RootEnvironmentModifier: ViewModifier {
    let services: AppServices
    let auth: AccountAuthStore
    let forumAuth: ForumAuthStore
    let favorites: FavoritesStore
    let readingHistory: ReadingHistoryStore
    let shelfPreferences: ShelfPreferences
    let downloadQueue: DownloadQueue
    let wenkuIntake: WenkuEPUBIntake
    let wenkuDownloads: WenkuLocalLibraryStore
    let wenkuStore: WenkuStore
    let webNovelDownloads: WebNovelDownloadStore
    let webDAVSync: WebDAVSyncStore
    let libraryWordCounts: LibraryWordCountStore
    let updates: NoveliaUpdateStore
    let incomingDocuments: IncomingDocumentCoordinator
    let tintColor: Color

    func body(content: Content) -> some View {
        content
            .tint(tintColor)
            .environmentObject(services)
            .environmentObject(services.readerDependencies)
            .environmentObject(services.libraryDependencies)
            .environmentObject(services.communityDependencies)
            .environmentObject(services.syncDependencies)
            .environmentObject(services.discoverDependencies)
            .environmentObject(services.wenkuDependencies)
            .environmentObject(services.settingsDependencies)
            .environmentObject(services.local.readerSettings)
            .environmentObject(services.local.readerSettings.offlineChapterBatch)
            .environmentObject(services.local.library)
            .environmentObject(services.local.cloudBooks)
            .environmentObject(services.local.statistics)
            .environmentObject(services.local.recording)
            .environmentObject(services.local.blockedTags)
            .environmentObject(services.local.backgrounds)
            .environmentObject(auth)
            .environmentObject(forumAuth)
            .environmentObject(favorites)
            .environmentObject(readingHistory)
            .environmentObject(shelfPreferences)
            .environmentObject(downloadQueue)
            .environmentObject(wenkuIntake)
            .environmentObject(wenkuDownloads)
            .environmentObject(wenkuStore)
            .environmentObject(webNovelDownloads)
            .environmentObject(webDAVSync)
            .environmentObject(libraryWordCounts)
            .environmentObject(updates)
            .environmentObject(incomingDocuments)
            .environment(\.speechHandoff, services.speechHandoff)
            #if targetEnvironment(macCatalyst)
            .environment(\.rootEnvironmentBridge, RootEnvironmentBridge { view in
                AnyView(view.modifier(self))
            })
            #endif
    }
}

struct RootView: View {
    private static let lifecycleLogger = ShareableLogger(category: "lifecycle")
    private static func phaseName(_ phase: ScenePhase) -> String {
        switch phase {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
    }
    @ObservedObject private var services: AppServices
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(SettingsKey.appThemeColor) private var appThemeColorRaw = AppThemeColor.novelia.rawValue
    @AppStorage(SettingsKey.appThemeCustomHex) private var appThemeCustomHex = "559775"
    @Environment(\.openURL) private var openURL
    @AppStorage(NoveliaUpdateStore.enabledKey) private var checksUpdates = true
    @StateObject private var updates = NoveliaUpdateStore()
    @StateObject private var incomingDocuments = IncomingDocumentCoordinator()
    @StateObject private var auth: AccountAuthStore
    @StateObject private var forumAuth: ForumAuthStore
    @StateObject private var favorites: FavoritesStore
    @StateObject private var readingHistory: ReadingHistoryStore
    @StateObject private var shelfPreferences = ShelfPreferences(
        root: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NetworkShelf", isDirectory: true))
    @StateObject private var wenkuIntake = WenkuEPUBIntake()
    @StateObject private var downloadQueue: DownloadQueue
    @StateObject private var wenkuDownloads: WenkuLocalLibraryStore
    @StateObject private var wenkuStore: WenkuStore
    @StateObject private var webNovelDownloads: WebNovelDownloadStore
    @StateObject private var webDAVSync: WebDAVSyncStore
    @StateObject private var libraryWordCounts = LibraryWordCountStore()
    @AppStorage(SettingsKey.tabBarOrder) private var tabOrderRaw = ""
    /// 启动时按“我的 → 自定义底栏”的设置选中页面；之后只记录用户的切换。
    @State private var selectedTab = AppTabLayout.initialTab(
        launch: AppLaunchTab(rawValue: UserDefaults.standard.string(forKey: SettingsKey.tabBarLaunch)),
        lastSelected: UserDefaults.standard.string(forKey: SettingsKey.tabBarLastSelected),
        order: AppTabLayout.order(from: UserDefaults.standard.string(forKey: SettingsKey.tabBarOrder))
    )
    /// 界面底色预设。持有它让根视图在换档时重渲染，纸面与卡片的动态色随之刷新。
    @AppStorage(SettingsKey.appPaperStyle) private var paperStyleRaw = AppPaperStyle.gray.rawValue
    /// 深色模式纯黑 OLED 开关；持有它使切换时立即重渲染动态纸面色。
    @AppStorage(SettingsKey.appDarkOLED) private var appDarkOLED = false

    init(services: AppServices) {
        self.services = services
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let queue = DownloadQueue(snapshotURL: support?.appendingPathComponent("DownloadQueue-v1.plist"))
        #if DEBUG
        seedValidationDownloads(queue)
        #endif
        _downloadQueue = StateObject(wrappedValue: queue)
        _webDAVSync = StateObject(wrappedValue: services.local.sync)
        _favorites = StateObject(wrappedValue: FavoritesStore(api: services.api.favorites, session: services.account))
        _readingHistory = StateObject(wrappedValue: ReadingHistoryStore(api: services.api.history, session: services.account))
        _wenkuDownloads = StateObject(wrappedValue: WenkuLocalLibraryStore(downloadQueue: queue))
        _wenkuStore = StateObject(wrappedValue: WenkuStore(api: services.api.wenku, favorites: services.api.favorites, session: services.account))
        _webNovelDownloads = StateObject(wrappedValue: WebNovelDownloadStore(api: services.api.downloads, downloadQueue: queue, prepareTXTUpdate: { old, new in
            try await services.local.readerSettings.prepareTXTUpdate(old: old, new: new, rules: TXTChapterRuleStore.shared.configuration)
        }, prepareEPUBUpdate: { book, old, new in
            try await WebNovelEPUBUpdate.prepare(book: book, old: old, new: new, local: services.local)
        }))
        _auth = StateObject(wrappedValue: services.account)
        _forumAuth = StateObject(wrappedValue: services.forumAccount)
    }

    private var tabOrder: [AppTab] { AppTabLayout.order(from: tabOrderRaw) }

    /// 调试/自动化入口：Debug 构建中 `-openEPUBPrototype` 启动参数直接打开样例书。
    private var opensSampleReaderDirectly: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-openEPUBPrototype")
        #else
        false
        #endif
    }

    @ViewBuilder
    private func tabContent(_ tab: AppTab) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad && (tab == .library || tab == .discover || tab == .community) {
            switch tab {
            case .library:
                BrowseNavigationRoot { LibraryView() }
            case .discover:
                BrowseNavigationRoot { DiscoverHomeView() }
            case .community:
                BrowseNavigationRoot(
                    emptyTitle: "选择一个帖子",
                    emptySystemImage: "bubble.left.and.bubble.right",
                    emptyDescription: "从左侧列表选择帖子，查看正文与评论。",
                    navigationTitle: "帖子详情"
                ) { ForumView() }
            case .me:
                CompatNavigationStack { SettingsView() }
            }
        } else {
            CompatNavigationStack {
                switch tab {
                case .library: LibraryView()
                case .discover: DiscoverHomeView()
                case .community: ForumView()
                case .me: SettingsView()
                }
            }
        }
    }

    private var tabViewRoot: some View {
        TabView(selection: $selectedTab) {
            ForEach(tabOrder) { tab in
                tabContent(tab)
                // 由标签页内容的安全区承载，避免跨页听书条覆盖直板机底部标签栏。
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    SpeechMiniBarHost(store: services.speechHandoff)
                }
                .background(NoveliaStyle.paper.ignoresSafeArea())
                .tabItem { Label(tab.title, systemImage: tab.systemImage) }
                .tag(tab)
            }
        }
        // 调整顺序后整体重建底栏；就地重排时系统底栏的图标不会随标题更新。
        .id(tabOrderRaw)
    }

    private var rootEnvironment: RootEnvironmentModifier {
        RootEnvironmentModifier(
            services: services,
            auth: auth,
            forumAuth: forumAuth,
            favorites: favorites,
            readingHistory: readingHistory,
            shelfPreferences: shelfPreferences,
            downloadQueue: downloadQueue,
            wenkuIntake: wenkuIntake,
            wenkuDownloads: wenkuDownloads,
            wenkuStore: wenkuStore,
            webNovelDownloads: webNovelDownloads,
            webDAVSync: webDAVSync,
            libraryWordCounts: libraryWordCounts,
            updates: updates,
            incomingDocuments: incomingDocuments,
            tintColor: AppThemeColor.color(for: appThemeColorRaw, customHex: appThemeCustomHex)
        )
    }

    var body: some View {
        Group {
            #if targetEnvironment(macCatalyst)
            if #available(iOS 16, *) {
                MacNavigationRoot(
                    selectedTab: $selectedTab,
                    tabOrder: tabOrder,
                    speechHandoff: services.speechHandoff,
                    rootEnvironment: rootEnvironment
                )
            } else {
                tabViewRoot
            }
            #else
            tabViewRoot
            #endif
        }
        .onValueChange(of: selectedTab) { _, tab in
            UserDefaults.standard.set(tab.rawValue, forKey: SettingsKey.tabBarLastSelected)
        }
        // 从迷你条发起「回到书内朗读处」：书库标签负责按书籍身份打开对应书籍。
        .onReceive(services.speechHandoff.$openRequest) { request in
            if request != nil { selectedTab = .library }
        }
        // “用 Novelia 打开”/文件分享：先切到书库，再由书库的导入模型消费。
        .onOpenURL { url in
            guard url.isFileURL else { return }
            incomingDocuments.receive(url)
            selectedTab = .library
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        // 纸面/卡片的动态色提供器只在视图重新求值时重新解析；换底色预设时用行身份
        // 重建整棵 TabView 让全部界面立即跟随（tab 选择状态在本视图上，不受影响）。
        .id(paperStyleRaw)
        .modifier(rootEnvironment)
        .task(id: downloadQueue.pendingIntakes.map(\.id)) { await wenkuIntake.refresh(downloadQueue) }
        .background(WenkuIntakeAnchor(intake: wenkuIntake, tint: AppThemeColor.color(for: appThemeColorRaw, customHex: appThemeCustomHex)).frame(width: 0, height: 0))
        .modifier(WebDAVAutoSyncTriggers(sync: webDAVSync, web: webNovelDownloads, wenku: wenkuDownloads,
                                         library: services.local.library, blockedTags: services.local.blockedTags,
                                         identityMaps: services.local.readerSettings.webEPUBMaps, bookmarks: services.local.bookmarks,
                                         annotations: services.local.annotations,
                                         readerSettings: services.local.readerSettings,
                                         characters: services.local.readerSettings.characters))
        #if DEBUG
        .task { await RecoveryFixture.run(services.local, web: webNovelDownloads, wenku: wenkuDownloads) }
        #endif
        .task { if services.performsUpdateChecks { await updates.check() } }
        .task(id: auth.sessionIdentity) {
            services.local.readerSettings.offlineChapterBatch.accountDidChange(to: auth.offlineAccountScope)
            shelfPreferences.activate(auth.offlineAccountScope)
            let scope = auth.offlineAccountScope
            downloadQueue.syncAccountScope(scope)
            downloadQueue.restore(scope: scope) { request in
                // 网络小说首次下载恢复时按原件入库；文库恢复仍由窗口确认。
                switch request {
                case let .web(book, mode, source, file):
                    webNovelDownloads.startDownload(book, mode: mode, translationSource: source, file: file)
                case let .update(book, mode, source):
                    webNovelDownloads.restoreUpdate(book, configuration: mode.map {
                        WebNovelEPUBUpdateConfiguration(mode: $0, translationSource: source)
                    })
                case let .volume(volume):
                    wenkuDownloads.startVolume(volume, api: services.api.downloads, intake: wenkuIntake)
                case let .chapters(book, indices, update, subtitle):
                    let settings = services.local.readerSettings
                    let identity = auth.sessionIdentity
                    settings.offlineChapterBatch.start(book: book, indices: indices, update: update, subtitle: subtitle,
                        account: scope, cache: settings.offlineChapters, service: services.api.content, queue: downloadQueue
                    ) { [auth] in auth.offlineAccountScope == scope && auth.sessionIdentity == identity }
                }
            }
            #if DEBUG
            // 用超过文件并发上限的三个真实队列任务验证等待确认期间仍可下载。
            if ProcessInfo.processInfo.arguments.contains("-architectureValidation"),
               ProcessInfo.processInfo.arguments.contains("-architectureBatchIntake"),
               Bundle.main.bundleIdentifier == "cc.novelia.ios.architecture-validation" {
                for number in 1...3 {
                    if number == 2, ProcessInfo.processInfo.arguments.contains("-architectureAppendIntake") {
                        try? await Task.sleep(nanoseconds: 7_000_000_000)
                        guard !Task.isCancelled else { return }
                    }
                    let name = "第 \(number) 卷.epub"
                    let filename = WenkuEPUBMode.translated.websiteDownloadFilename(volumeId: name, translationsMode: .priority, translators: [.gpt])
                    let volume = DownloadRequestSnapshot.Volume(parentID: "intake", parentTitle: "架构验证文库", volumeID: name,
                        filename: filename, title: "架构验证文库 · \(name)", mode: "zh", translator: "gpt",
                        packaging: "priority", translators: ["gpt"], authors: [])
                    wenkuDownloads.startVolume(volume, api: services.api.downloads, intake: wenkuIntake)
                }
            }
            #endif
            // 启动与切换账号只同步本地缓存与账号隔离状态，不自动全量拉取云端收藏，
            // 避免冷启动发出过多翻页请求；进入收藏页或详情操作时再按需拉取。
            readingHistory.syncAccount(auth.username)
            favorites.syncAccount(auth.username)
            wenkuStore.syncFavoriteAccount(auth.username)
        }
        .onValueChange(of: checksUpdates) { _, enabled in
            if enabled && services.performsUpdateChecks { Task { await updates.check(force: true) } }
            else { updates.release = nil }
        }
        .alert("发现新版本", isPresented: Binding(
            get: { updates.release != nil },
            set: { if !$0 { updates.release = nil } }
        ), presenting: updates.release) { release in
            // 「查看更新」打开已经过来源检查的 Release 页，说明和安装包都在该页。「稍后」只关闭本次提示。
            Button("查看更新") { if let url = release.downloadPage { openURL(url) } }
            Button("稍后", role: .cancel) { updates.release = nil }
            Button("忽略此版本") { updates.ignore(release) }
        } message: { release in
            // 摘要已是纯文本。verbatim 避免把残留符号再当成 Markdown。
            Text(verbatim: release.updatePromptMessage)
        }
        .task {
            auth.forumAuth = forumAuth
            forumAuth.accountAuth = auth
            await NoveliaSessionRenewal.shared.register(app: "n") { [weak auth] in
                guard let auth, await auth.refreshSession() else { return nil }
                return auth.accessToken
            }
            await NoveliaSessionRenewal.shared.register(app: "f") { [weak forumAuth] in
                guard let forumAuth, await forumAuth.refreshSession() else { return nil }
                return await MainActor.run { forumAuth.accessToken }
            }
            await restoreSessions()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            // 内存紧张时系统可能结束 Readium 的 WebContent 进程，章节随之重建，是跳页的常见诱因。
            Self.lifecycleLogger.notice(ReaderDiagnosticMessage.memoryWarning())
        }
        .onValueChange(of: scenePhase) { _, phase in
            // 切换前后台会触发阅读器截图与重排，记录时间点以便与阅读日志对照。
            Self.lifecycleLogger.notice(ReaderDiagnosticMessage.scenePhase(Self.phaseName(phase)))
            if phase != .active { services.speechHandoff.session?.flushResumePoint() }
            if phase == .active { Task { await restoreSessions() } }
        }
        .sheet(isPresented: $auth.isLoginPresented) {
            NoveliaLoginSheet(auth: auth)
                .modifier(rootEnvironment)
        }
        .fullScreenCover(isPresented: .constant(opensSampleReaderDirectly)) {
            // 全屏呈现不继承上面注入的环境对象，阅读器需要的对象在此单独注入。
            CompatNavigationStack {
                EPUBReaderHost(initialURL: nil)
            }
            .environmentObject(services)
            .environmentObject(services.readerDependencies)
            .environment(\.speechHandoff, services.speechHandoff)
            .environmentObject(services.local.readerSettings)
            .environmentObject(services.local.readerSettings.offlineChapterBatch)
            .environmentObject(services.local.recording)
            .environmentObject(services.local.blockedTags)
            .environmentObject(services.local.backgrounds)
            // 全屏呈现不继承 TabView 上的 tint；不补主题色时验证用直达阅读器的强调色会退回系统蓝。
            .tint(AppThemeColor.color(for: appThemeColorRaw, customHex: appThemeCustomHex))
        }
    }

    private func restoreSessions() async {
        if auth.username != nil || forumAuth.username != nil {
            if auth.username == nil || forumAuth.username != auth.username {
                _ = await auth.establishUnifiedSession()
                return
            }
        }
        _ = await NoveliaSessionRenewal.shared.token(app: "n", current: auth.accessToken)
        _ = await NoveliaSessionRenewal.shared.token(app: "f", current: forumAuth.accessToken)
    }

}
