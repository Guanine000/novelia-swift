#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""用平台适配层编译实际发布的书库 Store；只使用临时合成数据。

持久化、模型解码、文件 I/O 与移动协调均为生产代码；
UIKit 图片转换、EPUB 元数据与远程下载为本地测试适配层。
--benchmark 只记录主机上的微基准，不代表实体设备达标。
"""
from pathlib import Path
import argparse
import json
import hashlib
import subprocess
import tempfile
import sys

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--benchmark', action='store_true')
parser.add_argument('--output', type=Path)
parser.add_argument('--baseline-ref', help='Explicit pre-transaction commit to compare in isolated temporary directories')
args = parser.parse_args()
layout = json.loads((ROOT / 'scripts/source_layout.json').read_text())
parts = [
 layout['TestStorage.swift'], layout['ControlledRequest.swift'],
 layout['FailingFileWriter.swift'], layout['SyntheticBookFactory.swift'],
 'Sources/NoveliaIOSCore/Domain/Novel.swift',
 'Sources/NoveliaIOSCore/Domain/LocalBookRecords.swift',
 'Sources/NoveliaIOSCore/Features/Library/LibraryOrganizer.swift',
 'Sources/NoveliaIOSCore/Support/FileContentHash.swift',
 'Sources/NoveliaIOSCore/Support/DiagnosticContext.swift',
 'Sources/NoveliaIOSCore/Support/SerialAsyncGate.swift',
 layout['LocalLibraryIndexWriter.swift'], layout['LibraryFileTransaction.swift'], layout['UpdateWebNovel.swift'],
 'Sources/NoveliaIOSCore/Features/Downloads/DownloadQueue.swift',
 'iOSApp/Features/Library/WenkuLocalLibraryStore.swift',
 'iOSApp/Features/Downloads/WebNovelDownloadStore.swift',
]
code = '\n'.join((ROOT / name).read_text().replace('import UIKit\n', '') for name in parts)
# 下载 API 仍由假服务提供，实际 Store 使用生产的请求进度类型和观察机制。
services = (ROOT / 'Sources/NoveliaIOSCore/Domain/APIServices.swift').read_text()
code += '\n' + services[services.index('enum NovelFileTransferProgress:'):services.index('/// 将 EPUB 交付到指定目标')]
mover = (ROOT / 'iOSApp/Features/Downloads/DownloadsViews.swift').read_text()
code += '\n' + mover[mover.index('@MainActor\nenum LibraryMover'):mover.index('private let epubImportLog')]
code += '\n' + mover[mover.index('private enum LibraryMoveError:'):]
baseline_commit = None
if args.baseline_ref:
    if not args.benchmark:
        parser.error('--baseline-ref requires --benchmark')
    baseline_commit = subprocess.check_output(['git','rev-parse',args.baseline_ref],cwd=ROOT,text=True).strip()
    previous = subprocess.check_output(['git','show',baseline_commit+':iOSApp/Features/Library/WenkuLocalLibraryStore.swift'],cwd=ROOT,text=True)
    previous = previous.replace('import UIKit\n','').replace('WenkuLocalLibraryStore','BaselineWenkuLocalLibraryStore')
    previous = previous.replace('LocalLibraryDuplicateError','BaselineLocalLibraryDuplicateError').replace('WenkuLocalLibraryError','BaselineWenkuLocalLibraryError')
    expected = 'init(fileManager: FileManager = .default) {'
    if expected not in previous:
        parser.error('Baseline must be the older synchronous-index Store')
    previous = previous.replace(expected,'init(fileManager: FileManager = .default, benchmarkDirectory: URL) {')
    previous = previous.replace('directory = applicationSupport.appendingPathComponent("WenkuEPUB", isDirectory: true)','directory = benchmarkDirectory')
    code += '\n' + previous

code += r'''
final class UIImage: @unchecked Sendable {
 func jpegData(compressionQuality: Double) -> Data? {
  precondition(!Thread.isMainThread, "cover encoding must leave the main thread")
  return Data("synthetic cover".utf8)
 }
}
enum EPUBContainer {
 struct Metadata { var title: String?; var description: String?; var authors: [String]; var cover: UIImage? }
 static func metadata(fileURL: URL, coverMaxSize: CGSize) async -> Metadata? { nil }
}
enum TXTLoadSource { case download, `import` }
actor TXTBookCache {
 static let shared = TXTBookCache()
 func contentHash(of url: URL) throws -> String { try FileContentHash.sha256(url) }
 func validateDecodable(at url: URL, source: TXTLoadSource, trace: String) throws -> String { try contentHash(of: url) }
}
protocol NovelDownloadService {
 func downloadWebNovelEPUB(to: URL, providerId: String, novelId: String, title: String,
                          translationSource: NovelTranslationSource?, mode: WebNovelDownloadMode) async throws
 func downloadWebNovelFile(to destinationURL: URL, providerId: String, novelId: String, title: String, japaneseTitle: String?, request: WebNovelFileDownload) async throws
}
struct FakeAPI: NovelDownloadService {
 func downloadWebNovelEPUB(to: URL, providerId: String, novelId: String, title: String,
                          translationSource: NovelTranslationSource?, mode: WebNovelDownloadMode) async throws {
  try Data("PKsynthetic".utf8).write(to: to)
 }
 func downloadWebNovelFile(to destinationURL: URL, providerId: String, novelId: String, title: String, japaneseTitle: String?, request: WebNovelFileDownload) async throws {
  try Data("PKsynthetic".utf8).write(to: destinationURL)
 }
}
actor UpdatingAPI: NovelDownloadService {
 var data = Data("new EPUB".utf8)
 var fails = false
 private var pending: ControlledRequest?
 func blockNextDownload() -> ControlledRequest {
  precondition(pending == nil)
  let request = ControlledRequest()
  pending = request
  return request
 }
 private func beginDownload() async throws {
  entered = true
  let request = pending
  pending = nil
  try await request?.hold()
 }
 var entered = false
 var receivedFile: WebNovelFileDownload?
 var receivedMode: WebNovelDownloadMode?
 var receivedSource: NovelTranslationSource?
 func configure(data: Data? = nil, fails: Bool = false) {
  if let data { self.data = data }; self.fails = fails
 }
 func downloadWebNovelEPUB(to: URL, providerId: String, novelId: String, title: String,
                          translationSource: NovelTranslationSource?, mode: WebNovelDownloadMode) async throws {
  receivedMode = mode; receivedSource = translationSource
  try await beginDownload()
  if fails { throw CocoaError(.fileReadCorruptFile) }
  try data.write(to: to)
 }
 func downloadWebNovelFile(to destinationURL: URL, providerId: String, novelId: String, title: String, japaneseTitle: String?, request: WebNovelFileDownload) async throws {
  receivedFile = request
  try await beginDownload()
  if fails { throw CocoaError(.fileReadCorruptFile) }
  try data.write(to: destinationURL)
 }
}
@MainActor final class LibraryStateStore {
 var transfers: [(String, String)] = []
 func transfer(from: String, to: String) { transfers.append((from, to)) }
}
@MainActor func waitUntil(_ predicate: () -> Bool) async throws {
 for _ in 0..<10000 {
  if predicate() { return }
  try await Task.sleep(nanoseconds: 1_000_000)
 }
 throw CocoaError(.fileReadUnknown)
}
func createBook(_ directory: URL, title: String = "Old", count: Int = 1) throws -> [LocalWenkuEPUB] {
 try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
 let file = directory.appendingPathComponent("book.txt")
 try Data("第一章 起点\n正文\n第二章 后续\n内容".utf8).write(to: file)
 let records = (0..<count).map { LocalWenkuEPUB(id: UUID(), title: "\(title) \($0)", filename: "book.txt",
                       addedAt: Date(timeIntervalSince1970: Double($0)), metadataLoaded: true, fileFormat: .txt) }
 try JSONEncoder().encode(records).write(to: directory.appendingPathComponent("library.json"))
 return records
}
func disk(_ directory: URL) throws -> [LocalWenkuEPUB] {
 try JSONDecoder().decode([LocalWenkuEPUB].self, from: Data(contentsOf: directory.appendingPathComponent("library.json")))
}
// 通用生成接口必须保留多译源、文件名与双语顺序，只有 EPUB 走章节校验。
@MainActor func checkLibraryOwnership(_ root: URL) async throws {
 let fm = FileManager.default
 let shared = root.appendingPathComponent("shared-file")
 let pair = try createBook(shared, count: 2)
 let library = WenkuLocalLibraryStore(directory: shared)
 try await library.remove(pair[0])
 precondition(library.books == [pair[1]] && fm.fileExists(atPath: library.fileURL(for: pair[1]).path))
 try await library.remove(pair[1])
 precondition(!fm.fileExists(atPath: library.fileURL(for: pair[1]).path))

 // 在写盘挂起时用另一份文件接管路径。失败回滚与成功删除均不能误删替代文件。
 let bytes = Data("other owner".utf8)
 let source = root.appendingPathComponent("source.epub")
 try Data("PK original".utf8).write(to: source)
 for operation in ["import", "restore", "delete"] {
  let dir = root.appendingPathComponent("identity-" + operation)
  let writer = FailingFileWriter(failWrites: operation == "delete" ? [] : [1], pauseOnWrite: 1)
  let book = try createBook(dir)[0]
  let store = WenkuLocalLibraryStore(directory: dir, indexWriter: writer.makeWriter())
  try await store.loadIfNeeded()
  let task = Task {
   switch operation {
   case "delete": try await store.remove(book)
   case "restore":
    let remote = LocalWenkuEPUB(id: UUID(), title: "Cloud", filename: "cloud.epub", addedAt: Date(), metadataLoaded: true, fileFormat: .epub)
    try await store.restoreFromSync(remote, files: [remote.filename: source])
   default: try await store.importCopy(from: source, filename: "in.epub", title: "Import")
   }
  }
  try await writer.gate.waitForEntry()
  let target: URL
  do {
   defer { writer.gate.release() }
   if operation == "delete" { target = store.fileURL(for: book) }
   else {
    let files = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
    guard let installed = files.first(where: { $0.pathExtension == "epub" }) else { throw CocoaError(.fileNoSuchFile) }
    target = installed
   }
   try bytes.write(to: target, options: .atomic)
  }
  do { try await task.value; precondition(operation == "delete") }
  catch { precondition(operation != "delete") }
  let retained = try Data(contentsOf: target)
  let saved = try disk(dir)
  precondition(retained == bytes && saved == store.books && saved == (operation == "delete" ? [] : [book]))
 }
 // 同步替换其中一本后，另一本仍然使用旧路径。旧删除请求不能删除刚取回的版本。
 let versions = root.appendingPathComponent("shared-versions")
 let old = try createBook(versions, count: 2)
 let versionStore = WenkuLocalLibraryStore(directory: versions)
 let text = root.appendingPathComponent("updated.txt")
 try bytes.write(to: text)
 try await versionStore.replaceFromSync(old[0], files: [old[0].filename: text])
 do { try await versionStore.remove(old[0]); preconditionFailure("stale deletion") } catch {}
 let openAgain = WenkuLocalLibraryStore(directory: versions)
 try await openAgain.loadIfNeeded()
 precondition(openAgain.books.count == 2 && fm.fileExists(atPath: openAgain.fileURL(for: old[1]).path))

 let incoming = WenkuLocalLibraryStore(directory: root.appendingPathComponent("toolbox"))
 try await incoming.importCopy(from: source, filename: "title.epub", title: "Toolbox")
 do { try await incoming.importCopy(from: source, filename: "title.epub", title: "Duplicate"); preconditionFailure() }
 catch is LocalLibraryDuplicateError {}
 let names = try fm.contentsOfDirectory(atPath: root.appendingPathComponent("toolbox").path)
 precondition(names.sorted() == ["library.json", "title.epub"] && fm.fileExists(atPath: source.path))
 incoming.startDownload(key: "new", filename: "title.epub", title: "Volume", parentWenkuID: "work",
     parentWenkuTitle: "Work", volumeID: "vol", fetch: { try Data("PK volume".utf8).write(to: $0) })
 try await waitUntil { incoming.activeDownloadKeys.isEmpty }
 precondition(incoming.completedDownloadKeys.contains("new") && incoming.books.count == 2)
 precondition(incoming.books.first { $0.volumeID == "vol" }?.filename == "title-2.epub")
 let original = try Data(contentsOf: root.appendingPathComponent("toolbox/title.epub"))
 precondition(original == Data("PK original".utf8))
}

@MainActor func checkGeneratedUpdate(_ root: URL, novel: Novel) async throws {
 for kind in [WebNovelGeneratedFileKind.epub, .txt] {
  let dir = root.appendingPathComponent("generated-\(kind.rawValue)")
  let api = UpdatingAPI()
  let request = WebNovelFileDownload(mode: .bilingual, translations: [.gpt, .sakura],
      translationsMode: .parallel, bilingualOrder: .chineseThenJapanese, fileType: kind, filenameLanguage: .japanese)
  var validations = 0
  let snapshot = dir.appendingPathComponent("queue.plist")
  let queue = DownloadQueue(snapshotURL: snapshot)
  queue.restore(scope: "test") { _ in preconditionFailure() }
  let store = WebNovelDownloadStore(api: api, directory: dir, downloadQueue: queue, prepareEPUBUpdate: { _, old, new in
   let original = try Data(contentsOf: old), replacement = try Data(contentsOf: new)
   precondition(original != replacement)
   validations += 1
  })
  let accepted = await store.download(novel, mode: request.mode, translationSource: .gpt, file: request) { $0 }
  precondition(accepted)
  let old = store.books[0]
  await api.configure(data: Data("changed".utf8))
  queue.setPaused(true)
  let cancelled = Task { try await store.updateEPUB(old) }
  try await waitUntil { queue.queuedCount == 1 }
  precondition(store.progress[old.id] == .queued)
  // 保存暂停时的独立副本，模拟进程退出后重建服务和书库。
  let backup = dir.appendingPathComponent("relaunch.plist")
  try FileManager.default.copyItem(at: snapshot, to: backup)
  cancelled.cancel()
  do { _ = try await cancelled.value; preconditionFailure("queued update survived cancellation") }
  catch is CancellationError {}
  precondition(store.progress.isEmpty && queue.activeCount == 0 && store.books == [old])
  let resumedQueue = DownloadQueue(snapshotURL: backup)
  let resumedAPI = UpdatingAPI()
  var inspected = false
  let resumed = WebNovelDownloadStore(api: resumedAPI, directory: dir, downloadQueue: resumedQueue,
      prepareEPUBUpdate: { _, _, _ in inspected = true })
  // 先模拟相同内容，恢复的更新不应产生替换或触发体检。
  await resumedAPI.configure(data: try Data(contentsOf: store.fileURL(for: old)))
  resumedQueue.restore(scope: "test") { request in
   guard case let .update(book, mode, source) = request else { preconditionFailure() }
   resumed.restoreUpdate(book, configuration: mode.map { WebNovelEPUBUpdateConfiguration(mode: $0, translationSource: source) })
  }
  precondition(resumedQueue.isPaused && resumedQueue.queuedCount == 1 && resumed.progress[old.id] == .queued)
  resumedQueue.setPaused(false)
  try await waitUntil { resumedQueue.activeCount == 0 }
  let restoredRequest = await resumedAPI.receivedFile
  precondition(restoredRequest == request && resumedQueue.failedCount == 0 && resumed.books == [old] && !inspected)
  let gate = await api.blockNextDownload()
  let task = Task { try await store.updateEPUB(old) }
  try await waitUntil { queue.queuedCount == 1 }
  queue.setPaused(false)
  try await gate.waitForRequest()
  precondition(store.progress[old.id] == .waiting && store.books == [old])
  do { _ = try await store.updateEPUB(old); preconditionFailure("duplicate update") }
  catch WebNovelEPUBUpdateError.busy {}
  gate.release()
  let changed = try await task.value
  let received = await api.receivedFile, legacyMode = await api.receivedMode
  precondition(changed && received == request && legacyMode == nil)
  precondition(store.progress.isEmpty && store.errors.isEmpty && validations == (kind == .epub ? 1 : 0))
  let reopened = WebNovelDownloadStore(api: api, directory: dir)
  try await reopened.loadIfNeeded()
  let saved = reopened.books[0]
  let contents = try Data(contentsOf: reopened.fileURL(for: saved))
  precondition(saved.generatedFileDownload == request && saved == store.books[0])
  precondition(contents == Data("changed".utf8) && !FileManager.default.fileExists(atPath: store.fileURL(for: old).path))
  let same = try await store.updateEPUB(saved)
  precondition(!same && store.books == [saved] && validations == (kind == .epub ? 1 : 0))
 }
}

@MainActor func checkInstalledUpdate(_ root: URL, _ book: DownloadedWebNovel, _ oldBytes: Data) async throws {
 let fm = FileManager.default
 for phase in ["queued", "writing", "out-of-space"] {
  let dir = root.appendingPathComponent(phase)
  try fm.createDirectory(at: dir, withIntermediateDirectories: true)
  try oldBytes.write(to: dir.appendingPathComponent(book.fileFilename))
  let index = dir.appendingPathComponent("library.json")
  try JSONEncoder().encode([book]).write(to: index)
  let faults = FailingFileWriter(failWrites: phase == "out-of-space" ? [1] : [], pauseOnWrite: 1)
  let store = WebNovelDownloadStore(api: UpdatingAPI(), directory: dir,
      indexWriter: faults.makeWriter())
  try await store.loadIfNeeded()
  // 另一书占用写入队列时，新文件已安装但尚可取消。写入已开始则以实际落盘结果为准。
  var blocker: Task<Bool, Never>?
  let updating: Task<Bool, Error>
  do {
   defer { faults.gate.release() }
   if phase == "queued" {
    let other = SyntheticBookFactory.remote("other", title: "Other")
    blocker = Task { await store.download(other, mode: .bilingual, translationSource: .sakura) { $0 } }
    try await faults.gate.waitForEntry()
    let duplicate = await store.download(other, mode: .bilingual, translationSource: .sakura) { _ in
     preconditionFailure("duplicate download reached preparation")
    }
    precondition(!duplicate)
   }
   updating = Task { try await store.updateEPUB(book) }
   if phase == "queued" {
    try await waitUntil { (try? fm.contentsOfDirectory(atPath: dir.path).count) == 4 }
   } else {
    try await faults.gate.waitForEntry()
   }
   let prior = try JSONDecoder().decode([DownloadedWebNovel].self, from: Data(contentsOf: index))
   let installed = try fm.contentsOfDirectory(atPath: dir.path)
   precondition(prior == [book] && installed.count == (phase == "queued" ? 4 : 3))
   updating.cancel()
  }
  if let blocker {
   let completed = await blocker.value
   precondition(completed)
  }
  do {
   let changed = try await updating.value
   precondition(changed && phase == "writing")
  } catch is CancellationError { precondition(phase != "writing") }
  let reopened = WebNovelDownloadStore(api: UpdatingAPI(), directory: dir)
  try await reopened.loadIfNeeded()
  precondition(store.progress.isEmpty && reopened.books == store.books && reopened.books.count == (phase == "queued" ? 2 : 1))
  let files = try fm.contentsOfDirectory(atPath: dir.path)
  precondition(Set(files) == Set(["library.json"] + reopened.books.map { $0.fileFilename }))
  for saved in reopened.books {
   let bytes = try Data(contentsOf: reopened.fileURL(for: saved))
   if saved.id == book.id && phase != "writing" { precondition(saved == book && bytes == oldBytes) }
   else { precondition(bytes == Data("new EPUB".utf8)) }
  }
 }
}

@main struct Checks {
 @MainActor static func main() async throws {
  let fm = FileManager.default
  let library = try TemporaryLibrary()
  defer { library.cleanUp() }
  let root = library.directory
  if CommandLine.arguments.contains("--benchmark") { try await benchmark(root); return }
  // 旧版可选字段仍可解码；初始化时不提前读写索引。
  let legacyDir = root.appendingPathComponent("legacy")
  let old = try createBook(legacyDir)[0]
  let index = legacyDir.appendingPathComponent("library.json")
  var json = try JSONSerialization.jsonObject(with: Data(contentsOf: index)) as! [[String: Any]]
  for key in ["metadataUpdatedAt", "fileFormat", "metadataLoaded", "sourceWebNovel", "lastLocatorJSON"] { json[0].removeValue(forKey: key) }
  try JSONSerialization.data(withJSONObject: json).write(to: index)
  let legacy = WenkuLocalLibraryStore(directory: legacyDir)
  precondition(legacy.books.isEmpty && legacy.isLoading && !legacy.isReady)
  try await legacy.loadIfNeeded()
  precondition(legacy.books.count == 1 && legacy.books[0].id == old.id && legacy.books[0].resolvedFileFormat == .txt)
  // 引入格式／模式字段之前的下载记录仍可读取。
  let webLegacyDir = root.appendingPathComponent("legacy-web")
  try fm.createDirectory(at: webLegacyDir, withIntermediateDirectories: true)
  try Data("legacy text".utf8).write(to: webLegacyDir.appendingPathComponent("legacy.txt"))
  let legacyNovel = Novel(id: "legacy", title: "Legacy", author: "", summary: "", genres: [], chapters: [], accent: .plum)
  let legacyWeb = DownloadedWebNovel(novel: legacyNovel, fileFilename: "legacy.txt", downloadedAt: Date(),
                                    translationSource: nil, downloadMode: nil, fileFormat: nil)
  try JSONEncoder().encode([legacyWeb]).write(to: webLegacyDir.appendingPathComponent("library.json"))
  let webLegacy = WebNovelDownloadStore(api: FakeAPI(), directory: webLegacyDir)
  try await webLegacy.loadIfNeeded()
  precondition(webLegacy.books.first?.resolvedFileFormat == .txt && webLegacy.books.first?.resolvedDownloadMode == .original)
  // 损坏的索引不能悄悄变成空书库并被覆盖。
  let corruptDir = root.appendingPathComponent("corrupt")
  try fm.createDirectory(at: corruptDir, withIntermediateDirectories: true)
  let corruptURL = corruptDir.appendingPathComponent("library.json")
  let damaged = Data("broken index".utf8); try damaged.write(to: corruptURL)
  let corrupt = WenkuLocalLibraryStore(directory: corruptDir)
  do { try await corrupt.loadIfNeeded(); preconditionFailure("must reject damaged index") } catch {}
  precondition(corrupt.storageError != nil && !corrupt.isLoading && !corrupt.isReady)
  let keptCorrupt = try Data(contentsOf: corruptURL); precondition(keptCorrupt == damaged)
  _ = try createBook(corruptDir)
  try await corrupt.loadIfNeeded(); precondition(corrupt.books.count == 1 && corrupt.storageError == nil && corrupt.isReady)
  // 编辑／删除失败时不发布状态也不删除文件；重试后能成功持久化。
  let editDir = root.appendingPathComponent("edit"); let original = try createBook(editDir)[0]
  let faults = FailingFileWriter(failWrites: [1, 2])
  let edits = WenkuLocalLibraryStore(directory: editDir, indexWriter: faults.makeWriter())
  try await edits.loadIfNeeded()
  do { try await edits.updateMetadata(id: original.id, title: "New", author: nil, description: nil, cover: .replace(UIImage())); preconditionFailure("must fail edit") } catch {}
  precondition(edits.books == [original]); let savedBefore = try disk(editDir); precondition(savedBefore == [original])
  precondition(!(try fm.contentsOfDirectory(atPath: editDir.path)).contains { $0.hasPrefix("cover-") })
  do { try await edits.remove(original); preconditionFailure("must fail delete") } catch {}
  precondition(edits.books == [original] && fm.fileExists(atPath: edits.fileURL(for: original).path))
  try await edits.remove(original); precondition(edits.books.isEmpty)
  precondition(!fm.fileExists(atPath: edits.fileURL(for: original).path))
  // 关联与解除只改元数据；失败不发布，也不改文件、身份或原有阅读信息。
  let linkDir = root.appendingPathComponent("wenku-link")
  let linkOriginal = try createBook(linkDir)[0]
  let linkFaults = FailingFileWriter(failWrites: [1])
  let links = WenkuLocalLibraryStore(directory: linkDir, indexWriter: linkFaults.makeWriter())
  try await links.loadIfNeeded()
  let linkBytes = try Data(contentsOf: links.fileURL(for: linkOriginal))
  do { try await links.updateWenkuAssociation(id: linkOriginal.id, parentID: "work", parentTitle: "作品", volumeID: "卷一"); preconditionFailure("must fail association write") } catch {}
  precondition(links.books == [linkOriginal]); let linkDiskBefore = try disk(linkDir); precondition(linkDiskBefore == [linkOriginal])
  do { try await links.updateWenkuAssociation(id: linkOriginal.id, parentID: "work", parentTitle: "作品", volumeID: nil); preconditionFailure("must reject missing volume") } catch {}
  try await links.updateWenkuAssociation(id: linkOriginal.id, parentID: "work", parentTitle: "作品", volumeID: "卷一", now: Date(timeIntervalSince1970: 100))
  let linked = links.books[0]
  precondition(linked.id == linkOriginal.id && linked.filename == linkOriginal.filename && linked.lastLocatorJSON == linkOriginal.lastLocatorJSON)
  precondition(linked.parentWenkuID == "work" && linked.volumeID == "卷一")
  let linkedBytes = try Data(contentsOf: links.fileURL(for: linked)); precondition(linkedBytes == linkBytes)
  let reopenedLinks = WenkuLocalLibraryStore(directory: linkDir); try await reopenedLinks.loadIfNeeded()
  precondition(reopenedLinks.books == links.books)
  var remoteLink = linked; remoteLink.parentWenkuID = "other"; remoteLink.parentWenkuTitle = "另一作品"; remoteLink.volumeID = "卷二"; remoteLink.metadataUpdatedAt = Date(timeIntervalSince1970: 200); remoteLink.wenkuAssociationUpdatedAt = remoteLink.metadataUpdatedAt
  try await links.applySyncedMetadata(remoteLink, cover: nil)
  precondition(links.books[0].parentWenkuID == "other" && links.books[0].volumeID == "卷二")
  var legacyMetadata = links.books[0]; legacyMetadata.parentWenkuID = nil; legacyMetadata.parentWenkuTitle = nil; legacyMetadata.volumeID = nil; legacyMetadata.wenkuAssociationUpdatedAt = nil; legacyMetadata.metadataUpdatedAt = Date(timeIntervalSince1970: 300)
  try await links.applySyncedMetadata(legacyMetadata, cover: nil)
  precondition(links.books[0].parentWenkuID == "other", "Old-client metadata must not unlink a known work")
  try await links.updateWenkuAssociation(id: linkOriginal.id, parentID: nil, parentTitle: nil, volumeID: nil)
  precondition(links.books[0].parentWenkuID == nil && links.books[0].volumeID == nil)
  let unlinkedBytes = try Data(contentsOf: links.fileURL(for: linkOriginal)); precondition(unlinkedBytes == linkBytes)
  // 网络封面下载后才调用实际 Store：旧快照不能覆盖更晚的本机编辑，时间相同也保留本机。
  let syncEditDir = root.appendingPathComponent("sync-metadata")
  let syncOriginal = try createBook(syncEditDir)[0]
  let syncEdits = WenkuLocalLibraryStore(directory: syncEditDir)
  try await syncEdits.loadIfNeeded()
  var remoteSnapshot = syncOriginal
  remoteSnapshot.title = "Old remote snapshot"
  remoteSnapshot.metadataUpdatedAt = Date(timeIntervalSince1970: 100)
  try await syncEdits.updateMetadata(id: syncOriginal.id, title: "New local edit", author: "Local author", description: "Local description", cover: .replace(UIImage()))
  let newLocal = syncEdits.books[0]
  let newCover = syncEdits.coverFileURL(for: newLocal)!
  let coverBytes = try Data(contentsOf: newCover)
  precondition(newLocal.metadataUpdatedAt! > remoteSnapshot.metadataUpdatedAt!)
  try await syncEdits.applySyncedMetadata(remoteSnapshot, cover: nil)
  precondition(syncEdits.books == [newLocal])
  remoteSnapshot.metadataUpdatedAt = newLocal.metadataUpdatedAt
  try await syncEdits.applySyncedMetadata(remoteSnapshot, cover: nil)
  precondition(syncEdits.books == [newLocal])
  let persistedLocal = try disk(syncEditDir)
  let preservedCover = try Data(contentsOf: newCover)
  precondition(persistedLocal == [newLocal] && preservedCover == coverBytes)
  // 即使修改时间更晚，也不能跨文件版本套用信息；正常的同版本较新信息仍可落盘。
  let wrongVersion = LocalWenkuEPUB(id: syncOriginal.id, title: "Wrong file version", filename: syncOriginal.filename,
                              addedAt: syncOriginal.addedAt.addingTimeInterval(1), metadataUpdatedAt: Date.distantFuture)
  try await syncEdits.applySyncedMetadata(wrongVersion, cover: nil)
  precondition(syncEdits.books == [newLocal])
  remoteSnapshot.metadataUpdatedAt = newLocal.metadataUpdatedAt!.addingTimeInterval(10)
  remoteSnapshot.title = "Valid newer remote edit"
  try await syncEdits.applySyncedMetadata(remoteSnapshot, cover: nil)
  precondition(syncEdits.books[0].title == remoteSnapshot.title && syncEdits.books[0].coverFilename == nil)
  let persistedRemote = try disk(syncEditDir)
  precondition(persistedRemote == syncEdits.books && !fm.fileExists(atPath: newCover.path))
  // 后台元数据失败可重试，成功后不残留过期的错误。
  let metadataDir = root.appendingPathComponent("metadata")
  var incomplete = try createBook(metadataDir)[0]; incomplete.metadataLoaded = nil
  try JSONEncoder().encode([incomplete]).write(to: metadataDir.appendingPathComponent("library.json"))
  let metadataFault = FailingFileWriter(failWrites: [1])
  let metadataStore = WenkuLocalLibraryStore(directory: metadataDir,
      indexWriter: metadataFault.makeWriter())
  await metadataStore.refreshMissingMetadata()
  precondition(metadataStore.storageError != nil && metadataStore.books == [incomplete])
  await metadataStore.refreshMissingMetadata()
  precondition(metadataStore.storageError == nil && metadataStore.books.first?.metadataLoaded == true)
  // 同时导入内容完全相同的文件只保留一份，且不会把它删掉。
  let duplicateDir = root.appendingPathComponent("duplicates")
  let duplicateStore = WenkuLocalLibraryStore(directory: duplicateDir)
  try await duplicateStore.loadIfNeeded()
  let one = duplicateDir.appendingPathComponent("one.txt"), two = duplicateDir.appendingPathComponent("two.txt")
  try Data("same text".utf8).write(to: one); try Data("same text".utf8).write(to: two)
  let firstImport = Task { () async throws -> Bool in
   do { try await duplicateStore.importCopy(from: one, filename: "first.txt", title: "One"); return true }
   catch is LocalLibraryDuplicateError { return false }
  }
  let secondImport = Task { () async throws -> Bool in
   do { try await duplicateStore.importCopy(from: two, filename: "second.txt", title: "Two"); return true }
   catch is LocalLibraryDuplicateError { return false }
  }
  let importResults = try await [firstImport.value, secondImport.value]
  precondition(importResults.filter { $0 }.count == 1 && duplicateStore.books.count == 1)
  precondition(fm.fileExists(atPath: duplicateStore.fileURL(for: duplicateStore.books[0]).path))
  try await checkLibraryOwnership(root)
  // 源端提交失败时回滚目标端；原书仍可读取。
  let sourceDir = root.appendingPathComponent("source"); let sourceBook = try createBook(sourceDir)[0]
  let sourceFaults = FailingFileWriter(failWrites: [1])
  let source = WenkuLocalLibraryStore(directory: sourceDir, indexWriter: sourceFaults.makeWriter())
  let targetDir = root.appendingPathComponent("target")
  let target = WebNovelDownloadStore(api: FakeAPI(), directory: targetDir)
  let state = LibraryStateStore()
  try await source.loadIfNeeded(); try await target.loadIfNeeded()
  do { try await LibraryMover.moveToNetwork(sourceBook, web: target, wenku: source, state: state); preconditionFailure("source commit must fail") } catch {}
  precondition(source.books == [sourceBook] && target.books.isEmpty && state.transfers.isEmpty)
  precondition(fm.fileExists(atPath: source.fileURL(for: sourceBook).path))
  try await LibraryMover.moveToNetwork(sourceBook, web: target, wenku: source, state: state)
  precondition(source.books.isEmpty && target.books.count == 1 && state.transfers.count == 1)
  let existingTarget = target.books[0]
  let targetFilesBefore = try fm.contentsOfDirectory(atPath: targetDir.path).sorted()
  do {
   _ = try await target.importForMove(from: target.fileURL(for: existingTarget), book: sourceBook)
   preconditionFailure("duplicate target identity must be rejected")
  } catch WebNovelMoveError.alreadyExists {}
  let targetFilesAfter = try fm.contentsOfDirectory(atPath: targetDir.path).sorted()
  precondition(target.books == [existingTarget] && targetFilesBefore == targetFilesAfter)
  // 目标端回滚失败会明确报告；源数据与进度都不丢弃。
  let rollbackDir = root.appendingPathComponent("rollback-source"); let rollbackBook = try createBook(rollbackDir)[0]
  let sourceFail = FailingFileWriter(failWrites: [1])
  let targetFail = FailingFileWriter(failWrites: [2])
  let rs = WenkuLocalLibraryStore(directory: rollbackDir, indexWriter: sourceFail.makeWriter())
  let rt = WebNovelDownloadStore(api: FakeAPI(), directory: root.appendingPathComponent("rollback-target"), indexWriter: targetFail.makeWriter())
  let rstate = LibraryStateStore()
  do { try await LibraryMover.moveToNetwork(rollbackBook, web: rt, wenku: rs, state: rstate); preconditionFailure("must surface rollback failure") }
  catch { precondition(error.localizedDescription.contains("副本清理失败")) }
  precondition(rs.books.count == 1 && rt.books.count == 1 && rstate.transfers.isEmpty)
  // 若源端删除失败期间目标端被编辑，回滚须保留该编辑并明确报告重复。
  let protectedSourceDir = root.appendingPathComponent("protected-web")
  try fm.createDirectory(at: protectedSourceDir, withIntermediateDirectories: true)
  try Data("original".utf8).write(to: protectedSourceDir.appendingPathComponent(legacyWeb.fileFilename))
  try JSONEncoder().encode([legacyWeb]).write(to: protectedSourceDir.appendingPathComponent("library.json"))
  let protectedFault = FailingFileWriter(failWrites: [1], pauseOnWrite: 1)
  let protectedSource = WebNovelDownloadStore(api: FakeAPI(), directory: protectedSourceDir,
      indexWriter: protectedFault.makeWriter())
  let protectedTarget = WenkuLocalLibraryStore(directory: root.appendingPathComponent("protected-wenku"))
  let protectedState = LibraryStateStore()
  let protectedMove = Task { try await LibraryMover.moveToWenku(legacyWeb, web: protectedSource, wenku: protectedTarget, state: protectedState) }
  try await protectedFault.gate.waitForEntry()
  let createdTarget = protectedTarget.books[0]
  try await protectedTarget.updateMetadata(id: createdTarget.id, title: "Edited destination", author: nil, description: nil, cover: .keep)
  protectedFault.gate.release()
  do { try await protectedMove.value; preconditionFailure("must preserve a modified destination") }
  catch { precondition(error.localizedDescription.contains("副本清理失败")) }
  precondition(protectedSource.books == [legacyWeb] && protectedTarget.books.first?.title == "Edited destination" && protectedState.transfers.isEmpty)
  // 索引写入进行中时仍显示旧快照；随后的插入基于已提交的编辑。
  let concurrentDir = root.appendingPathComponent("concurrent"); let base = try createBook(concurrentDir)[0]
  let delayed = FailingFileWriter(pauseOnWrite: 1)
  let concurrent = WenkuLocalLibraryStore(directory: concurrentDir, indexWriter: delayed.makeWriter())
  try await concurrent.loadIfNeeded()
  let edit = Task { try await concurrent.updateMetadata(id: base.id, title: "Edited", author: "Author", description: nil, cover: .keep) }
  try await delayed.gate.waitForEntry()
  precondition(concurrent.books[0].title == base.title, "no optimistic publication before disk commit")
  let incoming = LocalWenkuEPUB(id: UUID(), title: "Incoming", filename: "incoming.txt", addedAt: Date(), metadataLoaded: true, fileFormat: .txt)
  let incomingFile = root.appendingPathComponent("incoming.txt"); try Data("new content".utf8).write(to: incomingFile)
  let insert = Task { try await concurrent.restoreFromSync(incoming, files: [incoming.filename: incomingFile]) }
  delayed.gate.release(); try await edit.value; try await insert.value
  precondition(concurrent.books.count == 2 && concurrent.books.contains { $0.title == "Edited" })
  let savedConcurrent = try disk(concurrentDir); precondition(savedConcurrent == concurrent.books)
  // 目标端写入开始后取消，仍会发布已提交的状态，再由不受取消影响的清理任务回滚。
  let cancelDir = root.appendingPathComponent("cancel-source"); let cancelBook = try createBook(cancelDir)[0]
  let cs = WenkuLocalLibraryStore(directory: cancelDir)
  let paused = FailingFileWriter(pauseOnWrite: 1)
  let ct = WebNovelDownloadStore(api: FakeAPI(), directory: root.appendingPathComponent("cancel-target"), indexWriter: paused.makeWriter())
  let cancelState = LibraryStateStore()
  let moving = Task { try await LibraryMover.moveToNetwork(cancelBook, web: ct, wenku: cs, state: cancelState) }
  try await paused.gate.waitForEntry(); moving.cancel(); paused.gate.release()
  do { try await moving.value; preconditionFailure("cancelled move must fail") } catch {}
  precondition(cs.books.count == 1 && ct.books.isEmpty && cancelState.transfers.isEmpty)
  precondition(fm.fileExists(atPath: cs.fileURL(for: cancelBook).path))
  // 删除后才完成的替换副本不能让旧书复活。
  let raceDir = root.appendingPathComponent("race"); let raceBook = try createBook(raceDir)[0]
  let copyGate = ControlledFileOperation()
  let copier = LocalLibraryFileCopier { input, output in
   copyGate.hold()
   try FileManager.default.copyItem(at: input, to: output)
  }
  let race = WenkuLocalLibraryStore(directory: raceDir, fileCopier: copier)
  try await race.loadIfNeeded()
  let replacement = Task { try await race.replaceFromSync(raceBook, files: [raceBook.filename: incomingFile]) }
  try await copyGate.waitForEntry()
  let removing = Task { try await race.remove(raceBook) }
  try await waitUntil { race.books.isEmpty }; copyGate.release()
  try await removing.value
  do { try await replacement.value; preconditionFailure("deleted book must not be restored by an old copy") } catch {}
  precondition(race.books.isEmpty)
  let raceNames = try fm.contentsOfDirectory(atPath: raceDir.path)
  precondition(!raceNames.contains { $0.hasPrefix("sync-") || $0.hasPrefix(".copy-") })
  // 真实下载 Store 的手动 EPUB 更新：保留译源/模式、同内容不替换、失败不损坏旧文件。
  let updateDir = root.appendingPathComponent("epub-update")
  try fm.createDirectory(at: updateDir, withIntermediateDirectories: true)
  let novel = SyntheticBookFactory.remote("one", title: "Update")
  // 首次下载在确认前不发布记录，跳过清理暂存，修复副本沿用原书身份和下载配置。
  let intakeDir = root.appendingPathComponent("epub-intake")
  let intake = WebNovelDownloadStore(api: UpdatingAPI(), directory: intakeDir)
  var staging: URL?
  let skipped = await intake.download(novel, mode: .bilingual, translationSource: .sakura) { file in
   staging = file.deletingLastPathComponent()
   precondition(intake.books.isEmpty && fm.fileExists(atPath: file.path))
   return nil
  }
  precondition(!skipped && intake.books.isEmpty && intake.errors[novel.id] == nil)
  precondition(staging.map { !fm.fileExists(atPath: $0.path) } == true)
  // 索引尚未落盘时，原路径可能已经被另一份文件接管。失败不能按路径误删。
  for replace in [false, true] {
   let dir = root.appendingPathComponent("intake-failure-\(replace)")
   let writer = FailingFileWriter(failWrites: [1], pauseOnWrite: 1)
   let store = WebNovelDownloadStore(api: UpdatingAPI(), directory: dir, indexWriter: writer.makeWriter())
   let task = Task { await store.download(novel, mode: .bilingual, translationSource: .sakura) { $0 } }
   try await writer.gate.waitForEntry()
   let replacement = Data("another transaction".utf8)
   let installed: URL
   do {
    defer { writer.gate.release() }
    let files = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
    precondition(files.count == 1)
    installed = files[0]
    if replace { try replacement.write(to: installed, options: .atomic) }
   }
   let success = await task.value
   precondition(!success && store.books.isEmpty && store.progress.isEmpty)
   if replace {
    let retained = try? Data(contentsOf: installed)
    precondition(retained == replacement, "rollback removed another transaction's file")
   } else {
    precondition(!fm.fileExists(atPath: installed.path))
   }
  }
  let repairedBytes = Data("repaired EPUB".utf8)
  let accepted = await intake.download(novel, mode: .bilingual, translationSource: .sakura) { file in
   staging = file.deletingLastPathComponent()
   let repaired = file.deletingLastPathComponent().appendingPathComponent("repaired.epub")
   try repairedBytes.write(to: repaired)
   return repaired
  }
  precondition(accepted && intake.books.count == 1)
  let acceptedBook = intake.books[0]
  precondition(acceptedBook.id == novel.id && acceptedBook.downloadMode == .bilingual && acceptedBook.translationSource == .sakura)
  let acceptedBytes = try Data(contentsOf: intake.fileURL(for: acceptedBook))
  precondition(acceptedBytes == repairedBytes && !acceptedBook.fileFilename.hasPrefix("repaired"))
  precondition(staging.map { !fm.fileExists(atPath: $0.path) } == true)

  // 重新下载期间删除原书，迟到的确认不能把书目写回。
  let stale = await intake.download(novel, mode: .bilingual, translationSource: .sakura) { file in
   try await intake.remove(acceptedBook)
   return file
  }
  let reopened = WebNovelDownloadStore(api: UpdatingAPI(), directory: intakeDir)
  try await reopened.loadIfNeeded()
  let remaining = try fm.contentsOfDirectory(atPath: intakeDir.path)
  precondition(!stale && intake.books.isEmpty && reopened.books.isEmpty && remaining == ["library.json"])

  let updateBook = DownloadedWebNovel(novel: novel, fileFilename: "old.epub", downloadedAt: Date(timeIntervalSince1970: 1),
                                    translationSource: .sakura, downloadMode: .bilingual, fileFormat: .epub)
  let oldBytes = Data("old EPUB".utf8)
  try await checkGeneratedUpdate(root, novel: novel)
  try await checkInstalledUpdate(root, updateBook, oldBytes)
  try oldBytes.write(to: updateDir.appendingPathComponent(updateBook.fileFilename))
  try JSONEncoder().encode([updateBook]).write(to: updateDir.appendingPathComponent("library.json"))
  let updateAPI = UpdatingAPI()
  let updating = WebNovelDownloadStore(api: updateAPI, directory: updateDir)
  try await updating.loadIfNeeded()
  // A 暂停在下载中，B 以相同文件名完成首次下载，随后取消 A。
  do {
   let other = SyntheticBookFactory.remote("two", title: novel.title)
   let held = await updateAPI.blockNextDownload()
   let waiting = Task { try await updating.updateEPUB(updateBook) }
   try await held.waitForRequest()
   let done = await updating.download(other, mode: .bilingual, translationSource: .sakura) { $0 }
   precondition(done)
   let saved = updating.books.first { $0.id == other.id }!
   let target = updating.fileURL(for: saved)
   let before = try Data(contentsOf: target)
   waiting.cancel()
   do { _ = try await waiting.value; preconditionFailure("update must cancel") } catch is CancellationError {}
   let reopened = WebNovelDownloadStore(api: updateAPI, directory: updateDir)
   try await reopened.loadIfNeeded()
   let after = try Data(contentsOf: target)
   let original = try Data(contentsOf: updating.fileURL(for: updateBook))
   precondition(before == after && original == oldBytes && reopened.books == [saved, updateBook])
   try await updating.remove(saved)
  }
  let updated = try await updating.updateEPUB(updateBook)
  precondition(updated && updating.books.count == 1 && updating.books[0].id == updateBook.id)
  precondition(updating.books[0].downloadedAt > updateBook.downloadedAt)
  let mode = await updateAPI.receivedMode, translator = await updateAPI.receivedSource
  precondition(mode == .bilingual && translator == .sakura)
  let updatedRecord = updating.books[0], updatedURL = updating.fileURL(for: updating.books[0])
  precondition(!fm.fileExists(atPath: updateDir.appendingPathComponent("old.epub").path))
  let filesBeforeIdentical = try fm.contentsOfDirectory(atPath: updateDir.path).sorted()
  let identical = try await updating.updateEPUB(updatedRecord)
  let filesAfterIdentical = try fm.contentsOfDirectory(atPath: updateDir.path).sorted()
  precondition(!identical && updating.books == [updatedRecord] && filesBeforeIdentical == filesAfterIdentical)
  await updateAPI.configure(fails: true)
  do { _ = try await updating.updateEPUB(updatedRecord); preconditionFailure("download must fail") } catch {}
  precondition(updating.books == [updatedRecord] && fm.fileExists(atPath: updatedURL.path))
  let failUpdate = FailingFileWriter(failWrites: [1])
  let updateWriterFailure = WebNovelDownloadStore(api: FakeAPI(), directory: updateDir,
      indexWriter: failUpdate.makeWriter())
  try await updateWriterFailure.loadIfNeeded()
  do { _ = try await updateWriterFailure.updateEPUB(updatedRecord); preconditionFailure("commit must fail") } catch {}
  precondition(updateWriterFailure.books == [updatedRecord] && fm.fileExists(atPath: updatedURL.path))
  do {
  // 缺失历史配置时在任何下载请求之前拒绝；明确选择且同内容时保存配置，不改原文件时间。
  let legacyDir = root.appendingPathComponent("legacy-update-options")
  try fm.createDirectory(at: legacyDir, withIntermediateDirectories: true)
  let legacy = DownloadedWebNovel(novel: novel, fileFilename: "legacy.epub", downloadedAt: Date(timeIntervalSince1970: 3), translationSource: .sakura, downloadMode: nil, fileFormat: .epub)
  try oldBytes.write(to: legacyDir.appendingPathComponent("legacy.epub"))
  try JSONEncoder().encode([legacy]).write(to: legacyDir.appendingPathComponent("library.json"))
  let legacyAPI = UpdatingAPI(); await legacyAPI.configure(data: oldBytes)
  let legacyStore = WebNovelDownloadStore(api: legacyAPI, directory: legacyDir)
  try await legacyStore.loadIfNeeded()
  do { _ = try await legacyStore.updateEPUB(legacy); preconditionFailure("must require configuration") }
  catch WebNovelEPUBUpdateError.configurationRequired {}
  let enteredWithoutOptions = await legacyAPI.entered; precondition(!enteredWithoutOptions)
  do { _ = try await legacyStore.updateEPUB(legacy, configuration: .init(mode: .translated, translationSource: nil)); preconditionFailure("must require translator") }
  catch WebNovelEPUBUpdateError.configurationRequired {}
  let enteredInvalid = await legacyAPI.entered; precondition(!enteredInvalid)
  let sameLegacy = try await legacyStore.updateEPUB(legacy, configuration: .init(mode: .bilingual, translationSource: .gpt))
  precondition(!sameLegacy && legacyStore.books[0].downloadMode == .bilingual && legacyStore.books[0].translationSource == .gpt)
  precondition(legacyStore.books[0].fileFilename == legacy.fileFilename && legacyStore.books[0].downloadedAt == legacy.downloadedAt)
  let legacyReloaded = WebNovelDownloadStore(api: legacyAPI, directory: legacyDir); try await legacyReloaded.loadIfNeeded()
  precondition(legacyReloaded.books[0].epubUpdateConfiguration == .init(mode: .bilingual, translationSource: .gpt))
  _ = try await legacyReloaded.updateEPUB(legacyReloaded.books[0])
  let autoMode = await legacyAPI.receivedMode, autoSource = await legacyAPI.receivedSource
  precondition(autoMode == .bilingual && autoSource == .gpt)
  let beforeFailedChoice = legacyReloaded.books[0]
  await legacyAPI.configure(fails: true)
  do { _ = try await legacyReloaded.updateEPUB(beforeFailedChoice, configuration: .init(mode: .original, translationSource: .sakura)); preconditionFailure("download must fail") } catch {}
  precondition(legacyReloaded.books == [beforeFailedChoice])
  await legacyAPI.configure(data: Data("changed EPUB".utf8))
  _ = try await legacyReloaded.updateEPUB(beforeFailedChoice, configuration: .init(mode: .original, translationSource: .sakura))
  let originalSource = await legacyAPI.receivedSource, originalMode = await legacyAPI.receivedMode
  precondition(originalMode == .original && originalSource == nil)
  precondition(legacyReloaded.books[0].downloadMode == .original && legacyReloaded.books[0].translationSource == nil)
  }
  // 验证失败、取消和下载期间删除，均不能覆盖或复活旧记录。
  let validationFailure = WebNovelDownloadStore(api: FakeAPI(), directory: updateDir,
      prepareEPUBUpdate: { _, _, _ in throw CocoaError(.fileReadCorruptFile) })
  try await validationFailure.loadIfNeeded()
  do { _ = try await validationFailure.updateEPUB(updatedRecord); preconditionFailure("validation must fail") } catch {}
  precondition(validationFailure.books == [updatedRecord] && fm.fileExists(atPath: updatedURL.path))
  let cancelAPI = UpdatingAPI()
  let held = await cancelAPI.blockNextDownload()
  let cancelledUpdate = WebNovelDownloadStore(api: cancelAPI, directory: updateDir)
  try await cancelledUpdate.loadIfNeeded()
  let cancelTask = Task { try await cancelledUpdate.updateEPUB(updatedRecord) }
  try await held.waitForRequest()
  cancelTask.cancel()
  do { _ = try await cancelTask.value; preconditionFailure("cancel must fail") } catch is CancellationError {}
  precondition(cancelledUpdate.books == [updatedRecord] && fm.fileExists(atPath: updatedURL.path))
  let deletionAPI = UpdatingAPI(); await deletionAPI.configure(data: Data("newest EPUB".utf8))
  var deleting: WebNovelDownloadStore!
  deleting = WebNovelDownloadStore(api: deletionAPI, directory: updateDir,
      prepareEPUBUpdate: { _, _, _ in try await deleting.remove(updatedRecord) })
  try await deleting.loadIfNeeded()
  do { _ = try await deleting.updateEPUB(updatedRecord); preconditionFailure("must not resurrect deleted record") }
  catch WebNovelEPUBUpdateError.changed {}
  precondition(deleting.books.isEmpty)
  let remainingUpdateFiles = try fm.contentsOfDirectory(atPath: updateDir.path)
  precondition(remainingUpdateFiles == ["library.json"])
  // 云端取回使用同一真实 Store 替换事务，保留远端版本时间并调用状态承接钩子。
  let cloudDir = root.appendingPathComponent("cloud-epub-update")
  try fm.createDirectory(at: cloudDir, withIntermediateDirectories: true)
  try oldBytes.write(to: cloudDir.appendingPathComponent(updateBook.fileFilename))
  try JSONEncoder().encode([updateBook]).write(to: cloudDir.appendingPathComponent("library.json"))
  let cloudRecord = DownloadedWebNovel(novel: novel, fileFilename: "cloud.epub", downloadedAt: Date(timeIntervalSince1970: 2),
                                    translationSource: .sakura, downloadMode: .bilingual, fileFormat: .epub)
  let cloudFile = root.appendingPathComponent("cloud-source.epub"), cloudBytes = Data("exact WebDAV bytes".utf8)
  try cloudBytes.write(to: cloudFile)
  // 移出再移回会复用业务 ID。迟到的同步替换只能清理它自己的候选文件。
  do {
   let dir = root.appendingPathComponent("round-trip")
   try fm.createDirectory(at: dir, withIntermediateDirectories: true)
   try oldBytes.write(to: dir.appendingPathComponent(updateBook.fileFilename))
   try JSONEncoder().encode([updateBook]).write(to: dir.appendingPathComponent("library.json"))
   let local = WenkuLocalLibraryStore(directory: root.appendingPathComponent("round-trip-local"))
   let state = LibraryStateStore()
   var web: WebNovelDownloadStore!
   defer { web = nil }
   web = WebNovelDownloadStore(api: FakeAPI(), directory: dir, prepareEPUBUpdate: { original, _, _ in
    try await LibraryMover.moveToWenku(original, web: web, wenku: local, state: state)
    try await LibraryMover.moveToNetwork(local.books[0], web: web, wenku: local, state: state)
   })
   try await web.loadIfNeeded()
   do {
    try await web.replaceFromSync(cloudRecord, files: [cloudRecord.fileFilename: cloudFile])
    preconditionFailure("stale replacement overwrote reimport")
   } catch let error as CocoaError { precondition(error.code == .fileWriteUnknown) }
   let reopened = WebNovelDownloadStore(api: FakeAPI(), directory: dir)
   try await reopened.loadIfNeeded()
   precondition(local.books.isEmpty && reopened.books == web.books && reopened.books.count == 1)
   let returned = reopened.books[0]
   precondition(returned.id == updateBook.id && returned.fileFilename != updateBook.fileFilename)
   let bytes = try Data(contentsOf: reopened.fileURL(for: returned))
   let files = try fm.contentsOfDirectory(atPath: dir.path)
   precondition(bytes == oldBytes && Set(files) == ["library.json", returned.fileFilename])
  }
  var preparedCloud = false
  let cloudStore = WebNovelDownloadStore(api: FakeAPI(), directory: cloudDir, prepareEPUBUpdate: { originalRecord, oldURL, newURL in
   precondition(originalRecord == updateBook)
   let oldData = try Data(contentsOf: oldURL); precondition(oldData == oldBytes)
   let newData = try Data(contentsOf: newURL); precondition(newData == cloudBytes)
   preparedCloud = true
  })
  try await cloudStore.replaceFromSync(cloudRecord, files: [cloudRecord.fileFilename: cloudFile])
  let keptCloud = cloudStore.books[0], keptCloudURL = cloudStore.fileURL(for: cloudStore.books[0])
  precondition(preparedCloud && keptCloud.downloadedAt == cloudRecord.downloadedAt && keptCloud.downloadMode == .bilingual)
  let keptBytes = try Data(contentsOf: keptCloudURL); precondition(keptBytes == cloudBytes)
  do { try await cloudStore.replaceFromSync(updateBook, files: [updateBook.fileFilename: cloudFile]); preconditionFailure("older remote must fail") } catch {}
  let cloudValidation = WebNovelDownloadStore(api: FakeAPI(), directory: cloudDir, prepareEPUBUpdate: { _, _, _ in throw CocoaError(.fileReadCorruptFile) })
  try await cloudValidation.loadIfNeeded()
  do { try await cloudValidation.replaceFromSync(cloudRecord, files: [cloudRecord.fileFilename: cloudFile]); preconditionFailure("invalid replacement must fail") } catch {}
  precondition(cloudValidation.books == [keptCloud] && fm.fileExists(atPath: keptCloudURL.path))
  let cloudFaults = FailingFileWriter(failWrites: [1])
  let cloudCommit = WebNovelDownloadStore(api: FakeAPI(), directory: cloudDir, indexWriter: cloudFaults.makeWriter())
  try await cloudCommit.loadIfNeeded()
  do { try await cloudCommit.replaceFromSync(cloudRecord, files: [cloudRecord.fileFilename: cloudFile]); preconditionFailure("cloud commit must fail") } catch {}
  precondition(cloudCommit.books == [keptCloud] && fm.fileExists(atPath: keptCloudURL.path))
  var cloudDeleting: WebNovelDownloadStore!
  cloudDeleting = WebNovelDownloadStore(api: FakeAPI(), directory: cloudDir, prepareEPUBUpdate: { _, _, _ in try await cloudDeleting.remove(keptCloud) })
  try await cloudDeleting.loadIfNeeded()
  do { try await cloudDeleting.replaceFromSync(cloudRecord, files: [cloudRecord.fileFilename: cloudFile]); preconditionFailure("cloud replacement must not resurrect") } catch {}
  precondition(cloudDeleting.books.isEmpty)
  let remainingCloud = try fm.contentsOfDirectory(atPath: cloudDir.path); precondition(remainingCloud == ["library.json"])
  print("Cloud EPUB replacement passed: exact bytes, remote timestamp, state hook, stale record, validation/commit failures, deletion race")
  print("Manual EPUB updates passed: mode/source, identical content, network/validation/commit failure, cancellation and delete race")
  print("Library transactions passed: legacy load, corrupt-index recovery, failed edit/delete, stale/equal/wrong-version synced metadata, newer remote metadata persistence, move rollback and rollback failure, in-flight commit, cancellation and copy/delete race")
 }
 @MainActor static func responsiveness(_ root: URL, synchronous: Bool) async throws -> [String: Double] {
  var maxGap = 0.0
  let ticker = Task { @MainActor in
   var last = ProcessInfo.processInfo.systemUptime
   while !Task.isCancelled {
    do { try await Task.sleep(nanoseconds: 1_000_000) } catch { break }
    let now = ProcessInfo.processInfo.systemUptime
    maxGap = max(maxGap, (now-last)*1000); last = now
   }
  }
  let writer = LocalLibraryIndexWriter { data, url in
   Thread.sleep(forTimeInterval: 0.08)
   try data.write(to: url, options: .atomic)
  }
  try await Task.sleep(nanoseconds: 10_000_000)
  let start = ProcessInfo.processInfo.systemUptime
  let url = root.appendingPathComponent("responsiveness-\(synchronous).json")
  if synchronous { try writer.writeSync(["sample"], to: url) }
  else { try await writer.write(["sample"], to: url) }
  let elapsed = (ProcessInfo.processInfo.systemUptime-start)*1000
  try await Task.sleep(nanoseconds: 10_000_000)
  ticker.cancel(); await ticker.value
  return ["operation_ms": elapsed, "max_main_actor_gap_ms": maxGap]
 }
 @MainActor static func benchmark(_ root: URL) async throws {
  var results: [[String: Any]] = []
  for count in [0, 300, 3000] {
   var load: [Double] = []; var edit: [Double] = []
   var baselineLoad: [Double] = []; var baselineEdit: [Double] = []
   for sample in 0..<5 {
    // BASELINE_BENCHMARK
    let directory = root.appendingPathComponent("bench-\(count)-\(sample)")
    _ = try createBook(directory, count: count)
    let store = WenkuLocalLibraryStore(directory: directory)
    let start = ProcessInfo.processInfo.systemUptime; try await store.loadIfNeeded()
    load.append((ProcessInfo.processInfo.systemUptime-start)*1000)
    if let book = store.books.first {
     let start = ProcessInfo.processInfo.systemUptime
     try await store.updateMetadata(id: book.id, title: "Edited", author: nil, description: nil, cover: .keep)
     edit.append((ProcessInfo.processInfo.systemUptime-start)*1000)
    }
   }
   results.append(["books": count, "load_ms": load, "edit_commit_ms": edit,
                   "baseline_load_ms": baselineLoad, "baseline_edit_ms": baselineEdit])
  }
  let file = root.appendingPathComponent("large.txt")
  try Data(repeating: 65, count: 9*1024*1024).write(to: file)
  var copying: [Double] = []
  for sample in 0..<5 {
   let start = ProcessInfo.processInfo.systemUptime
   try await LocalLibraryFileCopier().copy(from: file, to: root.appendingPathComponent("copied-\(sample).txt"))
   copying.append((ProcessInfo.processInfo.systemUptime-start)*1000)
  }
  let blocking = try await responsiveness(root, synchronous: true)
  let background = try await responsiveness(root, synchronous: false)
  let object: [String: Any] = ["scope": "host_microbenchmark", "os": ProcessInfo.processInfo.operatingSystemVersionString,
      "configuration": "swiftc -O; synthetic library, platform image/metadata adapters", "samples": 5, "cache": "warm filesystem cache", "baseline_commit": "BASELINE_COMMIT",
      "library": results, "copy_9_mib_ms": copying,
      "controlled_io_stress": ["injected_delay_ms": 80, "synchronous": blocking, "background": background],
      "limitations": ["not physical iOS device", "filesystem copy may use cloning/caching, not storage throughput", "not EPUB layout or TXT parsing", "does not qualify CPU, battery, peak memory or real server sync"]]
  let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
  print(String(decoding: data, as: UTF8.self))
 }
}
'''
code += r'''
func require(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
 if !condition() { fatalError("Regression failed at generated line \(line): \(message)") }
}
'''
code = code.replace('precondition(', 'require(')
if baseline_commit:
    code = code.replace('// BASELINE_BENCHMARK', r'''
    let baselineDirectory = root.appendingPathComponent("baseline-\(count)-\(sample)")
    _ = try createBook(baselineDirectory, count: count)
    let baselineStart = ProcessInfo.processInfo.systemUptime
    let baseline = BaselineWenkuLocalLibraryStore(benchmarkDirectory: baselineDirectory)
    baselineLoad.append((ProcessInfo.processInfo.systemUptime-baselineStart)*1000)
    if let book = baseline.books.first {
     let start = ProcessInfo.processInfo.systemUptime
     try baseline.updateMetadata(id: book.id, title: "Edited", author: nil, description: nil, cover: .keep)
     baselineEdit.append((ProcessInfo.processInfo.systemUptime-start)*1000)
    }
''').replace('BASELINE_COMMIT', baseline_commit)
else:
    code = code.replace('BASELINE_COMMIT', 'none').replace('var baselineLoad: [Double] = []; var baselineEdit: [Double] = []', 'let baselineLoad: [Double] = []; let baselineEdit: [Double] = []')
# Swift 断言的自动闭包中不能包含会抛错的操作。
code = code.replace('require(!(try fm.contentsOfDirectory(atPath: editDir.path)).contains { $0.hasPrefix("cover-") })',
                    'let editFiles = try fm.contentsOfDirectory(atPath: editDir.path); require(!editFiles.contains { $0.hasPrefix("cover-") })')
with tempfile.TemporaryDirectory(prefix='NoveliaLibraryTransactions-') as temporary:
    work = Path(temporary)
    (work/'Checks.swift').write_text(code)
    subprocess.run(['xcrun','swiftc','-O','-parse-as-library','-module-cache-path',str(work/'cache'),str(work/'Checks.swift'),'-o',str(work/'checks')],check=True)
    result = subprocess.run([str(work/'checks')] + (['--benchmark'] if args.benchmark else []),capture_output=True,text=True)
    if result.returncode:
        diagnostic = Path(tempfile.gettempdir())/'novelia-library-transactions-failed.swift'
        diagnostic.write_text(code)
        print(result.stderr[:6000], file=sys.stderr)
        raise SystemExit(f'Transaction regression failed; generated source: {diagnostic}')
    if args.benchmark:
        report = json.loads(result.stdout)
        report['generated_source_sha256'] = hashlib.sha256(code.encode()).hexdigest()
        report['swift_version'] = subprocess.check_output(['xcrun','swiftc','--version'],text=True).strip()
        result.stdout = json.dumps(report,ensure_ascii=False,indent=2) + '\n'
    if args.output:
        args.output.parent.mkdir(parents=True,exist_ok=True)
        args.output.write_text(result.stdout)
    print(result.stdout, end='')
