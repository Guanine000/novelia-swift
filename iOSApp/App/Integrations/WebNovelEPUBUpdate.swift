import Foundation
import SwiftSoup

/// 网站/阅读器/WebDAV替换共用的预提交钩子。只读两份文件，不访问网站正文，也不改写EPUB。
@MainActor
enum WebNovelEPUBUpdate {
    static func prepare(book: DownloadedWebNovel, old: URL, new: URL, local: LocalAppServices) async throws {
        let updated = try await EPUBContainer.open(fileURL: new)
        try await updated.validateForReadium()
        guard book.novel.isRemote, let provider = book.novel.providerId, let novel = book.novel.novelId,
              let previous = try? await EPUBContainer.open(fileURL: old) else { return }
        let hashes = try await Task.detached(priority: .utility) {
            (try FileContentHash.sha256(old), try FileContentHash.sha256(new))
        }.value
        try Task.checkCancellation()
        let key = WebNovelEPUBContext.key(provider: provider, novel: novel)
        let settings = local.readerSettings
        let oldPaths = previous.spine.map(\.href), newPaths = updated.spine.map(\.href)
        let context = settings.webEPUBMaps.context(bookKey: key, hash: hashes.0)
        try WebNovelEPUBMigration.migrate(context: context, paths: oldPaths, settings: settings)
        guard hashes.0 != hashes.1, !context.chapterIDs.isEmpty || settings.positions.epubPosition(hash: hashes.0) != nil else { return }
        let oldResources = try await resources(previous)
        let newResources = try await resources(updated)
        let matches = await Task.detached(priority: .utility) {
            WebNovelEPUBFileMatcher.matchingPaths(old: oldResources, new: newResources)
        }.value
        try Task.checkCancellation()
        // 解析期间可能有新的映射或阅读位置，承接时读取共享 Store 的当前状态。
        let sourceKey = key + ":" + hashes.0, targetKey = key + ":" + hashes.1
        if let source = settings.webEPUBMaps.maps[sourceKey] {
            let target = settings.webEPUBMaps.maps[targetKey] ?? WebNovelEPUBMap(bookKey: key, fileHash: hashes.1, bindings: [:])
            let inherited = WebNovelEPUBFileMatcher.inherit(matchingPaths: matches, source: source, target: target)
            if inherited != target { try settings.webEPUBMaps.merge([inherited.key: inherited]) }
        }
        // 事务取消或冲突时，目标哈希的状态只在以后打开同一份文件时才会使用。
        WebNovelEPUBMigration.carryPosition(oldHash: hashes.0, targetHash: hashes.1, oldPaths: oldPaths,
                                          newPaths: newPaths, matchingPaths: matches, positions: settings.positions)
    }
    private static func resources(_ container: EPUBContainer) async throws -> [WebNovelEPUBFileMatcher.Resource] {
        let indices = container.spine.indices.filter {
            container.spine[$0].href.range(of: #"(?:^|/)episode[0-9]+\.xhtml$"#, options: .regularExpression) != nil
        }
        var result: [WebNovelEPUBFileMatcher.Resource] = []
        for index in indices.isEmpty ? Array(container.spine.indices) : indices {
            try Task.checkCancellation()
            let html = try await container.chapterHTML(at: index), path = container.spine[index].href
            let resource = try await Task.detached(priority: .utility) {
                let doc = try SwiftSoup.parse(html)
                return WebNovelEPUBFileMatcher.Resource(path: path,
                    heading: try doc.select("h1,h2").array().map { try $0.text() }.joined(separator: "\u{1f}"),
                    body: try doc.select("p").array().map { try $0.text() }.joined(separator: "\n"))
            }.value
            result.append(resource)
        }
        return result
    }
}
