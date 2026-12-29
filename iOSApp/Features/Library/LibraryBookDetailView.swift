import SwiftUI

// MARK: - 打开阅读

/// 沿用原有阅读器：TXT 使用 TXT 阅读器，EPUB 使用 EPUB 阅读器。
struct LibraryReaderDestination: View {
    let book: LibraryBook
    @StateObject private var rules = TXTChapterRuleStore.shared
    @StateObject private var readingSession = LibraryReadingSession()

    var body: some View {
        Group {
        if book.format == .txt {
            DownloadedWebNovelTXTReader(url: book.fileURL, title: book.title, rules: rules.configuration, statisticsID: book.key)
        } else if case .webNovel(let record) = book.origin, record.novel.isRemote {
            WebNovelEPUBReader(book: record)
        } else {
            EPUBReaderHost(initialURL: book.fileURL, statisticsID: book.key, statisticsTitle: book.title,
                           onReachedEnd: { readingSession.reachedEnd() })
        }
        }
        .environment(\.speechBookRoute, .library(book.key))
        .environment(\.libraryReaderContext, LibraryReaderContext(book: book, session: readingSession))
        .libraryCompletionCardPresentation(book: book, session: readingSession)
    }
}

// MARK: - 书籍详细信息

/// 书库列表只保留书名、作者、格式与字数；来源、系列、文库分卷、阅读状态和文件信息集中在这里。
struct LibraryBookDetailView: View {
    private let initialBook: LibraryBook
    let embedded: Bool
    let readerChapter: String?
    let onRead: ((LibraryBook) -> Void)?
    @State private var editing = false
    @State private var expanded = false

    init(book: LibraryBook, embedded: Bool = false, readerChapter: String? = nil, onRead: ((LibraryBook) -> Void)? = nil) {
        initialBook = book
        self.embedded = embedded
        self.readerChapter = readerChapter
        self.onRead = onRead
    }

    // 编辑后只按本地记录 ID 刷新，不从在线作品或出版物猜测本卷信息。
    private var book: LibraryBook {
        guard !initialBook.isCloudOnly, case .wenku(let original) = initialBook.origin,
              let current = wenkuDownloads.books.first(where: { $0.id == original.id }) else { return initialBook }
        return LibraryBook(origin: .wenku(current), fileURL: initialBook.fileURL, coverURL: wenkuDownloads.coverURL(for: current))
    }

    private var canExpand: Bool { introduction.count > 60 || introduction.contains("\n") }

    private var introduction: String {
        let value: String
        switch book.origin {
        case .webNovel(let record): value = record.novel.summary
        case .wenku(let record): value = record.bookDescription ?? ""
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var state: LibraryStateStore
    @EnvironmentObject private var wordCounts: LibraryWordCountStore
    @EnvironmentObject private var readerSettings: ReaderSettings
    @EnvironmentObject private var libraryDeps: LibraryDependencies
    @EnvironmentObject private var webDownloads: WebNovelDownloadStore
    @EnvironmentObject private var wenkuDownloads: WenkuLocalLibraryStore
    @EnvironmentObject private var cloudBooks: CloudBookStore
    @State private var isShowingCompletionCard = false
    @State private var isShowingPreviousVolumeRecap = false

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private var hash: String? { state.hashByBook[book.key] ?? book.cloudFileHash }

    var body: some View {
        if embedded { detailContent }
        else { CompatNavigationStack { detailContent } }
    }

    private var detailContent: some View {
        let status = state.status(for: book)
        let bookStatus = state.bookStatus(for: book)
        return Form {
                Section {
                    bookHeroCard(status: status, bookStatus: bookStatus)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)
                }
                if let readerChapter {
                    Section {
                        if !readerChapter.isEmpty { CompatLabeledContent("当前章节", value: readerChapter) }
                        if let novel = LibraryReaderContext.homepageNovel(for: book) {
                            NavigationLink { NovelDetailView(novel: novel) } label: {
                                Label("书籍主页", systemImage: "book.closed")
                            }
                        }
                        if case .wenku(let record) = book.origin, let parent = record.parentWenkuID {
                            NavigationLink {
                                WenkuDetailView(outline: WenkuNovelOutline(id: parent, title: record.parentWenkuTitle ?? book.title))
                            } label: { Label("查看文库详情", systemImage: "info.circle") }
                        }
                    }
                }
                Section("内容简介") {
                    if introduction.isEmpty {
                        Text("暂无简介").foregroundStyle(.secondary)
                    } else {
                        Text(introduction).font(.body).lineSpacing(5).lineLimit(expanded || !canExpand ? nil : 4)
                        if canExpand {
                            Button(expanded ? "收起" : "展开全文") { expanded.toggle() }
                        }
                    }
                    if book.isWenku && !book.isCloudOnly {
                        Button(introduction.isEmpty ? "补充简介" : "编辑信息") { editing = true }
                    }
                }
                Section("书籍") {
                    CompatLabeledContent("来源", value: book.categoryTitle)
                    if case .wenku(let record) = book.origin {
                        CompatLabeledContent("文库作品", value: record.parentWenkuTitle ?? "未关联")
                        CompatLabeledContent("分卷", value: record.volumeID ?? "未关联")
                    }
                    CompatLabeledContent("系列", value: state.seriesName(for: book) ?? "未分组")
                    if book.coverURL != nil {
                        Picker("封面显示", selection: Binding(
                            get: { state.coverFitMode(for: book) },
                            set: { state.setCoverFitMode($0, for: book) }
                        )) {
                            ForEach(LibraryBookCoverFitMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                    }
                    CompatLabeledContent("字数", value: wordCounts.total(hash: hash).map(BookWordCount.format) ?? "正在统计…")
                }
                Section("阅读") {
                    Picker("阅读分类", selection: Binding(
                        get: { state.bookStatus(for: book) },
                        set: { state.setBookStatus($0, for: book) }
                    )) {
                        ForEach(LibraryBookStatus.allCases) { item in
                            Label(item.title, systemImage: item.systemImage).tag(item)
                        }
                    }
                    CompatLabeledContent("进度", value: status.detail)
                    CompatLabeledContent("最近阅读", value: status.lastReadAt.map { Self.dateFormatter.string(from: $0) } ?? "尚未阅读")
                    Button {
                        isShowingCompletionCard = true
                    } label: {
                        Label("生成阅读完读卡", systemImage: "sparkles.rectangle.stack")
                    }
                    if let previousVolume {
                        Button {
                            isShowingPreviousVolumeRecap = true
                        } label: {
                            HStack(spacing: 8) {
                                Label("回顾上一卷", systemImage: "clock.arrow.circlepath")
                                Spacer()
                                Text(previousVolume.title)
                                    .font(.caption)
                                    .foregroundStyle(NoveliaStyle.muted)
                                    .lineLimit(1)
                            }
                        }
                    }
                    NavigationLink {
                        WorldviewLexiconView(
                            workID: worldviewWorkID,
                            workTitle: worldviewWorkTitle,
                            books: worldviewBooks,
                            initialBookKey: book.key,
                            store: readerSettings.worldview,
                            ai: libraryDeps.readingAI
                        )
                    } label: {
                        HStack(spacing: 8) {
                            Label("世界观词条", systemImage: "globe.asia.australia")
                            Spacer()
                            let entryCount = readerSettings.worldview.count(for: worldviewWorkID)
                            if entryCount > 0 {
                                Text("\(entryCount) 条")
                                    .font(.caption)
                                    .foregroundStyle(NoveliaStyle.muted)
                            }
                        }
                    }
                }
                Section {
                    DisclosureGroup("文件信息") {
                        CompatLabeledContent("导入时间", value: Self.dateFormatter.string(from: book.importedAt))
                        CompatLabeledContent("本机文件", value: localFileText)
                        CompatLabeledContent("云端", value: cloudStateText)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Group {
                    if let onRead {
                        Button { onRead(book) } label: { readLabel(status) }
                    } else if embedded {
                        BrowseReadingLink(destination: .library(book)) { readLabel(status) }
                            .disabled(book.isCloudOnly)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("library-detail-read")
                .padding(.horizontal, 20).padding(.vertical, 10).background(.regularMaterial)
            }
            .compatSheet(isPresented: $editing) {
                if case .wenku(let record) = book.origin {
                    LibraryBookInfoEditor(record: record, coverURL: book.coverURL) { title, author, description, cover in
                        try await wenkuDownloads.updateMetadata(id: record.id, title: title, author: author,
                                                                description: description, cover: cover)
                    }
                }
            }
            .compatScrollContentBackgroundHidden()
            .background(NoveliaStyle.paper.ignoresSafeArea())
            .navigationTitle(readerChapter != nil ? "书籍信息" : (embedded ? "书籍详情" : "详细信息"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if !embedded { Button("完成") { dismiss() } }
                }
            }
            .task {
                if let hash { wordCounts.request(book, hash: hash) }
            }
            .compatSheet(isPresented: $isShowingCompletionCard) {
                LibraryCompletionCardContainer(book: book)
            }
            .compatSheet(isPresented: $isShowingPreviousVolumeRecap) {
                if let previousVolume {
                    PreviousVolumeRecapSheet(
                        previousBook: previousVolume,
                        currentBookTitle: book.title,
                        store: readerSettings.recaps,
                        ai: libraryDeps.readingAI
                    )
                }
            }
    }

    private func readLabel(_ status: LibraryReadingStatus) -> some View {
        Label(book.isCloudOnly ? "下载" : (status.isUnread ? "开始阅读" : "继续阅读"),
              systemImage: book.isCloudOnly ? "icloud.and.arrow.down" : "book.fill")
            .font(.headline).foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 48)
            .background(NoveliaStyle.brandGreen, in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium))
    }

    private func bookHeroCard(status: LibraryReadingStatus, bookStatus: LibraryBookStatus) -> some View {
        let shape = RoundedRectangle(cornerRadius: NoveliaStyle.radiusLarge, style: .continuous)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                LibraryCoverView(
                    book: book,
                    width: 88,
                    height: 122,
                    elevated: true,
                    fitMode: state.coverFitMode(for: book)
                )
                VStack(alignment: .leading, spacing: 7) {
                    Text(book.title)
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundStyle(NoveliaStyle.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(book.author.isEmpty ? "未知作者" : book.author)
                        .font(.subheadline)
                        .foregroundStyle(NoveliaStyle.muted)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Text(book.format.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(NoveliaStyle.brandGreen)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(NoveliaStyle.brandGreen.opacity(0.12), in: Capsule())
                        Label(bookStatus.title, systemImage: bookStatus.systemImage)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(NoveliaStyle.muted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(NoveliaStyle.muted.opacity(0.12), in: Capsule())
                    }
                    Spacer(minLength: 2)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(status.detail)
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(NoveliaStyle.muted)
                        if let fraction = status.fraction {
                            let clamped = min(1.0, max(0.0, fraction))
                            GeometryReader { bar in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(NoveliaStyle.muted.opacity(0.16))
                                    if clamped > 0 {
                                        Capsule()
                                            .fill(NoveliaStyle.brandGreen)
                                            .frame(width: max(4, bar.size.width * clamped))
                                    }
                                }
                            }
                            .frame(height: 4)
                            .accessibilityHidden(true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

        }
        .padding(16)
        .background {
            ZStack {
                NoveliaStyle.card
                if let url = book.coverURL {
                    CoverImage(url: url) { Color.clear }
                        .scaledToFill()
                        .blur(radius: 36)
                        .opacity(0.20)
                        .allowsHitTesting(false)
                }
                Rectangle().fill(.ultraThinMaterial).opacity(0.68)
            }
        }
        .clipShape(shape)
        .overlay(
            shape.stroke(NoveliaStyle.hairline, lineWidth: 0.75)
                .allowsHitTesting(false)
        )
        .shadow(color: NoveliaStyle.cardShadowColor, radius: 8, x: 0, y: 3)
    }

    private var seriesID: String? { state.series.seriesID(forBook: book.key) }

    private var seriesMembers: [LibraryBook] {
        guard let seriesID else { return [book] }
        let keys = state.series.bookKeys(inSeries: seriesID)
        return state.books(web: webDownloads, wenku: wenkuDownloads, cloud: cloudBooks)
            .filter { keys.contains($0.key) }
    }

    private var previousVolume: LibraryBook? {
        guard let seriesID else { return nil }
        let members = seriesMembers
        let confirmed = readerSettings.characters.order(work: seriesID)
        guard let prevKey = LibrarySeriesVolumeResolver.previousBookKey(
            for: book.key,
            confirmedOrder: confirmed,
            members: members.map { .init(key: $0.key, title: $0.title) }
        ) else { return nil }
        return members.first { $0.key == prevKey }
    }

    private var worldviewWorkID: String { seriesID ?? book.key }
    private var worldviewWorkTitle: String { state.seriesName(for: book) ?? book.title }
    private var worldviewBooks: [LibraryBook] { seriesID == nil ? [book] : seriesMembers }


    private var localFileText: String {
        guard !book.isCloudOnly else { return "仅云端，未下载" }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: book.fileURL.path),
              let size = attributes[.size] as? Int64 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    private var cloudStateText: String {
        if book.cloudFileMissing { return "云端文件已移除" }
        if book.isCloudOnly { return "仅云端，未下载" }
        return book.cloudFileHash == nil ? "仅本机" : "本机与云端"
    }
}
