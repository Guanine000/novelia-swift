import SwiftUI
import UIKit

struct NovelCommentsView: View {
    @EnvironmentObject private var discoverDeps: DiscoverDependencies
    @EnvironmentObject private var auth: AccountAuthStore
    let title: String
    let subjectKey: String

    @State private var commentPage: NoveliaCommentPage?
    @State private var page = 1
    @State private var draft = ""
    @State private var replyTarget: CommentReplyTarget<Int>?
    @State private var editing: NoveliaComment?
    @FocusState private var isComposerFocused: Bool
    @State private var pendingDelete: NoveliaComment?
    @State private var pendingBlock: NoveliaComment?
    @State private var hiddenAuthors: Set<Int> = []
    @State private var extraReplies: [Int: NoveliaCommentPage] = [:]
    @State private var loadingReplyIDs: Set<Int> = []
    @State private var replyPaging: [Int: ReplyPaging] = [:]
    @State private var isLoading = false
    @State private var isSending = false
    @State private var errorMessage: String?
    @State private var sendError: String?
    @State private var expandedUnavailableIDs: Set<Int> = []
    @AppStorage(SettingsKey.communityHideUnavailableComments) private var hideUnavailableComments = false

    private let pageSize = 10
    private let composerScrollID = "novel-comment-composer"

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title)
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundStyle(NoveliaStyle.ink)
                    Text("与 Novelia 网页端实时同步")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(NoveliaStyle.muted)
                }

                if auth.username != nil {
                    composer
                        .id(composerScrollID)
                } else {
                    Button {
                        auth.isLoginPresented = true
                    } label: {
                        Label("登录后发表评论", systemImage: "person.crop.circle.badge.plus")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(NoveliaStyle.brandGreen, in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                HStack {
                    Text("评论")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                    Spacer()
                    if let commentPage {
                        Text("共 \(commentPage.total) 条")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(NoveliaStyle.muted)
                    }
                }

                if isLoading && commentPage == nil {
                    HStack { Spacer(); ProgressView("加载评论…"); Spacer() }
                        .padding(.vertical, 25)
                } else if let errorMessage, commentPage == nil {
                    CompatUnavailable {
                        Label("评论加载失败", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("重试") { Task { await loadComments() } }
                            .buttonStyle(.borderedProminent)
                            .tint(NoveliaStyle.brandGreen)
                    }
                } else if let commentPage, commentPage.items.isEmpty {
                    CompatUnavailable("还没有评论", systemImage: "text.bubble", description: Text("来发表第一条评论吧。"))
                } else if let commentPage {
                    ForEach(commentPage.items.filter { $0.isVisible(hideUnavailable: hideUnavailableComments) && !hiddenAuthors.contains($0.authorId) }) { comment in
                        commentThread(comment, scrollProxy: proxy)
                    }

                    if commentPage.total > pageSize {
                        HStack {
                            Button("上一页") { Task { await loadComments(page: page - 1) } }
                                .disabled(page <= 1 || isLoading)
                            Spacer()
                            Text("第 \(page) / \(max(1, Int(ceil(Double(commentPage.total) / Double(pageSize)))) ) 页")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(NoveliaStyle.muted)
                            Spacer()
                            Button("下一页") { Task { await loadComments(page: page + 1) } }
                                .disabled(page >= Int(ceil(Double(commentPage.total) / Double(pageSize))) || isLoading)
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .tint(NoveliaStyle.brandGreen)
                        .padding(.top, 5)
                    }
                }
            }
            .padding(20)
        }
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .navigationTitle("评论区")
        .forumInAppLinkDestinations()
        .navigationBarTitleDisplayMode(.inline)
        .task(id: subjectKey) { await loadComments() }
        .alert("删除这条评论？", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("删除", role: .destructive) {
                if let comment = pendingDelete { Task { await delete(comment) } }
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: { Text("删除后不能恢复。作者只能在发表后的约 20 分钟内删除。") }
        .alert("屏蔽该用户？", isPresented: Binding(get: { pendingBlock != nil }, set: { if !$0 { pendingBlock = nil } })) {
            Button("屏蔽", role: .destructive) {
                if let comment = pendingBlock { Task { await block(comment) } }
            }
            Button("取消", role: .cancel) { pendingBlock = nil }
        } message: { Text("屏蔽后不再显示这个账号在作品评论里的发言。") }
        .alert("操作未完成", isPresented: Binding(get: { sendError != nil }, set: { if !$0 { sendError = nil } })) {
            Button("好", role: .cancel) { sendError = nil }
            if auth.username == nil { Button("登录") { auth.isLoginPresented = true } }
        } message: {
            Text(sendError ?? "请稍后重试。")
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let editing {
                HStack {
                    Text("编辑评论")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NoveliaStyle.brandGreen)
                    Spacer()
                    Button("取消编辑") { self.editing = nil; draft = "" }
                        .font(.system(size: 12, weight: .medium))
                }
            } else if let replyTarget {
                HStack {
                    Text("回复 @\(replyTarget.authorUsername)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NoveliaStyle.brandGreen)
                    Spacer()
                    Button("取消回复") {
                        draft = replyTarget.removingAutoPrefix(from: draft)
                        self.replyTarget = nil
                    }
                        .font(.system(size: 12, weight: .medium))
                }
            }
            let inputShape = RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium, style: .continuous)
            TextEditor(text: $draft)
                .focused($isComposerFocused)
                .foregroundStyle(NoveliaStyle.ink)
                .frame(minHeight: 86)
                .padding(7)
                .compatScrollContentBackgroundHidden()
                .background(NoveliaStyle.paper, in: inputShape)
                .overlay(
                    inputShape
                        .stroke(isComposerFocused ? NoveliaStyle.brandGreen : NoveliaStyle.hairline, lineWidth: isComposerFocused ? 1.5 : 0.75)
                        .allowsHitTesting(false)
                )
                .overlay(alignment: .topLeading) {
                    if draft.isEmpty {
                        Text(replyTarget == nil ? "写下你的评论…" : "写下你的回复…")
                            .font(.system(size: 14))
                            .foregroundStyle(NoveliaStyle.muted.opacity(0.7))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 15)
                            .allowsHitTesting(false)
                    }
                }
            HStack {
                Text("以 \(auth.username ?? "") 的身份评论")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(NoveliaStyle.muted)
                Spacer()
                Button {
                    Task { await sendComment() }
                } label: {
                    if isSending {
                        ProgressView().tint(.white)
                    } else {
                        Label("发送", systemImage: "paperplane.fill")
                    }
                }
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(NoveliaStyle.brandGreen, in: Capsule())
                .disabled(isSending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
    }

    private func commentThread(_ comment: NoveliaComment, scrollProxy: ScrollViewProxy) -> some View {
        let initialReplies = comment.replies?.items ?? []
        let appendedReplies = extraReplies[comment.id]?.items ?? []
        let visibleReplies = initialReplies + appendedReplies
        return VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .firstTextBaseline) {
                Text(comment.authorUsername)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(NoveliaStyle.ink)
                Spacer()
                Text(comment.createdAt.forumDisplayDate)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(NoveliaStyle.muted)
            }
            if let label = comment.unavailableLabel {
                unavailableCommentBody(id: comment.id, label: label, markdown: comment.content, isReply: false)
            } else {
                ForumMarkdownBody(markdown: comment.content, mode: .comment)
                    .font(.system(size: 14))
                    .foregroundStyle(NoveliaStyle.ink)
                    .lineSpacing(4)
                    .textSelection(.enabled)
            }
            if auth.username != nil {
                commentActions(comment, rootComment: comment, scrollProxy: scrollProxy)
            }

            let filteredReplies = visibleReplies.filter { $0.isVisible(hideUnavailable: hideUnavailableComments) && !hiddenAuthors.contains($0.authorId) }
            if !filteredReplies.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(filteredReplies) { reply in
                        HStack(alignment: .top, spacing: 8) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(NoveliaStyle.brandGreen.opacity(0.35))
                                .frame(width: 3)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(reply.authorUsername)
                                        .font(.system(size: 11, weight: .bold))
                                    Spacer()
                                    Text(reply.createdAt.forumDisplayDate)
                                        .font(.system(size: 9, weight: .medium).monospacedDigit())
                                        .foregroundStyle(NoveliaStyle.muted)
                                }
                                if let label = reply.unavailableLabel {
                                    unavailableCommentBody(id: reply.id, label: label, markdown: reply.content, isReply: true)
                                } else {
                                    ForumMarkdownBody(markdown: reply.content, mode: .comment)
                                        .font(NoveliaStyle.fontFootnote)
                                        .lineSpacing(3)
                                }
                                if auth.username != nil {
                                    commentActions(reply, rootComment: comment, scrollProxy: scrollProxy)
                                }
                            }
                        }
                        .foregroundStyle(NoveliaStyle.ink)
                    }
                }
                .padding(.leading, 4)
            }
            if comment.replyCount > visibleReplies.count, replyPaging[comment.id]?.isExhausted != true {
                Button {
                    Task { await loadMoreReplies(for: comment, shown: visibleReplies) }
                } label: {
                    if loadingReplyIDs.contains(comment.id) {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("加载更多回复（剩余 \(comment.replyCount - visibleReplies.count) 条）")
                            .font(.system(size: 11, weight: .semibold))
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(NoveliaStyle.brandGreen)
                .disabled(loadingReplyIDs.contains(comment.id))
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
    }

    @MainActor
    private func loadComments(page requestedPage: Int? = nil) async {
        let targetPage = requestedPage ?? page
        guard targetPage > 0 else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let api = discoverDeps.bookComments
            let result = try await api.novelComments(subjectKey: subjectKey, page: targetPage, pageSize: pageSize)
            commentPage = result
            page = targetPage
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func sendComment() async {
        guard auth.username != nil else {
            auth.isLoginPresented = true
            return
        }
        let content = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        isSending = true
        defer { isSending = false }
        do {
            let api = discoverDeps.bookComments
            let wasEditing = editing != nil
            let wasReplying = replyTarget != nil
            if let editing {
                guard canModify(editing) else { throw NoveliaAPIError.invalidInput("评论修改时限已过。") }
                _ = try await api.updateNovelComment(id: editing.id, content: content)
            } else {
                try await api.postNovelComment(subjectKey: subjectKey, content: content, rootID: replyTarget?.rootID)
            }
            draft = ""
            replyTarget = nil
            editing = nil
            isComposerFocused = false
            extraReplies.removeAll()
            replyPaging.removeAll()
            await loadComments(page: (wasEditing || wasReplying) ? page : 1)
        } catch {
            sendError = error.localizedDescription
        }
    }

    @MainActor
    /// `shown` 为已显示的回复（预览加已加载）；新页与它们按 ID 去重，避免预览回复重复出现。
    private func loadMoreReplies(for comment: NoveliaComment, shown: [NoveliaComment]) async {
        guard loadingReplyIDs.insert(comment.id).inserted else { return }
        defer { loadingReplyIDs.remove(comment.id) }
        do {
            let api = discoverDeps.bookComments
            var paging = replyPaging[comment.id] ?? ReplyPaging()
            let result = try await api.novelCommentReplies(
                subjectKey: subjectKey,
                rootID: comment.id,
                page: paging.nextPage + 1,
                pageSize: 20
            )
            let added = paging.accept(result.items, shown: shown, pageSize: 20)
            replyPaging[comment.id] = paging
            let existing = extraReplies[comment.id]?.items ?? []
            extraReplies[comment.id] = NoveliaCommentPage(total: result.total, items: existing + added)
        } catch {
            sendError = error.localizedDescription
        }
    }

    private var viewer: NoveliaAccountClaims? {
        auth.accessToken.flatMap(NoveliaAccountClaims.parse)
    }

    private func canModify(_ comment: NoveliaComment) -> Bool {
        guard let created = NovelCommentModeration.createdDate(from: comment.createdAt) else {
            return viewer?.role == "admin"
        }
        let userID = viewer?.userID ?? (viewer?.username == comment.authorUsername ? comment.authorId : nil)
        return NovelCommentModeration.canModify(
            authorID: comment.authorId, createdAt: created,
            viewerUserID: userID, viewerRole: viewer?.role)
    }

    @ViewBuilder
    private func unavailableCommentBody(id: Int, label: String, markdown: String, isReply: Bool) -> some View {
        let hasOriginal = viewer?.role == "admin" && !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isExpanded = expandedUnavailableIDs.contains(id)
        if hasOriginal {
            Button {
                if isExpanded { expandedUnavailableIDs.remove(id) }
                else { expandedUnavailableIDs.insert(id) }
            } label: {
                Text("\(label) · \(isExpanded ? "收起原文" : "查看原文")")
                    .font(isReply ? NoveliaStyle.fontFootnote : .system(size: 13, weight: .medium))
                    .foregroundStyle(NoveliaStyle.brandGreen)
            }
            .buttonStyle(.plain)
            if isExpanded {
                ForumMarkdownBody(markdown: markdown, mode: .comment)
                    .font(isReply ? NoveliaStyle.fontFootnote : .system(size: 14))
                    .foregroundStyle(NoveliaStyle.ink)
                    .lineSpacing(isReply ? 3 : 4)
            }
        } else {
            Text(label)
                .font(isReply ? NoveliaStyle.fontFootnote : .system(size: 13))
                .foregroundStyle(NoveliaStyle.muted)
        }
    }

    @ViewBuilder
    private func commentActions(_ comment: NoveliaComment, rootComment: NoveliaComment, scrollProxy: ScrollViewProxy) -> some View {
        let canReplyItem = comment.status == 0 && rootComment.status == 0
        let canEditOrDelete = comment.status == 0 && canModify(comment)
        let canBlock = viewer?.userID != comment.authorId && viewer?.username != comment.authorUsername
        if canReplyItem || canEditOrDelete || canBlock {
            HStack(spacing: 14) {
                if canReplyItem {
                    Button {
                        let isSelfReply = (viewer?.userID != nil && viewer?.userID == comment.authorId)
                            || viewer?.username == comment.authorUsername
                            || auth.username == comment.authorUsername
                        let target = CommentReplyTarget(
                            rootID: comment.rootId ?? rootComment.id,
                            targetID: comment.id,
                            authorUsername: comment.authorUsername,
                            isSelfReply: isSelfReply
                        )
                        if editing != nil {
                            editing = nil
                            draft = target.initialDraft
                        } else {
                            draft = target.applying(to: draft, previous: replyTarget)
                        }
                        replyTarget = target
                        withAnimation { scrollProxy.scrollTo(composerScrollID, anchor: .top) }
                        isComposerFocused = true
                    } label: {
                        Label("回复", systemImage: "arrowshape.turn.up.left")
                    }
                }
                if canEditOrDelete {
                    Button {
                        editing = comment
                        replyTarget = nil
                        draft = comment.content
                        withAnimation { scrollProxy.scrollTo(composerScrollID, anchor: .top) }
                        isComposerFocused = true
                    } label: { Label("编辑", systemImage: "pencil") }
                    Button { pendingDelete = comment } label: { Label("删除", systemImage: "trash") }
                }
                if canBlock {
                    Button { pendingBlock = comment } label: { Label("屏蔽", systemImage: "hand.raised") }
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .buttonStyle(.plain)
            .foregroundStyle(NoveliaStyle.brandGreen)
        }
    }

    @MainActor
    private func delete(_ comment: NoveliaComment) async {
        pendingDelete = nil
        guard canModify(comment) else { sendError = "评论删除时限已过。"; return }
        do {
            try await discoverDeps.bookComments.deleteNovelComment(id: comment.id)
            extraReplies.removeAll()
            replyPaging.removeAll()
            await loadComments(page: page)
        } catch { sendError = error.localizedDescription }
    }

    @MainActor
    private func block(_ comment: NoveliaComment) async {
        pendingBlock = nil
        do {
            try await discoverDeps.bookComments.setNovelCommentAuthorBlocked(userID: comment.authorId, blocked: true)
            hiddenAuthors.insert(comment.authorId)
            await loadComments(page: page)
        } catch { sendError = error.localizedDescription }
    }
}

enum NoveliaFavoritesUIError: LocalizedError {
    case noFolders

    var errorDescription: String? { "网页账号下没有可用的收藏夹，请先在 Novelia 网页端创建收藏夹。" }
}
