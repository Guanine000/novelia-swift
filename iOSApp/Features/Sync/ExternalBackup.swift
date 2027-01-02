// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// 归档只允许显式列出的数据。服务密码和密钥不得放进可回溯的 ZIP。
enum BackupPart: String, Codable, CaseIterable, Identifiable, Sendable {
    case books, series, statuses, maps, chapters, positions, bookmarks, notes, trash, statistics
    case backgrounds, fonts, characters, toolbar, rules, tags, preferences
    var id: String { rawValue }
    var title: String {
        switch self {
        case .books: "书籍文件与封面"
        case .series: "系列与归属"
        case .statuses: "书籍阅读状态"
        case .maps: "网络小说章节映射"
        case .chapters: "TXT 手工分章"
        case .positions: "阅读进度"
        case .bookmarks: "书签"
        case .notes: "摘录、笔记与标签"
        case .trash: "笔记回收站"
        case .statistics: "阅读统计"
        case .backgrounds: "阅读背景与图片"
        case .fonts: "导入字体"
        case .characters: "人物卡与角色图片"
        case .preferences: "应用、排版与标记偏好"
        case .toolbar: "阅读工具栏"
        case .rules: "单书文字处理"
        case .tags: "标签屏蔽"
        }
    }
    static let sections: [(String, [Self])] = [
        ("书库与书籍", [.books, .series, .statuses, .maps, .chapters]),
        ("阅读数据", [.positions, .bookmarks, .notes, .trash, .statistics]),
        ("个性化资源", [.backgrounds, .fonts, .characters]),
        ("阅读配置", [.toolbar, .preferences, .rules, .tags])
    ]
    static let full = Set(allCases)
    static let legacy = full.subtracting([.toolbar, .preferences])
    static let light = full.subtracting([.books, .fonts, .backgrounds, .characters])
    static let config: Set<Self> = [.toolbar, .preferences, .rules, .tags]
    static let presets = [full, light, config]
    static let labels = ["完整", "轻量", "仅配置", "自定义"]
    static func name(_ value: Set<Self>) -> String { labels[presets.firstIndex(of: value) ?? 3] }
    static func valid(_ value: Set<Self>) -> Bool {
        !value.isEmpty && (!value.contains(.trash) || value.contains(.notes))
    }
    static func toggle(_ part: Self, in value: inout Set<Self>) {
        if value.remove(part) == nil {
            value.insert(part)
            if part == .trash { value.insert(.notes) }
        } else if part == .notes { value.remove(.trash) }
    }
}

enum BackupRetention: Int, CaseIterable, Identifiable {
    case latest = 0, previous = 1, week = 7, fortnight = 14, month = 30
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .latest: "仅最新一份"
        case .previous: "最新与上一日"
        default: "最近 \(rawValue) 天"
        }
    }

    /// 每个自然日只保留最后一次成功写入。上一日没有备份时，保留最近一个有记录的更早日期。
    func kept(_ dates: [Date], calendar: Calendar = .current) -> Set<Date> {
        guard let newest = dates.max() else { return [] }
        var result: Set<Date> = [newest]
        guard self != .latest else { return result }
        let today = calendar.startOfDay(for: newest)
        var seen: Set<Date> = [today]
        for date in dates.sorted(by: >) {
            let day = calendar.startOfDay(for: date)
            guard seen.insert(day).inserted else { continue }
            if self == .previous { result.insert(date); break }
            if let age = calendar.dateComponents([.day], from: day, to: today).day, age < rawValue {
                result.insert(date)
            }
        }
        return result
    }
}

struct ExternalBackupFile: Identifiable, Sendable {
    let name: String
    let date: Date
    let bytes: Int64
    var id: String { name }
}

private enum FolderIssue: LocalizedError {
    case sandbox, access, verification
    var errorDescription: String? {
        switch self {
        case .sandbox: "应用目录会随删除一起移除。请选择 iCloud 云盘或其他独立文件夹。"
        case .access: "无法访问备份目录，请重新选择并授权。"
        case .verification: "写入后的文件校验失败，已保留之前的备份。"
        }
    }
}

/// 文件提供器可能需要下载占位文件。协调访问和大文件校验放在主线程之外，授权覆盖整个操作。
enum BackupDirectory {
    static let prefix = "Novelia-"
    static func authorize(_ folder: URL) throws -> (Data, String) {
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        let path = folder.resolvingSymlinksInPath().path
        guard path != home, !path.hasPrefix(home + "/") else { throw FolderIssue.sandbox }
        let data = try folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        // 文件提供器根目录可能只返回内部存储名，不能将它误报为已上传的云盘。
        let name = (try? folder.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? folder.lastPathComponent
        return (data, name == "File Provider Storage" ? "已授权的文件夹" : name)
    }

    static func access<T>(_ data: Data, write: Bool = false, _ work: (URL) throws -> T) throws -> T {
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale, url.startAccessingSecurityScopedResource() else { throw FolderIssue.access }
        defer { url.stopAccessingSecurityScopedResource() }
        let coordinator = NSFileCoordinator()
        var error: NSError?
        var result: Result<T, Error>?
        if write {
            coordinator.coordinate(writingItemAt: url, options: .forMerging, error: &error) { folder in
                result = Result { try work(folder) }
            }
        } else {
            coordinator.coordinate(readingItemAt: url, options: [], error: &error) { folder in
                result = Result { try work(folder) }
            }
        }
        if let error { throw error }
        guard let result else { throw FolderIssue.access }
        return try result.get()
    }

    static func list(_ data: Data) throws -> [ExternalBackupFile] {
        try access(data) { folder in
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
            return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
                .compactMap { url -> ExternalBackupFile? in
                    guard url.lastPathComponent.hasPrefix(prefix), url.pathExtension == "zip",
                          let info = try? url.resourceValues(forKeys: keys), info.isRegularFile == true,
                          info.isSymbolicLink != true else { return nil }
                    return ExternalBackupFile(name: url.lastPathComponent, date: info.contentModificationDate ?? .distantPast,
                                              bytes: Int64(info.fileSize ?? 0))
                }.sorted { $0.date > $1.date }
        }
    }

    static func copyForRestore(_ data: Data, file: ExternalBackupFile) throws -> URL {
        try access(data) { folder in
            let source = folder.appendingPathComponent(file.name)
            let info = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true,
                  source.lastPathComponent == file.name else { throw FolderIssue.access }
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
            try FileManager.default.copyItem(at: source, to: copy)
            return copy
        }
    }

    struct Receipt: Codable, Sendable {
        let date: Date
        let digest: String
    }

    /// 只清理本次安装在此目录写入且内容仍匹配的文件。重装、换目录或用户手动放入的副本只读。
    static func save(_ source: URL, data: Data, receipts: [String: Receipt], policy: BackupRetention) throws -> [String: Receipt] {
        let checksum = try FileContentHash.sha256(source)
        return try access(data, write: true) { folder in
            let fm = FileManager.default
            let id = UUID().uuidString
            let name = prefix + id + ".zip"
            let temporary = folder.appendingPathComponent(id + ".partial")
            defer { try? fm.removeItem(at: temporary) }
            try fm.copyItem(at: source, to: temporary)
            guard try FileContentHash.sha256(temporary) == checksum else { throw FolderIssue.verification }
            try fm.moveItem(at: temporary, to: folder.appendingPathComponent(name))
            var next = receipts
            next[name] = Receipt(date: Date(), digest: checksum)
            let keep = policy.kept(next.values.map(\.date))
            for (key, old) in receipts where !keep.contains(old.date) {
                let file = folder.appendingPathComponent(key)
                guard file.lastPathComponent == key, key.hasPrefix(prefix), key.hasSuffix(".zip") else { continue }
                if !fm.fileExists(atPath: file.path) { next[key] = nil; continue }
                guard (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                      (try? FileContentHash.sha256(file)) == old.digest else { continue }
                do { try fm.removeItem(at: file); next[key] = nil } catch { continue }
            }
            return next
        }
    }
}

/// 外部目录页只持有选择和任务进度，书库和阅读状态均来自 App 的同一组实例。
struct ExternalBackupView: View {
    @EnvironmentObject private var sync: SyncDependencies
    @EnvironmentObject private var web: WebNovelDownloadStore
    @EnvironmentObject private var wenku: WenkuLocalLibraryStore
    @EnvironmentObject private var settings: ReaderSettings
    @State private var bookmark: Data?
    @State private var folderName = ""
    @State private var selection = BackupPart.full
    @State private var policy = BackupRetention.previous
    @State private var files: [ExternalBackupFile] = []
    @State private var busy = false
    @State private var status = ""
    @State private var problem = false
    @State private var picker = false
    @State private var showingContents = false
    @State private var restoring: RestorePreview?
    @State private var loaded = false
    @State private var confirmWrite = false
    private let prefix = "externalBackup.v1."
    private var defaults: UserDefaults { settings.defaults }
    private struct RestorePreview: Identifiable {
        let id: URL
        let meta: LocalBackupMetadata
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Image(systemName: "externaldrive.badge.checkmark")
                            .font(.title2).foregroundStyle(NoveliaStyle.brandGreen)
                            .frame(width: 46, height: 46)
                            .background(NoveliaStyle.brandGreen.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(bookmark == nil ? "选择独立文件夹" : folderName).font(.headline).lineLimit(2)
                            if let latest = files.first {
                                Text("最近写入 \(latest.date.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text(bookmark == nil ? "重装后可重新授权此目录" : "此目录暂无可用的 ZIP 备份")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if busy || !status.isEmpty {
                        HStack {
                            if busy { ProgressView() }
                            Text(status).font(.footnote).foregroundStyle(problem ? NoveliaStyle.danger : NoveliaStyle.muted)
                        }
                    }
                    Button {
                        if bookmark == nil { picker = true }
                        else if !files.isEmpty { confirmWrite = true }
                        else { save() }
                    } label: {
                        Label(bookmark == nil ? "选择文件夹" : "立即备份", systemImage: bookmark == nil ? "folder" : "square.and.arrow.up")
                            .font(.body.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("backup-write")
                }.padding(.vertical, 5)
            } footer: {
                Text("手动写入未加密的 ZIP，请选择受信任的独立目录。备份不含登录信息、服务密码或 API 密钥。")
            }
            Section {
                Button { showingContents = true } label: {
                    HStack {
                        Label { Text("备份内容").foregroundColor(.primary) } icon: { Image(systemName: "checklist") }
                        Spacer()
                        Text("\(BackupPart.name(selection)) · \(selection.count) 项").foregroundColor(.secondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                }.accessibilityIdentifier("backup-content")
                Picker(selection: $policy) {
                    ForEach(BackupRetention.allCases) { value in Text(value.title).tag(value) }
                } label: { Label("保留策略", systemImage: "clock.arrow.circlepath") }
                    .pickerStyle(.menu)
                    .onValueChange(of: policy) { _, new in defaults.set(new.rawValue, forKey: prefix + "retention") }
                if bookmark != nil {
                    Button { picker = true } label: { Label("重新选择文件夹", systemImage: "folder") }
                }
            } header: { Text("备份设置") } footer: {
                Text("每个自然日保留最后一份。更改策略在下次成功备份后生效，只清理本次授权后创建且未被修改的副本。")
            }
            Section {
                if let bookmark {
                    NavigationLink {
                        ServiceBackupView(bookmark: bookmark)
                    } label: {
                        Label("服务配置与密钥", systemImage: "lock.shield")
                    }.accessibilityIdentifier("backup-services")
                } else {
                    Button { picker = true } label: { Label("选择文件夹以备份服务配置", systemImage: "lock.shield") }
                }
            } header: { Text("独立加密备份") } footer: {
                Text("WebDAV 与 AI 配置需单独保存。只保留最新加密文件，不进入 ZIP 和历史版本。")
            }
            if bookmark != nil {
                Section {
                    ForEach(files) { file in
                        Button { inspect(file) } label: {
                            HStack {
                                Image(systemName: "doc.zipper")
                                Text(file.date.formatted(date: .abbreviated, time: .shortened))
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file))
                                    .font(.caption).foregroundColor(.secondary)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                        }.accessibilityIdentifier("backup-record")
                    }
                    Button { reload() } label: { Label("刷新目录", systemImage: "arrow.clockwise") }
                } header: { Text("历史版本 · \(files.count)") } footer: {
                    Text("点按版本查看内容并按项恢复。云盘上传状态请在系统“文件”中确认。")
                }
            }
        }
        .navigationTitle("外部文件夹备份")
        .navigationBarTitleDisplayMode(.inline)
        .tint(NoveliaStyle.brandGreen)
        .disabled(busy)
        .navigationBarBackButtonHidden(busy)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let values = defaults.stringArray(forKey: prefix + "parts") {
                let parts = Set(values.compactMap(BackupPart.init(rawValue:)))
                if BackupPart.valid(parts) { selection = parts }
            }
            policy = (defaults.object(forKey: prefix + "retention") as? Int).flatMap(BackupRetention.init(rawValue:)) ?? .previous
            bookmark = defaults.data(forKey: prefix + "bookmark")
            folderName = defaults.string(forKey: prefix + "name") ?? "备份文件夹"
            reload()
        }
        .fileImporter(isPresented: $picker, allowedContentTypes: [.folder]) { result in
            do {
                let folder = try result.get()
                let (data, displayName) = try BackupDirectory.authorize(folder)
                bookmark = data
                folderName = displayName
                defaults.set(data, forKey: prefix + "bookmark")
                defaults.set(folderName, forKey: prefix + "name")
                defaults.removeObject(forKey: prefix + "receipts")
                files = []
                reload()
            } catch { fail(error) }
        }
        .confirmationDialog("保存新的恢复点？", isPresented: $confirmWrite, titleVisibility: .visible) {
            Button("确认备份") { save() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将按“\(policy.title)”清理旧副本。未选中的项目不会写入新版本。")
        }
        .sheet(isPresented: $showingContents) {
            BackupChecklist(available: BackupPart.full, initial: selection, restore: false) { parts in
                selection = parts
                defaults.set(parts.map(\.rawValue), forKey: prefix + "parts")
            }
        }
        .sheet(item: $restoring) { preview in
            let available = preview.meta.selected ?? BackupPart.legacy
            BackupChecklist(available: available, initial: available, restore: true) { parts in
                restore(preview.id, parts)
            }.onDisappear {
                if !busy { try? FileManager.default.removeItem(at: preview.id) }
            }
        }
    }

    private func fail(_ error: Error) {
        problem = true
        status = error.localizedDescription
    }

    private func reload() {
        guard let data = bookmark else { return }
        perform("正在读取目录…") {
            files = try await Task.detached { try BackupDirectory.list(data) }.value
            status = ""
        }
    }

    private func perform(_ stage: String, _ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        problem = false
        status = stage
        Task { @MainActor in
            defer { busy = false }
            do { try await operation() } catch { fail(error) }
        }
    }

    private func save() {
        guard let data = bookmark else { return }
        perform("正在准备备份…") {
            let url = try await LocalLibraryBackupService.exportBackup(
                web: web, wenku: wenku, local: sync.localState, statistics: sync.statistics,
                selected: selection) { status = $0 }
            defer { try? FileManager.default.removeItem(at: url) }
            _ = try await LocalLibraryBackupService.restoreBackup(
                from: url, verifyOnly: true, web: web, wenku: wenku, local: sync.localState,
                statistics: sync.statistics) { status = $0 }
            status = "正在写入并校验副本…"
            let old = defaults.data(forKey: prefix + "receipts").flatMap {
                try? JSONDecoder().decode([String: BackupDirectory.Receipt].self, from: $0)
            } ?? [:]
            let retention = policy
            let updated = try await Task.detached {
                try BackupDirectory.save(url, data: data, receipts: old, policy: retention)
            }.value
            defaults.set(try JSONEncoder().encode(updated), forKey: prefix + "receipts")
            files = try await Task.detached { try BackupDirectory.list(data) }.value
            status = "已写入并校验 · \(selection.count) 项"
        }
    }

    private func inspect(_ file: ExternalBackupFile) {
        guard let data = bookmark else { return }
        perform("正在读取备份清单…") {
            let url = try await Task.detached { try BackupDirectory.copyForRestore(data, file: file) }.value
            do {
                let meta = try await LocalLibraryBackupService.inspect(url)
                status = ""
                restoring = RestorePreview(id: url, meta: meta)
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
        }
    }

    private func restore(_ url: URL, _ parts: Set<BackupPart>) {
        perform("正在校验备份…") {
            defer { try? FileManager.default.removeItem(at: url) }
            _ = try await LocalLibraryBackupService.restoreBackup(
                from: url, selection: parts, web: web, wenku: wenku, local: sync.localState,
                statistics: sync.statistics) { status = $0 }
            status = "恢复完成 · 已处理 \(parts.count) 项"
        }
    }
}

private struct BackupChecklist: View {
    @Environment(\.dismiss) private var dismiss
    let available: Set<BackupPart>
    let restore: Bool
    let finish: (Set<BackupPart>) -> Void
    @State private var draft: Set<BackupPart>
    @State private var custom: Bool
    @State private var confirm = false
    // 弹窗的 accentColor 可能退回系统蓝，沿用阅读工具栏的主题解析方式。
    @AppStorage(SettingsKey.appThemeColor) private var theme = AppThemeColor.novelia.rawValue
    @AppStorage(SettingsKey.appThemeCustomHex) private var customHex = "559775"
    private var tint: Color { AppThemeColor.color(for: theme, customHex: customHex) }

    init(available: Set<BackupPart>, initial: Set<BackupPart>, restore: Bool, finish: @escaping (Set<BackupPart>) -> Void) {
        self.available = available
        self.restore = restore
        self.finish = finish
        _draft = State(initialValue: initial)
        _custom = State(initialValue: !BackupPart.presets.contains(initial))
    }

    private func commit() { finish(draft); dismiss() }

    var body: some View {
        NavigationView {
            Form {
                if !restore {
                    Section {
                        Picker("方案", selection: Binding(get: {
                            custom ? 3 : BackupPart.presets.firstIndex(of: draft) ?? 3
                        }, set: { index in
                            custom = index == 3
                            if !custom { draft = BackupPart.presets[index] }
                        })) {
                            ForEach(0..<4, id: \.self) { index in Text(BackupPart.labels[index]).tag(index) }
                        }.pickerStyle(.segmented)
                    } footer: {
                        Text(draft.contains(.books) ? "包含本机书籍文件。文库与导入书籍的编辑信息随原书保存。" : "不包含书籍文件。恢复后需另行获取原书。")
                    }
                }
                Section {
                    HStack {
                        Text("已选择 \(draft.count) / \(available.count) 项").font(.subheadline)
                        Spacer()
                        Button(draft == available ? "全不选" : "全选") {
                            custom = true
                            draft = draft == available ? [] : available
                        }
                    }
                    ForEach(BackupPart.sections.indices, id: \.self) { index in
                        let section = BackupPart.sections[index]
                        let parts = section.1.filter(available.contains)
                        if !parts.isEmpty {
                            let count = parts.filter(draft.contains).count
                            HStack(spacing: 4) {
                                Button {
                                    custom = true
                                    if count == parts.count { draft.subtract(parts) } else { draft.formUnion(parts) }
                                } label: {
                                    Image(systemName: count == 0 ? "circle" : count == parts.count ? "checkmark.circle.fill" : "minus.circle.fill")
                                        .font(.title3).foregroundStyle(count == 0 ? NoveliaStyle.muted : NoveliaStyle.brandGreen)
                                        .frame(width: 44, height: 44)
                                }.buttonStyle(.borderless).accessibilityLabel("选择" + section.0)
                                NavigationLink {
                                    Form {
                                        Section {
                                            ForEach(parts) { part in
                                                Button {
                                                    custom = true
                                                    BackupPart.toggle(part, in: &draft)
                                                } label: {
                                                    HStack {
                                                        Text(part.title).foregroundColor(.primary)
                                                        Spacer()
                                                        Image(systemName: draft.contains(part) ? "checkmark.circle.fill" : "circle")
                                                    }.frame(minHeight: 30)
                                                }.accessibilityValue(draft.contains(part) ? "已选" : "未选")
                                            }
                                        } footer: {
                                            if parts.contains(.trash) { Text("回收站需要笔记删除记录。选择回收站会同时选择摘录与笔记。") }
                                        }
                                    }.navigationTitle(section.0).navigationBarTitleDisplayMode(.inline)
                                } label: {
                                    HStack {
                                        Text(section.0)
                                        Spacer()
                                        Text("\(count)/\(parts.count)").foregroundStyle(.secondary)
                                    }
                                }.accessibilityIdentifier("backup-category-\(index)")
                            }
                        }
                    }
                } footer: {
                    Text(restore ? "仅合并勾选项。同 ID 书籍保留本机文件，工具栏和偏好按备份替换。笔记按删除与恢复顺序合并。" : "点圆圈选择整组，点分类查看单项。此备份不含登录信息和服务密钥。")
                }
            }
            .navigationTitle(restore ? "选择恢复内容" : "备份内容")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(restore ? "恢复" : "完成") {
                        if restore { confirm = true } else { commit() }
                    }.disabled(!BackupPart.valid(draft))
                }
            }
            .confirmationDialog("确认恢复所选 \(draft.count) 项？", isPresented: $confirm, titleVisibility: .visible) {
                Button("确认恢复") { commit() }
                Button("取消", role: .cancel) {}
            }
        }.navigationViewStyle(.stack).tint(tint)
    }
}
