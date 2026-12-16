// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// 从 ReadingSessionState 派生的只读快照，供朗读、统计、AI 回顾、人物卡与剩余阅读时间等周边模块一致读取会话状态。
struct ReadingSessionSnapshot: Equatable, Sendable {
    let sessionID: UUID?
    let bookKey: String?
    let chapterIndex: Int?
    let engine: ReaderEnginePolicy.Engine?
    let isActive: Bool

    init(state: ReadingSessionState) {
        switch state {
        case .idle:
            sessionID = nil
            bookKey = nil
            chapterIndex = nil
            engine = nil
            isActive = false
        case let .opening(id, book, engine, _):
            sessionID = id
            bookKey = book.bookKey
            chapterIndex = nil
            self.engine = engine
            isActive = true
        case let .active(id, book, chapter, engine, _):
            sessionID = id
            bookKey = book.bookKey
            chapterIndex = chapter.index
            self.engine = engine
            isActive = true
        case let .closed(id, book, _):
            sessionID = id
            bookKey = book.bookKey
            chapterIndex = nil
            engine = nil
            isActive = false
        }
    }
}

/// 单实例会话事件到阅读时长统计的轻量桥接：
/// 仅订阅所属阅读器的 ReadingSessionCoordinator（不构成全局事件总线），
/// 在非恢复章节激活或真实位置提交时触发 checkpoint，在会话关闭时触发 end；朗读移交不误关统计。
@MainActor
final class ReadingSessionActivityBridge {
    private weak var coordinator: ReadingSessionCoordinator?
    private var observerID: UUID?

    init(
        coordinator: ReadingSessionCoordinator,
        onCheckpoint: @escaping () -> Void,
        onEnd: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.observerID = coordinator.addObserver { event in
            switch event {
            case let .chapterActivated(_, _, _, _, isRestoring):
                if !isRestoring { onCheckpoint() }
            case .positionCommitted:
                onCheckpoint()
            case .closed:
                onEnd()
            case .opened, .engineSwitched, .contentVersionChanged, .speechHandedOff:
                break
            }
        }
    }

    convenience init(
        coordinator: ReadingSessionCoordinator,
        sessionID: UUID,
        recorder: any ReadingTimeRecording
    ) {
        self.init(
            coordinator: coordinator,
            onCheckpoint: { recorder.checkpoint(id: sessionID) },
            onEnd: { recorder.end(id: sessionID) }
        )
    }

    func detach() {
        if let observerID {
            coordinator?.removeObserver(observerID)
        }
        observerID = nil
        coordinator = nil
    }
}
