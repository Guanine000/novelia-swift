import Foundation

/// 论坛评论与小说书评的“加载更多回复”。页码按已请求的页数逐页前进，不按已显示数量推算：
/// 预览回复与分页的顺序可能不同，按数量推算会反复请求同一页而没有进展。
/// 新页与已显示的回复（含预览）按 ID 去重；返回不足一页时视为已到末尾。
struct ReplyPaging: Equatable {
    /// 下一次请求的页序号，从 0 开始；1 起始的接口调用时加 1。
    private(set) var nextPage = 0
    private(set) var isExhausted = false

    mutating func accept<Item: Identifiable>(_ page: [Item], shown: [Item], pageSize: Int) -> [Item] {
        nextPage += 1
        if page.count < pageSize { isExhausted = true }
        var known = Set(shown.map(\.id))
        return page.filter { known.insert($0.id).inserted }
    }
}

/// 论坛评论与小说书评共用的回复目标。
/// 两级评论接口只接受顶层评论的 `rootID`；回复他人的子评论时仍提交到顶层 `rootID`，
/// 同时保留被回复者用户名，并在草稿开头预填 `@用户名 `（回复自己的子评论不预填，与网页端一致）。
struct CommentReplyTarget<ID: Hashable>: Equatable {
    let rootID: ID
    let targetID: ID
    let authorUsername: String
    let isSelfReply: Bool

    init(rootID: ID, targetID: ID, authorUsername: String, isSelfReply: Bool = false) {
        self.rootID = rootID
        self.targetID = targetID
        self.authorUsername = authorUsername
        self.isSelfReply = isSelfReply
    }

    var isNestedReply: Bool { targetID != rootID }

    var initialDraft: String {
        guard isNestedReply, !isSelfReply, !authorUsername.isEmpty else { return "" }
        return "@\(authorUsername) "
    }

    /// 切换回复目标时更新草稿：若当前为空或仅含先前自动填入的 `@用户 `，替换为新目标前缀；
    /// 已有正文时保留正文，仅按需替换或补上开头的 `@用户 `。
    func applying(to existingDraft: String, previous: CommentReplyTarget?) -> String {
        let stripped = previous?.removingAutoPrefix(from: existingDraft) ?? existingDraft
        if stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return initialDraft
        }
        guard !initialDraft.isEmpty, !stripped.hasPrefix(initialDraft) else { return stripped }
        return initialDraft + stripped
    }

    func removingAutoPrefix(from existingDraft: String) -> String {
        guard !initialDraft.isEmpty, existingDraft.hasPrefix(initialDraft) else { return existingDraft }
        return String(existingDraft.dropFirst(initialDraft.count))
    }
}

/// 社区帖子本地浏览记录条目：只保存列表展示所需的轻量字段，不包含正文。
public struct ForumBrowseHistoryItem: Codable, Identifiable, Hashable, Sendable {
    public let id: Int64
    public let categoryId: Int64
    public let title: String
    public let authorUsername: String
    public let viewsCount: Int64
    public let commentsCount: Int64
    public let commentsLocked: Bool
    public let tags: [ForumTag]
    public let createdAt: String
    public let visitedAt: Date

    public init(post: ForumPost, visitedAt: Date = Date()) {
        self.id = post.id
        self.categoryId = post.categoryId
        self.title = post.title
        self.authorUsername = post.authorUsername
        self.viewsCount = post.viewsCount
        self.commentsCount = post.commentsCount
        self.commentsLocked = post.commentsLocked
        self.tags = post.tags
        self.createdAt = post.createdAt
        self.visitedAt = visitedAt
    }

    public init(
        id: Int64,
        categoryId: Int64,
        title: String,
        authorUsername: String,
        viewsCount: Int64,
        commentsCount: Int64,
        commentsLocked: Bool,
        tags: [ForumTag],
        createdAt: String,
        visitedAt: Date
    ) {
        self.id = id
        self.categoryId = categoryId
        self.title = title
        self.authorUsername = authorUsername
        self.viewsCount = viewsCount
        self.commentsCount = commentsCount
        self.commentsLocked = commentsLocked
        self.tags = tags
        self.createdAt = createdAt
        self.visitedAt = visitedAt
    }
}

/// 论坛本地浏览记录的纯函数维护规则：按帖子 ID 去重、最新浏览置顶、超出上限裁剪尾部。
public enum ForumBrowseHistoryCodec {
    public static let maxEntries = 200

    public static func record(
        _ post: ForumPost,
        at date: Date = Date(),
        into items: [ForumBrowseHistoryItem],
        limit: Int = maxEntries
    ) -> [ForumBrowseHistoryItem] {
        let cap = max(1, limit)
        var updated = items.filter { $0.id != post.id }
        updated.insert(ForumBrowseHistoryItem(post: post, visitedAt: date), at: 0)
        if updated.count > cap {
            updated.removeSubrange(cap...)
        }
        return updated
    }

    public static func remove(id: Int64, from items: [ForumBrowseHistoryItem]) -> [ForumBrowseHistoryItem] {
        items.filter { $0.id != id }
    }

    public static func decode(_ data: Data?) -> [ForumBrowseHistoryItem] {
        guard let data, !data.isEmpty else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ForumBrowseHistoryItem].self, from: data)) ?? []
    }

    public static func encode(_ items: [ForumBrowseHistoryItem]) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(items)
    }
}
