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

    func testTXTCompletionFraction() {
        XCTAssertNil(LibraryReadingCompletion.txtCompletionFraction(
            chapterIndex: 0, chapterCount: nil, chapterProgression: 1
        ))
        XCTAssertEqual(
            LibraryReadingCompletion.txtCompletionFraction(
                chapterIndex: 0, chapterCount: 1, chapterProgression: 1
            ),
            1,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            LibraryReadingCompletion.txtCompletionFraction(
                chapterIndex: 4, chapterCount: 5, chapterProgression: 1
            ),
            1,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            LibraryReadingCompletion.txtCompletionFraction(
                chapterIndex: 4, chapterCount: 5, chapterProgression: 0
            ),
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
