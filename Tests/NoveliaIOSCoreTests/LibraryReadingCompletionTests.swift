import Foundation
import XCTest
@testable import NoveliaIOSCore

final class LibraryReadingCompletionTests: XCTestCase {
    func testWebNovelLastChapterID() {
        XCTAssertTrue(LibraryReadingCompletion.isAtLastChapter(
            remoteLastChapterID: "c-last", positionChapterID: "c-last"
        ))
        XCTAssertFalse(LibraryReadingCompletion.isAtLastChapter(
            remoteLastChapterID: "c-last", positionChapterID: "c-1"
        ))
        // 有源站章节 ID 时，不因目录序号误判。
        XCTAssertFalse(LibraryReadingCompletion.isAtLastChapter(
            remoteLastChapterID: "c-last",
            positionChapterID: "c-1",
            chapterIndex: 9,
            chapterCount: 10
        ))
    }

    func testTXTLastChapterIndex() {
        XCTAssertTrue(LibraryReadingCompletion.isAtLastChapter(chapterIndex: 4, chapterCount: 5))
        XCTAssertTrue(LibraryReadingCompletion.isAtLastChapter(chapterIndex: 0, chapterCount: 1))
        XCTAssertFalse(LibraryReadingCompletion.isAtLastChapter(chapterIndex: 3, chapterCount: 5))
        XCTAssertFalse(LibraryReadingCompletion.isAtLastChapter(chapterIndex: 4, chapterCount: 0))
        XCTAssertFalse(LibraryReadingCompletion.isAtLastChapter(chapterIndex: 0, chapterCount: nil))
        XCTAssertFalse(LibraryReadingCompletion.isAtLastChapter(chapterIndex: nil, chapterCount: 5))
    }

    func testShouldPresentEndSheetOncePerSession() {
        XCTAssertTrue(LibraryReadingCompletion.shouldPresentEndSheet(
            didPresentThisSession: false, isAtEnd: true, isForwardTurn: true
        ))
        XCTAssertFalse(LibraryReadingCompletion.shouldPresentEndSheet(
            didPresentThisSession: true, isAtEnd: true, isForwardTurn: true
        ))
        XCTAssertFalse(LibraryReadingCompletion.shouldPresentEndSheet(
            didPresentThisSession: false, isAtEnd: true, isForwardTurn: false
        ))
        XCTAssertFalse(LibraryReadingCompletion.shouldPresentEndSheet(
            didPresentThisSession: false, isAtEnd: false, isForwardTurn: true
        ))
    }

    func testExplicitlyRequestedEndSheetCanReopenOnlyAtEnd() {
        XCTAssertTrue(LibraryReadingCompletion.shouldPresentEndSheet(
            didPresentThisSession: false, isAtEnd: true, isForwardTurn: false, explicitlyRequested: true
        ))
        XCTAssertTrue(LibraryReadingCompletion.shouldPresentEndSheet(
            didPresentThisSession: true, isAtEnd: true, isForwardTurn: false, explicitlyRequested: true
        ))
        XCTAssertFalse(LibraryReadingCompletion.shouldPresentEndSheet(
            didPresentThisSession: false, isAtEnd: false, isForwardTurn: false, explicitlyRequested: true
        ))
    }

    func testTXTEndMarkerMustBeInVisibleReadingArea() {
        let viewport = CGRect(x: 0, y: 100, width: 400, height: 700)
        let footer = CGRect(x: 0, y: 720, width: 400, height: 80)
        func canFinish(_ markerY: CGFloat?) -> Bool {
            LibraryReadingCompletion.isTXTEndVisible(
                endMarker: markerY.map { CGRect(x: 20, y: $0, width: 360, height: 1) },
                viewport: viewport,
                footer: footer
            )
        }
        XCTAssertFalse(canFinish(nil)) // 正文尚未排版
        XCTAssertFalse(canFinish(1_600)) // 刚打开长末章
        XCTAssertFalse(canFinish(750)) // 正文末尾仍被底栏遮挡
        XCTAssertFalse(canFinish(90)) // 末尾已离开视口
        XCTAssertTrue(canFinish(719)) // 正文末尾已滚入视口
        XCTAssertTrue(canFinish(250)) // 短末章无需滚动即可看完
    }

    func testEnteringTXTLastChapterDoesNotCompleteTheBook() {
        // 50 章的书，刚进入末章的估算已经达到通用的 98% 阈值。
        XCTAssertEqual(LibraryReadingCompletion.txtCompletionFraction(
            chapterIndex: 49, chapterCount: 50, chapterProgression: nil
        ), 0.98)
        XCTAssertFalse(LibraryReadingCompletion.hasFinishedTXT(
            chapterIndex: 49, chapterCount: 50, chapterProgression: nil
        ))
        XCTAssertFalse(LibraryReadingCompletion.hasFinishedTXT(
            chapterIndex: 49, chapterCount: 50, chapterProgression: 0.99
        ))
        XCTAssertFalse(LibraryReadingCompletion.hasFinishedTXT(
            chapterIndex: 50, chapterCount: 50, chapterProgression: 1
        ))
        XCTAssertFalse(LibraryReadingCompletion.hasFinishedTXT(
            chapterIndex: 3, chapterCount: 5, chapterProgression: 1
        ))
        XCTAssertTrue(LibraryReadingCompletion.hasFinishedTXT(
            chapterIndex: 49, chapterCount: 50, chapterProgression: 1
        ))
    }

    func testTXTCompletionFraction() throws {
        XCTAssertNil(LibraryReadingCompletion.txtCompletionFraction(
            chapterIndex: 0, chapterCount: nil, chapterProgression: 1
        ))
        XCTAssertEqual(
            try XCTUnwrap(LibraryReadingCompletion.txtCompletionFraction(
                chapterIndex: 0, chapterCount: 1, chapterProgression: 1
            )),
            1,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            try XCTUnwrap(LibraryReadingCompletion.txtCompletionFraction(
                chapterIndex: 4, chapterCount: 5, chapterProgression: 1
            )),
            1,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            try XCTUnwrap(LibraryReadingCompletion.txtCompletionFraction(
                chapterIndex: 4, chapterCount: 5, chapterProgression: 0
            )),
            0.8,
            accuracy: 0.0001
        )
        XCTAssertGreaterThanOrEqual(
            LibraryReadingCompletion.txtCompletionFraction(
                chapterIndex: 9, chapterCount: 10, chapterProgression: 0.8
            ) ?? 0,
            0.98
        )
        XCTAssertTrue(
            LibraryBookStatusAutoClassifier.isCompleted(
                fraction: LibraryReadingCompletion.txtCompletionFraction(
                    chapterIndex: 9, chapterCount: 10, chapterProgression: 1
                ),
                isAtLastChapter: true
            )
        )
        XCTAssertFalse(
            LibraryBookStatusAutoClassifier.isCompleted(
                fraction: LibraryReadingCompletion.txtCompletionFraction(
                    chapterIndex: 3, chapterCount: 10, chapterProgression: 0.5
                ),
                isAtLastChapter: false
            )
        )
    }
}
