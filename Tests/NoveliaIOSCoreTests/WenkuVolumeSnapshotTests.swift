import XCTest
@testable import NoveliaIOSCore

final class WenkuVolumeSnapshotTests: XCTestCase {
    private func detail(_ ids: [String], translated: [String] = [], id: String = "work", count: Int = 1, metadata: [WenkuVolumeMetadata] = []) throws -> WenkuNovelDetail {
        let volumes = try ids.map { volume in
            try JSONDecoder().decode(WenkuVolumeAvailability.self, from: JSONSerialization.data(withJSONObject:
                ["volumeId": volume, "total": count, "baidu": 0, "youdao": 0, "gpt": count, "sakura": 0]))
        }
        return .init(id: id, title: id, titleZh: "", cover: nil, authors: [], artists: [], keywords: [],
            publisher: nil, imprint: nil, latestPublishAt: nil, level: "0", introduction: "", webIds: [],
            volumes: metadata, glossary: [:], visited: 0, favored: nil, volumeZh: translated, volumeJp: volumes)
    }
    func testFirstCheckAndNewIDsIgnoreOrderingAndRemovals() throws {
        var history = WenkuVolumeHistory()
        let first = history.record(try detail(["one", "two"]), account: "a")
        XCTAssertEqual(first.status, .initial); XCTAssertTrue(first.newVolumeIDs.isEmpty)
        let second = history.record(try detail(["three", "two", "one"]), account: "a")
        XCTAssertEqual(second.status, .compared); XCTAssertEqual(second.newVolumeIDs, ["three"])
        XCTAssertTrue(history.record(try detail(["two", "three"]), account: "a").newVolumeIDs.isEmpty)
    }
    func testHistoryRoundTripIsolatesAccountsAndWorks() throws {
        var history = WenkuVolumeHistory()
        _ = history.record(try detail(["one"]), account: "a")
        XCTAssertEqual(history.record(try detail(["one", "two"]), account: "b").status, .initial)
        XCTAssertEqual(history.record(try detail(["one", "two"], id: "other"), account: "a").status, .initial)
        var reopened = try JSONDecoder().decode(WenkuVolumeHistory.self, from: JSONEncoder().encode(history))
        XCTAssertEqual(reopened.record(try detail(["one", "two"]), account: "a").newVolumeIDs, ["two"])
    }
    func testEmptyResponseDoesNotDestroyPreviousBaseline() throws {
        var history = WenkuVolumeHistory()
        _ = history.record(try detail(["one"]), account: "a", now: Date(timeIntervalSince1970: 10))
        let empty = history.record(try detail([]), account: "a")
        XCTAssertEqual(empty.status, .unavailable); XCTAssertNil(empty.snapshot)
        XCTAssertEqual(empty.previousCheck, Date(timeIntervalSince1970: 10))
        XCTAssertEqual(history.record(try detail(["one", "two"]), account: "a").newVolumeIDs, ["two"])
    }
    func testExistingOriginalCatalogIgnoresTranslatedAndChapterCountChanges() throws {
        var history = WenkuVolumeHistory()
        _ = history.record(try detail(["one"], translated: ["zh-one"], count: 1), account: "a")
        let next = history.record(try detail(["one"], translated: ["zh-one", "zh-two"], count: 99), account: "a")
        XCTAssertEqual(next.snapshot?.catalog, .original); XCTAssertTrue(next.newVolumeIDs.isEmpty)
    }
    func testSwitchingCatalogTypeStartsANewBaseline() throws {
        var history = WenkuVolumeHistory()
        _ = history.record(try detail([], translated: ["zh-one"]), account: "a")
        let changed = history.record(try detail(["jp-one"]), account: "a")
        XCTAssertEqual(changed.status, .catalogChanged); XCTAssertTrue(changed.newVolumeIDs.isEmpty)
        XCTAssertEqual(history.record(try detail(["jp-one", "jp-two"]), account: "a").newVolumeIDs, ["jp-two"])
    }
}

extension WenkuVolumeSnapshotTests {
    func testPublicationChangesDoNotChangeDownloadCatalog() throws {
        let data = Data(#"[{"asin":"B","title":"二","cover":"2"},{"asin":"A","title":"一","cover":"1"}]"#.utf8)
        let covers = try JSONDecoder().decode([WenkuVolumeMetadata].self, from: data)
        var history = WenkuVolumeHistory()
        let first = try detail(["A.epub", "special.epub"], metadata: covers)
        let baseline = history.record(first, account: "a")
        XCTAssertEqual(baseline.snapshot?.volumeIDs, ["A.epub", "special.epub"])
        let changed = try detail(["special.epub", "A.epub"], metadata: [covers[1]])
        XCTAssertTrue(history.record(changed, account: "a").newVolumeIDs.isEmpty)
        XCTAssertNil(WenkuVolumeSnapshot.make(from: try detail([], metadata: covers)))
    }
}

final class WenkuCatalogLevelTests: XCTestCase {
    func testWebLevelCodesAndAccountEligibility() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cutoff = now.addingTimeInterval(-30 * 86400)
        let basic: [WenkuCatalogLevel] = [.all, .lightNovel, .lightLiterature, .literature, .nonfiction]
        XCTAssertEqual(WenkuCatalogLevel.available(to: nil), basic)
        XCTAssertEqual(basic.map(\.rawValue), [0, 1, 2, 3, 4])
        var claims = NoveliaAccountClaims(username: "test", role: "member", userID: 1, createdAt: cutoff.addingTimeInterval(1))
        XCTAssertEqual(WenkuCatalogLevel.available(to: claims, now: now), basic)
        claims.createdAt = cutoff
        for role in ["member", "restricted", "trusted", "admin"] {
            claims.role = role
            XCTAssertEqual(WenkuCatalogLevel.available(to: claims, now: now), basic + [.adultMale, .adultFemale])
        }
        XCTAssertEqual(WenkuCatalogLevel.adultMale.rawValue, 5)
        XCTAssertEqual(WenkuCatalogLevel.adultFemale.rawValue, 6)
        for role in ["banned", "unknown"] {
            claims.role = role
            XCTAssertEqual(WenkuCatalogLevel.available(to: claims, now: now), basic)
        }
        claims.role = "admin"; claims.createdAt = nil
        XCTAssertEqual(WenkuCatalogLevel.available(to: claims, now: now), basic)
    }
}
