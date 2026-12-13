// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import NoveliaIOSCore

final class RequestGenerationTests: XCTestCase {
    func testOnlyNewestRequestIsCurrent() {
        var requests = RequestGeneration()
        let first = requests.begin()
        XCTAssertTrue(requests.isCurrent(first))
        let second = requests.begin()
        XCTAssertFalse(requests.isCurrent(first))
        XCTAssertTrue(requests.isCurrent(second))
    }

    func testInvalidationWithoutReplacementAndRestart() {
        var requests = RequestGeneration()
        let old = requests.begin()
        requests.invalidate()
        XCTAssertFalse(requests.isCurrent(old))
        requests.invalidate()
        let fresh = requests.begin()
        XCTAssertFalse(requests.isCurrent(old))
        XCTAssertTrue(requests.isCurrent(fresh))
    }

    func testIndependentRequestGroupsRejectEachOthersTokens() {
        var search = RequestGeneration()
        var ranking = RequestGeneration()
        let query = search.begin()
        let page = ranking.begin()
        XCTAssertFalse(search.isCurrent(page))
        XCTAssertFalse(ranking.isCurrent(query))
        search.invalidate()
        XCTAssertTrue(ranking.isCurrent(page))
    }
}
