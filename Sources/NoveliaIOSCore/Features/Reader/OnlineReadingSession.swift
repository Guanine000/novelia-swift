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
        onReportHistory: (@MainActor () async -> Void)? = nil
    ) -> Bool {
        guard expectedEngine != .scroll,
              let binding = currentBinding,
              coordinator.isCurrent(binding),
              currentEngine == expectedEngine,
              currentContentVersion == expectedVersion,
              chapter.index != lastPagedChapterIndex else { return false }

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
