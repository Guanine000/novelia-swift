// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// 只计算历史快照。账号切换、请求失效和写盘时机仍由 App 的历史 Store 管理。
enum ReadingHistoryRules {
    static func localRecord(
        novel: Novel, chapterID: String, chapterIndex: Int, chapterTitle: String?, readAt: Date
    ) -> WebNovelLocalReadRecord? {
        guard !novel.id.isEmpty, !chapterID.isEmpty, chapterIndex >= 0 else { return nil }
        return WebNovelLocalReadRecord(
            novel: WebNovelBookshelfLogic.compactNovel(novel),
            chapterID: chapterID,
            chapterIndex: chapterIndex,
            chapterTitle: chapterTitle?.isEmpty == true ? nil : chapterTitle,
            readAt: readAt
        )
    }

    // 保留操作顺序，避免设备时钟变化时按时间重新排序。
    static func inserting(_ record: WebNovelLocalReadRecord, into records: [WebNovelLocalReadRecord]) -> [WebNovelLocalReadRecord] {
        var existing = records
        existing.removeAll { $0.novel.id == record.novel.id }
        existing.insert(record, at: 0)
        if existing.count > 200 {
            existing = Array(existing.prefix(200))
        }
        return existing
    }

    static func localScope(for account: String?) -> String {
        guard let account, !account.isEmpty else { return "anonymous" }
        return "account:" + account
    }

    static func cacheKey(for account: String) -> String { "cloudReadingHistory.v1.\(account)" }
    static func localReadCacheKey(for scope: String) -> String { "localWebReadHistory.v1.\(scope)" }

    static func deduplicated(_ items: [NoveliaCloudReadingHistoryItem]) -> [NoveliaCloudReadingHistoryItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }
}
