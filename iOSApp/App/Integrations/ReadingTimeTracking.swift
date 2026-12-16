import SwiftUI

/// 阅读页面的生命周期适配，消费 Root 注入的计时控制器；视图状态持有当前会话 ID。
/// 仅在页面可见、正文就绪、App 前台且记录开启时计时，退出或关闭后结束会话；
/// 若传入所属阅读器的 ReadingSessionCoordinator，翻页/切章与会话关闭同步触发 checkpoint / end。
private struct ReadingTimeModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var store: ReadingActivityController
    @State private var sessionID = UUID()
    @State private var visible = false
    @State private var activityBridge: ReadingSessionActivityBridge?
    private var recorder: ReadingActivityController { store }
    let book: ReadingBook
    let ready: Bool
    let session: ReadingSessionCoordinator?

    func body(content: Content) -> some View {
        content
            .onAppear {
                visible = true
                attachBridgeIfNeeded()
                update()
            }
            .onDisappear {
                visible = false
                activityBridge?.detach()
                activityBridge = nil
                recorder.end(id: sessionID)
            }
            .onValueChange(of: scenePhase) { _, _ in update() }
            .onValueChange(of: ready) { _, _ in update() }
            .onValueChange(of: store.isRecordingEnabled) { _, _ in update() }
            // 定期保存检查点；任务条件变化会取消循环，不能在后台继续累计。
            .task(id: visible && ready && scenePhase == .active && store.isRecordingEnabled) {
                guard visible && ready && scenePhase == .active && store.isRecordingEnabled else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
                    guard !Task.isCancelled else { return }
                    recorder.checkpoint(id: sessionID)
                }
            }
    }

    private func attachBridgeIfNeeded() {
        activityBridge?.detach()
        guard let session else {
            activityBridge = nil
            return
        }
        let id = sessionID
        let controller = store
        activityBridge = ReadingSessionActivityBridge(
            coordinator: session,
            onCheckpoint: { controller.checkpoint(id: id) },
            onEnd: { controller.end(id: id) }
        )
    }

    private func update() {
        if visible && ready && scenePhase == .active && store.isRecordingEnabled {
            recorder.begin(id: sessionID, book: book)
        } else {
            recorder.end(id: sessionID)
        }
    }
}

extension View {
    /// 阅读器只发送书籍、就绪状态与可选阅读会话，具体记录实现由 App 组装选择。
    func trackReadingTime(_ book: ReadingBook, ready: Bool, session: ReadingSessionCoordinator? = nil) -> some View {
        modifier(ReadingTimeModifier(book: book, ready: ready, session: session))
    }
}

