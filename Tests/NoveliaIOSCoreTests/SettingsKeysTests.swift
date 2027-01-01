import Foundation
import XCTest
@testable import NoveliaIOSCore

/// 已存储在设备上的设置通过这些精确字符串查找；修改任一名称
/// 都会无提示地重置所有现有用户的对应设置。
final class SettingsKeysTests: XCTestCase {
    func testReaderShortcutLayoutPreservesOrderAndRejectsInvalidPreferences() {
        XCTAssertEqual(SettingsKey.readerShortcuts, "reader.shortcuts.v1")
        XCTAssertEqual(ReaderShortcut.layout("search,autoRead,notes"), [.contents, .autoRead, .notes])
        XCTAssertEqual(ReaderShortcut.layout("contents,autoRead,search,speech"), [.contents, .autoRead, .bookmarks, .speech])
        XCTAssertEqual(ReaderShortcut.layout("contents,bookmarks,speech,search"), ReaderShortcut.defaults)
        XCTAssertEqual(ReaderShortcut.layout("autoRead,notes,search,bad"), ReaderShortcut.defaults)
        XCTAssertEqual(ReaderShortcut.layout("timeline,characters,images,question"), [.timeline, .characters, .images, .question])
        for raw in ["", "speech,contents", "search,search,notes", "notes,images,bad,settings",
                    "contents,settings,notes,", "settings,speech,images,notes,contents"] {
            XCTAssertEqual(ReaderShortcut.layout(raw), [.contents, .bookmarks, .speech, .settings], raw)
        }
    }

    func testBilingualOrderPreservesLanguageIdentityAndEmptyParagraphs() {
        let original = "原文😀"
        let translation = "译文"
        XCTAssertEqual(ReaderBilingualOrder.originalFirst.ordered(original: original, translation: translation), [original, translation])
        XCTAssertEqual(ReaderBilingualOrder.translationFirst.ordered(original: original, translation: translation), [translation, original])
        XCTAssertEqual(ReaderBilingualOrder.translationFirst.ordered(original: original, translation: ""), ["", original])
        XCTAssertEqual(ReaderBilingualOrder(rawValue: "originalFirst"), .originalFirst)
        XCTAssertEqual(ReaderBilingualOrder(rawValue: "translationFirst"), .translationFirst)
    }

    func testPersistedKeysAreUnchanged() {
        XCTAssertEqual(SettingsKey.annotationFavoriteColors, "reader.annotation.favoriteColors")
        XCTAssertEqual(SettingsKey.annotationCustomColorHex, "reader.annotation.lastCustomColorHex")
        XCTAssertEqual(SettingsKey.annotationColor, "reader.annotation.lastColor")
        XCTAssertEqual(SettingsKey.annotationStyle, "reader.annotation.lastStyle")
        XCTAssertEqual(SettingsKey.readerFontSize, "readerFontSize")
        XCTAssertEqual(SettingsKey.readerAppearance, "readerAppearance")
        XCTAssertEqual(SettingsKey.autoReadSpeed, "reader.autoRead.speed")
        XCTAssertEqual(SettingsKey.autoReadInterval, "reader.autoRead.interval")
        XCTAssertEqual(SettingsKey.noteRecoveryDays, "reader.noteRecoveryDays.v1")
        XCTAssertEqual(SettingsKey.autoReadMinutes, "reader.autoRead.minutes")
        XCTAssertEqual(SettingsKey.readerMode, "readerMode")
        XCTAssertEqual(SettingsKey.readerTranslationSource, "readerTranslationSource")
        XCTAssertEqual(SettingsKey.readerPagedText, "readerPagedText")
        XCTAssertEqual(SettingsKey.readerEPUBDisablesScripts, "readerEPUBDisablesScripts")
        XCTAssertEqual(SettingsKey.readerBookBackgroundFollow, "readerBookBackgroundFollow")
        XCTAssertEqual(SettingsKey.readerTapZoneMode, "reader.tapZoneMode.v1")
        XCTAssertEqual(SettingsKey.readerFooterShowsBattery, "reader.footer.battery.v1")
        XCTAssertEqual(SettingsKey.readerFooterShowsTime, "reader.footer.time.v1")
        XCTAssertEqual(SettingsKey.readerFooterShowsProgress, "reader.footer.progress.v1")
        XCTAssertEqual(SettingsKey.appThemeColor, "appThemeColor")
        XCTAssertEqual(SettingsKey.appThemeCustomHex, "appThemeCustomHex")
        XCTAssertEqual(SettingsKey.libraryAutoReadingStatus, "library.autoReadingStatus.v1")
        XCTAssertEqual(SettingsKey.libraryAutoOnHoldDays, "library.autoReadingStatus.onHoldDays.v1")
        XCTAssertEqual(SettingsKey.libraryCoverFitModes, "library.coverFitModes.v1")
        XCTAssertEqual(SettingsKey.communityHideUnavailableComments, "community.hideUnavailableComments.v1")
        XCTAssertEqual(SettingsKey.tabBarOrder, "tabBar.order")
        XCTAssertEqual(SettingsKey.tabBarLaunch, "tabBar.launch")
        XCTAssertEqual(SettingsKey.tabBarLastSelected, "tabBar.lastSelected")
        XCTAssertEqual(SettingsKey.importedFontSync, "readerFonts.sync.v1")
        XCTAssertEqual(SettingsKey.Download.webNovelPreferences, "download.webNovel.preferences.v1")
        XCTAssertEqual(SettingsKey.Download.wenkuPreferences, "download.wenku.preferences.v1")
        XCTAssertEqual(SettingsKey.bookmarks(novelID: "syosetu/n1"), "bookmarks.syosetu/n1")
        XCTAssertEqual([SettingsKey.WebDAV.enabled, SettingsKey.WebDAV.address, SettingsKey.WebDAV.username,
                        SettingsKey.WebDAV.syncBooks, SettingsKey.WebDAV.syncTags, SettingsKey.WebDAV.syncBackgrounds,
                        SettingsKey.WebDAV.syncFonts, SettingsKey.WebDAV.fileHashes],
                       ["webdav.enabled", "webdav.address", "webdav.username", "webdav.syncBooks", "webdav.syncTags",
                        "webdav.syncBackgrounds", "webdav.syncFonts", "webdav.fileHashes.v1"])
        XCTAssertEqual(ReadingProgressStore.chapterKey(novelID: "syosetu/n1"), "progress.syosetu/n1")
        XCTAssertEqual(ReadingProgressStore.timeKey(novelID: "syosetu/n1"), "progressTime.syosetu/n1")
    }

    func testReadingProgressStore() {
        let suite = "ReadingProgressTest-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ReadingProgressStore(defaults: defaults)
        XCTAssertNil(store.chapterIndex(novelID: "a"), "unread novel has no progress")
        XCTAssertNil(store.updatedAt(novelID: "a"))
        defaults.set(0, forKey: "progress.a")
        XCTAssertEqual(store.chapterIndex(novelID: "a"), 0, "chapter 0 is real progress, not absence")
        let date = Date(timeIntervalSince1970: 1_000)
        store.save(chapterIndex: 7, updatedAt: date, novelID: "a")
        XCTAssertEqual(store.chapterIndex(novelID: "a"), 7)
        XCTAssertEqual(store.updatedAt(novelID: "a"), date)
        XCTAssertEqual(defaults.integer(forKey: "progress.a"), 7, "same storage as @AppStorage in the reader")
    }

    func testWebNovelDownloadPreferencesPersistenceAndFallbacks() {
        let suite = "WebNovelDownloadPrefsTest-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(WebNovelDownloadPreferences.load(from: defaults), .default)

        let custom = WebNovelDownloadPreferences(
            language: .japaneseThenChinese,
            translations: [.sakura, .gpt],
            translationsMode: .parallel,
            fileType: .txt,
            filenameLanguage: .japanese
        )
        custom.save(to: defaults)
        let loaded = WebNovelDownloadPreferences.load(from: defaults)
        XCTAssertEqual(loaded, custom)

        // 无译文时强制原文，有译文时恢复记忆语言。
        XCTAssertEqual(loaded.resolvedLanguage(availableSources: []), .original)
        XCTAssertEqual(loaded.resolvedLanguage(availableSources: [.youdao]), .japaneseThenChinese)

        // 保留记忆顺序并过滤掉当前作品缺失的译源；完全无交集时回退为当前作品可用译源。
        XCTAssertEqual(loaded.resolvedTranslations(availableSources: [.youdao, .gpt, .sakura]), [.sakura, .gpt])
        XCTAssertEqual(loaded.resolvedTranslations(availableSources: [.youdao, .sakura]), [.sakura])
        XCTAssertEqual(loaded.resolvedTranslations(availableSources: [.youdao]), [.youdao])
        XCTAssertEqual(loaded.resolvedTranslations(availableSources: []), [])

        // 损坏数据回退为默认值。
        defaults.set(Data("not-json".utf8), forKey: SettingsKey.Download.webNovelPreferences)
        XCTAssertEqual(WebNovelDownloadPreferences.load(from: defaults), .default)
    }

    func testWenkuDownloadPreferencesPersistenceAndFallbacks() {
        let suite = "WenkuDownloadPrefsTest-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let initial = WenkuDownloadPreferences.load(from: defaults)
        XCTAssertEqual(initial, .default)
        XCTAssertEqual(initial.resolvedMode, .translated)
        let defaultPick = initial.resolvedTranslator(availableTranslators: [.youdao, .sakura])
        XCTAssertEqual(defaultPick.translator, .youdao)
        XCTAssertFalse(defaultPick.isCustomSelection)

        let custom = WenkuDownloadPreferences(mode: .translationThenOriginal, translator: .gpt)
        custom.save(to: defaults)
        let loaded = WenkuDownloadPreferences.load(from: defaults)
        XCTAssertEqual(loaded, custom)
        XCTAssertEqual(loaded.resolvedMode, .translationThenOriginal)

        // 当前卷存在记忆译源时直接选用并标记自定义；不存在时回退为首个可用译源。
        let matched = loaded.resolvedTranslator(availableTranslators: [.baidu, .gpt, .sakura])
        XCTAssertEqual(matched.translator, .gpt)
        XCTAssertTrue(matched.isCustomSelection)

        let fallback = loaded.resolvedTranslator(availableTranslators: [.baidu, .sakura])
        XCTAssertEqual(fallback.translator, .baidu)
        XCTAssertFalse(fallback.isCustomSelection)

        // 异常保存为 .original 时回退为 .translated。
        WenkuDownloadPreferences(mode: .original, translator: .sakura).save(to: defaults)
        XCTAssertEqual(WenkuDownloadPreferences.load(from: defaults).resolvedMode, .translated)

        // 损坏数据回退为默认值。
        defaults.set(Data("{bad".utf8), forKey: SettingsKey.Download.wenkuPreferences)
        XCTAssertEqual(WenkuDownloadPreferences.load(from: defaults), .default)
    }
}
