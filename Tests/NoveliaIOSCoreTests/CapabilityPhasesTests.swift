// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import NoveliaIOSCore

final class ChapterIllustrationTests: XCTestCase {
    func testOfficialMarkerAcceptsHTTPSAndPixivRefererOnly() {
        let pixiv = ChapterIllustration.httpsURL(in: "<图片>https://i.pximg.net/img-original/img/a.png")
        XCTAssertEqual(pixiv?.host, "i.pximg.net")
        XCTAssertEqual(ChapterIllustration.referer(for: pixiv!), ChapterIllustration.pixivReferer)

        let syosetu = ChapterIllustration.httpsURL(in: "<图片>https://example.com/chapter.png")
        XCTAssertNotNil(syosetu)
        XCTAssertNil(ChapterIllustration.referer(for: syosetu!))

        XCTAssertNil(ChapterIllustration.httpsURL(in: "见 <图片>https://i.pximg.net/a.png"))
        XCTAssertNil(ChapterIllustration.httpsURL(in: "<图片>http://i.pximg.net/a.png"))
        XCTAssertNil(ChapterIllustration.referer(for: URL(string: "https://i.pximg.net:8443/a.png")!))
        XCTAssertNil(ChapterIllustration.httpsURL(in: "https://i.pximg.net/a.png"))
    }

    func testCommentEditWindowIsTwentyMinutesForTheAuthor() throws {
        let created = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(NovelCommentModeration.canModify(authorID: 7, createdAt: created, viewerUserID: 7, viewerRole: "member", now: created.addingTimeInterval(19 * 60)))
        XCTAssertFalse(NovelCommentModeration.canModify(authorID: 7, createdAt: created, viewerUserID: 7, viewerRole: "member", now: created.addingTimeInterval(20 * 60)))
        XCTAssertFalse(NovelCommentModeration.canModify(authorID: 7, createdAt: created, viewerUserID: 8, viewerRole: "member", now: created))
        XCTAssertTrue(NovelCommentModeration.canModify(authorID: 7, createdAt: created, viewerUserID: nil, viewerRole: "admin", now: created.addingTimeInterval(3600)))
        let parsed = NovelCommentModeration.createdDate(from: "2026-01-02T03:04:05Z")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: try XCTUnwrap(parsed))
        XCTAssertEqual(parts.year, 2026)
        XCTAssertEqual(parts.month, 1)
        XCTAssertEqual(parts.day, 2)
        XCTAssertEqual(parts.hour, 3)
        XCTAssertEqual(parts.minute, 4)
        XCTAssertEqual(parts.second, 5)
    }
}

final class WebNovelFileDownloadTests: XCTestCase {
    @MainActor
    func testDownloadProgressIsIsolatedToTheObservedRequest() async {
        let outer = expectation(description: "原请求收到排队状态")
        let inner = expectation(description: "另一请求收到接收状态")

        await NovelFileTransferObservation.observe({ progress in
            XCTAssertEqual(progress, .queued)
            XCTAssertNil(progress.fraction)
            outer.fulfill()
        }) {
            await NovelFileTransferObservation.observe({ progress in
                XCTAssertEqual(progress, .receiving(bytes: 5, total: 10))
                XCTAssertEqual(progress.fraction, 0.5)
                inner.fulfill()
            }) {
                NovelFileTransferObservation.observer?(.receiving(bytes: 5, total: 10))
                await fulfillment(of: [inner], timeout: 2)
            }
            NovelFileTransferObservation.observer?(.queued)
            await fulfillment(of: [outer], timeout: 2)
        }
        XCTAssertNil(NovelFileTransferObservation.observer)
    }

    func testOfficialFilenameAndRepeatedTranslationQuery() {
        let request = WebNovelFileDownload(
            mode: .bilingual,
            translations: [.sakura, .gpt],
            translationsMode: .parallel,
            bilingualOrder: .chineseThenJapanese,
            fileType: .txt,
            filenameLanguage: .japanese
        )
        XCTAssertEqual(request.apiMode, "zh-jp")
        XCTAssertEqual(request.filename(chineseTitle: "中文名", japaneseTitle: "日本語/名"), "zh-jp.Bsg.日本語名.txt")
        let names = request.queryItems(chineseTitle: "中文名", japaneseTitle: "日本語").filter { $0.name == "translations" }.map(\.value)
        XCTAssertEqual(names, ["sakura", "gpt"])
        let chinese = WebNovelFileDownload.legacy(mode: .translated, translationSource: .youdao)
        XCTAssertEqual(chinese.filename(chineseTitle: "中文名", japaneseTitle: "日本語"), "zh.Yy.中文名.epub")
        XCTAssertEqual(chinese.translationsMode, .priority)
        let oldBilingual = WebNovelFileDownload.legacy(mode: .bilingual, translationSource: .sakura)
        XCTAssertEqual(oldBilingual.apiMode, "jp-zh")
        XCTAssertEqual(oldBilingual.translationsMode, .parallel)
    }

    func testOldDownloadRecordOmitsGeneratedOptions() throws {
        let novel = Novel(id: "remote/syosetu/n1", title: "书", author: "作者", summary: "", genres: [], chapters: [], accent: .moss, providerId: "syosetu", novelId: "n1")
        let record = DownloadedWebNovel(novel: novel, fileFilename: "old.epub", downloadedAt: Date(timeIntervalSince1970: 10),
                                        translationSource: .sakura, downloadMode: .bilingual, fileFormat: .epub)
        XCTAssertNil(record.generatedFileDownload)
        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(DownloadedWebNovel.self, from: data)
        XCTAssertEqual(decoded.fileFilename, "old.epub")
        XCTAssertNil(decoded.downloadTranslations)
    }

    func testAcceptTextDownloadRejectsEmptyZipAndHTML() throws {
        let client = NoveliaAPIClient()
        let response = HTTPURLResponse(url: URL(string: "https://n.novelia.cc/api/novel/syosetu/n1/file")!,
                                       statusCode: 200, httpVersion: nil, headerFields: nil)!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func run(_ bytes: Data) throws -> URL {
            let src = dir.appendingPathComponent(UUID().uuidString + ".tmp")
            let dst = dir.appendingPathComponent(UUID().uuidString + ".txt")
            try bytes.write(to: src)
            try client.acceptTextDownload(at: src, response: response, to: dst)
            return dst
        }

        XCTAssertThrowsError(try run(Data()))
        XCTAssertThrowsError(try run(Data([0x50, 0x4b, 0x03, 0x04])))
        XCTAssertThrowsError(try run(Data("  <!DOCTYPE html><html></html>".utf8)))
        let saved = try run(Data("第一章 正文".utf8))
        XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), "第一章 正文")
    }

    func testCustomFileDownloaderInjectedIntoNoveliaAPIClientWithoutDoubleRetry() async throws {
        final class StubFileDownloader: NoveliaSessionRenewal.FileDownloading, @unchecked Sendable {
            private let lock = NSLock()
            private(set) var callCount = 0
            private(set) var lastAuthorization: String?
            let statusCode: Int
            let payload: Data

            init(statusCode: Int, payload: Data) {
                self.statusCode = statusCode
                self.payload = payload
            }

            func download(request: URLRequest) async throws -> (URL, URLResponse) {
                lock.lock()
                callCount += 1
                lastAuthorization = request.value(forHTTPHeaderField: "Authorization")
                lock.unlock()
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("stub-dl-\(UUID().uuidString)")
                try payload.write(to: tmp)
                let response = HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (tmp, response)
            }
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 成功路径：确认走自定义下载器并携带 Bearer 令牌。
        let okDownloader = StubFileDownloader(statusCode: 200, payload: Data("正文内容".utf8))
        let client = NoveliaAPIClient(tokenProvider: { "test-jwt" }, fileDownloader: okDownloader)
        let dest = dir.appendingPathComponent("out.txt")
        let req = WebNovelFileDownload(mode: .translated, translations: [.sakura], translationsMode: .priority,
                                       bilingualOrder: .chineseThenJapanese, fileType: .txt, filenameLanguage: .chinese)
        try await client.downloadWebNovelFile(to: dest, providerId: "syosetu", novelId: "n1", title: "书", japaneseTitle: nil, request: req)
        XCTAssertEqual(okDownloader.callCount, 1)
        XCTAssertEqual(okDownloader.lastAuthorization, "Bearer test-jwt")
        XCTAssertEqual(try String(contentsOf: dest, encoding: .utf8), "正文内容")

        // 503 路径：自定义下载器内部已负责重试，外层 NoveliaSessionRenewal 不应二次重试。
        let failDownloader = StubFileDownloader(statusCode: 503, payload: Data("busy".utf8))
        let failClient = NoveliaAPIClient(tokenProvider: { nil }, fileDownloader: failDownloader)
        do {
            try await failClient.downloadWebNovelFile(to: dir.appendingPathComponent("fail.txt"), providerId: "syosetu", novelId: "n1", title: "书", japaneseTitle: nil, request: req)
            XCTFail("expected 503 error")
        } catch {
            XCTAssertEqual(failDownloader.callCount, 1)
        }
    }

    func testCommentBackwardCompatibilityAndAccountClaims() throws {
        let legacyJSON = Data(#"{"id":42,"subjectKey":"web-syosetu-n1","content":"你好","authorId":9,"authorUsername":"alice","status":0,"createdAt":"2026-01-02T03:04:05Z","updatedAt":"2026-01-02T03:04:05Z","replyCount":0}"#.utf8)
        let comment = try JSONDecoder().decode(NoveliaComment.self, from: legacyJSON)
        XCTAssertEqual(comment.id, 42)
        XCTAssertFalse(comment.authorBlocked)

        let payload = Data(#"{"sub":"alice","uid":9,"role":"admin","crat":1700000000}"#.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let claims = try XCTUnwrap(NoveliaAccountClaims.parse("hdr.\(payload).sig"))
        XCTAssertEqual(claims.username, "alice")
        XCTAssertEqual(claims.userID, 9)
        XCTAssertEqual(claims.role, "admin")
        XCTAssertEqual(claims.createdAt, Date(timeIntervalSince1970: 1_700_000_000))
    }

    func testCommentDeletionStateAndTimestampFormatting() throws {
        let normalNovel = try JSONDecoder().decode(
            NoveliaComment.self,
            from: Data(#"{"id":1,"subjectKey":"web-syosetu-n1","content":"正常评论","authorId":2,"authorUsername":"alice","status":0,"createdAt":"2026-01-02T03:04:05.123456Z","updatedAt":"2026-01-02T03:04:05.123456Z","replyCount":0}"#.utf8)
        )
        XCTAssertFalse(normalNovel.isDeleted)
        XCTAssertNil(normalNovel.unavailableLabel)
        XCTAssertTrue(normalNovel.isVisible(hideUnavailable: false))
        XCTAssertTrue(normalNovel.isVisible(hideUnavailable: true))

        let hiddenNovel = try JSONDecoder().decode(
            NoveliaComment.self,
            from: Data(#"{"id":2,"subjectKey":"web-syosetu-n1","content":"","authorId":2,"authorUsername":"alice","status":1,"createdAt":"2026-01-02T03:04:05Z","updatedAt":"2026-01-02T03:04:05Z","replyCount":0}"#.utf8)
        )
        XCTAssertTrue(hiddenNovel.isDeleted)
        XCTAssertEqual(hiddenNovel.unavailableLabel, "该评论已隐藏")
        XCTAssertTrue(hiddenNovel.isVisible(hideUnavailable: false))
        XCTAssertFalse(hiddenNovel.isVisible(hideUnavailable: true))

        let deletedForum = try JSONDecoder().decode(
            ForumComment.self,
            from: Data(#"{"id":4,"postId":10,"content":"","authorId":2,"authorUsername":"bob","status":2,"createdAt":"2026-01-02T03:04:05Z","updatedAt":"2026-01-02T03:04:05Z"}"#.utf8)
        )
        XCTAssertTrue(deletedForum.isDeleted)
        XCTAssertEqual(deletedForum.unavailableLabel, "该评论已删除")
        XCTAssertTrue(deletedForum.isVisible(hideUnavailable: false))
        XCTAssertFalse(deletedForum.isVisible(hideUnavailable: true))

        let blockedNovel = try JSONDecoder().decode(
            NoveliaComment.self,
            from: Data(#"{"id":5,"subjectKey":"web-syosetu-n1","content":"正常","authorId":3,"authorUsername":"carol","status":0,"createdAt":"2026-01-02T03:04:05Z","updatedAt":"2026-01-02T03:04:05Z","replyCount":0,"authorBlocked":true}"#.utf8)
        )
        XCTAssertFalse(blockedNovel.isVisible(hideUnavailable: false))
        XCTAssertFalse(blockedNovel.isVisible(hideUnavailable: true))

        let shanghai = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        XCTAssertEqual(
            NovelCommentModeration.displayTimestamp(from: "2026-01-02T03:04:05Z", timeZone: shanghai),
            "2026-01-02 11:04:05"
        )
        XCTAssertEqual(
            NovelCommentModeration.displayTimestamp(from: "2026-01-02T03:04:05.123456Z", timeZone: shanghai),
            "2026-01-02 11:04:05"
        )
        XCTAssertEqual(
            NovelCommentModeration.displayTimestamp(from: "2026-01-02T11:04:05.123456789+08:00", timeZone: shanghai),
            "2026-01-02 11:04:05"
        )
        XCTAssertEqual(
            NovelCommentModeration.displayTimestamp(from: "2026-01-02 03:04:05.987654+00", timeZone: shanghai),
            "2026-01-02 11:04:05"
        )
        XCTAssertEqual(
            NovelCommentModeration.displayTimestamp(from: "2026-01-02 03:04:05", timeZone: shanghai),
            "2026-01-02 11:04:05"
        )
        XCTAssertEqual(
            NovelCommentModeration.displayTimestamp(from: "2026-01-02T11:04:05+0800", timeZone: shanghai),
            "2026-01-02 11:04:05"
        )
        XCTAssertEqual(
            NovelCommentModeration.displayTimestamp(from: "invalid-time", timeZone: shanghai),
            "invalid-time"
        )
    }
}
