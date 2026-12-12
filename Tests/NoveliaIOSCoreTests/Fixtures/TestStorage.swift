// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// 只能清理本实例创建的目录。测试入口用 defer 明确限定异步任务的使用期限。
struct TemporaryLibrary {
    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("NoveliaTests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    func cleanUp() {
        do { try FileManager.default.removeItem(at: directory) }
        catch { fatalError("清理测试书库失败：\(error)") }
    }
}

/// 一次测试可以模拟多个独立安装。保留实例直到清理，避免按对象标识关联的目录被误复用。
final class IsolatedDefaults {
    private var suites: [String: UserDefaults] = [:]

    func make() -> UserDefaults {
        let name = "NoveliaTests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        suites[name] = defaults
        return defaults
    }

    func cleanUp() {
        for (name, defaults) in suites { defaults.removePersistentDomain(forName: name) }
        suites.removeAll()
    }
}
