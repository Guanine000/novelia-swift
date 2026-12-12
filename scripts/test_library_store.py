#!/usr/bin/env python3
"""用隔离文件测试生产代码的显示与哈希方法；绝不触碰用户书库。"""
from pathlib import Path
import json
import subprocess
import tempfile
root = Path(__file__).resolve().parents[1]
layout = json.loads((root / 'scripts/source_layout.json').read_text())
fixtures = [str(root / layout[name]) for name in ['TestStorage.swift', 'ControlledRequest.swift']]
source = (root / 'iOSApp/Features/Library/LibraryStore.swift').read_text()
display_end = source.index('\n    }', source.index('    private func displayIdentity')) + len('\n    }')
display = source[source.index('    func displayBooks'):display_end] + '\n'
identity = source[source.index('    nonisolated private static func identity'):source.index('    private func hash(for')]
refresh = source[source.index('    func refreshHashes'):source.index('    // MARK: 排序设置')]
forget = source[source.index('    func forget(keys:'):source.index('    /// WebDAV 合并后的系列状态。')]
fixture = 'import Foundation\n'
fixture += r'''
struct LibraryBook { let key: String; let fileURL: URL; var categoryTitle = "文库"; let positionPrefix = "epub:"; var importedAt = Date.distantPast; var cloudFileHash: String? = nil; var isCloudOnly: Bool { cloudFileHash != nil } }
enum FileContentHash {
 static let lock = NSLock(); static var count = 0
 private static var pending: ControlledFileOperation?
 static func blockNextHash() -> ControlledFileOperation {
  let gate = ControlledFileOperation()
  lock.withLock { pending = gate }
  return gate
 }
 static func sha256(_ url: URL) throws -> String {
  precondition(!Thread.isMainThread, "hash must run off main thread")
  let gate = lock.withLock {
   count += 1
   defer { pending = nil }
   return pending
  }
  gate?.hold()
  return String(decoding: try Data(contentsOf: url), as: UTF8.self)
 }
 static var calls: Int { lock.lock(); defer { lock.unlock() }; return count }
}
@MainActor final class HashStore {
 var series = LibrarySeriesState()
 var readingStatuses = LibraryBookStatusState()
 var hashRefreshGeneration = 0
 var hashes: [String: String] = [:]
 var publications = 0
 var hashByBook: [String: String] = [:] { didSet { publications += 1 } }
 let defaults: UserDefaults
 init(defaults: UserDefaults) { self.defaults = defaults }
 enum Key { static let hashes = "hashes" }
 var lastOpened: [String: Date] = [:]; var lastOpenedWrites = 0
 var prunes: [Set<String>] = []
 func pruneOrphanedState(books: [LibraryBook], keepingHashes: Set<String>) { prunes.append(keepingHashes) }
 func save(_ state: LibrarySeriesState) { series = state }
 func save(_ statuses: LibraryBookStatusState) { readingStatuses = statuses }
 func persistLastOpened() { lastOpenedWrites += 1 }
'''
fixture += display + identity + refresh + forget + '\n}\n'
organizer = (root / 'Sources/NoveliaIOSCore/Features/Library/LibraryOrganizer.swift').read_text()
fixture += organizer[:organizer.index('// MARK: - 书架更新检查聚合模型')]
fixture += r'''
@main struct Checks {
 @MainActor static func main() async throws {
  let library = try TemporaryLibrary()
  defer { library.cleanUp() }
  let directory = library.directory
  let preferences = IsolatedDefaults()
  defer { preferences.cleanUp() }
  let targets = try (0..<30).map { index in
   let url = directory.appendingPathComponent("hash-\(index).txt")
   try Data("content-\(index)".utf8).write(to: url)
   return LibraryBook(key: "book-\(index)", fileURL: url)
  }
  let loading = HashStore(defaults: preferences.make())
  loading.hashByBook = ["retained": "hash"]
  let publications = loading.publications
  await loading.refreshHashes(for: targets, librariesReady: false)
  precondition(loading.prunes.isEmpty && loading.hashByBook == ["retained": "hash"] && loading.publications == publications,
               "an incomplete library must not clear hash cache or orphaned reading state")
  let hashes = HashStore(defaults: preferences.make())
  await hashes.refreshHashes(for: targets)
  precondition(hashes.hashByBook.count == 30 && hashes.publications == 1, "one batch publication")
  precondition(hashes.prunes.count == 1 && hashes.prunes[0].count == 30, "cleanup runs with every local hash")
  let unreadable = LibraryBook(key: "missing", fileURL: directory.appendingPathComponent("missing.txt"))
  let partial = HashStore(defaults: preferences.make())
  await partial.refreshHashes(for: targets + [unreadable])
  precondition(partial.prunes.isEmpty, "no cleanup while a local book has no hash")
  var cloudOnly = LibraryBook(key: "cloud", fileURL: directory.appendingPathComponent("cloud.txt")); cloudOnly.cloudFileHash = "cloud-hash"
  let withCloud = HashStore(defaults: preferences.make())
  await withCloud.refreshHashes(for: [targets[0], cloudOnly])
  precondition(withCloud.prunes.first?.contains("cloud-hash") == true, "cloud books keep their positions")
  let calls = FileContentHash.calls
  await hashes.refreshHashes(for: targets)
  precondition(FileContentHash.calls == calls && hashes.publications == 1, "cached batch does no hash or publish")
  let displayStore = HashStore(defaults: preferences.make())
  let duplicate = LibraryBook(key: "different-id", fileURL: targets[0].fileURL)
  await displayStore.refreshHashes(for: targets + [duplicate])
  precondition(displayStore.displayBooks(from: targets + [duplicate]).count == 30, "identical content in same category appears once")
  let selected = displayStore.displayBooks(from: targets + [duplicate]).first { $0.key == targets[0].key }!
  let onlyOneRemoved = (targets + [duplicate]).filter { $0.key != selected.key }
  precondition(displayStore.displayBooks(from: onlyOneRemoved).count == 30, "reproduces hidden duplicate replacing the deleted row")
  let deleteGroup = displayStore.booksForDeletion([selected], from: targets + [duplicate])
  precondition(Set(deleteGroup.map(\.key)) == [targets[0].key, duplicate.key])
  let removedKeys = Set(deleteGroup.map(\.key))
  precondition(displayStore.displayBooks(from: (targets + [duplicate]).filter { !removedKeys.contains($0.key) }).count == 29,
               "deleting a displayed book removes its hidden identical copies")
  let noHash = HashStore(defaults: preferences.make())
  precondition(noHash.booksForDeletion([targets[0]], from: targets + [duplicate]).count == 1,
               "unknown content never broadens deletion")
  var cloudDuplicate = LibraryBook(key: "cloud-duplicate", fileURL: targets[0].fileURL)
  cloudDuplicate.cloudFileHash = displayStore.hashByBook[targets[0].key]
  precondition(Set(displayStore.booksForDeletion([selected], from: targets + [cloudDuplicate]).map(\.key)) == [selected.key, cloudDuplicate.key],
               "the same displayed group includes hidden cloud copies for cloud deletion")
  var differentCategory = duplicate; differentCategory.categoryTitle = "网络小说"
  precondition(displayStore.displayBooks(from: targets + [differentCategory]).count == 31, "same bytes across categories remain distinct")
  precondition(displayStore.booksForDeletion([targets[0]], from: targets + [differentCategory]).count == 1)
  let series = displayStore.series.createSeries(named: "Different series")
  displayStore.series.assign(book: duplicate.key, to: series.id)
  precondition(displayStore.displayBooks(from: targets + [duplicate]).count == 31, "different series remain distinct")
  precondition(displayStore.booksForDeletion([targets[0]], from: targets + [duplicate]).count == 1)
  let cancelledStore = HashStore(defaults: preferences.make())
  let hashing = FileContentHash.blockNextHash()
  let old = Task { await cancelledStore.refreshHashes(for: targets) }
  try await hashing.waitForEntry()
  old.cancel()
  hashing.release()
  await cancelledStore.refreshHashes(for: [targets[29]])
  await old.value
  precondition(cancelledStore.hashByBook.count == 1 && cancelledStore.hashByBook[targets[29].key] != nil)
  precondition(cancelledStore.publications == 1, "cancelled batch cannot overwrite latest library")
  await cancelledStore.refreshHashes(for: [])
  precondition(cancelledStore.hashByBook.isEmpty && cancelledStore.hashes.isEmpty, "empty library clears stale hashes")
  let forgetting = HashStore(defaults: preferences.make())
  let kept = forgetting.series.createSeries(named: "Kept")
  forgetting.series.assign(book: "wenku:gone", to: kept.id)
  forgetting.series.assign(book: "wenku:stay", to: kept.id)
  forgetting.lastOpened = ["wenku:gone": Date(), "wenku:stay": Date()]
  forgetting.forget(keys: ["wenku:gone", "wenku:never-seen"])
  precondition(forgetting.series.seriesID(forBook: "wenku:gone") == nil && forgetting.series.seriesID(forBook: "wenku:stay") == kept.id)
  precondition(forgetting.series.memberships["wenku:gone"] != nil, "removal is recorded so sync propagates it")
  precondition(forgetting.series.memberships["wenku:never-seen"] == nil, "unknown books add no records")
  precondition(Set(forgetting.lastOpened.keys) == ["wenku:stay"] && forgetting.lastOpenedWrites == 1)
  forgetting.forget(keys: ["wenku:gone"])
  precondition(forgetting.lastOpenedWrites == 1, "nothing to forget writes nothing")
  print("Library display grouping, forget-after-delete and background hash/cache/cancellation regressions passed")
 }
}
'''
with tempfile.TemporaryDirectory(prefix='NoveliaLibraryStoreRegression-') as temporary:
 path = Path(temporary)
 (path / 'Checks.swift').write_text(fixture)
 subprocess.run(['swiftc', '-parse-as-library', *fixtures, '-module-cache-path', str(path/'cache'), str(path/'Checks.swift'), '-o', str(path/'checks')], check=True)
 subprocess.run([str(path/'checks')], check=True)
