// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import UIKit
import Combine

/// 由 NoveliaApp 持有的组装入口：统一创建配置、账号、API 和本地服务并供 Root 注入。
/// 开发替换必须显式提供完整服务集合，页面与 Store 不自行选择生产客户端。
@MainActor
final class AppServices: ObservableObject {
    let performsUpdateChecks: Bool
    let local: LocalAppServices
    let configuration: APIConfiguration
    let api: APIServiceCollection
    let account: AccountAuthStore
    let forumAccount: ForumAuthStore
    let readingAI: ReadingAIStore
    let speech: any SpeechEngineSelecting
    /// 阅读器退出后仍在播放的朗读会话；根视图的迷你条观察这里，阅读器出现时回收。
    let speechHandoff = SpeechHandoffStore()
    let readerDependencies: ReaderDependencies
    let libraryDependencies: LibraryDependencies
    let communityDependencies: CommunityDependencies
    let syncDependencies: SyncDependencies
    let discoverDependencies: DiscoverDependencies
    let wenkuDependencies: WenkuDependencies
    let settingsDependencies: SettingsDependencies

    init(configuration: APIConfiguration, api: APIServiceCollection,
         account: AccountAuthStore, forumAccount: ForumAuthStore, local: LocalAppServices? = nil,
         performsUpdateChecks: Bool = true, speechService: (any CloudSpeechSynthesizing)? = nil,
         readingAI: ReadingAIStore? = nil, backupKeys: (any ReadingAIKeyStoring)? = nil) {
        self.performsUpdateChecks = performsUpdateChecks
        speech = AppSpeechEngineFactory(service: speechService)
        self.local = local ?? LocalAppServices()
        self.readingAI = readingAI ?? ReadingAIStore(defaults: self.local.readerSettings.defaults,
                                                   keys: MemoryReadingAIKeys(), client: UnavailableReadingAIClient())
        self.configuration = configuration
        self.api = api
        self.account = account
        self.forumAccount = forumAccount
        account.forumAuth = forumAccount
        forumAccount.accountAuth = account
        readerDependencies = ReaderDependencies(
            catalog: api.catalog,
            content: api.content,
            speech: speech,
            readingAI: self.readingAI
        )
        libraryDependencies = LibraryDependencies(
            catalog: api.catalog,
            wenku: api.wenku,
            readingAI: self.readingAI,
            speechHandoff: speechHandoff
        )
        communityDependencies = CommunityDependencies(
            forum: api.forum,
            configuration: configuration,
            forumAccount: forumAccount,
            forumHistory: self.local.forumHistory
        )
        syncDependencies = SyncDependencies(
            localState: self.local.syncLocalState,
            statistics: self.local.statistics,
            backupKeys: backupKeys ?? MemoryReadingAIKeys()
        )
        discoverDependencies = DiscoverDependencies(
            catalog: api.catalog,
            wenku: api.wenku,
            history: api.history,
            bookComments: api.bookComments
        )
        wenkuDependencies = WenkuDependencies(
            wenku: api.wenku,
            downloads: api.downloads
        )
        settingsDependencies = SettingsDependencies(
            readingAI: self.readingAI,
            forum: api.forum,
            performsUpdateChecks: performsUpdateChecks
        )
    }

    /// 生产组装保留小说/论坛独立会话；API 每次读取账号使用的同一凭据存储，避免令牌快照过期。
    static func novelia(configuration: APIConfiguration = .production,
                        session: URLSession? = nil) -> AppServices {
        let transportSession = session ?? NoveliaECHController.shared.session
        RetiredSpeechServiceCleanup.removeStoredKey()
        // 小说与论坛续期使用同一刷新 Cookie，共用一个队列与 Cookie 存储逐个执行。
        let refreshQueue = SerialAsyncGate()
        let cookieStore = AuthRefreshCookieKeychainStore(authentication: configuration.authentication)
        let account = AccountAuthStore(configuration: configuration, session: transportSession,
                                       refreshQueue: refreshQueue, cookieStore: cookieStore)
        let forum = ForumAuthStore(configuration: configuration, session: transportSession,
                                   refreshQueue: refreshQueue, cookieStore: cookieStore)
        let api = APIServiceCollection.novelia(
            configuration: configuration, session: transportSession,
            novelToken: { [store = account.tokenStore] in store.read() },
            forumToken: { [store = forum.tokenStore] in store.read() },
            fileDownloader: NoveliaECHController.shared.fileDownloader)
        return AppServices(configuration: configuration, api: api, account: account, forumAccount: forum,
                           speechService: EdgeSpeechClient(),
                           readingAI: ReadingAIStore(defaults: .standard, keys: ReadingAIKeychain(), client: OpenAIReadingClient()),
                           backupKeys: ReadingAIKeychain(service: "cc.novelia.ios.backup-key.v1"))
    }


}

/// 由 AppServices 持有的本地状态所有者；阅读器、书库、统计与同步使用同一套实例。
/// 进度与阅读设置共用注入的偏好存储，同步通过 App 适配访问接口，不新建第二套状态。
@MainActor
final class LocalAppServices {
    let positions: ReadingPositionStore
    let bookmarks: ReaderBookmarkStore
    let annotations: ReaderAnnotationStore
    let readerSettings: ReaderSettings
    let recording: ReadingActivityController
    let statistics: ReadingStatisticsStore
    let library: LibraryStateStore
    let syncLocalState: any WebDAVSyncLocalState
    let sync: WebDAVSyncStore
    /// 只在云端有文件的书；书库显示，同步更新。
    let cloudBooks: CloudBookStore
    let blockedTags: BlockedTagsStore
    let backgrounds: ReaderBackgroundStore
    let forumHistory: ForumBrowseHistoryStore

    /// 生产入口显式提供默认资源，旧偏好键、文件目录与 Keychain 身份保持不变。
    convenience init() {
        self.init(defaults: .standard,
                  bookmarks: ReaderBookmarkStore(directory: ReaderBookmarkStore.defaultDirectory),
                  annotations: ReaderAnnotationStore(directory: ReaderAnnotationStore.defaultDirectory, preferences: .standard),
                  statistics: ReadingStatisticsStore(deviceModel: UIDevice.current.model),
                  blockedTags: BlockedTagsStore(), backgrounds: ReaderBackgroundStore(), cloudBooks: CloudBookStore(),
                  passwordStore: .keychain)
    }

    /// 替代组装必须提供全部持久化对象，避免只隔离偏好却意外访问生产文件与凭据。
    /// 字体由平台字体注册服务管理，不属于此容器的隔离契约。
    init(defaults: UserDefaults, bookmarks: ReaderBookmarkStore, annotations: ReaderAnnotationStore? = nil,
         statistics: ReadingStatisticsStore,
         blockedTags: BlockedTagsStore, backgrounds: ReaderBackgroundStore, cloudBooks: CloudBookStore,
         passwordStore: WebDAVPasswordStore, recorder: (any ReadingTimeRecording)? = nil) {
        let positions = ReadingPositionStore(defaults: defaults)
        self.positions = positions
        self.bookmarks = bookmarks
        self.annotations = annotations ?? ReaderAnnotationStore()
        self.statistics = statistics
        self.blockedTags = blockedTags
        self.backgrounds = backgrounds
        forumHistory = ForumBrowseHistoryStore(defaults: defaults)
        readerSettings = ReaderSettings(defaults: defaults, positions: positions, bookmarks: bookmarks,
                                        annotations: self.annotations)
        recording = ReadingActivityController(recorder: recorder ?? statistics)
        library = LibraryStateStore(positions: positions, defaults: defaults)
        self.cloudBooks = cloudBooks
        let localState = AppWebDAVSyncLocalState(blocked: blockedTags, backgrounds: backgrounds,
                                                 positions: positions, library: library,
                                                 identityMaps: readerSettings.webEPUBMaps, bookmarkStore: bookmarks,
                                                 annotationStore: self.annotations,
                                                 readerSettings: readerSettings, characterStore: readerSettings.characters)
        syncLocalState = localState
        sync = WebDAVSyncStore(local: localState,
                               statistics: statistics, cloudBooks: cloudBooks,
                               defaults: defaults, passwordStore: passwordStore)
    }
}
