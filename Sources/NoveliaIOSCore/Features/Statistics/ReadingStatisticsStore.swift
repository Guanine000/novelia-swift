// SPDX-License-Identifier: GPL-3.0-only
import Combine
import Foundation
import Security

/// LocalAppServices 持有的统计存储，实现计时事件和同步快照接口；界面观察同一实例。
/// 保留设备身份及既有合并规则，关闭记录时结束计时但不删除历史。
/// 本机累计与同步缓存保存在 `ReadingStatisticsFiles` 的文件中（旧版在偏好里，首次启动时迁移）；
/// 开关、设备 ID 与名称等小数据仍在偏好中。
@MainActor
final class ReadingStatisticsStore: ObservableObject, ReadingTimeRecording, ReadingStatisticsSyncing {
    /// 旧版保存本机累计与同步缓存的偏好键；只用于迁移和降级后再升级时的合并。
    private static let legacyLocalKey = "reading.statistics.v1"
    private static let legacySyncKey = "reading.statistics.devices.v1"
    private static let deviceKey = "reading.statistics.deviceID"
    private static let enabledKey = "reading.statistics.enabled"
    private static let everEnabledKey = "reading.statistics.everEnabled"
    private static let deviceInfoKey = "reading.statistics.deviceInfo"
    /// 为 true 表示偏好中的设备 ID 已写入本机 Keychain；偏好被备份带到另一台设备时用它识别复制。
    private static let deviceKeychainBoundKey = "reading.statistics.deviceIDKeychainBound"
    @Published private(set) var statistics: ReadingStatistics
    /// 按设备拆分的统计，本机排在最前；同步后包含其他设备。
    @Published private(set) var devices: [ReadingDeviceStatistics] = []
    @Published var isRecordingEnabled: Bool {
        didSet {
            defaults.set(isRecordingEnabled, forKey: Self.enabledKey)
            if isRecordingEnabled { defaults.set(true, forKey: Self.everEnabledKey) }
            else {
                tracker.stop(date: Date(), uptime: ProcessInfo.processInfo.systemUptime)
                persist()
            }
        }
    }
    var recordingEnabledChanges: AnyPublisher<Bool, Never> { $isRecordingEnabled.eraseToAnyPublisher() }
    var hasEnabledRecording: Bool { defaults.bool(forKey: Self.everEnabledKey) }
    private let defaults: UserDefaults
    private let files: ReadingStatisticsFiles
    private let deviceID: String
    /// 本机名称与类型；名称可由用户修改，随统计同步给其他设备显示。
    private(set) var deviceInfo: ReadingDeviceInfo
    private var synced: ReadingStatisticsSync
    private var savedLocal: ReadingStatistics
    private var tracker: ReadingTimeTracker

    /// `deviceModel` 由 App 组装传入系统设备类型（iPhone、iPad），本类型不依赖 UIKit。
    /// `deviceIDs` 保存不随备份迁移的设备 ID；测试传入内存实现，避免读写真实 Keychain。
    /// `directory` 为统计文件目录；测试传入临时目录。
    init(defaults: UserDefaults = .standard, deviceModel: String = "设备",
         deviceIDs: any ReadingDeviceIDStoring = KeychainReadingDeviceIDStore(),
         directory: URL = ReadingStatisticsFiles.defaultDirectory) {
        self.defaults = defaults
        let files = ReadingStatisticsFiles(directory: directory)
        self.files = files
        let resolution = ReadingDeviceIdentity.resolve(
            keychainID: deviceIDs.load(), defaultsID: defaults.string(forKey: Self.deviceKey),
            defaultsBound: defaults.bool(forKey: Self.deviceKeychainBoundKey))
        let id = resolution.id
        deviceID = id
        if resolution.needsKeychainSave {
            // 写入失败时不标记绑定，下次启动仍按旧版升级处理并沿用同一 ID。
            defaults.set(deviceIDs.save(id), forKey: Self.deviceKeychainBoundKey)
        }
        defaults.set(id, forKey: Self.deviceKey)
        let restoredInfo = defaults.data(forKey: Self.deviceInfoKey)
            .flatMap { try? JSONDecoder().decode(ReadingDeviceInfo.self, from: $0) }
        var cache = Self.load(ReadingStatisticsSync.self, from: files.devicesURL, legacyKey: Self.legacySyncKey,
                              defaults: defaults, files: files, merge: ReadingStatisticsSync.merged) ?? ReadingStatisticsSync()
        var saved = Self.load(ReadingStatistics.self, from: files.localURL, legacyKey: Self.legacyLocalKey,
                              defaults: defaults, files: files, merge: ReadingStatistics.mergedMaximum) ?? ReadingStatistics()
        if let copiedID = resolution.copiedFromID {
            // 偏好来自另一台设备（备份恢复或迁移）：本机记录与名称归还原设备，本机从零开始计时。
            cache.devices[copiedID] = ReadingStatistics.mergedMaximum(cache.devices[copiedID] ?? ReadingStatistics(), saved)
            if let restoredInfo {
                cache.deviceInfo = (cache.deviceInfo ?? [:]).merging([copiedID: restoredInfo]) { $0.updatedAt >= $1.updatedAt ? $0 : $1 }
            }
            // 缓存中本机 ID 已有的记录（同步取回的本机历史）保留。
            saved = ReadingStatistics()
            files.write(saved, to: files.localURL)
            files.write(cache, to: files.devicesURL)
        }
        var info = (resolution.copiedFromID == nil ? restoredInfo : nil)
            ?? ReadingDeviceInfo(name: deviceModel, model: deviceModel, updatedAt: .distantPast)
        if info.model != deviceModel {
            // 名称从未修改过（仍是旧类型）时跟随新类型。
            if info.name == info.model { info.name = deviceModel }
            info.model = deviceModel
            info.updatedAt = Date()
        }
        deviceInfo = info
        let local = ReadingStatistics.mergedMaximum(saved, cache.devices[id] ?? ReadingStatistics())
        cache.devices[id] = local
        synced = cache
        savedLocal = saved
        statistics = cache.statistics
        tracker = ReadingTimeTracker(statistics: local)
        isRecordingEnabled = defaults.bool(forKey: Self.enabledKey)
        saveDeviceInfo()
        devices = deviceList(cache.devices)
    }

    /// 读取统计文件，并迁移旧版偏好中的同类数据。偏好与文件都有数据时（例如降级到旧版又升级回来），
    /// 按既有规则合并，确保降级期间记录的时长不丢；写入文件成功后才删除偏好键。
    private static func load<Value: Codable & Sendable>(
        _ type: Value.Type, from url: URL, legacyKey: String, defaults: UserDefaults,
        files: ReadingStatisticsFiles, merge: (Value, Value) -> Value
    ) -> Value? {
        let stored = files.read(type, from: url)
        guard let data = defaults.data(forKey: legacyKey) else { return stored }
        guard let legacy = try? JSONDecoder().decode(type, from: data) else { return stored }
        let value = stored.map { merge($0, legacy) } ?? legacy
        if files.writeNow(value, to: url) { defaults.removeObject(forKey: legacyKey) }
        return value
    }

    var syncDeviceID: String { deviceID }

    /// 修改本机显示名称；空白恢复为设备类型，超长截断。下次同步时其他设备可见。
    func renameDevice(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.isEmpty ? deviceInfo.model : String(trimmed.prefix(ReadingDeviceInfo.maxNameLength))
        guard value != deviceInfo.name else { return }
        deviceInfo.name = value
        deviceInfo.updatedAt = Date()
        saveDeviceInfo()
        devices = deviceList(currentSnapshots)
    }

    /// 移除已退役或不再使用的其他设备统计记录（本机不可删除）。
    func removeDevice(id: String) {
        guard id != deviceID, synced.devices[id] != nil || synced.deviceInfo?[id] != nil else { return }
        synced.devices.removeValue(forKey: id)
        synced.deviceInfo?.removeValue(forKey: id)
        files.write(synced, to: files.devicesURL)
        statistics = synced.statistics
        devices = deviceList(currentSnapshots)
    }

    private func saveDeviceInfo() {
        if let data = try? JSONEncoder().encode(deviceInfo) { defaults.set(data, forKey: Self.deviceInfoKey) }
    }

    private var currentSnapshots: [String: ReadingStatistics] {
        var snapshots = synced.devices
        snapshots[deviceID] = tracker.statistics
        return snapshots
    }

    private func deviceList(_ snapshots: [String: ReadingStatistics]) -> [ReadingDeviceStatistics] {
        snapshots.map { id, statistics in
            let info = id == deviceID ? deviceInfo : synced.deviceInfo?[id]
            return ReadingDeviceStatistics(id: id, name: info?.name ?? "未命名设备（\(id.prefix(4))）",
                                           model: info?.model, isCurrent: id == deviceID, statistics: statistics)
        }.sorted {
            if $0.isCurrent != $1.isCurrent { return $0.isCurrent }
            if $0.statistics.seconds() != $1.statistics.seconds() { return $0.statistics.seconds() > $1.statistics.seconds() }
            return $0.id < $1.id
        }
    }

    /// 返回是否需要在首次启用时提示开启统计同步；“暂不开启”之后不重复弹窗。
    func setRecordingEnabled(_ enabled: Bool, webDAVEnabled: Bool, statisticsSyncEnabled: Bool) -> Bool {
        let firstEnable = enabled && !hasEnabledRecording
        isRecordingEnabled = enabled
        return firstEnable && webDAVEnabled && !statisticsSyncEnabled
    }

    func begin(id: UUID, book: ReadingBook) {
        guard isRecordingEnabled else { return }
        tracker.begin(id: id, book: book, date: Date(), uptime: ProcessInfo.processInfo.systemUptime)
        persist()
    }

    func checkpoint(id: UUID) {
        tracker.checkpoint(id: id, date: Date(), uptime: ProcessInfo.processInfo.systemUptime)
        persist()
    }

    func end(id: UUID) {
        tracker.end(id: id, date: Date(), uptime: ProcessInfo.processInfo.systemUptime)
        persist()
    }

    func syncSnapshot() -> ReadingStatisticsSync {
        tracker.checkpointActive(date: Date(), uptime: ProcessInfo.processInfo.systemUptime)
        persist()
        var snapshot = synced
        snapshot.devices[deviceID] = tracker.statistics
        snapshot.deviceInfo = (snapshot.deviceInfo ?? [:]).merging([deviceID: deviceInfo]) { $1 }
        return snapshot
    }

    func applySynced(_ snapshot: ReadingStatisticsSync) {
        synced = .merged(snapshot, syncSnapshot())
        tracker.mergeBaseline(synced.devices[deviceID] ?? ReadingStatistics())
        // 本机名称只由本机修改，远端带回的本机记录不覆盖。
        synced.deviceInfo?[deviceID] = deviceInfo
        files.write(synced, to: files.devicesURL)
        persist()
        // 其他设备可能只改了名称，总时长不变时 persist 不会刷新列表。
        devices = deviceList(currentSnapshots)
    }

    private func persist() {
        let local = tracker.statistics
        if savedLocal != local {
            files.write(local, to: files.localURL)
            savedLocal = local
        }
        let snapshots = currentSnapshots
        let combined = ReadingStatistics.combined(snapshots)
        if statistics != combined {
            statistics = combined
            devices = deviceList(snapshots)
        }
    }
}

/// 阅读统计的本机文件：`local.json` 为本机累计，`devices.json` 为含其他设备的同步缓存。
/// 计时检查点频繁写入，编码与写盘在全局串行队列按提交顺序执行，不占用主线程；
/// 读取先等待此前提交的写入完成，因此同一进程重新创建 Store 也能读到最新内容。
/// 无法解码的文件改名保留（`.corrupt-<时间>`），不被新数据直接覆盖。
final class ReadingStatisticsFiles: Sendable {
    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ReadingStatistics", isDirectory: true)
    }
    private static let queue = DispatchQueue(label: "cc.novelia.reading-statistics.files", qos: .utility)

    let directory: URL
    var localURL: URL { directory.appendingPathComponent("local.json") }
    var devicesURL: URL { directory.appendingPathComponent("devices.json") }

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func read<Value: Decodable>(_ type: Value.Type, from url: URL) -> Value? {
        Self.queue.sync {
            guard let data = try? Data(contentsOf: url) else { return nil }
            if let value = try? JSONDecoder().decode(type, from: data) { return value }
            let stamp = Int(Date().timeIntervalSince1970)
            try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("corrupt-\(stamp)"))
            return nil
        }
    }

    func write<Value: Encodable & Sendable>(_ value: Value, to url: URL) {
        Self.queue.async { _ = Self.persist(value, to: url) }
    }

    /// 迁移时同步写入，确认成功后才删除旧数据。
    func writeNow<Value: Encodable & Sendable>(_ value: Value, to url: URL) -> Bool {
        Self.queue.sync { Self.persist(value, to: url) }
    }

    private static func persist<Value: Encodable>(_ value: Value, to url: URL) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}

/// 设备 ID 的持久位置。生产实现为本机 Keychain，不随 iCloud 备份或迁移复制到其他设备。
protocol ReadingDeviceIDStoring {
    func load() -> String?
    /// 返回是否保存成功。
    func save(_ id: String) -> Bool
}

struct KeychainReadingDeviceIDStore: ReadingDeviceIDStoring {
    private static let service = "cc.novelia.ios.statistics"
    private static let account = "deviceID"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: Self.account]
    }

    func load() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        if SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data, let id = String(data: data, encoding: .utf8), !id.isEmpty {
            return id
        }
#if targetEnvironment(macCatalyst)
        if let data = MacCatalystLocalKeychainFallback.read(service: Self.service, account: Self.account),
           let id = String(data: data, encoding: .utf8), !id.isEmpty {
            return id
        }
#endif
        return nil
    }

    func save(_ id: String) -> Bool {
        let value = Data(id.utf8)
        let updated = SecItemUpdate(query as CFDictionary, [kSecValueData as String: value] as CFDictionary)
        if updated == errSecSuccess {
#if targetEnvironment(macCatalyst)
            MacCatalystLocalKeychainFallback.delete(service: Self.service, account: Self.account)
#endif
            return true
        }
        if updated != errSecItemNotFound {
#if targetEnvironment(macCatalyst)
            if updated == errSecMissingEntitlement || updated == errSecNotAvailable {
                return MacCatalystLocalKeychainFallback.save(value, service: Self.service, account: Self.account)
            }
#endif
            return false
        }
        var attributes = query
        attributes[kSecValueData as String] = value
        // ThisDeviceOnly：不进入备份迁移，新设备恢复备份后读不到，从而识别出偏好是复制来的。
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(attributes as CFDictionary, nil)
        if addStatus == errSecSuccess {
#if targetEnvironment(macCatalyst)
            MacCatalystLocalKeychainFallback.delete(service: Self.service, account: Self.account)
#endif
            return true
        }
#if targetEnvironment(macCatalyst)
        if addStatus == errSecMissingEntitlement || addStatus == errSecNotAvailable {
            return MacCatalystLocalKeychainFallback.save(value, service: Self.service, account: Self.account)
        }
#endif
        return false
    }
}

/// 决定本机统计设备 ID。偏好会随备份复制，Keychain（ThisDeviceOnly）不会：
/// - Keychain 有 ID：以它为准；偏好里是另一个 ID 时，说明偏好来自其他设备。
/// - Keychain 没有、偏好有 ID 但尚未绑定：旧版升级，沿用偏好 ID 以保持云端统计文件连续。
/// - Keychain 没有、偏好 ID 已绑定：偏好是从其他设备复制来的，生成新 ID。
/// 本版本之前就已复制到第二台设备的偏好无法区分，仍会共用 ID。
enum ReadingDeviceIdentity {
    struct Resolution: Equatable {
        let id: String
        /// 偏好中的统计属于这个设备，而不是本机。
        let copiedFromID: String?
        let needsKeychainSave: Bool
    }

    static func resolve(keychainID: String?, defaultsID: String?, defaultsBound: Bool,
                        makeID: () -> String = { UUID().uuidString }) -> Resolution {
        if let keychainID {
            let copied = defaultsID.flatMap { $0 == keychainID ? nil : $0 }
            return Resolution(id: keychainID, copiedFromID: copied, needsKeychainSave: false)
        }
        guard let defaultsID else { return Resolution(id: makeID(), copiedFromID: nil, needsKeychainSave: true) }
        if defaultsBound { return Resolution(id: makeID(), copiedFromID: defaultsID, needsKeychainSave: true) }
        return Resolution(id: defaultsID, copiedFromID: nil, needsKeychainSave: true)
    }
}

/// 统计页按设备展示的一行。
struct ReadingDeviceStatistics: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let model: String?
    let isCurrent: Bool
    let statistics: ReadingStatistics
}

