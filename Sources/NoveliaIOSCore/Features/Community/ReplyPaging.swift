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
