// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// 普通 ZIP 只接收白名单偏好。字段缺省时保留目标设备的值，绝不导入任意 defaults 键。
struct PreferenceBackup: Codable {
    typealias K = SettingsKey
    let flags: [String: Bool]
    let values: [String: String]
    let numbers: [String: Double]
    let favorites: [String]?
    let style: EPUBReaderStyle?
    let prefetch: ChapterPrefetchPolicy?
    let webDownload: WebNovelDownloadPreferences?
    let wenkuDownload: WenkuDownloadPreferences?

    private static let flagKeys = [K.readerNativePageCurl, K.readerReadiumPageCurl, K.readerPagedText,
        K.readerKeepScreenOn, K.readerFoldIllustrations, K.readerFooterShowsBattery, K.readerFooterShowsTime,
        K.readerFooterShowsProgress, K.readerEPUBReadium, K.appDarkOLED, K.libraryAutoReadingStatus,
        K.libraryAutoInspectEPUBOnImport, K.communityHideUnavailableComments]
    private static let validators: [String: (String) -> Bool] = [
        K.readerAppearance: { ["dark", "light", "system"].contains($0) },
        K.readerMode: { ReaderMode(rawValue: $0) != nil },
        K.readerBilingualOrder: { ReaderBilingualOrder(rawValue: $0) != nil },
        K.readerTapZoneMode: { ReaderTapZoneMode(rawValue: $0) != nil },
        K.appThemeColor: { AppThemeColor(rawValue: $0) != nil },
        K.appPaperStyle: { AppPaperStyle(rawValue: $0) != nil },
        K.appThemeCustomHex: { ReaderAnnotation.normalizedHex($0) != nil },
        K.annotationCustomColorHex: { ReaderAnnotation.normalizedHex($0) != nil },
        K.annotationColor: { $0 == "custom" || ReaderAnnotation.Color(rawValue: $0) != nil },
        K.annotationStyle: { ReaderAnnotation.MarkStyle(rawValue: $0) != nil },
        "library.booksLayout": { LibraryBooksLayout(rawValue: $0) != nil }
    ]
    private static let ranges: [String: ClosedRange<Double>] = [
        K.readerFontSize: 12...36, K.autoReadSpeed: 5...120, K.autoReadInterval: 3...90, K.autoReadMinutes: 0...1440
    ]

    @MainActor init(_ reader: ReaderSettings) {
        let d = reader.defaults
        func read<T: Decodable>(_ key: String) -> T? {
            d.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
        }
        flags = Dictionary(uniqueKeysWithValues: Self.flagKeys.compactMap { k in
            d.object(forKey: k) == nil ? nil : (k, d.bool(forKey: k))
        })
        values = Dictionary(uniqueKeysWithValues: Self.validators.compactMap { k, valid in
            guard let v = d.string(forKey: k), valid(v) else { return nil }
            return (k, v)
        })
        numbers = Dictionary(uniqueKeysWithValues: Self.ranges.compactMap { k, r in
            guard d.object(forKey: k) != nil, r.contains(d.double(forKey: k)) else { return nil }
            return (k, d.double(forKey: k))
        })
        favorites = reader.annotations.favoriteColors
        style = read(ReaderSettings.epubStyleKey)
        prefetch = reader.prefetch
        webDownload = read(K.Download.webNovelPreferences)
        wenkuDownload = read(K.Download.wenkuPreferences)
    }

    func validate() throws {
        guard flags.keys.allSatisfy(Self.flagKeys.contains),
              values.allSatisfy({ Self.validators[$0.key]?($0.value) == true }),
              numbers.allSatisfy({ Self.ranges[$0.key]?.contains($0.value) == true }),
              (favorites ?? []).allSatisfy({ ReaderAnnotation.normalizedHex($0) != nil }),
              try JSONEncoder().encode(self).count <= 256 * 1024 else { throw LocalBackupError.invalidArchive }
        if let prefetch {
            guard [1, 3, 5, 10, 20].contains(prefetch.count),
                  [50, 100, 250, 500, 1000].contains(prefetch.megabytes) else { throw LocalBackupError.invalidArchive }
        }
        if let s = style {
            guard (8...72).contains(s.fontSize), (-10...48).contains(s.lineSpacing),
                  (0...80).contains(s.paragraphSpacing), (-5...10).contains(s.letterSpacing ?? 0),
                  (0...10).contains(s.firstLineIndentEm ?? 0),
                  [s.topMargin, s.bottomMargin, s.leftMargin, s.rightMargin].allSatisfy({ (0...160).contains($0) }),
                  (s.fontFamily ?? "").utf8.count <= 256 else { throw LocalBackupError.invalidArchive }
        }
    }

    @MainActor func apply(_ reader: ReaderSettings) throws {
        try validate()
        guard reader.activeBookID == nil else { throw LocalBackupError.invalidArchive }
        let d = reader.defaults
        if let style { d.set(try JSONEncoder().encode(style), forKey: ReaderSettings.epubStyleKey) }
        if let prefetch { reader.prefetch = prefetch }
        if let webDownload { d.set(try JSONEncoder().encode(webDownload), forKey: K.Download.webNovelPreferences) }
        if let wenkuDownload { d.set(try JSONEncoder().encode(wenkuDownload), forKey: K.Download.wenkuPreferences) }
        if let favorites { d.set(favorites, forKey: K.annotationFavoriteColors) }
        for (k,v) in flags { d.set(v, forKey: k) }
        for (k,v) in values { d.set(v, forKey: k) }
        for (k,v) in numbers {
            if k == K.autoReadMinutes { d.set(Int(v), forKey: k) } else { d.set(v, forKey: k) }
        }
        // 保持 App 注入的阅读设置与磁盘同步，避免下次退出阅读时写回旧值。
        if let v = flags[K.readerNativePageCurl] { reader.nativePageCurlEnabled = v }
        if let v = flags[K.readerReadiumPageCurl] { reader.readiumPageCurlEnabled = v }
        if let v = flags[K.readerPagedText] { reader.pagedTextReading = v }
        if let v = numbers[K.readerFontSize] { reader.fontSize = v }
        if let v = values[K.readerAppearance] { reader.appearanceRaw = v }
    }
}
