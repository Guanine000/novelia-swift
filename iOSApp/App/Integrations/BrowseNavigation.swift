import SwiftUI
import UIKit

/// 浏览选择只保存页面目标；账号、书库、进度等实例仍由 AppServices 和 RootView 持有。
enum BrowseDestination: Identifiable {
    case library(LibraryBook)
    case novel(Novel)
    case wenku(WenkuNovelOutline)
    case forumPost(Int64)

    var id: String {
        switch self {
        case .library(let book): "library:" + book.key
        case .novel(let novel): "novel:" + novel.id
        case .wenku(let novel): "wenku:" + novel.id
        case .forumPost(let id): "forum:\(id)"
        }
    }
}

/// iPad 浏览器发起完整窗口阅读；手机没有此环境动作，继续沿用原有导航链接。
enum BrowseReadingDestination: Identifiable {
    case library(LibraryBook)
    case online(Novel, Int)
    var id: String {
        switch self {
        case .library(let book): "library:" + book.key
        case .online(let novel, let chapter): "online:\(novel.id):\(chapter)"
        }
    }
}

/// 每次关闭阅读都产生一次定位请求，确保最近阅读排序变化后仍能找到刚才的书。
struct BrowseReadingReturn: Equatable {
    let id = UUID()
    let bookKey: String
}
private struct BrowseReadingReturnKey: EnvironmentKey {
    static let defaultValue: BrowseReadingReturn? = nil
}
private struct BrowseSelectionKey: EnvironmentKey {
    static let defaultValue: ((BrowseDestination) -> Void)? = nil
}
private struct BrowseSelectedIDKey: EnvironmentKey {
    static let defaultValue: String? = nil
}
private struct BrowseReadingKey: EnvironmentKey {
    static let defaultValue: ((BrowseReadingDestination) -> Void)? = nil
}
extension EnvironmentValues {
    var browseReadingReturn: BrowseReadingReturn? {
        get { self[BrowseReadingReturnKey.self] }
        set { self[BrowseReadingReturnKey.self] = newValue }
    }
    var browseSelection: ((BrowseDestination) -> Void)? {
        get { self[BrowseSelectionKey.self] }
        set { self[BrowseSelectionKey.self] = newValue }
    }
    var browseSelectedID: String? {
        get { self[BrowseSelectedIDKey.self] }
        set { self[BrowseSelectedIDKey.self] = newValue }
    }
    var browseReading: ((BrowseReadingDestination) -> Void)? {
        get { self[BrowseReadingKey.self] }
        set { self[BrowseReadingKey.self] = newValue }
    }
}

/// 侧栏中的二级列表留在同一列，并显式传递选择动作；系统导航目标不能继承右列的空动作。
struct BrowseListLink<Destination: View, Label: View>: View {
    @Environment(\.browseSelection) private var select
    @Environment(\.browseSelectedID) private var selectedID
    let destination: () -> Destination
    let label: () -> Label
    var body: some View {
        NavigationLink {
            destination()
                .environment(\.browseSelection, select)
                .environment(\.browseSelectedID, selectedID)
        } label: { label() }
        .isDetailLink(false)
    }
}

/// 列表中的详情入口：分栏列表提交选择，其余页面仍可在所在导航栈内继续查看详情。
struct BrowseDetailLink<Label: View>: View {
    @Environment(\.browseSelection) private var select
    @Environment(\.browseSelectedID) private var selectedID
    let destination: BrowseDestination
    let label: () -> Label
    var body: some View {
        Group {
            if let select {
                Button { select(destination) } label: { label() }
            } else {
                NavigationLink { BrowseDetailContent(destination: destination) } label: { label() }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: NoveliaStyle.radiusLarge)
            .stroke(selectedID == destination.id ? NoveliaStyle.brandGreen : .clear, lineWidth: 2)
            .allowsHitTesting(false))
        .hoverEffect(.highlight)
        .accessibilityAddTraits(selectedID == destination.id ? .isSelected : [])
    }
}

struct BrowseReadingLink<Label: View>: View {
    @Environment(\.browseReading) private var present
    let destination: BrowseReadingDestination
    let label: () -> Label
    var body: some View {
        if let present {
            Button { present(destination) } label: { label() }
        } else {
            NavigationLink { BrowseReadingContent(destination: destination) } label: { label() }
        }
    }
}

private struct BrowseReadingContent: View {
    let destination: BrowseReadingDestination
    var body: some View {
        switch destination {
        case .library(let book): LibraryReaderDestination(book: book)
        case .online(let novel, let chapter): ReaderView(novel: novel, startingAt: chapter)
        }
    }
}

/// 滚动阅读原本依赖压栈后的系统返回键；全窗口展示时由覆盖层提供明确的关闭动作。
private struct BrowseReadingPresentation: View {
    @Environment(\.dismiss) private var dismiss
    let services: AppServices
    let destination: BrowseReadingDestination
    var body: some View {
        CompatNavigationStack {
            BrowseReadingContent(destination: destination)
                .environment(\.readerCloseAction, { dismiss() })
                .toolbar {
                    ToolbarItem(placement: .compatTopBarLeading) {
                        Button { dismiss() } label: { Image(systemName: "chevron.left") }
                            .accessibilityLabel("返回")
                    }
                }
        }
        // 全屏覆盖层及其内部 sheet 在 Mac Catalyst / SwiftUI 8 下不会稳定继承根视图环境对象，此处显式补齐。
        .environmentObject(services)
        .environmentObject(services.readerDependencies)
        .environmentObject(services.libraryDependencies)
        .environmentObject(services.local.readerSettings)
        .environmentObject(services.local.readerSettings.offlineChapterBatch)
        .environmentObject(services.local.library)
        .environmentObject(services.local.cloudBooks)
        .environmentObject(services.local.statistics)
        .environmentObject(services.local.recording)
        .environmentObject(services.local.blockedTags)
        .environmentObject(services.local.backgrounds)
        .environment(\.speechHandoff, services.speechHandoff)
    }
}

private struct BrowseDetailContent: View {
    let destination: BrowseDestination
    var body: some View {
        switch destination {
        case .library(let book): LibraryBookDetailView(book: book, embedded: true)
        case .novel(let novel): NovelDetailView(novel: novel)
        case .wenku(let novel): WenkuDetailView(outline: novel)
        case .forumPost(let postID): ForumPostDetailView(postID: postID)
        }
    }
}

/// 每个标签持有自己的选择和阅读展示；尺寸与横竖屏变化只交给系统分栏容器处理，不切换视图树。
/// iPad 竖屏（高度大于宽度）按紧凑单栏展示，避免左右并排挤压正文与列表；横屏恢复左右两栏。
struct BrowseNavigationRoot<Master: View>: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var libraryState: LibraryStateStore
    @State private var selection: BrowseDestination?
    @State private var reading: BrowseReadingDestination?
    @State private var readingBook: LibraryBook?
    @State private var readingBookKey: String?
    @State private var readingReturn: BrowseReadingReturn?
    var emptyTitle = "选择一本书"
    var emptySystemImage = "book"
    var emptyDescription = "从左侧列表选择书籍，查看详情或开始阅读。"
    var navigationTitle = "书籍详情"
    let master: () -> Master

    var body: some View {
        GeometryReader { geometry in
            let usesSingleColumn = horizontalSizeClass == .compact
                || (geometry.size.width > 0 && geometry.size.height > geometry.size.width)
            Group {
                if #available(iOS 17, *) {
                    ModernBrowseSplit(selection: $selection,
                                      usesSingleColumn: usesSingleColumn,
                                      contentSizeClass: horizontalSizeClass,
                                      emptyTitle: emptyTitle, emptySystemImage: emptySystemImage,
                                      emptyDescription: emptyDescription, navigationTitle: navigationTitle, master: master)
                } else {
                    LegacyBrowseSplit(selection: $selection,
                                      usesSingleColumn: usesSingleColumn,
                                      contentSizeClass: horizontalSizeClass,
                                      emptyTitle: emptyTitle, emptySystemImage: emptySystemImage,
                                      emptyDescription: emptyDescription, navigationTitle: navigationTitle, master: master)
                }
            }
            .environment(\.horizontalSizeClass, usesSingleColumn ? .compact : horizontalSizeClass)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .environment(\.browseReading, { destination in
            if case .library(let book) = destination {
                libraryState.markOpened(book)
                readingBook = book
                readingBookKey = book.key
            } else {
                readingBook = nil
                readingBookKey = nil
            }
            reading = destination
        })
        .environment(\.browseReadingReturn, readingReturn)
        .environment(\.keyboardPageActive, reading == nil)
        .fullScreenCover(item: $reading, onDismiss: {
            libraryState.reloadPositions(books: readingBook.map { [$0] })
            if let readingBookKey { readingReturn = BrowseReadingReturn(bookKey: readingBookKey) }
        }) { destination in
            BrowseReadingPresentation(services: services, destination: destination)
                .environment(\.browseSelection, nil)
                .environment(\.browseReading, nil)
                .environment(\.keyboardPageActive, true)
        }
    }
}

@available(iOS 17, *)
private struct ModernBrowseSplit<Master: View>: View {
    @Binding var selection: BrowseDestination?
    let usesSingleColumn: Bool
    let contentSizeClass: UserInterfaceSizeClass?
    @State private var visibility = NavigationSplitViewVisibility.all
    @State private var compactColumn = NavigationSplitViewColumn.sidebar
    let emptyTitle: String
    let emptySystemImage: String
    let emptyDescription: String
    let navigationTitle: String
    let master: () -> Master

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $compactColumn) {
            CompatNavigationStack { master() }
                .environment(\.horizontalSizeClass, contentSizeClass)
                .environment(\.browseSelection, { selection = $0; compactColumn = .detail })
                .environment(\.browseSelectedID, usesSingleColumn ? nil : selection?.id)
                .navigationSplitViewColumnWidth(min: 280, ideal: 360, max: 440)
        } detail: {
            CompatNavigationStack {
                BrowseSelectedDetail(selection: selection, emptyTitle: emptyTitle, emptySystemImage: emptySystemImage,
                                     emptyDescription: emptyDescription, navigationTitle: navigationTitle)
            }
            .id(selection?.id)
            .environment(\.horizontalSizeClass, contentSizeClass)
            .environment(\.browseSelection, nil)
        }
        .navigationSplitViewStyle(.balanced)
    }
}

/// iOS 15/16 使用系统双列 NavigationView，隐藏链接同时承担窄窗口的压栈和返回。
private struct LegacyBrowseSplit<Master: View>: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Binding var selection: BrowseDestination?
    let usesSingleColumn: Bool
    let contentSizeClass: UserInterfaceSizeClass?
    @State private var showsDetail = false
    let emptyTitle: String
    let emptySystemImage: String
    let emptyDescription: String
    let navigationTitle: String
    let master: () -> Master

    var body: some View {
        NavigationView {
            master()
                .environment(\.horizontalSizeClass, contentSizeClass)
                .environment(\.browseSelection, { selection = $0; showsDetail = true })
                .environment(\.browseSelectedID, usesSingleColumn ? nil : selection?.id)
                .background {
                    NavigationLink(isActive: $showsDetail) {
                        BrowseSelectedDetail(selection: selection, emptyTitle: emptyTitle, emptySystemImage: emptySystemImage,
                                             emptyDescription: emptyDescription, navigationTitle: navigationTitle)
                            .id(selection?.id)
                            .environment(\.horizontalSizeClass, contentSizeClass)
                            .environment(\.browseSelection, nil)
                    } label: { EmptyView() }
                    .hidden()
                }
            BrowseSelectedDetail(selection: nil, emptyTitle: emptyTitle, emptySystemImage: emptySystemImage,
                                 emptyDescription: emptyDescription, navigationTitle: navigationTitle)
                .environment(\.horizontalSizeClass, contentSizeClass)
        }
        .navigationViewStyle(.columns)
        .onValueChange(of: horizontalSizeClass) { _, value in
            if value == .regular, selection != nil { showsDetail = true }
        }
    }
}

private struct BrowseSelectedDetail: View {
    let selection: BrowseDestination?
    let emptyTitle: String
    let emptySystemImage: String
    let emptyDescription: String
    let navigationTitle: String
    var body: some View {
        Group {
            if let selection {
                BrowseDetailContent(destination: selection)
            } else {
                CompatUnavailable(emptyTitle, systemImage: emptySystemImage, description: Text(emptyDescription))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .navigationTitle(navigationTitle)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NoveliaStyle.paper.ignoresSafeArea())
    }
}

/// 键盘按当前实际筛选、排序后的数组移动选择；不维护第二份书库顺序。
func browseKeyboardActions(destinations: [BrowseDestination], selectedID: String?,
                           select: ((BrowseDestination) -> Void)?,
                           read: ((BrowseReadingDestination) -> Void)?,
                           search: @escaping () -> Void,
                           scrollTo: @escaping (String) -> Void) -> [PageKeyAction] {
    var actions: [PageKeyAction] = [.command("f", "搜索书籍", action: search)]
    guard let select, !destinations.isEmpty else { return actions }
    func move(_ delta: Int) {
        let old = destinations.firstIndex { $0.id == selectedID }
        let index = old.map { min(destinations.count - 1, max(0, $0 + delta)) } ?? (delta > 0 ? 0 : destinations.count - 1)
        let destination = destinations[index]
        select(destination); scrollTo(destination.id)
    }
    actions += [
        .init(input: UIKeyCommand.inputDownArrow, title: "选择下一本", perform: { _ in move(1) }),
        .init(input: UIKeyCommand.inputUpArrow, title: "选择上一本", perform: { _ in move(-1) }),
        .init(input: "\r", title: "查看所选书籍", perform: { _ in
            if let destination = destinations.first(where: { $0.id == selectedID }) ?? destinations.first { select(destination) }
        })
    ]
    if let read {
        actions.append(.command("\r", "阅读所选书籍") {
            guard let destination = destinations.first(where: { $0.id == selectedID }) else { return }
            switch destination {
            case .library(let book): if !book.isCloudOnly { read(.library(book)) }
            case .novel(let novel): if !novel.chapters.isEmpty { read(.online(novel, 0)) }
            case .wenku, .forumPost: break
            }
        })
    }
    return actions
}

#if targetEnvironment(macCatalyst)
/// Mac Catalyst 根布局：左侧为边栏导航，右侧为当前一级页面的独立导航栈。
/// 避免 SwiftUI `TabView` 在 macOS 上把标签挤入标题栏并与应用名冲突。
@available(iOS 16, *)
struct MacNavigationRoot: View {
    @Binding var selectedTab: AppTab
    let tabOrder: [AppTab]
    let speechHandoff: SpeechHandoffStore
    let rootEnvironment: RootEnvironmentModifier
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var libraryState: LibraryStateStore
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var reading: BrowseReadingDestination?
    @State private var readingBook: LibraryBook?
    @State private var readingBookKey: String?
    @State private var readingReturn: BrowseReadingReturn?

    private var sidebarSelection: Binding<AppTab?> {
        Binding(
            get: { selectedTab },
            set: { newValue in
                if let newValue { selectedTab = newValue }
            }
        )
    }

    @ViewBuilder
    private func detailRoot(for tab: AppTab) -> some View {
        switch tab {
        case .library: LibraryView()
        case .discover: DiscoverHomeView()
        case .community: ForumView()
        case .me: SettingsView()
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            List(selection: sidebarSelection) {
                ForEach(tabOrder) { tab in
                    Label(tab.title, systemImage: tab.systemImage)
                        .tag(tab)
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("Novelia")
            .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 260)
        } detail: {
            // 单个导航栈按选中的标签重建，避免隐藏标签页的导航栏工具项串到当前窗口栏；
            // 同时在 detail 列内外层显式注入环境对象，确保 Mac Catalyst / SwiftUI 8 下弹出的 `.sheet` 不丢失 `@EnvironmentObject`。
            CompatNavigationStack {
                detailRoot(for: selectedTab)
                    .modifier(rootEnvironment)
            }
            .modifier(rootEnvironment)
            .id(selectedTab)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                SpeechMiniBarHost(store: speechHandoff)
            }
            .background(NoveliaStyle.paper.ignoresSafeArea())
        }
        .navigationSplitViewStyle(.balanced)
        .environment(\.browseSelection, nil)
        .environment(\.browseReading, { destination in
            if case .library(let book) = destination {
                libraryState.markOpened(book)
                readingBook = book
                readingBookKey = book.key
            } else {
                readingBook = nil
                readingBookKey = nil
            }
            reading = destination
        })
        .environment(\.browseReadingReturn, readingReturn)
        .environment(\.keyboardPageActive, reading == nil)
        .fullScreenCover(item: $reading, onDismiss: {
            libraryState.reloadPositions(books: readingBook.map { [$0] })
            if let readingBookKey { readingReturn = BrowseReadingReturn(bookKey: readingBookKey) }
        }) { destination in
            BrowseReadingPresentation(services: services, destination: destination)
                .modifier(rootEnvironment)
                .environment(\.browseSelection, nil)
                .environment(\.browseReading, nil)
                .environment(\.keyboardPageActive, true)
        }
    }
}
#endif
