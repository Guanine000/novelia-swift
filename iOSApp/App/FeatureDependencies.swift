// SPDX-License-Identifier: GPL-3.0-only
import Combine
import Foundation

/// 由 AppServices 投影并注入的功能级窄依赖容器：
/// 各功能目录只消费本模块所需能力，不再直接依赖整个 AppServices；
/// 所有成员均引用 AppServices / LocalAppServices 持有的同一批唯一实例，绝不新建第二套持久化状态。

@MainActor
final class ReaderDependencies: ObservableObject {
    let content: any NovelContentService
    let speech: any SpeechEngineSelecting
    let readingAI: ReadingAIStore

    init(
        content: any NovelContentService,
        speech: any SpeechEngineSelecting,
        readingAI: ReadingAIStore
    ) {
        self.content = content
        self.speech = speech
        self.readingAI = readingAI
    }
}

@MainActor
final class LibraryDependencies: ObservableObject {
    let catalog: any NovelCatalogService
    let wenku: any WenkuCatalogService
    let readingAI: ReadingAIStore
    let speechHandoff: SpeechHandoffStore

    init(
        catalog: any NovelCatalogService,
        wenku: any WenkuCatalogService,
        readingAI: ReadingAIStore,
        speechHandoff: SpeechHandoffStore
    ) {
        self.catalog = catalog
        self.wenku = wenku
        self.readingAI = readingAI
        self.speechHandoff = speechHandoff
    }
}

@MainActor
final class CommunityDependencies: ObservableObject {
    let forum: any ForumService
    let configuration: APIConfiguration
    let forumAccount: ForumAuthStore
    let forumHistory: ForumBrowseHistoryStore

    init(
        forum: any ForumService,
        configuration: APIConfiguration,
        forumAccount: ForumAuthStore,
        forumHistory: ForumBrowseHistoryStore
    ) {
        self.forum = forum
        self.configuration = configuration
        self.forumAccount = forumAccount
        self.forumHistory = forumHistory
    }
}

@MainActor
final class SyncDependencies: ObservableObject {
    let localState: any WebDAVSyncLocalState
    let statistics: ReadingStatisticsStore

    init(
        localState: any WebDAVSyncLocalState,
        statistics: ReadingStatisticsStore
    ) {
        self.localState = localState
        self.statistics = statistics
    }
}
