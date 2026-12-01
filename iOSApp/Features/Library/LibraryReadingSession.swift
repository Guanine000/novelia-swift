import SwiftUI

/// 一次打开阅读器的完读卡会话：菜单入口与书末结束页共用，并记住本会话是否已经弹出过结束页。
@MainActor
final class LibraryReadingSession: ObservableObject {
    @Published var isShowingCompletionCard = false
    /// 结束页上的次要动作（已下载网络小说的章节检查／更新）；由阅读集成层注入。
    @Published var secondaryActionTitle: String?
    var secondaryAction: (() -> Void)?
    private var didPresentEndSheet = false

    func showCompletionCard() {
        isShowingCompletionCard = true
    }

    func reachedEnd() {
        guard LibraryReadingCompletion.shouldPresentEndSheet(
            didPresentThisSession: didPresentEndSheet,
            isAtEnd: true,
            isForwardTurn: true
        ) else { return }
        didPresentEndSheet = true
        isShowingCompletionCard = true
    }

    /// 从完读卡打开章节同步面板：先关闭结束页，避免与父视图再叠一层 sheet。
    func openSecondaryAction() {
        let action = secondaryAction
        isShowingCompletionCard = false
        // 等结束页开始关闭后再打开次要面板，避免 iOS 15 同时弹出两张 sheet。
        DispatchQueue.main.async {
            action?()
        }
    }
}

/// 打开书库阅读器时注入的书籍与完读卡会话，供 EPUB／TXT 阅读菜单和书末页使用。
struct LibraryReaderContext {
    let book: LibraryBook
    let session: LibraryReadingSession
}

private struct LibraryReaderContextKey: EnvironmentKey {
    static let defaultValue: LibraryReaderContext? = nil
}

extension EnvironmentValues {
    var libraryReaderContext: LibraryReaderContext? {
        get { self[LibraryReaderContextKey.self] }
        set { self[LibraryReaderContextKey.self] = newValue }
    }
}

extension LibraryReaderContext {
    /// 已下载（或移入文库后仍保留远程来源）的网络小说可打开与在线阅读相同的「书籍主页」。
    /// 纯本地导入与仅有文库关联的分卷不会得到该入口。
    static func homepageNovel(for book: LibraryBook) -> Novel? {
        switch book.origin {
        case .webNovel(let record) where record.novel.isRemote:
            return record.novel
        case .wenku(let record):
            if let novel = record.sourceWebNovel?.novel, novel.isRemote { return novel }
            return nil
        case .webNovel:
            return nil
        }
    }
}

/// 阅读菜单中的完读卡与「书籍主页」入口；有书库书籍上下文时即可使用。
struct LibraryReaderMenuItems: View {
    let book: LibraryBook
    var showCompletionCard: () -> Void

    var body: some View {
        Button(action: showCompletionCard) {
            Label("生成阅读完读卡", systemImage: "sparkles.rectangle.stack")
        }
        if let novel = LibraryReaderContext.homepageNovel(for: book) {
            NavigationLink {
                NovelDetailView(novel: novel)
            } label: {
                Label("书籍主页", systemImage: "book.closed")
            }
        }
    }
}

/// 从环境中的书库状态组装完读卡；书库详情与阅读器结束页共用。
struct LibraryCompletionCardContainer: View {
    let book: LibraryBook
    var allowsMarkAsRead: Bool = false
    var secondaryActionTitle: String? = nil
    var onSecondaryAction: (() -> Void)? = nil

    @EnvironmentObject private var state: LibraryStateStore
    @EnvironmentObject private var wordCounts: LibraryWordCountStore
    @EnvironmentObject private var readerSettings: ReaderSettings
    @EnvironmentObject private var statisticsStore: ReadingStatisticsStore

    private var hash: String? { state.hashByBook[book.key] ?? book.cloudFileHash }

    var body: some View {
        LibraryCompletionCardSheet(
            book: book,
            hash: hash,
            readingStatus: state.status(for: book),
            bookStatus: state.bookStatus(for: book),
            coverFitMode: state.coverFitMode(for: book),
            wordCount: wordCounts.total(hash: hash),
            statistics: statisticsStore.statistics.books[book.key],
            annotations: annotations,
            allowsMarkAsRead: allowsMarkAsRead,
            onMarkAsRead: allowsMarkAsRead ? { state.setBookStatus(.completed, for: book) } : nil,
            secondaryActionTitle: secondaryActionTitle,
            onSecondaryAction: onSecondaryAction
        )
        .task {
            if let hash { wordCounts.request(book, hash: hash) }
        }
    }

    private var annotations: [ReaderAnnotation] {
        let keys = state.annotationStorageKeys(for: book)
        var seen = Set<UUID>()
        var result: [ReaderAnnotation] = []
        for key in keys {
            for item in readerSettings.annotations.annotations(for: key) where seen.insert(item.id).inserted {
                result.append(item)
            }
        }
        return result
    }
}

struct LibraryCompletionCardPresentation: ViewModifier {
    let book: LibraryBook
    @ObservedObject var session: LibraryReadingSession

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $session.isShowingCompletionCard) {
                LibraryCompletionCardContainer(
                    book: book,
                    allowsMarkAsRead: true,
                    secondaryActionTitle: session.secondaryActionTitle,
                    onSecondaryAction: session.secondaryAction == nil ? nil : { session.openSecondaryAction() }
                )
            }
    }
}

extension View {
    func libraryCompletionCardPresentation(book: LibraryBook, session: LibraryReadingSession) -> some View {
        modifier(LibraryCompletionCardPresentation(book: book, session: session))
    }
}
