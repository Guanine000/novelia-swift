// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import ReadiumZIPFoundation
import SwiftUI
import UniformTypeIdentifiers

/// 本地整库备份的元信息；保存在压缩包根目录的 `backup-meta.json`。
struct LocalBackupMetadata: Codable, Equatable {
    var version = 1
    let createdAt: Date
    let appVersion: String
    let webBookCount: Int
    let wenkuBookCount: Int
    let blobCount: Int
    // 旧整库包没有选择清单，按原有合并范围读取。
    var selected: Set<BackupPart>?
}

/// 本地整库恢复结果摘要。
struct LocalBackupSummary: Equatable {
    var restoredBooks = 0
    var skippedExistingBooks = 0
    var appliedMetadataBooks = 0
    var mergedPositions = 0
    var mergedBookmarks = 0
    var mergedAnnotations = 0
    var restoredRecoveries = 0
    var mergedTXTAdjustments = 0
}

enum LocalBackupError: LocalizedError {
    case invalidArchive
    case unsupportedVersion
    case corruptBlob(String)
    case missingBlob(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidArchive:
            "备份文件格式无效或已损坏，未修改当前数据。"
        case .unsupportedVersion:
            "此备份由更新版本的 Novelia 生成，当前版本无法读取。"
        case .corruptBlob(let name):
            "备份中的文件「\(name)」校验失败，已中止恢复以保护现有数据。"
        case .missingBlob(let name):
            "备份缺少引用的文件「\(name)」，已中止恢复。"
        case .writeFailed(let reason):
            "创建备份失败：\(reason)"
        }
    }
}

/// 恢复快照只进入用户主动导出的归档，WebDAV 接口不暴露快照或保留期。
@MainActor
protocol NoteBackupAccess {
    var annotationStore: ReaderAnnotationStore { get }
    var readerSettings: ReaderSettings { get }
}

/// 本地整库备份与恢复服务：复用现有同步模型与合并规则，将全部本机书籍、进度、书签、摘录、
/// TXT 手工分章、单书文字处理、系列、标签、背景、字体、人物卡与阅读统计打包为单一 zip，
/// 恢复时按记录类型合并，笔记优先比较删除与恢复代次。不包含账号凭据、WebDAV 密码与 AI API 密钥。
@MainActor
enum LocalLibraryBackupService {
    private static let maxJSONBytes = 32 * 1024 * 1024

    static func exportBackup(
        web: any SyncBookLibrary<DownloadedWebNovel>,
        wenku: any SyncBookLibrary<LocalWenkuEPUB>,
        local: any WebDAVSyncLocalState,
        statistics: any ReadingStatisticsSyncing,
        selected: Set<BackupPart> = BackupPart.legacy,
        progress: @escaping @MainActor (String) -> Void = { _ in }
    ) async throws -> URL {
        guard BackupPart.valid(selected) else { throw LocalBackupError.invalidArchive }
        progress("正在读取本机书库…")
        try await web.prepareForSync()
        try await wenku.prepareForSync()

        var manifest = WebDAVManifest()
        var blobsByHash: [String: URL] = [:]

        progress("正在整理书籍文件…")
        for book in web.books where selected.contains(.books) {
            try Task.checkCancellation()
            let assets = try await collectAssets(from: web.syncFiles(for: book), into: &blobsByHash)
            guard !assets.isEmpty else { throw LocalBackupError.missingBlob("书籍文件") }
            manifest.webBooks.append(WebDAVBook(record: book, assets: assets))
        }
        for book in wenku.books where selected.contains(.books) {
            try Task.checkCancellation()
            let assets = try await collectAssets(from: wenku.syncFiles(for: book), into: &blobsByHash)
            guard !assets.isEmpty else { throw LocalBackupError.missingBlob("书籍文件") }
            manifest.wenkuBooks.append(WebDAVBook(record: book, assets: assets))
        }

        guard manifest.backupBookAssets() != nil else { throw LocalBackupError.invalidArchive }
        progress("正在收集阅读进度与偏好…")
        if selected.contains(.positions) { manifest.positions = local.readingPositions }
        if selected.contains(.series) { manifest.librarySeries = local.librarySeries }
        if selected.contains(.statuses), !local.libraryReadingStatuses.statuses.isEmpty {
            manifest.libraryReadingStatuses = local.libraryReadingStatuses
        }
        if selected.contains(.bookmarks) { manifest.bookmarks = local.bookmarks }
        if selected.contains(.rules) { manifest.textProjections = local.textProjections }
        if selected.contains(.notes) { manifest.annotations = local.annotations }
        let access = local as? any NoteBackupAccess
        let notes = selected.contains(.trash) ? access?.annotationStore : nil
        if notes?.recoveryReadFailed == true { throw ReaderAnnotationStore.RecoveryError.unreadable }
        let snapshots = notes?.recoveries.filter { notes?.remainingDays($0.value) != 0 } ?? [:]
        if selected.contains(.chapters) { manifest.txtChapterAdjustments = local.txtChapterAdjustments }
        if selected.contains(.tags) { manifest.blockedTags = local.blockedTags }

        var backgrounds: [String: SyncedReaderBackground] = [:]
        for dark in [false, true] where selected.contains(.backgrounds) {
            let snapshot = try local.background(dark: dark)
            backgrounds[dark ? "dark" : "light"] = snapshot
            for landscape in [false, true] {
                let url = local.backgroundImageURL(dark: dark, landscape: landscape)
                if FileManager.default.fileExists(atPath: url.path) {
                    let hash = try await hashFile(url)
                    blobsByHash[hash] = url
                }
            }
        }
        if !backgrounds.isEmpty { manifest.backgrounds = backgrounds }

        if selected.contains(.fonts) {
            let fonts = try local.fonts()
            manifest.fonts = fonts
            let files = try local.fontFiles()
            for (hash, url) in files where WebDAVAsset.isValidHash(hash) && FileManager.default.fileExists(atPath: url.path) {
                blobsByHash[hash] = url
            }
        }

        let webEPUBMaps = selected.contains(.maps) ? local.webEPUBMaps : [:]
        let characters = selected.contains(.characters) ? try local.characterSync?.characterSnapshot() : nil
        if let characters, let characterSync = local.characterSync {
            for hash in characters.portraitHashes {
                if let file = characterSync.portraitFile(hash), FileManager.default.fileExists(atPath: file.path) {
                    blobsByHash[hash] = file
                }
            }
        }
        let statsSnapshot = selected.contains(.statistics) ? statistics.syncSnapshot() : nil

        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let meta = LocalBackupMetadata(
            createdAt: Date(),
            appVersion: appVersion,
            webBookCount: manifest.webBooks.count,
            wenkuBookCount: manifest.wenkuBooks.count,
            blobCount: blobsByHash.count, selected: selected
        )

        let base = FileManager.default.temporaryDirectory.appendingPathComponent("NoveliaBackup", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let stamp = Self.filenameTimestamp(meta.createdAt)
        let archiveURL = base.appendingPathComponent("NoveliaBackup-\(stamp)-\(UUID().uuidString).zip")
        try? FileManager.default.removeItem(at: archiveURL)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        progress("正在打包压缩文件…")
        do {
            let archive = try await Archive(url: archiveURL, accessMode: .create)
            try await addJSON(meta, named: "backup-meta.json", to: archive, encoder: encoder)
            try await addJSON(manifest, named: "manifest.json", to: archive, encoder: encoder)
            if !snapshots.isEmpty {
                try await addJSON(snapshots, named: "note-recovery.json", to: archive, encoder: encoder)
            }
            if selected.contains(.preferences) {
                guard let access else { throw LocalBackupError.invalidArchive }
                let prefs = PreferenceBackup(access.readerSettings)
                try prefs.validate()
                try await addJSON(prefs, named: "preferences.json", to: archive, encoder: encoder)
            }
            if selected.contains(.toolbar), let access {
                let raw = access.readerSettings.defaults.string(forKey: SettingsKey.readerShortcuts) ?? ""
                let layout = ReaderShortcut.layout(raw).map(\.rawValue).joined(separator: ",")
                try await addJSON(layout, named: "toolbar.json", to: archive, encoder: encoder)
            }
            if let statsSnapshot, !statsSnapshot.devices.isEmpty {
                try await addJSON(statsSnapshot, named: "statistics.json", to: archive, encoder: encoder)
            }
            if !webEPUBMaps.isEmpty {
                try await addJSON(webEPUBMaps, named: "web-epub-maps.json", to: archive, encoder: encoder)
            }
            if let characters {
                try await addJSON(characters, named: "characters.json", to: archive, encoder: encoder)
            }
            let sortedBlobs = blobsByHash.sorted { $0.key < $1.key }
            for (index, item) in sortedBlobs.enumerated() {
                try Task.checkCancellation()
                progress("正在写入文件（\(index + 1)/\(sortedBlobs.count)）…")
                let ext = item.value.pathExtension.lowercased()
                let method: CompressionMethod = ["epub", "jpg", "jpeg", "png", "webp", "zip"].contains(ext) ? .none : .deflate
                try await archive.addEntry(with: "blobs/\(item.key)", fileURL: item.value, compressionMethod: method)
            }
            return archiveURL
        } catch {
            try? FileManager.default.removeItem(at: archiveURL)
            if error is CancellationError { throw error }
            throw LocalBackupError.writeFailed(error.localizedDescription)
        }
    }

    static func inspect(_ url: URL) async throws -> LocalBackupMetadata {
        let archive = try await Archive(url: url, accessMode: .read)
        let data = try await readEntry(named: "backup-meta.json", from: archive)
        let meta = try JSONDecoder().decode(LocalBackupMetadata.self, from: data)
        guard meta.version == 1, BackupPart.valid(meta.selected ?? BackupPart.legacy) else {
            throw LocalBackupError.unsupportedVersion
        }
        return meta
    }

    static func restoreBackup(
        from archiveURL: URL,
        selection: Set<BackupPart>? = nil,
        verifyOnly: Bool = false,
        web: any SyncBookLibrary<DownloadedWebNovel>,
        wenku: any SyncBookLibrary<LocalWenkuEPUB>,
        local: any WebDAVSyncLocalState,
        statistics: any ReadingStatisticsSyncing,
        progress: @escaping @MainActor (String) -> Void = { _ in }
    ) async throws -> LocalBackupSummary {
        progress("正在准备本机书库…")
        try await web.prepareForSync()
        try await wenku.prepareForSync()

        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("NoveliaRestore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        progress("正在读取并校验备份包…")
        let archive: Archive
        do {
            archive = try await Archive(url: archiveURL, accessMode: .read)
        } catch {
            throw LocalBackupError.invalidArchive
        }

        let metaData = try await readEntry(named: "backup-meta.json", from: archive)
        let meta: LocalBackupMetadata
        do {
            meta = try JSONDecoder().decode(LocalBackupMetadata.self, from: metaData)
        } catch {
            throw LocalBackupError.invalidArchive
        }
        guard meta.version == 1 else { throw LocalBackupError.unsupportedVersion }

        let included = meta.selected ?? BackupPart.legacy
        let selected = selection ?? included
        guard BackupPart.valid(included), BackupPart.valid(selected), selected.isSubset(of: included) else {
            throw LocalBackupError.invalidArchive
        }
        var preferences: PreferenceBackup?
        if selected.contains(.preferences) {
            guard let prefs: PreferenceBackup = try await readOptionalJSON(named: "preferences.json", from: archive),
                  let access = local as? any NoteBackupAccess, access.readerSettings.activeBookID == nil else {
                throw LocalBackupError.invalidArchive
            }
            try prefs.validate()
            preferences = prefs
        }
        let toolbar: String? = try await readOptionalJSON(named: "toolbar.json", from: archive)
        if selected.contains(.toolbar) {
            guard let toolbar, ReaderShortcut.layout(toolbar).map(\.rawValue).joined(separator: ",") == toolbar else {
                throw LocalBackupError.invalidArchive
            }
        }
        let manifestData = try await readEntry(named: "manifest.json", from: archive)
        let manifest: WebDAVManifest
        do {
            manifest = try JSONDecoder().decode(WebDAVManifest.self, from: manifestData)
        } catch {
            throw LocalBackupError.invalidArchive
        }
        guard manifest.version == 1 else { throw LocalBackupError.unsupportedVersion }

        let snapshots: [String: ReaderAnnotationStore.Recovery] = try await readOptionalJSON(
            named: "note-recovery.json", from: archive) ?? [:]
        // 在恢复任何书籍之前验证快照和删除记录的绑定，避免损坏的备份留下半份恢复数据。
        for (key, entry) in snapshots {
            guard let marker = manifest.annotations?[key], marker.id.uuidString == key,
                  marker.isValid, marker.isDeleted, entry.id == marker.id, entry.item.isValid,
                  !entry.item.isDeleted, entry.item.bookKey == marker.bookKey,
                  entry.deletedAt.timeIntervalSince1970.isFinite else { throw LocalBackupError.invalidArchive }
        }
        let statsSnapshot: ReadingStatisticsSync? = try await readOptionalJSON(named: "statistics.json", from: archive)
        let webEPUBMaps: [String: WebNovelEPUBMap]? = try await readOptionalJSON(named: "web-epub-maps.json", from: archive)
        let characters: CharacterSyncState? = try await readOptionalJSON(named: "characters.json", from: archive)

        var extractedBlobs: [String: URL] = [:]
        func ensureBlob(_ hash: String, displayName: String) async throws -> URL {
            guard WebDAVAsset.isValidHash(hash) else { throw LocalBackupError.corruptBlob(displayName) }
            if let existing = extractedBlobs[hash] { return existing }
            guard let entry = try? await archive.get("blobs/\(hash)") else { throw LocalBackupError.missingBlob(displayName) }
            let destination = staging.appendingPathComponent(hash)
            _ = try await archive.extract(entry, to: destination)
            let actual = try await hashFile(destination)
            guard actual == hash else {
                try? FileManager.default.removeItem(at: destination)
                throw LocalBackupError.corruptBlob(displayName)
            }
            extractedBlobs[hash] = destination
            return destination
        }

        // 先把完整备份校验到当前任务的暂存目录，避免第二本损坏时第一本已经入库。
        // 即使本地已有同 ID 书籍也要校验；后续合并复用已解压的文件。
        guard meta.webBookCount == manifest.webBooks.count, meta.wenkuBookCount == manifest.wenkuBooks.count,
              let assets = manifest.backupBookAssets() else { throw LocalBackupError.invalidArchive }
        let entries = try await archive.entries()
        let blobs = entries.filter { $0.path.hasPrefix("blobs/") && $0.path != "blobs/" }
        guard Set(entries.map(\.path)).count == entries.count, meta.blobCount == blobs.count else {
            throw LocalBackupError.invalidArchive
        }
        for asset in assets {
            try Task.checkCancellation()
            _ = try await ensureBlob(asset.hash, displayName: asset.filename)
        }
        for entry in blobs {
            try Task.checkCancellation()
            let hash = String(entry.path.dropFirst("blobs/".count))
            _ = try await ensureBlob(hash, displayName: entry.path)
        }
        for (key, background) in manifest.backgrounds ?? [:] {
            for hash in [background.portraitHash, background.landscapeHash].compactMap({ $0 }) {
                let file = try await ensureBlob(hash, displayName: "background-\(key)")
                guard local.isValidBackgroundImage(file) else { throw LocalBackupError.corruptBlob("background-\(key)") }
            }
        }
        let validatedCharacters = try characters?.validated()
        try Task.checkCancellation()
        // 轮换外部副本前走与导入相同的只读校验，避免新包损坏后仍清理旧包。
        if verifyOnly { return LocalBackupSummary() }
        var summary = LocalBackupSummary()

        // 1. 恢复缺失的网络小说与文库书籍；已存在的同版本文库书合并较新的编辑信息。
        let existingWebIDs = Set(web.books.map(\.id))
        for item in manifest.webBooks where selected.contains(.books) {
            try Task.checkCancellation()
            if existingWebIDs.contains(item.record.id) {
                summary.skippedExistingBooks += 1
                continue
            }
            progress("正在恢复网络小说：\(item.record.novel.title)")
            var files: [String: URL] = [:]
            for asset in item.assets {
                guard WebDAVAsset.isSafeFilename(asset.filename) else { throw LocalBackupError.invalidArchive }
                files[asset.filename] = try await ensureBlob(asset.hash, displayName: asset.filename)
            }
            try Task.checkCancellation()
            try await web.restoreFromSync(item.record, files: files)
            summary.restoredBooks += 1
        }

        let existingWenkuByID = Dictionary(uniqueKeysWithValues: wenku.books.map { ($0.id, $0) })
        for item in manifest.wenkuBooks where selected.contains(.books) {
            try Task.checkCancellation()
            if let localBook = existingWenkuByID[item.record.id] {
                if localBook.syncTimestamp == item.record.syncTimestamp,
                   let remoteAt = item.record.metadataUpdatedAt,
                   remoteAt > (localBook.metadataUpdatedAt ?? .distantPast) {
                    var coverURL: URL?
                    if let coverName = item.record.coverFilename,
                       let coverAsset = item.assets.first(where: { $0.filename == coverName }),
                       WebDAVAsset.isSafeFilename(coverAsset.filename) {
                        coverURL = try? await ensureBlob(coverAsset.hash, displayName: coverName)
                    }
                    try await wenku.applySyncedMetadata(item.record, cover: coverURL)
                    summary.appliedMetadataBooks += 1
                } else {
                    summary.skippedExistingBooks += 1
                }
                continue
            }
            progress("正在恢复书库书籍：\(item.record.title)")
            var files: [String: URL] = [:]
            for asset in item.assets {
                guard WebDAVAsset.isSafeFilename(asset.filename) else { throw LocalBackupError.invalidArchive }
                files[asset.filename] = try await ensureBlob(asset.hash, displayName: asset.filename)
            }
            try Task.checkCancellation()
            try await wenku.restoreFromSync(item.record, files: files)
            summary.restoredBooks += 1
        }

        try Task.checkCancellation()
        // 2. 合并阅读进度、系列、书签、摘录、文字处理、TXT 分章与标签。
        progress("正在合并阅读进度与书签…")
        if selected.contains(.positions), !manifest.positions.isEmpty {
            local.mergeReadingPositions(manifest.positions, webBooks: web.books)
            local.resetReadingPositionSyncBaseline()
            summary.mergedPositions = manifest.positions.count
        }
        if selected.contains(.series), let series = manifest.librarySeries {
            local.applyLibrarySeries(LibrarySeriesState.merged(local.librarySeries, series))
        }
        if selected.contains(.statuses), let statuses = manifest.libraryReadingStatuses {
            local.applyLibraryReadingStatuses(LibraryBookStatusState.merged(local.libraryReadingStatuses, statuses))
        }
        if selected.contains(.bookmarks), let bookmarks = manifest.bookmarks, !bookmarks.isEmpty {
            try local.applyBookmarks(ReaderBookmark.merged(local.bookmarks, bookmarks))
            summary.mergedBookmarks = bookmarks.count
        }
        if selected.contains(.rules), let projections = manifest.textProjections, !projections.isEmpty {
            local.applyTextProjections(ReaderTextProjectionRecord.merged(local.textProjections, projections))
        }
        if selected.contains(.notes), let annotations = manifest.annotations, !annotations.isEmpty {
            // ZIP 是本机全量备份，不裁剪到 WebDAV 的单条 16 KiB 和总量上限。
            if let notes = (local as? any NoteBackupAccess)?.annotationStore {
                let previous = Set(notes.recoveries.keys)
                try notes.applyBackup(annotations, snapshots: selected.contains(.trash) ? snapshots : [:])
                summary.restoredRecoveries = Set(notes.recoveries.keys).subtracting(previous).count
            } else {
                try local.applyAnnotations(ReaderAnnotation.merged(local.annotations, annotations))
            }
            summary.mergedAnnotations = annotations.count
        }
        if selected.contains(.chapters), let txtAdjustments = manifest.txtChapterAdjustments, !txtAdjustments.isEmpty {
            try await local.applyTXTChapterAdjustments(SyncedTXTChapterAdjustment.merged(local.txtChapterAdjustments, txtAdjustments))
            summary.mergedTXTAdjustments = txtAdjustments.count
        }
        if selected.contains(.tags), let blockedTags = manifest.blockedTags {
            local.applyBlockedTags(BlockedTagsStore.merged(local.blockedTags, blockedTags))
        }

        // 3. 合并阅读背景与导入字体。
        progress("正在恢复背景与字体…")
        if selected.contains(.backgrounds), let backgrounds = manifest.backgrounds {
            for dark in [false, true] {
                let key = dark ? "dark" : "light"
                guard let remote = backgrounds[key],
                      let current = try? local.background(dark: dark),
                      remote.updatedAt > current.updatedAt else { continue }
                var files: [String: URL] = [:]
                for hash in [remote.portraitHash, remote.landscapeHash].compactMap({ $0 }) {
                    let url = try await ensureBlob(hash, displayName: "background-\(key)")
                    guard local.isValidBackgroundImage(url) else { throw LocalBackupError.corruptBlob("background-\(key)") }
                    files[hash] = url
                }
                try local.applyBackground(remote, dark: dark, files: files)
            }
        }
        if selected.contains(.fonts), let remoteFonts = manifest.fonts, !remoteFonts.isEmpty,
           let localFonts = try? local.fonts(),
           let localFontFiles = try? local.fontFiles() {
            let mergedFonts = SyncedImportedFont.merged(localFonts, remoteFonts)
            var downloadedFonts: [String: URL] = [:]
            for (hash, record) in mergedFonts where !record.deleted && localFontFiles[hash] == nil {
                guard WebDAVAsset.isValidHash(hash) else { continue }
                if let url = try? await ensureBlob(hash, displayName: "\(record.hash.prefix(8)).\(record.format)") {
                    downloadedFonts[hash] = url
                }
            }
            try local.applyFonts(mergedFonts, files: downloadedFonts)
        }

        // 4. 合并网络小说章节映射、人物卡与阅读统计。
        if selected.contains(.maps), let maps = webEPUBMaps, !maps.isEmpty {
            try local.applyWebEPUBMaps(maps)
        }
        if selected.contains(.characters), let validated = validatedCharacters, let characterSync = local.characterSync {
            let current = try characterSync.characterSnapshot()
            let merged = try CharacterSyncState.merged(current, validated)
            for hash in merged.portraitHashes where characterSync.portraitFile(hash) == nil {
                if let file = try? await ensureBlob(hash, displayName: "portrait-\(hash.prefix(8))"),
                   let data = try? Data(contentsOf: file) {
                    try? characterSync.installPortrait(data, hash: hash)
                }
            }
            try characterSync.applyCharacters(merged)
        }
        if selected.contains(.statistics), let remoteStats = statsSnapshot, remoteStats.isValid {
            let merged = ReadingStatisticsSync.merged(statistics.syncSnapshot(), remoteStats)
            statistics.applySynced(merged)
        }

        if let preferences, let access = local as? any NoteBackupAccess { try preferences.apply(access.readerSettings) }
        if selected.contains(.toolbar), let toolbar, let access = local as? any NoteBackupAccess {
            access.readerSettings.defaults.set(toolbar, forKey: SettingsKey.readerShortcuts)
        }
        return summary
    }

    private static func collectAssets(from files: [String: URL], into blobs: inout [String: URL]) async throws -> [WebDAVAsset] {
        var assets: [WebDAVAsset] = []
        for (filename, url) in files.sorted(by: { $0.key < $1.key }) {
            guard WebDAVAsset.isSafeFilename(filename),
                  FileManager.default.fileExists(atPath: url.path) else { continue }
            let hash = try await hashFile(url)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            blobs[hash] = url
            assets.append(WebDAVAsset(filename: filename, hash: hash, size: size))
        }
        return assets
    }

    private static func hashFile(_ url: URL) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            try FileContentHash.sha256(url)
        }.value
    }

    private static func addJSON<Value: Encodable>(_ value: Value, named name: String, to archive: Archive, encoder: JSONEncoder) async throws {
        let data = try encoder.encode(value)
        guard data.count <= maxJSONBytes else { throw LocalBackupError.writeFailed("数据文件超过 32 MiB，无法生成可恢复的备份。") }
        try await archive.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) { position, size in
            let start = Int(position)
            return data.subdata(in: start..<(start + size))
        }
    }

    // ZIP 解压回调允许跨隔离域调用，逐块限制实际输出，避免并发修改同一个 Data。
    private actor EntryBuffer {
        private(set) var data = Data()
        func append(_ chunk: Data, limit: Int) throws {
            guard chunk.count <= limit - data.count else { throw LocalBackupError.invalidArchive }
            data.append(chunk)
        }
    }

    private static func readEntry(named name: String, from archive: Archive) async throws -> Data {
        guard let entry = try? await archive.get(name) else { throw LocalBackupError.invalidArchive }
        guard entry.uncompressedSize <= maxJSONBytes else { throw LocalBackupError.invalidArchive }
        let buffer = EntryBuffer(), limit = maxJSONBytes
        let checksum = try await archive.extract(entry) { chunk in
            try await buffer.append(chunk, limit: limit)
        }
        let data = await buffer.data
        guard data.count == entry.uncompressedSize, checksum == entry.checksum else { throw LocalBackupError.invalidArchive }
        return data
    }

    private static func readOptionalJSON<Value: Decodable>(named name: String, from archive: Archive) async throws -> Value? {
        guard (try? await archive.get(name)) != nil else { return nil }
        let data = try await readEntry(named: name, from: archive)
        do {
            return try JSONDecoder().decode(Value.self, from: data)
        } catch {
            throw LocalBackupError.invalidArchive
        }
    }

    private static func filenameTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }
}

/// “我的 → 同步 → 本地备份与恢复”页面。
struct LocalBackupView: View {
    @EnvironmentObject private var syncDeps: SyncDependencies
    @EnvironmentObject private var webDownloads: WebNovelDownloadStore
    @EnvironmentObject private var wenkuLibrary: WenkuLocalLibraryStore

    @State private var isBusy = false
    @State private var statusText = ""
    @State private var errorMessage: String?
    @State private var summaryMessage: String?
    @State private var exportedShare: LibraryArchiveShare?
    @State private var showsImporter = false

    private static var backupImportContentTypes: [UTType] {
        var types: [UTType] = []
        for candidate in [
            UTType(filenameExtension: "zip"),
            .zip,
            .archive,
            .data
        ].compactMap({ $0 }) where !types.contains(candidate) {
            types.append(candidate)
        }
        return types
    }

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    ExternalBackupView()
                } label: {
                    Label("外部文件夹备份", systemImage: "externaldrive.badge.checkmark")
                }
                .accessibilityIdentifier("external-backup")
                .disabled(isBusy)
            } footer: {
                Text("自选备份内容，保存到独立目录。重新安装后可重新选择该目录恢复。")
            }
            Section {
                Button {
                    startExport()
                } label: {
                    Label(isBusy ? "正在处理…" : "导出整库备份", systemImage: "square.and.arrow.up")
                }
                .disabled(isBusy)

                Button {
                    showsImporter = true
                } label: {
                    Label("从本地备份恢复", systemImage: "square.and.arrow.down")
                }
                .disabled(isBusy)
            } header: {
                Text("整库迁移")
            } footer: {
                Text("备份包含本机书籍文件、阅读进度、书签、摘录与笔记、本机回收站快照、TXT 手工分章、单书文字处理、系列、标签屏蔽、阅读背景、导入字体、人物卡与阅读统计；不包含账号凭据、WebDAV 密码和 AI 密钥。")
            }

            if isBusy {
                Section("进度") {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(statusText.isEmpty ? "正在处理…" : statusText)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let summaryMessage {
                Section("结果") {
                    Text(summaryMessage)
                        .foregroundStyle(.secondary)
                }
            }

            if let errorMessage {
                Section("错误") {
                    Text(errorMessage)
                        .foregroundStyle(NoveliaStyle.danger)
                }
            }

            Section {
                Text("恢复采用非破坏性合并：缺失的书籍会被恢复到书库，已存在的书籍不会覆盖；笔记按删除与恢复顺序合并，重新导入不会找回本机已清空的快照。备份内的删除记录可能仍含原文，请妥善保管。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("说明")
            }
        }
        .navigationTitle("本地备份与恢复")
        .compatSheet(item: $exportedShare, onDismiss: {
            if let url = exportedShare?.url { try? FileManager.default.removeItem(at: url) }
        }) { share in
            LibraryArchiveShareSheet(url: share.url)
        }
        // 改用 EPUBFilePicker（asCopy: true + 独立 fullScreenCover），避免与分享 sheet 冲突，
        // 以及 iOS 文件提供者中 .zip 因 UTI 差异置灰或 iCloud 占位文件无法直接读取的问题。
        .fullScreenCover(isPresented: $showsImporter) {
            EPUBFilePicker(contentTypes: Self.backupImportContentTypes, allowsMultipleSelection: false) { urls in
                showsImporter = false
                if let first = urls.first {
                    startRestore(from: first)
                }
            }
            .ignoresSafeArea()
        }
    }

    private func startExport() {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        summaryMessage = nil
        statusText = "正在准备导出…"
        Task { @MainActor in
            defer { isBusy = false }
            do {
                let url = try await LocalLibraryBackupService.exportBackup(
                    web: webDownloads,
                    wenku: wenkuLibrary,
                    local: syncDeps.localState,
                    statistics: syncDeps.statistics
                ) { stage in
                    statusText = stage
                }
                exportedShare = LibraryArchiveShare(url: url, title: url.lastPathComponent)
                summaryMessage = "已生成备份包：\(url.lastPathComponent)"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func startRestore(from url: URL) {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        summaryMessage = nil
        statusText = "正在打开备份文件…"
        Task { @MainActor in
            defer {
                isBusy = false
                let tempRoot = FileManager.default.temporaryDirectory.standardizedFileURL.path
                let candidatePath = url.standardizedFileURL.path
                if candidatePath.hasPrefix(tempRoot + "/") {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                let summary = try await LocalLibraryBackupService.restoreBackup(
                    from: url,
                    web: webDownloads,
                    wenku: wenkuLibrary,
                    local: syncDeps.localState,
                    statistics: syncDeps.statistics
                ) { stage in
                    statusText = stage
                }
                var parts: [String] = []
                parts.append("恢复书籍 \(summary.restoredBooks) 本")
                if summary.skippedExistingBooks > 0 { parts.append("保留已有 \(summary.skippedExistingBooks) 本") }
                if summary.appliedMetadataBooks > 0 { parts.append("更新书库信息 \(summary.appliedMetadataBooks) 本") }
                if summary.mergedPositions > 0 { parts.append("合并进度 \(summary.mergedPositions) 项") }
                if summary.mergedBookmarks > 0 { parts.append("合并书签 \(summary.mergedBookmarks) 条") }
                if summary.mergedAnnotations > 0 { parts.append("合并摘录 \(summary.mergedAnnotations) 条") }
                if summary.restoredRecoveries > 0 { parts.append("恢复本机快照 \(summary.restoredRecoveries) 条") }
                if summary.mergedTXTAdjustments > 0 { parts.append("合并 TXT 分章 \(summary.mergedTXTAdjustments) 本") }
                summaryMessage = "恢复完成：" + parts.joined(separator: "，") + "。"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
