// SPDX-License-Identifier: GPL-3.0-only
import Combine
import Foundation

/// 在线阅读会话协调器：供 ReaderView（滚动）与 OnlinePagedReader（原生分页 / Readium）共用同一会话实例。
/// 统一在线书籍身份、渲染版本、滚动加载代次、分页章节去重、恢复首帧保护及受代次约束的云端历史上报。
/// 不持有网络客户端、离线存储或 UI 状态，不设全局 shared。
@MainActor
final class OnlineReadingSession: ObservableObject {
    let coordinator: ReadingSessionCoordinator
    private(set) var currentBinding: ReadingBindingToken?
    private(set) var currentEngine: ReaderEnginePolicy.Engine?
    private(set) var currentContentVersion: String?
    private var lastPagedChapterIndex: Int?
    private var historyTask: Task<Void, Never>?

    init(onEvent: ((ReadingSessionEvent) -> Void)? = nil) {
        self.coordinator = ReadingSessionCoordinator(onEvent: onEvent)
    }

    deinit {
        historyTask?.cancel()
    }

    /// 构造会影响在线正文呈现或分页边界的渲染版本指纹。
    static func contentVersion(
        mode: String,
        translationSource: String,
        bilingualOrder: String,
        foldIllustrations: Bool,
        projectionRevision: Int
    ) -> String {
        "\(mode)|\(translationSource)|\(bilingualOrder)|\(foldIllustrations)|\(projectionRevision)"
    }

    /// 打开或恢复在线阅读会话；若已以相同书籍、引擎与渲染版本处于打开状态则保持不变。
    func openIfNeeded(
        novelID: String,
        providerID: String?,
        chapter: ReadingChapterIdentity,
        engine: ReaderEnginePolicy.Engine,
        contentVersion: String,
        restoring: Bool = true
    ) {
        let book = ReadingBookIdentity(
            source: .online(novelID: novelID, providerID: providerID),
            contentVersion: contentVersion
        )
        if let binding = currentBinding,
           coordinator.isCurrent(binding),
           currentEngine == engine,
           currentContentVersion == contentVersion,
           currentBookKey == book.bookKey {
            return
        }
        historyTask?.cancel()
        historyTask = nil
        lastPagedChapterIndex = nil
        currentEngine = engine
        currentContentVersion = contentVersion
        currentBinding = coordinator.open(
            book: book,
            initialChapter: engine == .scroll ? chapter : nil,
            engine: engine,
            restoring: restoring
        )
    }

    /// 仅在会话尚未打开（`.idle`）时兜底建立会话，避免子视图 `onAppear` 早于父视图时漏接；
    /// 已关闭（`.closed`）的会话绝不会被迟到回调重新打开。
    func ensureOpenedIfIdle(
        novelID: String,
        providerID: String?,
        chapter: ReadingChapterIdentity,
        engine: ReaderEnginePolicy.Engine,
        contentVersion: String,
        restoring: Bool = true
    ) {
        guard case .idle = coordinator.state else { return }
        openIfNeeded(
            novelID: novelID,
            providerID: providerID,
            chapter: chapter,
            engine: engine,
            contentVersion: contentVersion,
            restoring: restoring
        )
    }

    /// 切换在线阅读引擎（滚动 ↔ 原生分页 ↔ Readium），保留同一 sessionID 并使旧引擎绑定、加载和在途历史上报全部失效。
    func switchEngine(
        to newEngine: ReaderEnginePolicy.Engine,
        contentVersion: String,
        restoring: Bool = true
    ) {
        guard currentEngine != newEngine || currentContentVersion != contentVersion else { return }
        historyTask?.cancel()
        historyTask = nil
        lastPagedChapterIndex = nil
        guard let nextBinding = coordinator.switchEngine(
            to: newEngine,
            contentVersion: contentVersion,
            restoring: restoring
        ) else { return }
        currentBinding = nextBinding
        currentEngine = newEngine
        currentContentVersion = contentVersion
    }

    /// 在线显示模式、译源、双语顺序、折叠插图或文字投影变化时更新渲染版本，使旧绑定与旧加载失效。
    func updateContentVersion(_ newVersion: String, restoring: Bool = true) {
        guard currentContentVersion != newVersion else { return }
        historyTask?.cancel()
        historyTask = nil
        lastPagedChapterIndex = nil
        guard let nextBinding = coordinator.updateContentVersion(newVersion, restoring: restoring) else { return }
        currentBinding = nextBinding
        currentContentVersion = newVersion
    }

    /// 退出在线阅读器前若系统/云端朗读移交给跨页迷你条，发出 `.speechHandedOff` 供周边适配感知。
    @discardableResult
    func markSpeechHandoff() -> Bool {
        guard let binding = currentBinding else { return false }
        return coordinator.markSpeechHandoff(for: binding)
    }

    /// 退出在线阅读器时关闭会话，取消在途历史上报并拒绝一切后续迟到回调。
    func close(reason: ReadingSessionCloseReason = .exited) {
        historyTask?.cancel()
        historyTask = nil
        currentBinding = nil
        lastPagedChapterIndex = nil
        coordinator.close(reason: reason)
    }

    /// 滚动模式进入界面时的恢复守卫：若只是恢复已保存位置，不覆写同步位置；否则按当前章记录。
    func handleScrollAppear(
        chapter: ReadingChapterIdentity,
        isRestoringSavedPosition: Bool,
        recordPosition: () -> Void
    ) {
        guard currentEngine == .scroll, let binding = currentBinding, coordinator.isCurrent(binding) else { return }
        activateOpeningChapterIfNeeded(chapter, restoring: isRestoringSavedPosition, for: binding)
        if isRestoringSavedPosition {
            coordinator.commitPosition(chapter: chapter, cause: .restore, for: binding)
        } else if coordinator.commitPosition(chapter: chapter, cause: .turn, for: binding) {
            recordPosition()
        }
    }

    /// 滚动模式切章时记录进度并取消旧章在途历史上报。
    @discardableResult
    func handleScrollChapterChanged(
        chapter: ReadingChapterIdentity,
        cause: ReadingPositionCause = .turn,
        recordPosition: () -> Void
    ) -> Bool {
        guard currentEngine == .scroll, let binding = currentBinding, coordinator.isCurrent(binding) else { return false }
        historyTask?.cancel()
        historyTask = nil
        activateOpeningChapterIfNeeded(chapter, restoring: false, for: binding)
        guard coordinator.commitPosition(chapter: chapter, cause: cause, for: binding) else { return false }
        recordPosition()
        return true
    }

    /// 发起一次滚动章节加载，使旧章在途加载与历史上报立即失效。
    func beginScrollLoad(chapter: ReadingChapterIdentity) -> ReadingLoadToken? {
        guard currentEngine == .scroll, let binding = currentBinding, coordinator.isCurrent(binding) else { return nil }
        historyTask?.cancel()
        historyTask = nil
        return coordinator.beginChapterLoad(chapter: chapter, for: binding)
    }

    func isCurrent(_ load: ReadingLoadToken) -> Bool {
        coordinator.isCurrent(load)
    }

    @discardableResult
    func completeScrollLoad(_ load: ReadingLoadToken, restoring: Bool = false) -> Bool {
        coordinator.completeChapterLoad(load, restoring: restoring)
    }

    /// 协调在线分页（原生 / Readium）的位置回调：
    /// 校验会话未关闭、引擎与渲染版本匹配、章节去重、恢复首帧不覆写同步位置，并用可取消任务受控上报云端历史。
    @discardableResult
    func handlePagedPosition(
        chapter: ReadingChapterIdentity,
        expectedEngine: ReaderEnginePolicy.Engine,
        expectedVersion: String,
        isRestoringSavedPosition: () -> Bool,
        onUpdateChapterIndex: () -> Void,
        onRecordPosition: () -> Void,
        onPageTurn: () -> Void = {},
        onReportHistory: (@MainActor () async -> Void)? = nil
    ) -> Bool {
        guard expectedEngine != .scroll,
              let binding = currentBinding,
              coordinator.isCurrent(binding),
              currentEngine == expectedEngine,
              currentContentVersion == expectedVersion else { return false }

        // 首帧可能是恢复页的页首，不能用它覆盖原锚点。同章翻页只写本机，不重复上报。
        if lastPagedChapterIndex != nil { onPageTurn() }
        guard chapter.index != lastPagedChapterIndex else { return false }

        let isOpening = lastPagedChapterIndex == nil
        lastPagedChapterIndex = chapter.index
        let restoring = isOpening && isRestoringSavedPosition()
        activateOpeningChapterIfNeeded(chapter, restoring: restoring, for: binding)
        onUpdateChapterIndex()

        if restoring {
            coordinator.commitPosition(chapter: chapter, cause: .restore, for: binding)
        } else if coordinator.commitPosition(chapter: chapter, cause: .turn, for: binding) {
            onRecordPosition()
        }

        historyTask?.cancel()
        if let onReportHistory {
            historyTask = Task { [weak self] in
                guard !Task.isCancelled, let self, self.coordinator.isCurrent(binding) else { return }
                await onReportHistory()
            }
        } else {
            historyTask = nil
        }
        return true
    }

    private func activateOpeningChapterIfNeeded(
        _ chapter: ReadingChapterIdentity,
        restoring: Bool,
        for binding: ReadingBindingToken
    ) {
        if case .opening = coordinator.state,
           let load = coordinator.beginChapterLoad(chapter: chapter, for: binding) {
            coordinator.completeChapterLoad(load, restoring: restoring)
        }
    }

    private var currentBookKey: String? {
        switch coordinator.state {
        case let .opening(_, book, _, _), let .active(_, book, _, _, _):
            return book.bookKey
        case .idle, .closed:
            return nil
        }
    }
}

/// 每本在线书只保留最近一章的本机锚点。章节级同步仍由 ReadingPositionStore 管理。
struct OnlineChapterAnchor: Codable, Equatable {
    let chapterID: String
    let offset: Int
    let length: Int
    private let context: String
    private let inset: Int

    var fraction: Double { Double(offset) / Double(length) }
    var label: String { "章内 \(Int(fraction * 100))%" }

    init?(chapterID: String, text: String, offset: Int) {
        let source = text as NSString
        guard source.length > 0, !chapterID.isEmpty else { return nil }
        self.chapterID = chapterID
        length = source.length
        self.offset = min(max(0, offset), length - 1)
        // 保留短上下文，避开表情、组合字符的中间位置。
        let start = max(0, self.offset - 12)
        let range = source.rangeOfComposedCharacterSequences(for:
            NSRange(location: start, length: min(length - start, 32)))
        context = source.substring(with: range)
        inset = self.offset - range.location
    }

    func resolve(in text: String) -> Int? {
        let source = text as NSString
        guard source.length > 0 else { return nil }
        if offset == 0 { return 0 }
        let estimate = min(source.length - 1, Int((fraction * Double(source.length)).rounded()))
        let size = context.utf16.count
        if source.length == length, source.substring(with: NSRange(location: offset - inset, length: size)) == context {
            return offset
        }
        // 译源或单双语顺序变更后，重复句取最接近原比例的一处。完全找不到时才用比例。
        var best: Int?
        var cursor = 0
        while cursor <= source.length - size {
            let match = source.range(of: context, options: .literal,
                                     range: NSRange(location: cursor, length: source.length - cursor))
            guard match.location != NSNotFound else { break }
            let candidate = match.location + inset
            if let best, abs(best - estimate) <= abs(candidate - estimate) { break }
            best = candidate
            cursor = NSMaxRange(match)
        }
        return best ?? estimate
    }

    private static func key(_ book: String, _ account: String) -> String {
        "reader.onlineAnchor.v1.\(account.utf8.count).\(account).\(book)"
    }

    static func read(_ defaults: UserDefaults, book: String, account: String, chapter: String) -> Self? {
        guard let data = defaults.data(forKey: key(book, account)),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              value.chapterID == chapter, value.offset >= 0, value.offset < value.length,
              value.inset >= 0, value.inset <= value.offset, value.inset < value.context.utf16.count,
              value.context.utf16.count <= value.length - (value.offset - value.inset) else { return nil }
        return value
    }

    func save(_ defaults: UserDefaults, book: String, account: String) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.key(book, account))
        }
    }
}
