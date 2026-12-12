// SPDX-License-Identifier: GPL-3.0-only
#if canImport(NoveliaIOSCore)
@testable import NoveliaIOSCore
#endif

/// 允许不同作品共享标题，避免同名文件测试误用同一个业务标识。
enum SyntheticBookFactory {
    static func remote(_ id: String, title: String, provider: String = "site") -> Novel {
        Novel(id: "remote/\(provider)/\(id)", title: title, author: "", summary: "", genres: [],
              chapters: [], accent: .plum, providerId: provider, novelId: id)
    }

    static func catalog(_ name: String = "book") -> Novel {
        Novel(id: name, title: name, author: "Synthetic", summary: "", genres: [],
              chapters: [NovelChapter(id: "one", title: "One", originalText: "", translatedText: "")],
              accent: .ocean, providerId: "synthetic", novelId: name)
    }
}
