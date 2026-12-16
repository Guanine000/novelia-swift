// SPDX-License-Identifier: GPL-3.0-only
import Combine
import Foundation

/// 本地 TXT 阅读会话协调器：供滚动阅读（DownloadedWebNovelTXTReader）与分页阅读（TXTPagedReader）共用同一实例。
/// 统一文件哈希、手工目录修订与规则指纹身份、切引擎失效、手工目录调整期暂停提交与退出拦截；
/// 不改变 TXTReadingPosition 坐标格式，不持有文件缓存或持久化存储，不设全局 shared。
@MainActor
final class TXTReadingSession: ObservableObject {
    let coordinator: ReadingSessionCoordinator
    private(set) var currentBinding: ReadingBindingToken?
    private(set) var currentEngine: ReaderEnginePolicy.Engine?
    private(set) var currentFileHash: String?
    private(set) var currentAdjustmentRevision = 0
    private(set) var currentRulesFingerprint: String?

    init(onEvent: ((ReadingSessionEvent) -> Void)? = nil) {
        self.coordinator = ReadingSessionCoordinator(onEvent: onEvent)
    }

    /// 打开或同步当前 TXT 会话：
    /// - 同书切换引擎调用 `switchEngine`；
    /// - 同书手工目录修订或规则指纹变化调用 `updateBook` 使旧目录绑定失效；
    /// - 新书或已关闭后重新进入则建立新会话。
    func openOrUpdate(
        fileHash: String,
        adjustmentRevision: Int,
        rulesFingerprint: String,
        chapter: ReadingChapterIdentity?,
        engine: ReaderEnginePolicy.Engine,
        restoring: Bool = true
    ) {
        let book = ReadingBookIdentity(
            source: .txt(fileHash: fileHash, adjustmentRevision: adjustmentRevision),
            contentVersion: rulesFingerprint
        )

        if let binding = currentBinding,
           coordinator.isCurrent(binding),
           currentFileHash == fileHash {
            if currentEngine != engine {
                if let next = coordinator.switchEngine(to: engine, contentVersion: rulesFingerprint, restoring: restoring) {
                    currentBinding = next
                    currentEngine = engine
                    currentRulesFingerprint = rulesFingerprint
                }
                if currentAdjustmentRevision != adjustmentRevision,
                   let next = coordinator.updateBook(book, restoring: restoring) {
                    currentBinding = next
                    currentAdjustmentRevision = adjustmentRevision
                }
                if let chapter, let activeBinding = currentBinding {
                    activateOpeningChapterIfNeeded(chapter, restoring: restoring, for: activeBinding)
                }
                return
            }
            if currentAdjustmentRevision != adjustmentRevision || currentRulesFingerprint != rulesFingerprint {
                if let next = coordinator.updateBook(book, restoring: restoring) {
                    currentBinding = next
                    currentAdjustmentRevision = adjustmentRevision
                    currentRulesFingerprint = rulesFingerprint
                }
                if let chapter, let activeBinding = currentBinding {
                    activateOpeningChapterIfNeeded(chapter, restoring: restoring, for: activeBinding)
                }
                return
            }
            if let chapter {
                activateOpeningChapterIfNeeded(chapter, restoring: restoring, for: binding)
            }
            return
        }

        currentFileHash = fileHash
        currentAdjustmentRevision = adjustmentRevision
        currentRulesFingerprint = rulesFingerprint
        currentEngine = engine
        currentBinding = coordinator.open(
            book: book,
            initialChapter: chapter,
            engine: engine,
            restoring: restoring
        )
    }

    /// 切换 TXT 滚动 ↔ 原生分页 ↔ Readium，使旧引擎绑定与迟到回调立即失效。
    func switchEngine(to newEngine: ReaderEnginePolicy.Engine, restoring: Bool = true) {
        guard currentEngine != newEngine else { return }
        guard let next = coordinator.switchEngine(to: newEngine, contentVersion: currentRulesFingerprint, restoring: restoring) else {
            return
        }
        currentBinding = next
        currentEngine = newEngine
    }

    /// 手工目录调整页显示期间暂停位置提交，避免旧目录边界或分页回调覆写迁移中的进度。
    func setAdjustmentSuspended(_ suspended: Bool) {
        coordinator.setPositionCommitSuspended(suspended)
    }

    /// 协调一次 TXT 阅读位置写入：校验会话未关闭、未处于手工目录调整期，且文件哈希、规则指纹与当前引擎全部匹配。
    @discardableResult
    func commitPosition(
        chapter: ReadingChapterIdentity,
        expectedFileHash: String,
        expectedRulesFingerprint: String,
        expectedEngine: ReaderEnginePolicy.Engine,
        cause: ReadingPositionCause = .turn,
        record: () -> Void
    ) -> Bool {
        guard let binding = currentBinding,
              coordinator.isCurrent(binding),
              !coordinator.isPositionCommitSuspended,
              currentFileHash == expectedFileHash,
              currentRulesFingerprint == expectedRulesFingerprint,
              currentEngine == expectedEngine else { return false }

        activateOpeningChapterIfNeeded(chapter, restoring: false, for: binding)
        guard coordinator.commitPosition(chapter: chapter, cause: cause, for: binding) else { return false }
        record()
        return true
    }

    /// 退出 TXT 阅读器前若朗读移交跨页迷你条，发出 `.speechHandedOff` 供周边适配感知。
    @discardableResult
    func markSpeechHandoff() -> Bool {
        guard let binding = currentBinding else { return false }
        return coordinator.markSpeechHandoff(for: binding)
    }

    /// 退出 TXT 阅读器，使全部绑定失效并拒收后续迟到回调。
    func close(reason: ReadingSessionCloseReason = .exited) {
        currentBinding = nil
        coordinator.close(reason: reason)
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
}

/// 本地与网络 EPUB 阅读会话协调器：供原生分页（EPUBReaderModel）与 Readium（ReadiumEPUBReaderModel）各自持有单实例。
/// 统一 EPUB 文件哈希与网络小说身份、重排期提交暂停、恢复首帧守卫、朗读跨页移交与退出关闭；
/// 保留各引擎既有坐标（原生 spine/offset/nativeOffset/sourceHash 与 Readium Locator JSON），不设全局 shared。
@MainActor
final class EPUBReadingSession: ObservableObject {
    let coordinator: ReadingSessionCoordinator
    private(set) var currentBinding: ReadingBindingToken?
    private(set) var currentEngine: ReaderEnginePolicy.Engine?
    private(set) var currentFileHash: String?
    private(set) var isClosedForExit = false

    init(onEvent: ((ReadingSessionEvent) -> Void)? = nil) {
        self.coordinator = ReadingSessionCoordinator(onEvent: onEvent)
    }

    /// 打开 EPUB 会话；保留既有 `epub:<hash>` 身份与可选的网络小说 ID。
    func open(
        fileHash: String,
        webNovelID: String?,
        contentVersion: String = "",
        initialChapter: ReadingChapterIdentity? = nil,
        engine: ReaderEnginePolicy.Engine,
        restoring: Bool = true
    ) {
        isClosedForExit = false
        currentFileHash = fileHash
        currentEngine = engine
        let book = ReadingBookIdentity(
            source: .epub(fileHash: fileHash, webNovelID: webNovelID),
            contentVersion: contentVersion
        )
        currentBinding = coordinator.open(
            book: book,
            initialChapter: initialChapter,
            engine: engine,
            restoring: restoring
        )
    }

    /// 文本分页宿主（在线/TXT 经 Readium 打开）重开时清除退出关闭标记。
    func resetForHostedTextBook() {
        isClosedForExit = false
    }

    /// 重排期间暂停位置提交，避免临时归零或中间页码写入持久化存储。
    func setRelayoutSuspended(_ suspended: Bool) {
        coordinator.setPositionCommitSuspended(suspended)
    }

    /// 结束恢复首帧（不写入同步进度，仅清除恢复态）。
    func finishRestoration(chapter: ReadingChapterIdentity) {
        guard !isClosedForExit, let binding = currentBinding, coordinator.isCurrent(binding) else { return }
        activateOpeningChapterIfNeeded(chapter, restoring: true, for: binding)
        coordinator.commitPosition(chapter: chapter, cause: .restore, for: binding)
    }

    /// 协调一次 EPUB 位置提交；会话已关闭、处于重排暂停或文件哈希不匹配时拒绝写入。
    @discardableResult
    func commitPosition(
        chapter: ReadingChapterIdentity,
        expectedFileHash: String,
        cause: ReadingPositionCause,
        record: () -> Void
    ) -> Bool {
        guard !isClosedForExit,
              let binding = currentBinding,
              coordinator.isCurrent(binding),
              currentFileHash == expectedFileHash else { return false }

        activateOpeningChapterIfNeeded(chapter, restoring: false, for: binding)
        guard coordinator.commitPosition(chapter: chapter, cause: cause, for: binding) else { return false }
        record()
        return true
    }

    /// 标记朗读跨页移交（Readium 官方朗读随模型保留在跨页迷你条时调用，不关闭会话）。
    @discardableResult
    func markSpeechHandoff() -> Bool {
        guard !isClosedForExit, let binding = currentBinding else { return false }
        return coordinator.markSpeechHandoff(for: binding)
    }

    /// 退出阅读器时关闭会话，拦截所有迟到的导航器或异步文本换算回调。
    func close(reason: ReadingSessionCloseReason = .exited) {
        isClosedForExit = true
        currentBinding = nil
        coordinator.close(reason: reason)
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
}
