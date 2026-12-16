// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// 阅读内容的来源身份；保留既有 online/txt/epub 持久化键口径，不改变存储格式。
enum ReadingBookSource: Hashable, Sendable {
    case online(novelID: String, providerID: String?)
    case txt(fileHash: String, adjustmentRevision: Int)
    case epub(fileHash: String, webNovelID: String?)
}

/// 书籍与渲染版本身份；`bookKey` 区分所属书籍，`contentVersion` 承载译源、文字投影或手工目录等会改变正文的渲染版本。
struct ReadingBookIdentity: Hashable, Sendable {
    let source: ReadingBookSource
    let contentVersion: String

    init(source: ReadingBookSource, contentVersion: String = "") {
        self.source = source
        self.contentVersion = contentVersion
    }

    /// 沿用既有单书偏好与进度键前缀（online:/txt:/epub:）。
    var preferenceKey: String {
        switch source {
        case let .online(novelID, _): "online:\(novelID)"
        case let .txt(fileHash, _): "txt:\(fileHash)"
        case let .epub(fileHash, _): "epub:\(fileHash)"
        }
    }

    /// 判断是否属于同一本书（忽略渲染版本与 TXT 手工目录修订号）。
    var bookKey: String { preferenceKey }

    func withContentVersion(_ version: String) -> Self {
        Self(source: source, contentVersion: version)
    }
}

/// 章节身份；保留目录/spine 序号以及可选的稳定章节 ID（在线章节 ID 或已核对的网络 EPUB 章节 ID）。
struct ReadingChapterIdentity: Hashable, Sendable {
    let index: Int
    let stableID: String?

    init(index: Int, stableID: String? = nil) {
        self.index = index
        self.stableID = stableID
    }
}

/// 阅读位置变化原因；仅表达提交时机与意图，具体引擎坐标转换与落盘仍由对应阅读器与 ReadingPositionStore 负责。
enum ReadingPositionCause: String, Equatable, Sendable {
    case restore
    case turn
    case jump
    case speech
    case relayout
}

/// 会话关闭原因。
enum ReadingSessionCloseReason: String, Equatable, Sendable {
    case exited
    case switchedBook
}

/// 阅读会话生命周期事件；通过单实例显式回调分发，禁止全局事件总线。
enum ReadingSessionEvent: Equatable, Sendable {
    case opened(sessionID: UUID, book: ReadingBookIdentity, engine: ReaderEnginePolicy.Engine)
    case chapterActivated(
        sessionID: UUID,
        book: ReadingBookIdentity,
        chapter: ReadingChapterIdentity,
        engine: ReaderEnginePolicy.Engine,
        isRestoring: Bool
    )
    case positionCommitted(
        sessionID: UUID,
        book: ReadingBookIdentity,
        chapter: ReadingChapterIdentity,
        engine: ReaderEnginePolicy.Engine,
        cause: ReadingPositionCause
    )
    case engineSwitched(
        sessionID: UUID,
        book: ReadingBookIdentity,
        from: ReaderEnginePolicy.Engine,
        to: ReaderEnginePolicy.Engine
    )
    case contentVersionChanged(
        sessionID: UUID,
        book: ReadingBookIdentity,
        engine: ReaderEnginePolicy.Engine
    )
    case speechHandedOff(
        sessionID: UUID,
        book: ReadingBookIdentity,
        chapter: ReadingChapterIdentity?,
        engine: ReaderEnginePolicy.Engine
    )
    case closed(sessionID: UUID, book: ReadingBookIdentity, reason: ReadingSessionCloseReason)
}

/// 当前引擎绑定代次令牌；切引擎、内容版本变化、切书或退出后失效。
struct ReadingBindingToken: Sendable {
    let sessionID: UUID
    fileprivate let raw: RequestGeneration.Token
}

/// 单次章节加载代次令牌；绑定失效、启动新加载、切书或退出后均失效。
struct ReadingLoadToken: Sendable {
    let sessionID: UUID
    let chapter: ReadingChapterIdentity
    fileprivate let binding: RequestGeneration.Token
    fileprivate let raw: RequestGeneration.Token
}

/// 阅读会话状态机。
enum ReadingSessionState: Equatable, Sendable {
    case idle
    case opening(sessionID: UUID, book: ReadingBookIdentity, engine: ReaderEnginePolicy.Engine, isRestoring: Bool)
    case active(
        sessionID: UUID,
        book: ReadingBookIdentity,
        chapter: ReadingChapterIdentity,
        engine: ReaderEnginePolicy.Engine,
        isRestoring: Bool
    )
    case closed(sessionID: UUID, book: ReadingBookIdentity, reason: ReadingSessionCloseReason)
}

/// 单个阅读器实例持有的会话协调器；负责书籍/章节/版本身份、加载代次失效、恢复期提交保护、朗读移交与事件分发。
/// 不持有文件索引、章节缓存、持久化存储、排版引擎、WebView、音频合成器、统计或同步实现，不设全局 shared。
@MainActor
final class ReadingSessionCoordinator {
    private(set) var state: ReadingSessionState = .idle
    private(set) var isPositionCommitSuspended = false
    private var bindingGeneration = RequestGeneration()
    private var loadGeneration = RequestGeneration()
    private var onEvent: ((ReadingSessionEvent) -> Void)?
    private var observers: [(id: UUID, handler: (ReadingSessionEvent) -> Void)] = []

    init(onEvent: ((ReadingSessionEvent) -> Void)? = nil) {
        self.onEvent = onEvent
    }

    func setEventHandler(_ handler: ((ReadingSessionEvent) -> Void)?) {
        onEvent = handler
    }

    /// 在当前会话实例上注册独立观察者（不构成全局事件总线），返回用于注销的令牌。
    @discardableResult
    func addObserver(_ handler: @escaping (ReadingSessionEvent) -> Void) -> UUID {
        let id = UUID()
        observers.append((id: id, handler: handler))
        return id
    }

    func removeObserver(_ id: UUID) {
        observers.removeAll { $0.id == id }
    }

    /// 打开新会话；若当前已有进行中的会话，先以 `.switchedBook` 关闭并使全部旧绑定与旧加载失效。
    @discardableResult
    func open(
        book: ReadingBookIdentity,
        initialChapter: ReadingChapterIdentity? = nil,
        engine: ReaderEnginePolicy.Engine,
        restoring: Bool = true
    ) -> ReadingBindingToken {
        if activeContext != nil {
            close(reason: .switchedBook)
        }
        isPositionCommitSuspended = false
        let sessionID = UUID()
        let binding = ReadingBindingToken(sessionID: sessionID, raw: bindingGeneration.begin())
        loadGeneration.invalidate()

        if let initialChapter {
            state = .active(
                sessionID: sessionID,
                book: book,
                chapter: initialChapter,
                engine: engine,
                isRestoring: restoring
            )
            emit(.opened(sessionID: sessionID, book: book, engine: engine))
            emit(.chapterActivated(
                sessionID: sessionID,
                book: book,
                chapter: initialChapter,
                engine: engine,
                isRestoring: restoring
            ))
        } else {
            state = .opening(sessionID: sessionID, book: book, engine: engine, isRestoring: restoring)
            emit(.opened(sessionID: sessionID, book: book, engine: engine))
        }
        return binding
    }

    /// 校验引擎绑定是否仍属于当前未关闭会话。
    func isCurrent(_ binding: ReadingBindingToken) -> Bool {
        guard let context = activeContext, context.sessionID == binding.sessionID else { return false }
        return bindingGeneration.isCurrent(binding.raw)
    }

    /// 校验章节加载是否同时满足当前会话、当前绑定与最新加载代次。
    func isCurrent(_ load: ReadingLoadToken) -> Bool {
        guard let context = activeContext, context.sessionID == load.sessionID else { return false }
        return bindingGeneration.isCurrent(load.binding) && loadGeneration.isCurrent(load.raw)
    }

    /// 发起一次章节加载，使同一绑定下尚未完成的旧加载立即失效。
    func beginChapterLoad(chapter: ReadingChapterIdentity, for binding: ReadingBindingToken) -> ReadingLoadToken? {
        guard isCurrent(binding) else { return nil }
        let token = loadGeneration.begin()
        return ReadingLoadToken(sessionID: binding.sessionID, chapter: chapter, binding: binding.raw, raw: token)
    }

    /// 完成章节加载；仅当会话、绑定与加载代次全部仍有效时推进当前章节并发出 `.chapterActivated`。
    @discardableResult
    func completeChapterLoad(_ load: ReadingLoadToken, restoring: Bool = false) -> Bool {
        guard isCurrent(load), let context = activeContext else { return false }
        state = .active(
            sessionID: context.sessionID,
            book: context.book,
            chapter: load.chapter,
            engine: context.engine,
            isRestoring: restoring
        )
        emit(.chapterActivated(
            sessionID: context.sessionID,
            book: context.book,
            chapter: load.chapter,
            engine: context.engine,
            isRestoring: restoring
        ))
        return true
    }

    /// 在同一会话内切换阅读引擎（可选同时更新渲染版本）；旧引擎绑定与在途加载全部失效，等待新引擎重新激活章节。
    func switchEngine(
        to newEngine: ReaderEnginePolicy.Engine,
        contentVersion: String? = nil,
        restoring: Bool = true
    ) -> ReadingBindingToken? {
        guard let context = activeContext else { return nil }
        let updatedBook = contentVersion.map { context.book.withContentVersion($0) } ?? context.book
        let previousEngine = context.engine
        let binding = ReadingBindingToken(sessionID: context.sessionID, raw: bindingGeneration.begin())
        loadGeneration.invalidate()
        isPositionCommitSuspended = false
        state = .opening(
            sessionID: context.sessionID,
            book: updatedBook,
            engine: newEngine,
            isRestoring: restoring
        )
        emit(.engineSwitched(
            sessionID: context.sessionID,
            book: updatedBook,
            from: previousEngine,
            to: newEngine
        ))
        return binding
    }

    /// 同书渲染版本或修订变化（例如在线译源/双语排列、文字投影或 TXT 手工目录修订）；保留 sessionID，使旧绑定与旧加载失效。
    /// 若 `updatedBook` 属于另一本书，返回 nil，调用方应使用 `open(...)` 切书。
    func updateBook(_ updatedBook: ReadingBookIdentity, restoring: Bool = true) -> ReadingBindingToken? {
        guard let context = activeContext, updatedBook.bookKey == context.book.bookKey else { return nil }
        let binding = ReadingBindingToken(sessionID: context.sessionID, raw: bindingGeneration.begin())
        loadGeneration.invalidate()
        isPositionCommitSuspended = false
        state = .opening(
            sessionID: context.sessionID,
            book: updatedBook,
            engine: context.engine,
            isRestoring: restoring
        )
        emit(.contentVersionChanged(
            sessionID: context.sessionID,
            book: updatedBook,
            engine: context.engine
        ))
        return binding
    }

    /// 便捷入口：仅更新当前书的 `contentVersion`。
    func updateContentVersion(_ newVersion: String, restoring: Bool = true) -> ReadingBindingToken? {
        guard let context = activeContext else { return nil }
        return updateBook(context.book.withContentVersion(newVersion), restoring: restoring)
    }

    /// 在手工目录调整或重排期间暂停位置提交，避免旧目录/归零页码覆盖已保存进度。
    func setPositionCommitSuspended(_ suspended: Bool) {
        isPositionCommitSuspended = suspended
    }

    /// 协调一次阅读位置提交：
    /// - 会话未激活、绑定失效或处于暂停提交期时直接拒绝。
    /// - `.restore` 用于结束恢复态，不发出 `.positionCommitted`，避免打开恢复首帧误覆写同步进度。
    /// - `.relayout` 在恢复态下同样不提交；其余真实用户/朗读导航（`.turn`/`.jump`/`.speech`）清除恢复态并分发事件。
    @discardableResult
    func commitPosition(
        chapter: ReadingChapterIdentity,
        cause: ReadingPositionCause,
        for binding: ReadingBindingToken
    ) -> Bool {
        guard isCurrent(binding), !isPositionCommitSuspended else { return false }
        guard case let .active(sessionID, book, _, engine, isRestoring) = state else { return false }

        if cause == .restore {
            state = .active(sessionID: sessionID, book: book, chapter: chapter, engine: engine, isRestoring: false)
            return false
        }
        if cause == .relayout && isRestoring {
            return false
        }

        state = .active(sessionID: sessionID, book: book, chapter: chapter, engine: engine, isRestoring: false)
        emit(.positionCommitted(
            sessionID: sessionID,
            book: book,
            chapter: chapter,
            engine: engine,
            cause: cause
        ))
        return true
    }

    /// 标记朗读跨页移交，供宿主在退出阅读器前通知朗读与统计适配层。
    @discardableResult
    func markSpeechHandoff(for binding: ReadingBindingToken) -> Bool {
        guard isCurrent(binding), let context = activeContext else { return false }
        emit(.speechHandedOff(
            sessionID: context.sessionID,
            book: context.book,
            chapter: context.chapter,
            engine: context.engine
        ))
        return true
    }

    /// 结束当前阅读会话，使所有绑定与加载令牌立即失效；重复关闭安全无副作用。
    func close(reason: ReadingSessionCloseReason = .exited) {
        guard let context = activeContext else { return }
        bindingGeneration.invalidate()
        loadGeneration.invalidate()
        isPositionCommitSuspended = false
        state = .closed(sessionID: context.sessionID, book: context.book, reason: reason)
        emit(.closed(sessionID: context.sessionID, book: context.book, reason: reason))
    }

    private var activeContext: (
        sessionID: UUID,
        book: ReadingBookIdentity,
        chapter: ReadingChapterIdentity?,
        engine: ReaderEnginePolicy.Engine
    )? {
        switch state {
        case let .opening(sessionID, book, engine, _):
            return (sessionID, book, nil, engine)
        case let .active(sessionID, book, chapter, engine, _):
            return (sessionID, book, chapter, engine)
        case .idle, .closed:
            return nil
        }
    }

    private func emit(_ event: ReadingSessionEvent) {
        onEvent?(event)
        let currentObservers = observers
        for observer in currentObservers {
            observer.handler(event)
        }
    }
}
