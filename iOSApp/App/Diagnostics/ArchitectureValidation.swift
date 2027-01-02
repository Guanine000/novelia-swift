// SPDX-License-Identifier: GPL-3.0-only
#if DEBUG
import Foundation
import UIKit
import ReadiumZIPFoundation
import BackupCrypto

extension AppServices {
    /// 只允许独立 Debug App 使用的替代组装，创建合成后台和内存会话。
    /// 重置仅影响该应用容器；保留独立 bundle 校验，不能接入生产凭据或用户书库。
    static func architectureValidation() -> AppServices {
        precondition(Bundle.main.bundleIdentifier == "cc.novelia.ios.architecture-validation",
                     "Architecture validation requires its dedicated application bundle.")
        if ProcessInfo.processInfo.arguments.contains("-resetArchitectureValidation") {
            UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            for name in ["DownloadQueue-v1.plist", "DownloadQueue-v1.plist.intake", "Library", "NetworkShelf", "OfflineChapters", "WebNovelDownloads", "WenkuEPUB", "ReadingStatistics", "Bookmarks", "Annotations", "CharacterPortraits"] {
                try? FileManager.default.removeItem(at: support.appendingPathComponent(name))
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-seedPerformanceLibrary") {
            seedPerformanceLibrary()
        }
        if ProcessInfo.processInfo.arguments.contains("-architectureLegacyWebEPUB") {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let index = support.appendingPathComponent("WebNovelDownloads/library.json")
            if let data = try? Data(contentsOf: index), var records = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                for i in records.indices { records[i].removeValue(forKey: "downloadMode"); records[i].removeValue(forKey: "translationSource") }
                if let encoded = try? JSONSerialization.data(withJSONObject: records) { try? encoded.write(to: index, options: .atomic) }
            }
        }
        URLProtocol.registerClass(ArchitectureNetworkTrap.self)
        let readium = ProcessInfo.processInfo.arguments.contains("-architectureReadium")
        UserDefaults.standard.set(readium, forKey: SettingsKey.readerEPUBReadium)
        if ProcessInfo.processInfo.arguments.contains("-architectureTXT") {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let directory = support.appendingPathComponent("WenkuEPUB", isDirectory: true)
            try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let sentence = ProcessInfo.processInfo.arguments.contains("-architectureCharacterPortrait")
                ? "林舟是港口调查员，沉着寡言，重视承诺。\n林舟在寻找失踪的妹妹林澈，始终没有放弃。\n林舟与白岚是同行伙伴，两人决定共同调查。\n林舟在旧码头发现妹妹失踪的线索，并收起了地图。\n林舟猜想面具人来自北方，但尚未找到确切证据。\n林舟可能知道旧仓库的秘密，但他没有说明。\n\n" : "本地TXT验证正文，通过原有分章和Readium管线阅读。\n\n"
            // 同一组本机 AI 验证数据包含倒叙与推测，便于对照叙述顺序和实际日期。
            let prologue = ProcessInfo.processInfo.arguments.contains("-architectureBookQuestion")
                ? "2024年4月3日，林舟在旧港收到一封信。\n他想起2021年9月6日，白岚独自乘船离开。\n信封上的笔迹似乎和白岚的一样。\n" : ""
            // 缩短首章，以真实滚动速度验证章末停留和自动衔接。
            let firstCount = ProcessInfo.processInfo.arguments.contains("-architectureAutoRead") ? 12 : 80
            let uniquePassage = ProcessInfo.processInfo.arguments.contains("-architectureNotesCenter")
                ? "船靠岸时，灯塔正好亮了两次。\n\n" : ""
            let text = "第一章 起点\n" + prologue + String(repeating: sentence, count: firstCount)
                + "第二章 续听\n" + uniquePassage + String(repeating: ProcessInfo.processInfo.arguments.contains("-architectureCharacterPortrait") ? "林舟决定与白岚共同调查，并约定次日在旧码头会合。\n\n" : "第二章验证正文，用于跨章续听和重启恢复。\n\n", count: 80)
                + "第三章 终点\n" + String(repeating: "第三章验证正文，用于完整分章识别。\n\n", count: 80)
            try! Data(text.utf8).write(to: directory.appendingPathComponent("architecture.txt"))
            let record = LocalWenkuEPUB(id: UUID(), title: "架构验证TXT", filename: "architecture.txt", addedAt: Date(),
                                       metadataLoaded: true, fileFormat: .txt)
            try! JSONEncoder().encode([record]).write(to: directory.appendingPathComponent("library.json"))
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let credentials = ArchitectureLocalCredentials()
        let local = LocalAppServices(
            defaults: .standard,
            bookmarks: ReaderBookmarkStore(directory: support.appendingPathComponent("Bookmarks")),
            annotations: ReaderAnnotationStore(directory: support.appendingPathComponent("Annotations"), preferences: .standard),
            statistics: ReadingStatisticsStore(defaults: .standard, deviceIDs: credentials,
                                                directory: support.appendingPathComponent("ReadingStatistics")),
            blockedTags: BlockedTagsStore(defaults: .standard),
            backgrounds: ReaderBackgroundStore(defaults: .standard, directory: support.appendingPathComponent("ReaderBackgrounds")),
            cloudBooks: CloudBookStore(directory: support.appendingPathComponent("WebDAVCloudBooks")),
            passwordStore: WebDAVPasswordStore(load: { credentials.password }, save: { credentials.password = $0 }))
        if ProcessInfo.processInfo.arguments.contains("-architectureRecapMissingKey") {
            let url = support.appendingPathComponent("WenkuEPUB/architecture.txt")
            let hash = try! FileContentHash.sha256(url)
            local.positions.recordTXT(hash: hash, position: .init(chapter: 2))
            local.readerSettings.recaps.recordReading(book: "txt:" + hash, now: Date().addingTimeInterval(-8 * 86_400))
            var value = ReadingAIConfiguration(); value.isEnabled = true; value.baseURL = "https://unused.example/v1"; value.model = "fixture"
            UserDefaults.standard.set(try! JSONEncoder().encode(value), forKey: "reader.ai.configuration.v1")
        }
        if ProcessInfo.processInfo.arguments.contains("-architectureCharacterPortrait") {
            let directory = support.appendingPathComponent("WenkuEPUB", isDirectory: true)
            let records = try! JSONDecoder().decode([LocalWenkuEPUB].self, from: Data(contentsOf: directory.appendingPathComponent("library.json")))
            let record = records.first { $0.filename == "architecture.txt" }!
            let url = directory.appendingPathComponent(record.filename)
            let book = LibraryBook(origin: .wenku(record), fileURL: url, coverURL: nil)
            local.positions.recordTXT(hash: try! FileContentHash.sha256(url), position: .init(chapter: 2))
            // 单书变体验证“更多 → AI 人物词条”直达：不建系列，作品键直接用书键。
            let standalone = ProcessInfo.processInfo.arguments.contains("-architectureCharacterStandalone")
            let series = standalone ? book.key : local.library.createSeries(named: "雾港来信")
            if !standalone { local.library.assign(book, to: series) }
            local.library.markOpened(book)
            try! local.readerSettings.characters.confirmOrder(work: series, volumes: [book.key])
            if ProcessInfo.processInfo.arguments.contains("-architectureCharacterConversation") {
                // 合成对话仅供独立 Debug App 检查布局，不读取凭据或请求真实模型。
                local.readerSettings.characters.runs[series] = .init(
                    message: "本轮完成2章，人物卡已保存。", events: [
                        "我会先检查本地书籍和阅读位置，再分章整理人物资料。",
                        "《架构验证TXT》第 1–2 章并行处理中",
                        "《架构验证TXT》第 1 章已保存",
                        "《架构验证TXT》第 2 章已保存"
                    ], userRequest: "请整理这本书已读范围内的人物资料。", replySession: UUID())
            }
            Task {
                let volume = try! await CharacterVolumeLoader.load(book, settings: local.readerSettings)
                let scope = CharacterScope(work: series, volumes: [book.key], currentBook: book.key, currentChapter: 2,
                    identities: [book.key: volume.source.identity], readBoundaries: [book.key: 2])
                let chapters = try! await volume.source.load(0..<2)
                func fact(_ text: String, quote: String, category: String, chapter: Int = 0, related: String? = nil, pending: Bool = false) -> CharacterFact {
                    let offset = (chapters[chapter].text as NSString).range(of: quote).location
                    return CharacterFact(book: book.key, identity: volume.source.identity, chapter: chapter, offset: offset,
                        name: "林舟", text: text, quote: quote, category: category, needsReview: pending, relatedName: related)
                }
                let identityQuote = "林舟是港口调查员，沉着寡言，重视承诺。"
                let goalQuote = "林舟在寻找失踪的妹妹林澈，始终没有放弃。"
                let facts = [
                    fact("港口调查员", quote: identityQuote, category: "身份"),
                    fact("沉着、重视承诺", quote: identityQuote, category: "性格"),
                    fact("寻找失踪的妹妹", quote: goalQuote, category: "目标"),
                    fact("同行伙伴", quote: "林舟与白岚是同行伙伴，两人决定共同调查。", category: "关系", related: "白岚"),
                    fact("妹妹", quote: goalQuote, category: "关系", related: "林澈"),
                    fact("在旧码头发现失踪线索", quote: "林舟在旧码头发现妹妹失踪的线索，并收起了地图。", category: "经历"),
                    fact("决定与白岚共同调查", quote: "林舟决定与白岚共同调查，并约定次日在旧码头会合。", category: "经历", chapter: 1),
                    fact("面具人可能来自北方", quote: "林舟猜想面具人来自北方，但尚未找到确切证据。", category: "身份", pending: true),
                    fact("可能知晓旧仓库的秘密", quote: "林舟可能知道旧仓库的秘密，但他没有说明。", category: "能力", pending: true)
                ]
                let id = "portrait-fixture-person"
                let plan = try! CharacterExtractionPlan(scope: scope, book: book.key, identity: volume.source.identity, chapters: chapters)
                let signature = try! CharacterAutomaticUpdater.signature(identity: volume.source.identity, scope: scope, configuration: ReadingAIConfiguration())
                try! local.readerSettings.characters.applyAutomatic([.init(id: id, facts: facts)], plan: plan, signature: signature)
                if standalone {
                    // 一张有对端卡片、一张只有称呼，分别验证反向导航和未建卡展示。
                    let sister = CharacterFact(book: book.key, identity: volume.source.identity, chapter: 0,
                        offset: (chapters[0].text as NSString).range(of: goalQuote).location,
                        name: "林澈", text: "林舟失踪的妹妹", quote: goalQuote, category: "身份")
                    _ = try! local.readerSettings.characters.accept(.init(facts: [sister]), scope: scope)
                }
                let image = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 800)).pngData { context in
                    UIColor(red: 0.33, green: 0.59, blue: 0.46, alpha: 1).setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 600, height: 800))
                    UIColor.white.setFill(); context.cgContext.fillEllipse(in: CGRect(x: 160, y: 150, width: 280, height: 280))
                    context.cgContext.fill(CGRect(x: 110, y: 460, width: 380, height: 260))
                }
                let jpeg = CharacterPortraitCodec.jpeg(image, maximumPixels: 1_024)!
                try! local.readerSettings.characters.setPortrait(jpeg, entity: id, scope: scope)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-architectureNotesCenter") {
            let hash = try! FileContentHash.sha256(support.appendingPathComponent("WenkuEPUB/architecture.txt"))
            let notes = local.annotations
            let quote = "船靠岸时，灯塔正好亮了两次。"
            let item = try! notes.add(bookKey: "txt:" + hash, chapterIndex: 1,
                range: NSRange(location: 0, length: quote.utf16.count), quote: quote, projectionIdentity: "",
                color: .green, note: "从第二章继续阅读，记得核对前一章的线索。")
            try! notes.toggleFavorite(item)
            let old = try! notes.add(bookKey: "epub:missing", chapterIndex: 3,
                range: NSRange(location: 0, length: 9), quote: "沿着旧路走回了海边", projectionIdentity: "",
                color: .blue, note: "海边这一段也许是故事的转折点。")
            notes.rememberSources([old], title: "旧城手记") { _ in "第四章 回廊" }
            if ProcessInfo.processInfo.arguments.contains("-architectureRecoveryBatch") {
                // 只在独立测试库中构造即将到期、缺书和重叠三种恢复条件。
                let past = Date().addingTimeInterval(-28 * 86_400)
                let aged = try! notes.add(bookKey: item.bookKey, chapterIndex: 0, range: NSRange(location: 0, length: 4),
                    quote: "本地验证", projectionIdentity: "", note: "首章摘录", now: past)
                try! notes.remove(aged.id, now: past)
                try! notes.remove(old.id)
                let replaced = try! notes.prepare(bookKey: item.bookKey, chapterIndex: 1,
                    range: NSRange(location: 5, length: 2), quote: "灯塔", projectionIdentity: "")
                _ = try! notes.commit(replaced, color: .blue, note: "第二次标注，保留这一条。", replace: true)
            }
            let chapterDraft = try! notes.prepareNote(bookKey: "txt:" + hash, chapter: 2, title: "第三章 终点")
            _ = try! notes.commit(chapterDraft, color: .yellow, note: "终点和出发时的风景形成了呼应。")
            let draft = try! notes.prepareNote(bookKey: "txt:" + hash)
            _ = try! notes.commit(draft, color: .yellow, note: "重读时，留意故事里三次出现的车站。")
        }
        local.readerSettings.pagedTextReading = readium || ProcessInfo.processInfo.arguments.contains("-architectureNativeOnline")
        let configuration = APIConfiguration(
            novelAPI: URL(string: "https://novels.example.invalid/api/")!,
            forumAPI: URL(string: "https://forum.example.invalid/api/v1/")!,
            bookCommentsOrigin: URL(string: "https://forum.example.invalid/")!,
            novelOrigin: URL(string: "https://novels.example.invalid")!,
            forumOrigin: URL(string: "https://forum.example.invalid")!,
            authentication: try! AuthenticationConfiguration(origin: URL(string: "https://auth.example.invalid")!))
        let failure = ProcessInfo.processInfo.arguments.contains("-architectureFailFirstSearch") ? "searchNovels" : nil
        let ambiguous = ProcessInfo.processInfo.arguments.contains("-architectureWebEPUBAmbiguous")
        let large = ProcessInfo.processInfo.arguments.contains("-architectureLargeWebEPUB")
        // 独立验证 App 才能使用。只在首次重置时预置旧记录，重启必须读取真实更新结果。
        let txtSample: URL?
        if ProcessInfo.processInfo.arguments.contains("-architectureWebTXTUpdate") {
            let dir = support.appendingPathComponent("WebNovelDownloads")
            let text = "第一章 出发\n" + String(repeating: "离开旧港。\n", count: 25)
                + "第二章 重逢\n" + String(repeating: "灯塔下的信件还在。\n", count: 25)
                + "第三章 远航\n" + String(repeating: "再次出海。\n", count: 25)
            if ProcessInfo.processInfo.arguments.contains("-resetArchitectureValidation") {
                try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let novel = Novel(id: "remote/fixture/one", title: "连载验证", author: "合成作者", summary: "",
                                  genres: [], chapters: [], accent: .ocean, providerId: "fixture", novelId: "one")
                let record = DownloadedWebNovel(novel: novel, fileFilename: "old.txt", downloadedAt: Date(),
                                                translationSource: nil, downloadMode: .original, fileFormat: .txt)
                let data = Data(text.utf8)
                try! data.write(to: dir.appendingPathComponent(record.fileFilename))
                try! JSONEncoder().encode([record]).write(to: dir.appendingPathComponent("library.json"))
                let hash = FileContentHash.sha256(data), key = "txt:" + hash
                local.positions.recordTXT(hash: hash, position: .init(chapter: 1))
                let settings = local.readerSettings
                try! settings.bookmarks.add(bookKey: key, chapterIndex: 0, progression: 0,
                                            chapterTitle: "第一章 出发", snippet: "离开旧港。")
                settings.activateBook(key)
                settings.setBookPreferencesEnabled(true)
                settings.fontSize = 23
                var projection = ReadingTextProjection()
                projection.replacements = ["信件": "蓝色信笺"]
                settings.setProjection(projection)
                settings.deactivateBook(key)
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("updated-fixture.txt")
            try! Data((text + "第四章 新章\n新的章节。").utf8).write(to: url)
            txtSample = url
        } else { txtSample = nil }
        let webUpdate = ProcessInfo.processInfo.arguments.contains("-architectureWebEPUBUpdate")
        let initialFile: @Sendable () async throws -> URL = {
            // 为退出下载面板留出时间，复现传输结束晚于面板关闭的场景。
            if ProcessInfo.processInfo.arguments.contains("-architectureRejectTransfer") { throw URLError(.notConnectedToInternet) }
            if ProcessInfo.processInfo.arguments.contains("-architectureSlowWenku") {
                try await Task.sleep(nanoseconds: 4_000_000_000)
            }
            if let txtSample { return txtSample }
            if webUpdate { return try await ArchitectureWebEPUBFixture.file(updated: false, ambiguous: ambiguous, countOverride: large ? 130 : nil) }
            return try await EPUBSampleBook.sampleURL()
        }
        let newerFile: (@Sendable () async throws -> URL)?
        if webUpdate { newerFile = { try await ArchitectureWebEPUBFixture.file(updated: true, ambiguous: ambiguous, countOverride: large ? 131 : nil) } }
        else { newerFile = nil }
        // 验证画廊只读合成的本机图片，网络陷阱仍应记录零外部请求。
        let art = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 168)).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 168))
            UIImage(systemName: "book.closed.fill")?.draw(in: CGRect(x: 38, y: 58, width: 44, height: 52))
        }
        try? art.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("fixture-publication.png"), options: .atomic)
        let backend = ArchitectureFixtureBackend(initialFailure: failure, sampleFile: initialFile, updatedSampleFile: newerFile, ambiguousChapters: ambiguous, directorySize: large ? 131 : nil, onCall: { ArchitectureNetworkTrap.serviceCalled($0) })
        let refreshQueue = SerialAsyncGate()
        let cookieStore = MemoryAuthRefreshCookieStore()
        let account = AccountAuthStore(configuration: configuration,
            tokenStore: FixtureTokenStore(username: ArchitectureFixtureBackend.username),
            refreshQueue: refreshQueue, cookieStore: cookieStore)
        let forum = ForumAuthStore(configuration: configuration,
            tokenStore: FixtureTokenStore(username: ArchitectureFixtureBackend.username),
            refreshQueue: refreshQueue, cookieStore: cookieStore)
        if ProcessInfo.processInfo.arguments.contains("-architectureNotesCenter") {
            // 故意使用已过期的下标，验证从摘录按章节 ID 回到第二章。
            let quote = "段落28号"
            let item = try! local.annotations.add(bookKey: "online:remote/fixture/one", chapterIndex: 0,
                chapterID: "2", progression: 0.54, range: NSRange(location: 0, length: quote.utf16.count),
                quote: quote, projectionIdentity: "", color: .purple, note: "留意第二章的转折。")
            local.annotations.rememberSources([item], title: "架构验证小说") { _ in "第二章" }
            let owner = account.offlineAccountScope
            Task {
                let novel = try await backend.novel(providerId: "fixture", novelId: "one")
                try await local.readerSettings.offlineChapters.saveCatalog(novel, account: owner)
            }
        }
        let conversationAI: ReadingAIStore?
        if ProcessInfo.processInfo.arguments.contains("-architectureBookQuestion") {
            let ai = ReadingAIStore(defaults: local.readerSettings.defaults, keys: MemoryReadingAIKeys(), client: ArchitectureBookQuestionAI())
            var value = ReadingAIConfiguration()
            value.isEnabled = true
            value.baseURL = "https://unused.example/v1"
            value.model = "fixture"
            try! ai.save(value, newKey: "synthetic-fixture-key")
            conversationAI = ai
        } else if ProcessInfo.processInfo.arguments.contains("-architectureCharacterConversation") {
            let ai = ReadingAIStore(defaults: local.readerSettings.defaults, keys: MemoryReadingAIKeys(), client: ArchitectureCharacterReplyAI())
            var value = ReadingAIConfiguration(); value.baseURL = "https://unused.example/v1"; value.model = "fixture"
            try! ai.save(value, newKey: "synthetic-fixture-key")
            if let session = local.readerSettings.characters.runs.values.first?.replySession {
                Task { _ = try? await ReadingAIStore.$conversationID.withValue(session.uuidString) { try await ai.testConnection() } }
            }
            conversationAI = ai
        } else { conversationAI = nil }
        return AppServices(configuration: configuration, api: backend.services(), account: account,
            forumAccount: forum, local: local, performsUpdateChecks: false,
            speechService: ProcessInfo.processInfo.arguments.contains("-architectureSpeechAudio") ? ArchitectureSpeechAudio() : nil, readingAI: conversationAI)
    }
    /// 只为独立 Debug App 生成固定合成样本，基准脚本在计时前单独执行此步骤。
    private static func seedPerformanceLibrary() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-performanceLibraryCount"), arguments.indices.contains(index + 1),
              let count = Int(arguments[index + 1]), [0, 300, 3000].contains(count) else { return }
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WenkuEPUB", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var records: [LocalWenkuEPUB] = []
            for item in 0..<count {
                let filename = "benchmark-\(item).txt"
                let text = "第一章 起点\n性能基准正文 \(item)\n第二章 后续\n合成文本。"
                try Data(text.utf8).write(to: directory.appendingPathComponent(filename))
                records.append(LocalWenkuEPUB(id: UUID(), title: String(format: "基准书籍 %04d", item),
                    filename: filename, addedAt: Date(timeIntervalSince1970: Double(item)), metadataLoaded: true, fileFormat: .txt))
            }
            if arguments.contains("-performanceLargeTXT") {
                let sentence = "性能基准正文，用于测量本地长文本的首次打开。\n"
                let paragraph = String(repeating: sentence, count: max(1, (9 * 1024 * 1024 / 300 - 128) / sentence.utf8.count))
                var text = ""
                for chapter in 1...300 { text += "第\(chapter)章 基准章节\n" + paragraph }
                try Data(text.utf8).write(to: directory.appendingPathComponent("benchmark-large.txt"))
                records.append(LocalWenkuEPUB(id: UUID(), title: "基准长 TXT", filename: "benchmark-large.txt",
                    addedAt: Date(), metadataLoaded: true, fileFormat: .txt))
            }
            try JSONEncoder().encode(records).write(to: directory.appendingPathComponent("library.json"), options: .atomic)
        } catch { preconditionFailure("Unable to seed isolated performance fixtures") }
    }

}

/// 验证组装的设备身份和同步密码只存内存，不读取或写入 Keychain。
private final class ArchitectureLocalCredentials: ReadingDeviceIDStoring {
    private var deviceID: String?
    var password: Data?
    func load() -> String? { deviceID }
    func save(_ id: String) -> Bool { deviceID = id; return true }
}
#endif

#if DEBUG
import SwiftUI

/// 独立验证进程的 URLSession 外网拦截与计数；允许 Readium 本地服务。
/// 不覆盖任意 WebKit 网页请求，不能将计数为零解释为所有网络均已审计。
final class ArchitectureNetworkTrap: URLProtocol {
    private static let lock = NSLock()
    private static var attempts = 0
    private static var chapterAttempts = 0
    private static var localDocumentAttempts = 0
    private static var batchAttempts = 0
    private static var downloadAttempts = 0
    static var downloadCount: Int { lock.lock(); defer { lock.unlock() }; return downloadAttempts }
    static var batchCount: Int { lock.lock(); defer { lock.unlock() }; return batchAttempts }
    static var localDocumentCount: Int { lock.lock(); defer { lock.unlock() }; return localDocumentAttempts }
    static var chapterCount: Int { lock.lock(); defer { lock.unlock() }; return chapterAttempts }
    static func serviceCalled(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        if name == "chapter" { chapterAttempts += 1 }
        if name == "localEPUBDocument" { localDocumentAttempts += 1 }
        if name == "localEPUBBatch" { batchAttempts += 1 }
        if name == "downloadWebNovelEPUB" { downloadAttempts += 1 }
    }
    static var count: Int { lock.lock(); defer { lock.unlock() }; return attempts }
    override class func canInit(with request: URLRequest) -> Bool {
        guard let url = request.url, ["http", "https"].contains(url.scheme ?? "") else { return false }
        return !["localhost", "127.0.0.1", "::1"].contains(url.host ?? "")
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.attempts += 1; Self.lock.unlock()
        client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
    }
    override func stopLoading() {}
}

/// 独立验证App专用的静音WAV，运行真实云端播放器而不发送网络正文。
private struct ArchitectureSpeechAudio: CloudSpeechSynthesizing {
    func audio(text: String, voice: String, rate: Double) async throws -> Data {
        let byteCount: UInt32 = 8_000 * 2 * 60
        var data = Data("RIFF".utf8)
        func word(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        func short(_ value: UInt16) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        word(36 + byteCount); data.append(Data("WAVEfmt ".utf8)); word(16)
        short(1); short(1); word(8_000); word(16_000); short(2); short(16)
        data.append(Data("data".utf8)); word(byteCount); data.append(Data(count: Int(byteCount)))
        return data
    }
}

/// 显示验证进程的外部请求计数，供自动化读取；不参与业务交互且不进入 Release。
@MainActor
struct ArchitectureValidationIndicator: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            if let finished = RecoveryFixture.finished {
                Text(finished).font(.caption2).opacity(0.01).allowsHitTesting(false)
                    .accessibilityIdentifier("recovery-finished")
            }
            Text("验证环境 · 外部请求 \(ArchitectureNetworkTrap.count) · 正文请求 \(ArchitectureNetworkTrap.chapterCount) · 本机正文 \(ArchitectureNetworkTrap.localDocumentCount) · 批次 \(ArchitectureNetworkTrap.batchCount) · EPUB请求 \(ArchitectureNetworkTrap.downloadCount) · Readium起播 \(ReadiumSpeechEngine.validationStartCount)")
                .font(.caption2).padding(4).background(.regularMaterial).allowsHitTesting(false)
                .accessibilityIdentifier("architecture-validation-status")
                // 截图时保留自动化读取和外部请求计数，避免诊断条遮住阅读器顶栏。
                .opacity(ProcessInfo.processInfo.arguments.contains("-architectureToolbarPreview") ? 0.01 : 1)
        }
    }
}

/// 独立验证App的旧版/新版网络EPUB：网站有两章，初始文件只有一章，更新新增第二章。
private enum ArchitectureWebEPUBFixture {
    static func file(updated: Bool, ambiguous: Bool = false, countOverride: Int? = nil) async throws -> URL {
        // 并发下载的合成文件不能互相覆盖。
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("architecture-web-\(UUID().uuidString)-\(updated ? "new" : "old").epub")
        try? FileManager.default.removeItem(at: url)
        let archive = try await Archive(url: url, accessMode: .create)
        func add(_ path: String, _ text: String, compressed: Bool = true) async throws {
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try Data(text.utf8).write(to: temporary)
            defer { try? FileManager.default.removeItem(at: temporary) }
            try await archive.addEntry(with: path, fileURL: temporary, compressionMethod: compressed ? .deflate : .none)
        }
        try await add("mimetype", "application/epub+zip", compressed: false)
        try await add("META-INF/container.xml", "<container xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\" version=\"1.0\"><rootfiles><rootfile full-path=\"book.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>")
        let count = countOverride ?? (ambiguous ? (updated ? 3 : 2) : (updated ? 2 : 1))
        func title(_ index: Int) -> String { countOverride != nil ? "验证章节 \(index)" : ambiguous ? "幕间" : (index == 1 ? "第一章" : "第二章") }
        let items = (1...count).map { "<item id=\"c\($0)\" href=\"Text/episode\($0).xhtml\" media-type=\"application/xhtml+xml\"/>" }.joined()
        let spine = (1...count).map { "<itemref idref=\"c\($0)\"/>" }.joined()
        try await add("book.opf", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"2.0\" unique-identifier=\"book\"><metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:identifier id=\"book\">fixture-one</dc:identifier><dc:title>架构验证小说</dc:title><dc:language>zh</dc:language></metadata><manifest>\(items)<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/></manifest><spine>\(spine)</spine></package>")
        let links = (1...count).map { "<li><a href=\"Text/episode\($0).xhtml\">\(title($0))</a></li>" }.joined()
        try await add("nav.xhtml", "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\"><body><nav epub:type=\"toc\"><ol>\(links)</ol></nav></body></html>")
        // 测试分卷必须有不同正文，否则相同字节会触发书库的重复导入保护。
        let volume = ProcessInfo.processInfo.arguments.contains("-architectureBatchIntake") ? UUID().uuidString : ""
        let multi = ProcessInfo.processInfo.arguments.contains("-architectureParagraphMark")
        let text = multi ? "清晨，海边的雾还没散。远处的灯塔刚刚熄灭，潮水沿着石阶慢慢退去。</p><p>邮差推着自行车穿过老街，在第一家开门的面包店前停下。他把信放在窗台上。</p><p>收信人是个从来没有来过这里的旅客。</p><p>那封信的背面画了一张地图，蓝色的细线一路延伸到山谷深处。</p><p>他看了看表，转身往回走。" : volume + String(repeating: "这是替代服务提供的阅读正文，章节获取不经过真实服务器。", count: 50)
        for index in 1...count {
            let title = title(index)
            try await add("Text/episode\(index).xhtml", "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>\(title)</title></head><body><h1>\(title)</h1><p>\(text)</p></body></html>")
        }
        return url
    }
}
/// 合成流式回复，只供独立验证 App 检查消息展示，不连接外部接口。
/// 只接受用户勾选的片段，从第一个片段原样截取引文，不访问真实模型。
private struct ArchitectureBookQuestionAI: ReadingAICompleting {
    func complete(configuration: ReadingAIConfiguration, apiKey: String, request: ReadingAIRequest) async throws -> ReadingAIResponse {
        if request.instruction == TimelineChapterPlan.instruction,
           let input = try JSONSerialization.jsonObject(with: Data(request.input.utf8)) as? [String: Any],
           let text = input["text"] as? String {
            let rows = [
                ["summary": "林舟在旧港收到来信。", "quote": "2024年4月3日，林舟在旧港收到一封信。", "phase": "main", "kind": "fact", "time": "2024年4月3日"],
                ["summary": "白岚独自乘船离开。", "quote": "2021年9月6日，白岚独自乘船离开。", "phase": "past", "kind": "fact", "time": "2021年9月6日"],
                ["summary": "寄信人可能是白岚。", "quote": "信封上的笔迹似乎和白岚的一样。", "phase": "unknown", "kind": "inference", "time": ""]
            ].filter { text.contains($0["quote"] ?? "") }
            let data = try JSONSerialization.data(withJSONObject: ["events": rows])
            return .init(text: String(decoding: data, as: UTF8.self), inputTokens: nil, outputTokens: nil)
        }
        guard let input = try JSONSerialization.jsonObject(with: Data(request.input.utf8)) as? [String: Any],
              let rows = input["passages"] as? [[String: Any]], let text = rows.first?["text"] as? String,
              rows.count <= 2, input.count == 2 else { throw ReadingAIError.invalidResponse }
        let quote = text.split(whereSeparator: \.isNewline).first.map { String($0.prefix(40)) } ?? String(text.prefix(40))
        let answer: [String: Any] = ["source": 1, "statement": "验证回答", "quote": quote.count < 6 ? String(text.prefix(40)) : quote]
        let data = try JSONSerialization.data(withJSONObject: ["answers": [answer]])
        return .init(text: String(decoding: data, as: UTF8.self), inputTokens: nil, outputTokens: nil)
    }
}

private struct ArchitectureCharacterReplyAI: ReadingAICompleting {
    func complete(configuration: ReadingAIConfiguration, apiKey: String, request: ReadingAIRequest) async throws -> ReadingAIResponse {
        .init(text: #"{"candidates":[{"name":"林舟","facts":[{"text":"港口调查员，沉着寡言，重视承诺。"},{"text":"正在寻找失踪的妹妹林澈。"}]}]}"#, inputTokens: nil, outputTokens: nil)
    }
    func complete(configuration: ReadingAIConfiguration, apiKey: String, request: ReadingAIRequest,
                  onProgress: @escaping @Sendable (Int, String) -> Void) async throws -> ReadingAIResponse {
        let result = try await complete(configuration: configuration, apiKey: apiKey, request: request)
        for count in stride(from: 20, to: result.text.count, by: 20) {
            try Task.checkCancellation()
            let partial = String(result.text.prefix(count)); onProgress(partial.count, partial)
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        onProgress(result.text.count, result.text)
        return result
    }
}
/// 两个通道保持满载，让 UI 测试能确定地调整等待顺序，无需访问网络或写入书库。
@MainActor
func seedValidationDownloads(_ queue: DownloadQueue) {
    let args = ProcessInfo.processInfo.arguments
    guard Bundle.main.bundleIdentifier == "cc.novelia.ios.architecture-validation",
          args.contains("-architectureValidation"), args.contains("-architectureDownloads") else { return }
    for (index, name) in ["海边的旧书店", "春日来信 · 第三卷", "潮汐与灯塔", "白昼旅行者", "星河列车 · 第二卷", "风从海上来", "夏日放映室"].enumerated() {
        let chapters = index == 2 || index == 6
        let kind: DownloadQueueTaskKind = chapters ? .offlineChapters : (index % 3 == 1 ? .wenkuVolume : .webNovel)
        queue.enqueue(id: "fixture-download-\(index)", kind: kind, lane: chapters ? .offlineChapters : .file,
                      title: name, subtitle: chapters ? "第 1–100 章" : (index == 3 ? "TXT" : "EPUB")) { progress in
            progress(0.52, chapters ? "已缓存 52 章" : "5.2 MB / 10 MB")
            try await Task.sleep(nanoseconds: 180_000_000_000)
        }
    }
}

/// 只在独立验证 App 中改变内容区宽度和尺寸类别，不模拟或宣称系统真实分屏。
/// RootView 始终是同一个实例，用于核对分栏收起/展开时搜索、选择和导航状态的连续性。
struct ArchitectureBrowseViewport: ViewModifier {
    @State private var narrow = false
    private var isEnabled: Bool {
        Bundle.main.bundleIdentifier == "cc.novelia.ios.architecture-validation"
            && ProcessInfo.processInfo.arguments.contains("-architectureValidation")
            && ProcessInfo.processInfo.arguments.contains("-architectureBrowseResize")
    }
    func body(content: Content) -> some View {
        if isEnabled {
            GeometryReader { geometry in
                content
                    .frame(width: narrow ? min(480, geometry.size.width) : geometry.size.width, height: geometry.size.height)
                    .environment(\.horizontalSizeClass, narrow ? .compact : .regular)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .overlay(alignment: .bottomTrailing) {
                        Button(narrow ? "验证：恢复宽窗口" : "验证：切换窄窗口") { narrow.toggle() }
                            .padding(12)
                            .background(.regularMaterial)
                            .accessibilityIdentifier("architecture-browse-resize")
                    }
            }
        } else { content }
    }
}
#endif

#if DEBUG
/// 仅独立验证包启用。对端在两台模拟器的专用容器间传递测试清单，生产同步引擎负责合并和条件写入。
private actor RecoveryFixtureRemote: WebDAVRemote {
    let directory: URL
    var retryOnce: Bool
    private(set) var reads = 0
    init(_ directory: URL, retry: Bool) { self.directory = directory; retryOnce = retry }
    private var index: URL { directory.appendingPathComponent("index.json") }
    func verifyConnection() async throws {}
    func prepareFolders() async throws { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    func fetchManifest() async throws -> (WebDAVManifest, String?, Bool) {
        reads += 1
        guard FileManager.default.fileExists(atPath: index.path) else { return (WebDAVManifest(), nil, false) }
        let data = try Data(contentsOf: index)
        return (try JSONDecoder().decode(WebDAVManifest.self, from: data), FileContentHash.sha256(data), true)
    }
    func putManifest(_ manifest: WebDAVManifest, etag: String?, existed: Bool) async throws {
        if retryOnce { retryOnce = false; throw WebDAVSyncError.concurrentChange }
        let current = try? Data(contentsOf: index)
        guard existed == (current != nil), current.map({ FileContentHash.sha256($0) }) == etag else {
            throw WebDAVSyncError.concurrentChange
        }
        try JSONEncoder().encode(manifest).write(to: index, options: .atomic)
    }
    func uploadBlob(_ file: URL, hash: String) async throws {
        try Data(contentsOf: file).write(to: directory.appendingPathComponent(hash), options: .atomic)
    }
    func downloadBlob(_ hash: String) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: directory.appendingPathComponent(hash), to: url)
        return url
    }
    func deleteBlob(_ hash: String) async throws { try FileManager.default.removeItem(at: directory.appendingPathComponent(hash)) }
}

@MainActor
enum RecoveryFixture {
    static var finished: String?
    static func run(_ local: LocalAppServices, web: WebNovelDownloadStore, wenku: WenkuLocalLibraryStore) async {
        let args = ProcessInfo.processInfo.arguments
        guard Bundle.main.bundleIdentifier == "cc.novelia.ios.architecture-validation",
              args.contains("-architectureValidation"), let pos = args.firstIndex(of: "-recoveryFixture"),
              args.indices.contains(pos + 1) else { return }
        let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let result = root.appendingPathComponent("result.json")
        let zip = root.appendingPathComponent("test.zip")
        let store = local.annotations
        var report = [String: String]()
        do {
            let operation = args[pos + 1]
            try await wenku.prepareForSync()
            switch operation {
            case "seed":
                let file = try require(wenku.books.first)
                let hash = try FileContentHash.sha256(wenku.fileURL(for: file))
                let draft = try store.prepareNote(bookKey: "txt:" + hash, chapter: 1, title: "第二章 续听")
                let note = try store.commit(draft, color: .green, note: "灯塔来信")
                try store.organize([note], adding: ["伏笔"], favorite: true)
                store.rememberSources([note], title: file.title) { _ in "第二章 续听" }
            case "sync", "retry":
                let remote = RecoveryFixtureRemote(root.appendingPathComponent("remote"), retry: operation == "retry")
                _ = try await WebDAVSyncEngine.runRetryingConcurrentChange {
                    WebDAVSyncEngine(remote: remote, local: local.syncLocalState, web: web, wenku: wenku,
                        options: .init(books: true, tags: false, backgrounds: false, fonts: false, characters: false),
                        defaults: .standard) { _ in }
                }
                report["reads"] = String(await remote.reads)
            case "delete": try store.removeUnchanged(require(store.records.values.first { !$0.isDeleted }))
            case "edit":
                let note = try require(store.records.values.first { !$0.isDeleted })
                try store.update(note.id, note: "离线编辑保留", now: Date().addingTimeInterval(7200))
            case "restore": try store.restore(require(store.recoveries.values.first))
            case "purge": try store.purge(Set(store.recoveries.values))
            case "serviceExport", "serviceImport":
                try await verifyServices(local, folder: root.appendingPathComponent("fixture-service"),
                                         exporting: operation == "serviceExport")
            case "backupParts":
                // 使用隔离的测试库跑真实 ZIP。先检查恢复点按自然日归并，再验证按项恢复不会导入原书。
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone(secondsFromGMT: 0)!
                let today = calendar.startOfDay(for: Date())
                let dates = [0, 1, 2, 3, 8, 15, 31].map { today.addingTimeInterval(-Double($0) * 86400 + 3600) }
                let history = dates + [today]
                for (strategy, count) in [(BackupRetention.latest, 1), (.previous, 2), (.week, 4), (.fortnight, 5), (.month, 6)] {
                    guard strategy.kept(history, calendar: calendar) == Set(dates.prefix(count)) else {
                        throw LocalBackupError.invalidArchive
                    }
                }
                let state = local.syncLocalState
                let prefs = local.readerSettings.defaults
                let key = SettingsKey.readerShortcuts
                let previous = prefs.string(forKey: key)
                defer { prefs.set(previous, forKey: key) }
                let layout = "contents,notes,settings"
                prefs.set(layout, forKey: key)
                prefs.set(["AABBCC"], forKey: SettingsKey.annotationFavoriteColors)
                local.readerSettings.fontSize = 26
                let full = try await LocalLibraryBackupService.exportBackup(web: web, wenku: wenku, local: state,
                    statistics: local.statistics, selected: BackupPart.full)
                defer { try? FileManager.default.removeItem(at: full) }
                prefs.removeObject(forKey: key)
                local.readerSettings.fontSize = 18
                prefs.removeObject(forKey: SettingsKey.annotationFavoriteColors)
                let result = try await LocalLibraryBackupService.restoreBackup(from: full, selection: [.toolbar],
                    web: web, wenku: wenku, local: state, statistics: local.statistics)
                guard prefs.string(forKey: key) == layout, result == LocalBackupSummary() else {
                    throw LocalBackupError.invalidArchive
                }
                guard local.readerSettings.fontSize == 18 else { throw LocalBackupError.invalidArchive }
                _ = try await LocalLibraryBackupService.restoreBackup(from: full, selection: [.preferences],
                    web: web, wenku: wenku, local: state, statistics: local.statistics)
                guard local.readerSettings.fontSize == 26, local.annotations.favoriteColors == ["AABBCC"] else {
                    throw LocalBackupError.invalidArchive
                }
                for parts in [BackupPart.light, BackupPart.config] {
                    let url = try await LocalLibraryBackupService.exportBackup(web: web, wenku: wenku, local: state,
                        statistics: local.statistics, selected: parts)
                    defer { try? FileManager.default.removeItem(at: url) }
                    let meta = try await LocalLibraryBackupService.inspect(url)
                    guard meta.selected == parts, meta.blobCount == 0, meta.webBookCount == 0, meta.wenkuBookCount == 0 else {
                        throw LocalBackupError.invalidArchive
                    }
                    do {
                        _ = try await LocalLibraryBackupService.restoreBackup(from: url, selection: [.books],
                            web: web, wenku: wenku, local: state, statistics: local.statistics)
                        throw CocoaError(.fileReadCorruptFile)
                    } catch LocalBackupError.invalidArchive {}
                }
            case "export":
                let url = try await LocalLibraryBackupService.exportBackup(web: web, wenku: wenku, local: local.syncLocalState, statistics: local.statistics)
                try Data(contentsOf: url).write(to: zip, options: .atomic)
            case "import":
                let summary = try await LocalLibraryBackupService.restoreBackup(from: zip, web: web, wenku: wenku, local: local.syncLocalState, statistics: local.statistics)
                report["imported"] = String(summary.restoredRecoveries)
            default: throw CocoaError(.fileReadUnknown)
            }
            report["operation"] = operation
        } catch { report["error"] = String(describing: error) }
        report["active"] = String(store.records.values.filter { !$0.isDeleted }.count)
        report["snapshots"] = String(store.recoveries.count)
        report["books"] = String(wenku.books.count)
        report["snapshotText"] = store.recoveries.values.first?.item.note
        if let item = store.records.values.first {
            report["generation"] = String(item.generation)
            report["id"] = item.id.uuidString
            report["text"] = item.note
            report["favorite"] = String(item.isFavorite)
            report["tags"] = item.tags.joined(separator: ",")
        }
        try? JSONEncoder().encode(report).write(to: result, options: .atomic)
        finished = report["operation"] ?? report["error"]
    }

    // 两次冷启动仅经加密文件传递配置，使用隔离的内存凭据，不接触生产钥匙串。
    private static func verifyServices(_ local: LocalAppServices, folder: URL, exporting: Bool) async throws {
        let defaults = local.readerSettings.defaults
        let keys = MemoryReadingAIKeys()
        let ai = ReadingAIStore(defaults: defaults, keys: keys, client: UnavailableReadingAIClient())
        let dav = local.sync
        var stored: Data? = Data("legacy".utf8)
        let vault = WebDAVPasswordStore(load: { stored }, save: { stored = $0 })
        guard vault.password(for: "a", username: "u") == "legacy" else { throw LocalBackupError.invalidArchive }
        try vault.saveBound("bound", address: "a", username: "u")
        guard vault.password(for: "a", username: "u") == "bound",
              vault.password(for: "b", username: "u") == nil,
              vault.password(for: "a", username: "v") == nil else { throw LocalBackupError.invalidArchive }
        let passphrase = "fixture-only-37B-recovery"
        let secret = "fixture-only-37B-secret"
        let token = "fixture-only-37B-api"
        var config = ReadingAIConfiguration()
        config.baseURL = "https://ai.example.test/v1"
        config.requestFormat = .responses
        config.model = "fixture-model"
        config.isEnabled = true
        let address = "https://dav.example.test/files/"
        if exporting {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            dav.address = address
            dav.username = "fictional-user"
            dav.password = secret
            dav.syncFonts = true
            try ai.save(config, newKey: token)
            let record = try ServiceBackup.capture(dav, ai, webSelected: true, password: true, aiSelected: true, key: true)
            let encoded = try JSONEncoder().encode(record)
            let result = try await Task.detached { try BackupEnvelope.create(encoded, password: passphrase) }.value
            let old = try ServiceBackupFile.read(in: folder)
            try ServiceBackupFile.save(result.file, previous: old, in: folder)
            let updated = try BackupEnvelope.replace(result.file, key: result.key, data: encoded)
            try ServiceBackupFile.save(updated, previous: result.file, in: folder)
            do {
                try ServiceBackupFile.save(result.file, previous: result.file, in: folder)
                throw LocalBackupError.invalidArchive
            } catch ServiceBackupIssue.changed {}
            let copy = try require(ServiceBackupFile.read(in: folder))
            guard copy == updated, [address, config.baseURL, secret, token, passphrase].allSatisfy({
                copy.range(of: Data($0.utf8)) == nil
            }) else { throw LocalBackupError.invalidArchive }
            return
        }
        guard dav.password.isEmpty, dav.address.isEmpty, !ai.hasSavedKey else { throw LocalBackupError.invalidArchive }
        let file = try require(ServiceBackupFile.read(in: folder))
        let clear = try await Task.detached {
            var damaged = file
            damaged[damaged.count - 1] ^= 1
            guard (try? BackupEnvelope.unlock(file, password: "different-password")) == nil,
                  (try? BackupEnvelope.unlock(damaged, password: passphrase)) == nil else { throw LocalBackupError.invalidArchive }
            return try BackupEnvelope.unlock(file, password: passphrase).data
        }.value
        let record = try JSONDecoder().decode(ServiceBackup.self, from: clear)
        var altered = record
        altered.ai = .init(config: config, endpoint: "https://other.example.test/v1/responses", key: token)
        guard (try? altered.apply(dav, ai)) == nil, dav.address.isEmpty, !ai.hasSavedKey else { throw LocalBackupError.invalidArchive }
        var onlyAI = record
        onlyAI.dav = nil
        try onlyAI.apply(dav, ai)
        guard dav.address.isEmpty, ai.configuration == config, try ai.backupCurrentKey() == token,
              try keys.read(scope: "https://other.example.test/v1/responses") == nil else { throw LocalBackupError.invalidArchive }
        try record.apply(dav, ai)
        guard dav.address == address, dav.username == "fictional-user", dav.password == secret,
              dav.syncFonts, !dav.isEnabled, try ai.backupCurrentKey() == token else { throw LocalBackupError.invalidArchive }
        let safe = try ServiceBackup.capture(dav, ai, webSelected: true, password: false, aiSelected: true, key: false)
        guard safe.ai?.key == nil, safe.dav?.password == nil else { throw LocalBackupError.invalidArchive }
        try safe.apply(dav, ai)
        guard dav.password.isEmpty, !ai.configuration.isEnabled else { throw LocalBackupError.invalidArchive }
    }

    private static func require<T>(_ value: T?) throws -> T {
        guard let value else { throw CocoaError(.fileReadNoSuchFile) }
        return value
    }
}
#endif
