// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// 单账号隔离的本机网络小说实际阅读记录，仅在阅读器真正展示/加载章节时写入。
/// 不把仅打开详情页或批量预加载计作实际阅读，也不修改 WebDAV 同步格式。
struct WebNovelLocalReadRecord: Codable, Hashable, Sendable {
    let novel: Novel
    let chapterID: String
    let chapterIndex: Int
    let chapterTitle: String?
    let readAt: Date
}

/// 合并云端阅读历史与当前账号本机实际阅读记录后的统一历史条目。
struct WebNovelHistoryEntry: Identifiable, Equatable, Sendable {
    let novel: Novel
    let lastReadAt: Date?
    let chapterID: String?
    let chapterIndex: Int?
    let chapterTitle: String?
    /// 对应云端历史原始条目（用于删除单条云端记录或发起云端续读）。
    let cloudItem: NoveliaCloudReadingHistoryItem?

    var id: String { novel.id }

    /// 是否存在可用于「继续阅读」的实际阅读位置（本机章节位置，或可联网解析的云端历史记录）。
    var hasUsablePosition: Bool {
        if let chapterID, !chapterID.isEmpty { return true }
        if let chapterIndex, chapterIndex >= 0 { return true }
        if cloudItem != nil, novel.isRemote { return true }
        return false
    }
}

/// 收藏页顶部「继续阅读」横卡的候选作品。
struct WebNovelContinueReadingCandidate: Equatable, Sendable {
    let novel: Novel
    let chapterID: String?
    let chapterIndex: Int?
    let chapterTitle: String?
    let readAt: Date
    let isFavorited: Bool
    let cloudItem: NoveliaCloudReadingHistoryItem?

    /// 有稳定 ID 时不按旧序号猜章，避免目录插入或删章后误报可离线。
    func targetIndex(in catalog: Novel) -> Int? {
        if let chapterID, !chapterID.isEmpty { return catalog.chapters.firstIndex { $0.id == chapterID } }
        guard let chapterIndex, catalog.chapters.indices.contains(chapterIndex) else { return nil }
        return chapterIndex
    }

    func canResumeOffline(_ cached: WebNovelCachedBookItem?) -> Bool {
        guard let cached, cached.id == novel.id else { return false }
        let target: String?
        if let catalog = cached.catalogSnapshot, !catalog.chapters.isEmpty {
            target = targetIndex(in: catalog).map { catalog.chapters[$0].id }
        } else {
            target = chapterID
        }
        return cached.cachedChapters.contains { $0.chapterID == target }
    }
}

/// 本机已缓存网络小说的单章轻量摘要，用于离线章节列表和手动选章。
struct WebNovelCachedChapterSummary: Identifiable, Hashable, Sendable {
    let entryID: String
    let chapterID: String
    let title: String
    let savedAt: Date
    let bytes: Int

    var id: String { entryID }
}

/// 「已缓存」列表条目：合并目录快照与已缓存正文，明确区分仅缓存目录与仅缓存正文。
struct WebNovelCachedBookItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let author: String
    let catalogSnapshot: Novel?
    let cachedChapters: [WebNovelCachedChapterSummary]
    let totalBytes: Int
    let latestSavedAt: Date

    var hasCatalogSnapshot: Bool { catalogSnapshot != nil }
    var cachedChapterCount: Int { cachedChapters.count }
    var totalCatalogChapterCount: Int { catalogSnapshot?.chapters.count ?? 0 }
    /// 有目录快照但尚未下载任何章节正文。
    var isCatalogOnly: Bool { hasCatalogSnapshot && cachedChapters.isEmpty }
    /// 无目录快照但本机已有章节正文。
    var isChaptersOnly: Bool { !hasCatalogSnapshot && !cachedChapters.isEmpty }

    /// 用于稳定封面与标题展示的代表作品对象。
    var displayNovel: Novel {
        if let catalogSnapshot { return catalogSnapshot }
        let parts = id.split(separator: "/").map(String.init)
        let providerId = parts.count >= 3 && parts[0] == "remote" ? parts[1] : nil
        let novelId = parts.count >= 3 && parts[0] == "remote" ? parts[2...].joined(separator: "/") : nil
        return Novel(
            id: id,
            title: title,
            author: author,
            summary: "",
            genres: [],
            chapters: [],
            accent: .moss,
            providerId: providerId,
            novelId: novelId
        )
    }
}

/// 网络小说书架各分区的空状态分类，明确区分「断网/加载失败」与「确实为空」。
enum WebNovelBookshelfEmptyState: Equatable, Sendable {
    case none
    case loading
    case loginRequired
    case offlineUnavailable(message: String)
    case trulyEmpty
}

/// 离线续读解析结果：续读目标章未缓存时绝不自动跳章或改写进度，交由用户手动选章。
enum WebNovelResumeResolution: Equatable, Sendable {
    case openCatalogChapter(novel: Novel, chapterIndex: Int)
    case openCachedEntry(novel: Novel, entry: WebNovelCachedChapterSummary)
    case uncachedOffline(
        catalog: Novel?,
        targetChapterID: String?,
        targetChapterIndex: Int?,
        targetChapterTitle: String?,
        cachedChapters: [WebNovelCachedChapterSummary]
    )
}

/// 网络小说书架纯逻辑：排序、续读候选、缓存聚合、封面稳定色与离线续读保护。
enum WebNovelBookshelfLogic {
    /// 按稳定作品 ID 计算固定色板索引（FNV-1a 64 位），保证跨启动及收藏/历史/已缓存/续读卡配色一致。
    static func stablePaletteIndex(for novelID: String, count: Int) -> Int {
        guard count > 0 else { return 0 }
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in novelID.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return Int(hash % UInt64(count))
    }

    /// 压缩作品元数据用于本机阅读记录持久化（剥离章节正文与长目录）。
    static func compactNovel(_ novel: Novel) -> Novel {
        Novel(
            id: novel.id,
            title: novel.title,
            author: novel.author,
            originalTitle: novel.originalTitle,
            summary: novel.summary,
            genres: novel.genres,
            chapters: [],
            accent: novel.accent,
            providerId: novel.providerId,
            novelId: novel.novelId,
            wenkuId: novel.wenkuId,
            cloudFavoriteFolderID: novel.cloudFavoriteFolderID,
            translationChapterCounts: novel.translationChapterCounts,
            totalCharacters: novel.totalCharacters,
            publicationType: novel.publicationType
        )
    }

    /// 合并当前账号的云端历史与本机实际阅读记录，按最近实际阅读时间倒序（含未收藏作品）。
    static func mergedHistory(
        cloudItems: [NoveliaCloudReadingHistoryItem],
        localRecords: [WebNovelLocalReadRecord]
    ) -> [WebNovelHistoryEntry] {
        var cloudByID: [String: (index: Int, item: NoveliaCloudReadingHistoryItem)] = [:]
        for (index, item) in cloudItems.enumerated() where cloudByID[item.novel.id] == nil {
            cloudByID[item.novel.id] = (index, item)
        }
        var localByID: [String: WebNovelLocalReadRecord] = [:]
        for record in localRecords {
            if let existing = localByID[record.novel.id], existing.readAt >= record.readAt {
                continue
            }
            localByID[record.novel.id] = record
        }

        let allIDs = Set(cloudByID.keys).union(localByID.keys)
        var entries: [(entry: WebNovelHistoryEntry, cloudOrder: Int)] = []
        entries.reserveCapacity(allIDs.count)

        for id in allIDs {
            let cloud = cloudByID[id]
            let local = localByID[id]
            let cloudDate = cloud?.item.lastReadAt.flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
            let bestDate: Date?
            switch (cloudDate, local?.readAt) {
            case let (c?, l?): bestDate = max(c, l)
            case let (c?, nil): bestDate = c
            case let (nil, l?): bestDate = l
            case (nil, nil): bestDate = nil
            }
            // 优先使用元数据更完整的 Novel（若云端有则用云端，否则用本机记录）。
            let novel = cloud?.item.novel ?? local!.novel
            let entry = WebNovelHistoryEntry(
                novel: novel,
                lastReadAt: bestDate,
                chapterID: local?.chapterID,
                chapterIndex: local?.chapterIndex,
                chapterTitle: local?.chapterTitle,
                cloudItem: cloud?.item
            )
            entries.append((entry, cloud?.index ?? Int.max))
        }

        return entries.sorted { lhs, rhs in
            switch (lhs.entry.lastReadAt, rhs.entry.lastReadAt) {
            case let (l?, r?) where l != r: return l > r
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                if lhs.cloudOrder != rhs.cloudOrder { return lhs.cloudOrder < rhs.cloudOrder }
                return lhs.entry.id < rhs.entry.id
            }
        }.map(\.entry)
    }

    /// 收藏列表排序：读过的按最近实际阅读时间倒序，未读的排在后面并保持原有收藏顺序，不改服务端顺序。
    static func sortedFavorites(
        favorites: [Novel],
        folderID: String?,
        history: [WebNovelHistoryEntry]
    ) -> [Novel] {
        let filtered: [Novel]
        if let folderID, !folderID.isEmpty {
            filtered = favorites.filter { $0.cloudFavoriteFolderID == folderID }
        } else {
            filtered = favorites
        }

        var readAtByID: [String: Date] = [:]
        for entry in history {
            if let date = entry.lastReadAt {
                readAtByID[entry.id] = max(readAtByID[entry.id] ?? .distantPast, date)
            }
        }

        return filtered.enumerated().sorted { lhs, rhs in
            let lDate = readAtByID[lhs.element.id]
            let rDate = readAtByID[rhs.element.id]
            switch (lDate, rDate) {
            case let (l?, r?) where l != r: return l > r
            case (_?, nil): return true
            case (nil, _?): return false
            default: return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    /// 沿用 mergedHistory 的最近阅读顺序，跳过无位置记录后再计数，未收藏作品也可续读。
    static func continueReadingCandidates(
        history: [WebNovelHistoryEntry],
        favoriteIDs: Set<String>,
        cachedCatalogs: [String: Novel],
        limit: Int = 5
    ) -> [WebNovelContinueReadingCandidate] {
        guard limit > 0 else { return [] }
        var result: [WebNovelContinueReadingCandidate] = []
        var seen = Set<String>()
        for entry in history {
            guard let readAt = entry.lastReadAt, entry.hasUsablePosition, seen.insert(entry.id).inserted else { continue }
            let catalog = cachedCatalogs[entry.id]
            let resolvedTitle: String? = {
                if let title = entry.chapterTitle, !title.isEmpty { return title }
                if let catalog {
                    if let chapterID = entry.chapterID,
                       let match = catalog.chapters.first(where: { $0.id == chapterID }) {
                        return match.title
                    }
                    if entry.chapterID == nil, let chapterIndex = entry.chapterIndex,
                       catalog.chapters.indices.contains(chapterIndex) {
                        return catalog.chapters[chapterIndex].title
                    }
                }
                return nil
            }()
            result.append(WebNovelContinueReadingCandidate(
                novel: catalog ?? entry.novel,
                chapterID: entry.chapterID,
                chapterIndex: entry.chapterIndex,
                chapterTitle: resolvedTitle,
                readAt: readAt,
                isFavorited: favoriteIDs.contains(entry.id),
                cloudItem: entry.cloudItem
            ))
            if result.count == limit { break }
        }
        return result
    }

    /// 聚合当前账号的目录快照与已缓存章节条目，覆盖未收藏/无历史、仅目录快照与仅散章三类情况。
    static func cachedBooks(
        snapshots: [OnlineChapterOfflineStore.CatalogSnapshot],
        entries: [OnlineChapterOfflineStore.Entry]
    ) -> [WebNovelCachedBookItem] {
        var snapshotsByID: [String: OnlineChapterOfflineStore.CatalogSnapshot] = [:]
        for snapshot in snapshots {
            if let existing = snapshotsByID[snapshot.bookID], existing.savedAt >= snapshot.savedAt {
                continue
            }
            snapshotsByID[snapshot.bookID] = snapshot
        }

        let entriesByID = Dictionary(grouping: entries, by: \.bookID)
        let allIDs = Set(snapshotsByID.keys).union(entriesByID.keys)

        return allIDs.compactMap { bookID -> WebNovelCachedBookItem? in
            let snapshot = snapshotsByID[bookID]
            let bookEntries = entriesByID[bookID] ?? []
            guard snapshot != nil || !bookEntries.isEmpty else { return nil }

            let sortedSummaries: [WebNovelCachedChapterSummary]
            if let catalog = snapshot?.novel, !catalog.chapters.isEmpty {
                let orderMap = Dictionary(
                    uniqueKeysWithValues: catalog.chapters.enumerated().map { ($0.element.id, $0.offset) }
                )
                sortedSummaries = bookEntries.map {
                    WebNovelCachedChapterSummary(
                        entryID: $0.id,
                        chapterID: $0.chapter.id,
                        title: $0.chapter.title,
                        savedAt: $0.savedAt,
                        bytes: $0.bytes
                    )
                }.sorted { lhs, rhs in
                    let lOrder = orderMap[lhs.chapterID] ?? Int.max
                    let rOrder = orderMap[rhs.chapterID] ?? Int.max
                    if lOrder != rOrder { return lOrder < rOrder }
                    return lhs.savedAt < rhs.savedAt
                }
            } else {
                sortedSummaries = bookEntries.map {
                    WebNovelCachedChapterSummary(
                        entryID: $0.id,
                        chapterID: $0.chapter.id,
                        title: $0.chapter.title,
                        savedAt: $0.savedAt,
                        bytes: $0.bytes
                    )
                }.sorted { $0.savedAt < $1.savedAt }
            }

            let totalBytes = bookEntries.reduce(0) { $0 + $1.bytes }
            let latestEntryDate = bookEntries.map(\.savedAt).max()
            let latestDate = [snapshot?.savedAt, latestEntryDate].compactMap { $0 }.max() ?? .distantPast
            let title = snapshot?.novel.title ?? bookEntries.first?.bookTitle ?? "缓存作品"
            let author = snapshot?.novel.author ?? "本机缓存"

            return WebNovelCachedBookItem(
                id: bookID,
                title: title,
                author: author,
                catalogSnapshot: snapshot?.novel,
                cachedChapters: sortedSummaries,
                totalBytes: totalBytes,
                latestSavedAt: latestDate
            )
        }.sorted { lhs, rhs in
            if lhs.latestSavedAt != rhs.latestSavedAt { return lhs.latestSavedAt > rhs.latestSavedAt }
            return lhs.id < rhs.id
        }
    }

    /// 离线状态下的续读解析：仅当目标章节确实已缓存时直接打开；否则返回 `.uncachedOffline`，绝不自动跳章或改写进度。
    static func resolveOfflineResume(
        candidate: WebNovelContinueReadingCandidate,
        catalog: Novel?,
        cachedChapterIDs: Set<String>,
        cachedChapters: [WebNovelCachedChapterSummary]
    ) -> WebNovelResumeResolution {
        if let catalog, !catalog.chapters.isEmpty {
            if let resolvedIndex = candidate.targetIndex(in: catalog) {
                let targetChapter = catalog.chapters[resolvedIndex]
                if cachedChapterIDs.contains(targetChapter.id) {
                    return .openCatalogChapter(novel: catalog, chapterIndex: resolvedIndex)
                }
                return .uncachedOffline(
                    catalog: catalog,
                    targetChapterID: targetChapter.id,
                    targetChapterIndex: resolvedIndex,
                    targetChapterTitle: targetChapter.title,
                    cachedChapters: cachedChapters
                )
            }
            return .uncachedOffline(
                catalog: catalog,
                targetChapterID: candidate.chapterID,
                targetChapterIndex: candidate.chapterIndex,
                targetChapterTitle: candidate.chapterTitle,
                cachedChapters: cachedChapters
            )
        }

        if let targetID = candidate.chapterID,
           let matchedEntry = cachedChapters.first(where: { $0.chapterID == targetID }) {
            return .openCachedEntry(novel: candidate.novel, entry: matchedEntry)
        }

        return .uncachedOffline(
            catalog: nil,
            targetChapterID: candidate.chapterID,
            targetChapterIndex: candidate.chapterIndex,
            targetChapterTitle: candidate.chapterTitle,
            cachedChapters: cachedChapters
        )
    }

    /// 区分「需要登录」「加载中」「断网无法加载」与「确实为空」。
    static func classifyEmptyState(
        itemCount: Int,
        isLoading: Bool,
        requiresLogin: Bool,
        isLoggedIn: Bool,
        errorMessage: String?
    ) -> WebNovelBookshelfEmptyState {
        if itemCount > 0 { return .none }
        if requiresLogin && !isLoggedIn { return .loginRequired }
        if isLoading { return .loading }
        if let errorMessage, !errorMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .offlineUnavailable(message: errorMessage)
        }
        return .trulyEmpty
    }
}
