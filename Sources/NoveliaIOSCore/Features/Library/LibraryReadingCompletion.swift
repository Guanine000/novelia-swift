import Foundation

/// 书库完读判定与书末结束页触发条件。
/// 与 UI 分离，便于覆盖文库、导入 EPUB/TXT 与已下载网络小说的同一套规则。
enum LibraryReadingCompletion {
    /// 自动「读过」与完读卡「已读完」使用的末章判定。
    /// 已下载网络小说优先比较源站章节 ID；TXT 等本地书在已知目录章数时，以是否位于最后一章为准。
    static func isAtLastChapter(
        remoteLastChapterID: String? = nil,
        positionChapterID: String? = nil,
        chapterIndex: Int? = nil,
        chapterCount: Int? = nil
    ) -> Bool {
        if let remoteLastChapterID, let positionChapterID {
            return remoteLastChapterID == positionChapterID
        }
        guard let chapterIndex, let chapterCount, chapterCount > 0 else { return false }
        return chapterIndex >= chapterCount - 1
    }

    /// 书末的显式按钮可重复打开完读卡；向前翻的提示在同一阅读会话只出现一次。
    static func shouldPresentEndSheet(
        didPresentThisSession: Bool,
        isAtEnd: Bool,
        isForwardTurn: Bool,
        explicitlyRequested: Bool = false
    ) -> Bool {
        isAtEnd && (explicitlyRequested || (!didPresentThisSession && isForwardTurn))
    }

    /// 章末标记必须落在实际可读区域内；底栏可能覆盖滚动视口的一部分。
    static func isTXTEndVisible(endMarker: CGRect?, viewport: CGRect?, footer: CGRect?) -> Bool {
        guard let endMarker, let viewport, let footer,
              !endMarker.isEmpty, !viewport.isEmpty, !footer.isEmpty else { return false }
        let visibleBottom = min(viewport.maxY, footer.minY)
        return endMarker.minY >= viewport.minY && endMarker.maxY <= visibleBottom + 1
    }

    /// TXT 估算可以达到 98%，但只有确认过的最后一章末尾才算完读。
    static func hasFinishedTXT(chapterIndex: Int?, chapterCount: Int?, chapterProgression: Double?) -> Bool {
        guard let chapterCount, chapterCount > 0 else { return false }
        return chapterIndex == chapterCount - 1 && chapterProgression == 1
    }

    /// TXT 往往没有全书 `fraction`；在已记录目录章数时，用章序号与章内进度估算全书比例，供完读卡徽章使用。
    static func txtCompletionFraction(
        chapterIndex: Int?,
        chapterCount: Int?,
        chapterProgression: Double?
    ) -> Double? {
        guard let chapterIndex, let chapterCount, chapterCount > 0 else { return nil }
        let progression = min(1, max(0, chapterProgression ?? 0))
        return min(1, max(0, (Double(chapterIndex) + progression) / Double(chapterCount)))
    }
}
