import XCTest
@testable import NoveliaIOSCore

final class ReaderSettingsTests: XCTestCase {
    @MainActor
    func testReadiumCurlPreferenceIsIndependentAndDoesNotMigrateLayout() throws {
        let suite = "ReadiumCurl-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let layout = Data(#"{"fontSize":22,"leftMargin":31}"#.utf8)
        defaults.set(layout, forKey: ReaderSettings.epubStyleKey)
        let settings = ReaderSettings(defaults: defaults)
        XCTAssertFalse(settings.readiumPageCurlEnabled)
        XCTAssertNil(defaults.object(forKey: SettingsKey.readerReadiumPageCurl))
        settings.readiumPageCurlEnabled = true
        let restored = ReaderSettings(defaults: defaults)
        XCTAssertTrue(restored.readiumPageCurlEnabled)
        XCTAssertFalse(restored.nativePageCurlEnabled)
        XCTAssertEqual(defaults.data(forKey: ReaderSettings.epubStyleKey), layout)
        XCTAssertNil(defaults.object(forKey: SettingsKey.readerEPUBReadium))
    }

    @MainActor
    func testNativeCurlPreferenceDoesNotChangeLayoutOrReadium() throws {
        let suite = "NativeCurl-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let layout = Data(#"{"fontSize":22,"leftMargin":31}"#.utf8)
        defaults.set(layout, forKey: ReaderSettings.epubStyleKey)
        defaults.set(true, forKey: SettingsKey.readerEPUBReadium)
        let settings = ReaderSettings(defaults: defaults)
        XCTAssertFalse(settings.nativePageCurlEnabled)
        XCTAssertNil(defaults.object(forKey: SettingsKey.readerNativePageCurl))
        settings.nativePageCurlEnabled = true
        XCTAssertTrue(ReaderSettings(defaults: defaults).nativePageCurlEnabled)
        XCTAssertEqual(defaults.data(forKey: ReaderSettings.epubStyleKey), layout)
        XCTAssertTrue(defaults.bool(forKey: SettingsKey.readerEPUBReadium))
    }

    @MainActor
    func testExistingFlowPreferenceWinsAndReadsWithoutMigrationWrites() throws {
        let suite = "ReaderSettings-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(25.0, forKey: "readerFontSize")
        let original = Data(#"{"fontSize":21,"leftMargin":27,"futureOption":"keep"}"#.utf8)
        defaults.set(original, forKey: "epubPrototype.readerStyle.v1")
        let settings = ReaderSettings(defaults: defaults)
        XCTAssertEqual(settings.fontSize, 25)
        XCTAssertEqual(defaults.data(forKey: ReaderSettings.epubStyleKey), original)
        settings.fontSize = 28
        let style = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(defaults.data(forKey: ReaderSettings.epubStyleKey))) as? [String: Any])
        XCTAssertEqual(style["fontSize"] as? Double, 28)
        XCTAssertEqual(style["leftMargin"] as? Int, 27)
        XCTAssertEqual(style["futureOption"] as? String, "keep")
        XCTAssertEqual(defaults.double(forKey: "readerFontSize"), 28)
        XCTAssertEqual(ReaderSettings(defaults: defaults).fontSize, 28)
    }

    @MainActor
    func testEPUBFallbackAndInvalidValues() throws {
        let suite = "ReaderSettings-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data(#"{"fontSize":23}"#.utf8), forKey: ReaderSettings.epubStyleKey)
        let settings = ReaderSettings(defaults: defaults)
        XCTAssertEqual(settings.fontSize, 23)
        settings.fontSize = 100
        XCTAssertEqual(settings.fontSize, 36)
        settings.adjustFontSize(by: -100)
        XCTAssertEqual(settings.fontSize, 12)
        settings.fontSize = .nan
        XCTAssertEqual(settings.fontSize, 20)
        settings.appearanceRaw = "unexpected"
        XCTAssertEqual(settings.appearanceRaw, "system")
    }

    @MainActor
    func testAppearanceAndProgressUseExistingKeys() throws {
        let suite = "ReaderSettings-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ReaderSettings(defaults: defaults)
        XCTAssertFalse(settings.isDark(systemIsDark: false))
        XCTAssertTrue(settings.isDark(systemIsDark: true))
        settings.appearanceRaw = "light"
        XCTAssertFalse(settings.isDark(systemIsDark: true))
        settings.appearanceRaw = "dark"
        XCTAssertTrue(settings.isDark(systemIsDark: false))
        XCTAssertEqual(defaults.string(forKey: "readerAppearance"), "dark")
        settings.progress.save(chapterIndex: 6, updatedAt: .distantPast, novelID: "example")
        XCTAssertEqual(defaults.integer(forKey: "progress.example"), 6)
    }

    @MainActor
    func testPagedTextReadingDefaultsOffAndPersists() throws {
        let suite = "ReaderSettings-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ReaderSettings(defaults: defaults)
        XCTAssertFalse(settings.pagedTextReading)
        XCTAssertNil(defaults.object(forKey: SettingsKey.readerPagedText), "reading must not write")
        settings.pagedTextReading = true
        XCTAssertTrue(ReaderSettings(defaults: defaults).pagedTextReading)
    }

    func testBookBackgroundFollowDefaultsToIgnoringNearWhite() {
        XCTAssertEqual(ReaderBookBackgroundFollow(storedValue: nil), .ignoreNearWhite)
        XCTAssertEqual(ReaderBookBackgroundFollow(storedValue: "unknown"), .ignoreNearWhite)
        XCTAssertEqual(ReaderBookBackgroundFollow(storedValue: "keepBackgroundImage"), .keepBackgroundImage)
    }

    func testIgnoreNearWhiteFollowsColoredPagesOnly() {
        let rule = ReaderBookBackgroundFollow.ignoreNearWhite
        // #88C1EC 标题页底色：跟随，即使设有背景图片。
        XCTAssertTrue(rule.follows(red: 136.0 / 255, green: 193.0 / 255, blue: 236.0 / 255, hasBackgroundImage: true))
        // 纯白与米白（#FAF7F0）：不跟随。
        XCTAssertFalse(rule.follows(red: 1, green: 1, blue: 1, hasBackgroundImage: false))
        XCTAssertFalse(rule.follows(red: 250.0 / 255, green: 247.0 / 255, blue: 240.0 / 255, hasBackgroundImage: false))
    }

    func testKeepBackgroundImageFollowsOnlyWithoutImage() {
        let rule = ReaderBookBackgroundFollow.keepBackgroundImage
        XCTAssertTrue(rule.follows(red: 1, green: 1, blue: 1, hasBackgroundImage: false))
        XCTAssertFalse(rule.follows(red: 136.0 / 255, green: 193.0 / 255, blue: 236.0 / 255, hasBackgroundImage: true))
    }
}

final class ReaderEnginePolicyTests: XCTestCase {
    func testAllContentModesAndBuildCapabilities() {
        for linked in [false, true] {
            for version in [15, 16, 17, 26] {
                let policy = ReaderEnginePolicy(nativeLinked: linked, supportsNativeUI: version >= 17)
                let canChoose = linked && version >= 17
                XCTAssertEqual(policy.showsEnginePicker, canChoose)
                for prefersReadium in [false, true] {
                    let expected: ReaderEnginePolicy.Engine = canChoose && !prefersReadium ? .native : .readium
                    let diagnostic = !linked ? "readium (legacy)" : (version < 17 ? "readium (iOS < 17)" : expected.rawValue)
                    XCTAssertEqual(policy.paginationDiagnostic(prefersReadium: prefersReadium), diagnostic)
                    for content in [ReaderEnginePolicy.Content.epub, .txt, .online] {
                        for paged in [false, true] {
                            let result = policy.engine(for: content, paged: paged, prefersReadium: prefersReadium)
                            XCTAssertEqual(result, content == .epub || paged ? expected : .scroll,
                                           "iOS \\(version), linked=\\(linked), \\(content), paged=\\(paged), preference=\\(prefersReadium)")
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testUpgradeDoesNotPersistForcedReadium() throws {
        let suite = "EngineUpgrade-\\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = SettingsKey.readerEPUBReadium
        for saved in [nil, false, true] as [Bool?] {
            defaults.set(saved, forKey: key)
            let settings = ReaderSettings(defaults: defaults)
            for version in [15, 16, 17] {
                let policy = ReaderEnginePolicy(nativeLinked: true, supportsNativeUI: version >= 17)
                let preference = settings.defaults.bool(forKey: key)
                XCTAssertEqual(policy.engine(for: .epub, paged: true, prefersReadium: preference),
                               version < 17 || saved == true ? .readium : .native)
                XCTAssertEqual(defaults.object(forKey: key) as? Bool, saved)
            }
        }
    }
}
