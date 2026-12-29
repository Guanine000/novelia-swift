// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

/// 生成/更新均由用户触发。范围、逐卷进度和缺失文件在发送前展示，完整章节才提交检查点。
@MainActor
struct CharacterSeriesView: View {
    let workID: String
    let books: [LibraryBook]
    @ObservedObject var store: CharacterLexiconStore
    @ObservedObject var ai: ReadingAIStore
    var initialBook: String? = nil
    var readingBoundary: Int? = nil
    var readingIdentity: String? = nil
    var initialQuery = ""
    /// 浏览入口：隐藏卷序、生成、校准等列表操作，人物详情仍可编辑已有资料。
    var readOnly = false
    var openGraph = false
    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var library: LibraryStateStore
    @State private var order = [String]()
    @State private var currentBook = ""
    @State private var scanSeries = false
    @State private var requestLimit = 64
    @State private var concurrency = 2
    @State private var query = ""
    @State private var ready = false
    @State private var graphLoadID = ""
    @State private var identities: [String: String] = [:]
    @State private var boundaries: [String: Int] = [:]
    @State private var statuses: [String: String] = [:]
    private var message: String? {
        get { store.runs[workID]?.message }
        nonmutating set { store.runs[workID, default: .init()].message = newValue }
    }
    private var progress: String? {
        get { store.runs[workID]?.progress }
        nonmutating set { store.runs[workID, default: .init()].progress = newValue }
    }
    private var generation: Task<Void, Never>? {
        get { store.runningTasks[workID] }
        nonmutating set { store.runningTasks[workID] = newValue }
    }
    private var token: UUID {
        get { store.runs[workID]?.token ?? UUID() }
        nonmutating set { store.runs[workID, default: .init()].token = newValue }
    }
    @State private var confirmingReset = false
    @State private var showingAILog = false
    private var aiLog: [String] {
        get { store.runs[workID]?.events ?? [] }
        nonmutating set { store.runs[workID, default: .init()].events = newValue }
    }
    private var confirmed: Bool {
        guard !order.isEmpty else { return false }
        // 只读模式不要求先确认卷序：直接用已保存的卷序推断可见范围。
        return readOnly || store.order(work: workID) == order
    }
    private var eligibleBooks: [String] {
        guard let index = order.firstIndex(of: currentBook) else { return [] }
        return Array(order.prefix(index + 1))
    }
    private var selectedBooks: [String] { scope?.booksForScan(series: scanSeries) ?? [] }
    private var scope: CharacterScope? {
        // 只读模式只看已有卡片，不依赖阅读位置与卷序确认：
        // 否则 identities 尚未加载时 scope 为 nil，整块人物卡分区直接不渲染。
        if readOnly { return readOnlyScope }
        guard confirmed, ready else { return nil }
        return .init(work: workID, volumes: order, currentBook: currentBook, currentChapter: boundaries[currentBook] ?? 0,
            identities: identities, readBoundaries: boundaries)
    }
    /// 用已存事实自身推断可见范围：书、版本身份和章号都来自存档，不读取阅读进度。
    private var readOnlyScope: CharacterScope? {
        let entities = store.entities.filter { $0.work == workID }
        let facts = entities.flatMap(\.facts)
        var seen = [String: String]()
        for fact in facts where seen[fact.book] == nil { seen[fact.book] = fact.identity }
        let storedBooks = Set(facts.map(\.book))
        let volumes = order + storedBooks.subtracting(order).sorted()
        guard let lastBook = volumes.last(where: { storedBooks.contains($0) }) else { return nil }
        // 章号是从零开始的索引，过滤上界不包含自身；使用最后一卷已存资料的实际上界，
        // 避免把“无限制”的 Int.max 传给详情页并显示成章号。
        let boundary = (facts.filter { $0.book == lastBook }.map(\.chapter).max() ?? -1) + 1
        return .init(work: workID, volumes: volumes, currentBook: lastBook,
                     currentChapter: boundary, identities: seen, readBoundaries: nil)
    }

    private var visible: [VisibleCharacter] { scope.map { $0.visible(store.entities, query: query) } ?? [] }
    private var duplicateGroups: [CharacterDuplicateGroup] { scope.map { store.duplicates(scope: $0) } ?? [] }
    private var loadID: String { currentBook + "|" + order.joined(separator: ",") + "|\(settings.projectionRevision)|\(confirmed)" }
    private var actionID: String { loadID + "|\(scanSeries)" }
    private func title(_ key: String) -> String { books.first { $0.key == key }?.title ?? "缺失的卷" }
    private func processed(_ key: String) -> Int {
        guard let scope, let identity = identities[key],
              let signature = try? CharacterAutomaticUpdater.signature(identity: identity, scope: scope, configuration: ai.configuration) else { return 0 }
        return store.scannedThrough(work: workID, book: key, signature: signature)
    }
    private var remainingChapters: Int { selectedBooks.reduce(0) { $0 + max(0, (boundaries[$1] ?? 0) - processed($1)) } }
    private var hasHistory: Bool { selectedBooks.contains { processed($0) > 0 } }

    private var graph: some View {
        CharacterGraphView(scope: .init(work: workID, volumes: order, currentBook: currentBook,
            currentChapter: boundaries[currentBook] ?? 0, identities: identities, readBoundaries: boundaries),
            books: books, store: store, world: settings.worldview)
    }

    var body: some View {
        // 快捷入口直接展示图谱，和人物卡列表共用卷序校验及已读范围，避免弹窗出现时再推入第二层。
        Group {
            if !openGraph {
                cardsList
            } else if !ready || graphLoadID != loadID || currentBook.isEmpty {
                ProgressView("正在读取人物关系…")
            } else if order.count == 1 || store.order(work: workID) == order {
                graph
            } else {
                Text("请先在更新人物卡中确认卷序，再查看人物关系图谱。").padding()
            }
        }
        .onAppear {
            guard order.isEmpty else { return }
            let saved = store.order(work: workID).filter { key in books.contains { $0.key == key } }
            let remaining = books.filter { !saved.contains($0.key) }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }.map(\.key)
            order = saved + remaining; query = initialQuery
            currentBook = order.contains(initialBook ?? "") ? initialBook! : order.first ?? ""
        }
        // 进人物卡详情会让本页"消失"、返回时又会重跑 .task：这两处都不能顺手取消生成，
        // 否则点开一张卡就会把正在跑的扫描掐掉。只有显式暂停、改配置或换范围才取消。
        .task(id: loadID) { if generation == nil || !ready { await loadScope(cancelGeneration: false) } }
    }

    private var cardsList: some View {
        List {
            if !readOnly, progress != nil || message != nil || !aiLog.isEmpty {
                Section {
                    Button { showingAILog = true } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: progress != nil ? "sparkles" : "bubble.left.and.bubble.right")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(NoveliaStyle.brandGreen)
                                .frame(width: 30, height: 30)
                                .background(NoveliaStyle.brandGreen.opacity(0.12), in: Circle())
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(progress != nil ? "阅读助手正在整理" : "查看本轮对话")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(NoveliaStyle.ink)
                                    if progress != nil {
                                        ProgressView().controlSize(.mini)
                                    }
                                }
                                Text(progress ?? message ?? "查看处理过程与结果")
                                    .font(NoveliaStyle.fontFootnote)
                                    .foregroundStyle(NoveliaStyle.muted)
                                    .lineLimit(3)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(NoveliaStyle.muted.opacity(0.7))
                                .padding(.top, 4)
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(NoveliaStyle.card)
                    if progress != nil {
                        Button(role: .destructive) { cancel() } label: {
                            Label("暂停整理", systemImage: "pause.circle")
                                .font(.system(size: 14, weight: .medium))
                        }
                        .listRowBackground(NoveliaStyle.card)
                    }
                } header: { Text("阅读助手") }
            }

            if !readOnly, !confirmed {
                volumeOrderSection
            }

            if ready, graphLoadID == loadID, confirmed, !currentBook.isEmpty {
                Section {
                    if order.count == 1 || store.order(work: workID) == order {
                        NavigationLink {
                            graph
                        } label: {
                            Label("人物关系图谱", systemImage: "point.3.connected.trianglepath.dotted")
                        }.accessibilityIdentifier("character-graph")
                    } else {
                        Text("请先在更新人物卡中确认卷序，再查看人物关系图谱。").font(.footnote)
                    }
                }
            }

            if let scope {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(NoveliaStyle.muted)
                        TextField("按当前可见人名／别名查找", text: $query)
                            .font(.system(size: 15))
                            .foregroundStyle(NoveliaStyle.ink)
                        if !query.isEmpty {
                            Button { query = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(NoveliaStyle.muted)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("清空搜索")
                        }
                    }
                    .listRowBackground(NoveliaStyle.card)

                    ForEach(visible) { person in
                        NavigationLink {
                            CharacterCardView(id: person.id, initialScope: scope, books: books,
                                workTitle: library.series.series[workID]?.name ?? "", includeSeries: scanSeries, requestLimit: requestLimit,
                                concurrency: concurrency, store: store, ai: ai)
                        } label: {
                            characterRow(person, scope: scope)
                        }
                        .listRowBackground(NoveliaStyle.card)
                    }

                    if visible.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: query.isEmpty ? "person.crop.rectangle.stack" : "magnifyingglass")
                                .font(.system(size: 24))
                                .foregroundStyle(NoveliaStyle.muted.opacity(0.7))
                            Text(emptyCharacterHint)
                                .font(NoveliaStyle.fontBody)
                                .foregroundStyle(NoveliaStyle.muted)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                        .listRowBackground(NoveliaStyle.card)
                    }
                } header: {
                    HStack {
                        Text("人物卡")
                        Spacer()
                        if !visible.isEmpty {
                            Text("共 \(visible.count) 位")
                                .font(NoveliaStyle.fontCaption)
                                .foregroundStyle(NoveliaStyle.muted)
                        }
                    }
                }

                if !readOnly, !duplicateGroups.isEmpty {
                    Section {
                        NavigationLink {
                            CharacterDuplicateReviewView(scope: scope, store: store)
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "rectangle.stack.badge.minus")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(NoveliaStyle.warning)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text("校准重复人物")
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(NoveliaStyle.ink)
                                        Text("\(duplicateGroups.count) 组")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(NoveliaStyle.warning)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(NoveliaStyle.warning.opacity(0.14), in: Capsule())
                                    }
                                    Text("并发提取后同一人物可能在不同章节各建一张卡；这里逐组确认合并。")
                                        .font(NoveliaStyle.fontFootnote)
                                        .foregroundStyle(NoveliaStyle.muted)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .listRowBackground(NoveliaStyle.card)
                    }
                }
            } else if readOnly {
                Section("人物卡") {
                    Text("这本书还没有人物卡。回到阅读菜单用“更新人物卡”生成后再来查看。")
                        .font(NoveliaStyle.fontBody)
                        .foregroundStyle(NoveliaStyle.muted)
                        .padding(.vertical, 6)
                        .listRowBackground(NoveliaStyle.card)
                }
            }

            if confirmed, !readOnly {
                Section {
                    Picker("当前阅读书籍", selection: $currentBook) {
                        ForEach(order, id: \.self) { Text(title($0)).tag($0) }
                    }
                    .disabled(progress != nil)
                    .listRowBackground(NoveliaStyle.card)

                    Picker("生成与更新范围", selection: $scanSeries) {
                        Text("仅本书").tag(false)
                        Text("系列所有书籍").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .disabled(progress != nil)
                    .listRowBackground(NoveliaStyle.card)

                    if !ready {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("检查本地书籍与阅读位置…")
                                .font(NoveliaStyle.fontBody)
                                .foregroundStyle(NoveliaStyle.muted)
                        }
                        .listRowBackground(NoveliaStyle.card)
                    }

                    ForEach(selectedBooks, id: \.self) { key in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title(key))
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(NoveliaStyle.ink)
                            if let status = statuses[key] {
                                Text(status)
                                    .font(NoveliaStyle.fontFootnote)
                                    .foregroundStyle(NoveliaStyle.muted)
                            } else {
                                let upper = boundaries[key] ?? 0
                                let done = min(processed(key), upper)
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(upper > done ? NoveliaStyle.brandGreen : NoveliaStyle.muted.opacity(0.45))
                                        .frame(width: 6, height: 6)
                                    Text(upper > done ? "待处理第 \(done + 1)–\(upper) 章 · 已处理 \(done) 章" : "已更新到当前可用阅读位置")
                                        .font(NoveliaStyle.fontFootnote)
                                        .foregroundStyle(NoveliaStyle.muted)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                        .listRowBackground(NoveliaStyle.card)
                    }

                    if scanSeries, eligibleBooks.count < order.count {
                        Text("后续 \(order.count - eligibleBooks.count) 本未纳入；系列所有书籍仍受当前阅读卷和各卷进度限制。")
                            .font(NoveliaStyle.fontFootnote)
                            .foregroundStyle(NoveliaStyle.muted)
                            .listRowBackground(NoveliaStyle.card)
                    }

                    if scope != nil {
                        let primaryDisabled = progress != nil || !ai.isReadyForGeneration
                        Button { generate() } label: {
                            Label(
                                hasHistory || !store.entities.filter({ $0.work == workID }).isEmpty ? "更新人物卡" : "生成人物卡",
                                systemImage: "sparkles"
                            )
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                NoveliaStyle.brandGreen.opacity(primaryDisabled ? 0.45 : 1),
                                in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(primaryDisabled)
                        .listRowBackground(NoveliaStyle.card)

                        Text("本轮新增 \(remainingChapters) 章，最多 \(requestLimit) 次新请求，每次输出上限 \(ai.configuration.maximumOutputTokens) tokens；发送至 \((try? ai.configuration.endpoint().host) ?? "所配置接口")，可能产生费用。匹配缓存不产生请求。")
                            .font(NoveliaStyle.fontFootnote)
                            .foregroundStyle(NoveliaStyle.muted)
                            .listRowBackground(NoveliaStyle.card)

                        Button("重新创建人物卡", role: .destructive) { confirmingReset = true }
                            .font(.system(size: 14, weight: .medium))
                            .disabled(primaryDisabled)
                            .listRowBackground(NoveliaStyle.card)
                    }

                    DisclosureGroup("用量上限与并发设置") {
                        Picker("本轮新请求上限", selection: $requestLimit) {
                            ForEach([32, 64, 128, 256], id: \.self) { Text("\($0)次").tag($0) }
                        }.disabled(progress != nil)
                        Picker("同时处理章节", selection: $concurrency) {
                            Text("1章（最稳）").tag(1)
                            Text("2章").tag(2)
                            Text("3章").tag(3)
                            Text("4章").tag(4)
                            Text("5章").tag(5)
                            Text("6章（需接口扛得住）").tag(6)
                        }.disabled(progress != nil)
                        Text("并发只重叠请求，落盘仍按章序；并发会提高同名人物在不同章节被建成两张卡的可能，跑完可用“校准重复人物”合并。单 key 建议不超过 3，多把 key 或限流宽松的接口可以开更高。")
                            .font(NoveliaStyle.fontFootnote)
                            .foregroundStyle(NoveliaStyle.muted)
                    }
                    .listRowBackground(NoveliaStyle.card)

                    if !ai.isReadyForGeneration {
                        Label("请先在「AI 阅读辅助」中配置接口、模型和密钥并启用服务。", systemImage: "exclamationmark.triangle")
                            .font(NoveliaStyle.fontFootnote)
                            .foregroundStyle(NoveliaStyle.warning)
                            .listRowBackground(NoveliaStyle.card)
                    }
                } header: { Text("自动生成人物卡") } footer: {
                    Text("点击后按卷序分批处理并自动保存人物卡，不自动下载缺失书籍。完成的章节保存检查点，取消或失败后点击更新可继续；当前未完成章节不保存半成品。同名不直接合并，身份关联和疑点标为待核实。")
                }
            }

            if !readOnly, confirmed {
                volumeOrderSection
            }
        }
        .compatScrollContentBackgroundHidden()
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .navigationTitle("跨卷人物词条")
        .toolbar {
            ToolbarItem(placement: .compatTopBarTrailing) {
                if !readOnly { EditButton().disabled(progress != nil) }
            }
        }
        .compatSheet(isPresented: $showingAILog) {
            CharacterAILogView(workID: workID, store: store, ai: ai,
                canContinue: ready && confirmed && ai.isReadyForGeneration,
                onContinue: generate)
        }
        .alert("重新创建人物卡？", isPresented: $confirmingReset) {            Button("清空并重新开始", role: .destructive) { resetCards() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除本作品的全部人物卡、角色图片和逐章检查点，同时清空本机的“已否决”记录——之前删掉的条目也会重新参与提取。卷序保留。之后点“生成人物卡”从第一章重新扫描，会产生新的模型费用。")
        }
        .onValueChange(of: scanSeries) { _, _ in cancel(); message = nil }
        .onValueChange(of: ai.configuration) { _, _ in cancel(); message = nil }
        .onValueChange(of: settings.projectionRevision) { _, _ in cancel() }
    }

    private var emptyCharacterHint: String {
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "未找到与「\(query)」匹配的人物。"
        }
        return readOnly
            ? "这本书还没有人物卡。回到阅读菜单用“更新人物卡”生成后再来查看。"
            : "当前阅读范围内暂无人物卡，点击下方“生成人物卡”即可建立。"
    }

    private var volumeOrderSection: some View {
        Section {
            ForEach(Array(order.enumerated()), id: \.element) { index, key in
                HStack(spacing: 10) {
                    Text("\(index + 1)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(NoveliaStyle.brandGreen)
                        .frame(width: 22, height: 22)
                        .background(NoveliaStyle.brandGreen.opacity(0.12), in: Circle())
                    Text(title(key))
                        .font(.system(size: 14))
                        .foregroundStyle(NoveliaStyle.ink)
                }
                .listRowBackground(NoveliaStyle.card)
            }
            .onMove { offsets, destination in cancel(); order.move(fromOffsets: offsets, toOffset: destination) }

            Button {
                do { try store.confirmOrder(work: workID, volumes: order) }
                catch { message = error.localizedDescription }
            } label: {
                HStack {
                    Label(confirmed ? "卷序已确认" : "确认以上卷序", systemImage: confirmed ? "checkmark.circle.fill" : "checkmark.circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(confirmed ? NoveliaStyle.muted : NoveliaStyle.brandGreen)
                    Spacer()
                    if !confirmed {
                        Text("点右上角「编辑」可拖动排序")
                            .font(NoveliaStyle.fontCaption)
                            .foregroundStyle(NoveliaStyle.muted)
                    }
                }
            }
            .disabled(confirmed || progress != nil)
            .listRowBackground(NoveliaStyle.card)
        } header: {
            Text("系列卷序")
        } footer: {
            Text("卷序决定前后关系；各卷仅使用自己的保存位置之前的完整章节。无进度不扫描，当前章与后卷排除，跳读过的章节无法逐章识别。")
        }
    }

    private func characterRow(_ person: VisibleCharacter, scope: CharacterScope) -> some View {
        let confirmedFacts = person.facts.filter { $0.needsReview != true }
        let preview = confirmedFacts.last(where: { $0.category == "身份" })?.text
            ?? confirmedFacts.first?.text
        let pendingCount = person.facts.filter { $0.needsReview == true }.count
        let avatarShape = RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall, style: .continuous)

        return HStack(alignment: .center, spacing: 12) {
            CharacterPortraitImage(store: store, id: person.id, scope: scope, name: person.name, compact: true)
                .frame(width: 48, height: 62)
                .clipShape(avatarShape)
                .overlay(avatarShape.stroke(NoveliaStyle.hairline, lineWidth: 0.75))

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(person.name)
                        .font(.system(size: 16, weight: .semibold, design: .serif))
                        .foregroundStyle(NoveliaStyle.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if pendingCount > 0 {
                        Text("\(pendingCount) 条待核实")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(NoveliaStyle.warning)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(NoveliaStyle.warning.opacity(0.14), in: Capsule())
                    } else if !person.facts.isEmpty {
                        Text("\(person.facts.count) 条")
                            .font(NoveliaStyle.fontMicro)
                            .foregroundStyle(NoveliaStyle.muted)
                    }
                }

                if !person.aliases.isEmpty {
                    Text(person.aliases.joined(separator: " · "))
                        .font(NoveliaStyle.fontFootnote)
                        .foregroundStyle(NoveliaStyle.brandGreen.opacity(0.9))
                        .lineLimit(1)
                }

                if let preview, !preview.isEmpty {
                    Text(preview)
                        .font(NoveliaStyle.fontBody)
                        .foregroundStyle(NoveliaStyle.muted)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func cancel() { store.pause(work: workID) }
    /// 每次运行清空上一次的步骤记录，避免把两轮混在一起看。
    private func resetAILog() { aiLog = [] }
    /// 重建后必须让检查点、进度与列表一起刷新，所以统一走一次 loadScope。
    private func resetCards() {
        guard let scope else { return }
        cancel()
        do {
            try store.reset(scope: scope)
            message = "已清空本作品的人物卡与检查点，点“生成人物卡”从第一章重新开始。"
            Task { await loadScope(cancelGeneration: false) }
        } catch { message = error.localizedDescription }
    }
    private func loadScope(cancelGeneration: Bool = true) async {
        if cancelGeneration { cancel() }
        // 从人物卡返回会重跑一次：已有数据时保留用着的 identities/boundaries，别把 scope 清成 nil，
        // 否则列表会先整块消失再重建，滚动位置被顶回最上方。
        let hadData = ready
        if !hadData { identities = [:]; boundaries = [:]; statuses = [:] }
        guard confirmed else { ready = false; return }
        let snapshot = loadID
        for key in eligibleBooks {
            guard let book = books.first(where: { $0.key == key }) else { continue }
            do {
                let value = try await CharacterVolumeLoader.load(book, settings: settings)
                try Task.checkCancellation(); guard loadID == snapshot else { return }
                if key == initialBook, let readingIdentity, value.source.identity != readingIdentity { throw CharacterLexiconError.changed }
                identities[key] = value.source.identity
                let boundary = key == initialBook ? readingBoundary ?? value.boundary : value.boundary
                boundaries[key] = min(max(0, boundary), value.source.currentChapter)
                if boundaries[key] == 0 { statuses[key] = "没有可扫描的已读完整章节；暂不处理。" }
            } catch is CancellationError { return }
            catch {
                guard loadID == snapshot, !Task.isCancelled else { return }
                identities[key] = nil; boundaries[key] = nil
                statuses[key] = "本轮跳过：" + error.localizedDescription
            }
        }
        guard loadID == snapshot, !Task.isCancelled else { return }
        graphLoadID = snapshot
        ready = true
    }
    private func generate() {
        guard generation == nil else { return }
        cancel(); message = nil; progress = "准备生成…"; resetAILog()
        store.runs[workID]?.userRequest = "请整理\(scanSeries ? "这个系列" : "《" + title(currentBook) + "》")已读范围内的人物资料，只使用已读完整章节。"
        aiLog = ["我会先检查本地书籍和阅读位置，再分章整理人物资料。每章完成核验后保存，你可以随时暂停或返回阅读。"]
        showingAILog = true
        let snapshot = token, selection = selectedBooks, identity = actionID, config = ai.configuration, limit = requestLimit
        store.runs[workID]?.replySession = snapshot
        generation = Task {
          await ReadingAIStore.$conversationID.withValue(snapshot.uuidString) {
            var requests = 0, completed = 0
            do {
                await loadScope(cancelGeneration: false)
                try Task.checkCancellation()
                guard snapshot == token, actionID == identity, ai.configuration == config, let scope else { throw CancellationError() }
                let result = try await CharacterBookUpdater.run(books: books, scope: scope, selection: selection, settings: settings,
                    store: store, ai: ai, limit: limit, concurrency: concurrency) { text in
                    if snapshot == token {
                        progress = text
                        aiLog.append(text)
                        if aiLog.count > 80 { aiLog.removeFirst(aiLog.count - 80) }
                    }
                }
                completed = result.completed; requests = result.requests
                guard snapshot == token, !Task.isCancelled else { return }
                let duplicates = store.duplicates(scope: scope).count
                message = "本轮完成\(completed)章，新增\(requests)次请求。"
                    + String(format: "耗时：模型 %.0f 秒、本地 %.1f 秒（读章、分块与落盘）。",
                             Double(result.modelMilliseconds) / 1_000, Double(result.localMilliseconds) / 1_000)
                    + "人物卡已保存；缺失或无进度的书籍未纳入。疑点可在卡片中核实。"
                    + (duplicates > 0 ? "发现\(duplicates)组同名人物，可用“校准重复人物”合并。" : "")
            } catch is CancellationError {} catch {
                guard snapshot == token, !Task.isCancelled else { return }
                message = error.localizedDescription + " 完成的章节已保存，更新可继续。"
            }
            if snapshot == token { progress = nil; generation = nil }
          }
        }
    }
}

@MainActor
private struct CharacterCardView: View {
    let id: String
    let initialScope: CharacterScope
    let books: [LibraryBook]
    let workTitle: String
    let includeSeries: Bool
    let requestLimit: Int
    let concurrency: Int
    @ObservedObject var store: CharacterLexiconStore
    @ObservedObject var ai: ReadingAIStore
    @EnvironmentObject private var settings: ReaderSettings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sizeCategory) private var sizeCategory
    @State private var refreshedScope: CharacterScope?
    @State private var error: String?
    @State private var editing: CharacterFact?
    @State private var managingPortrait = false
    @State private var importingPortrait = false
    @State private var importing = false
    @State private var importTask: Task<Void, Never>?
    @State private var showingPortrait = false
    @State private var isPortraitDropTargeted = false
    private var updating: Bool { store.runningTasks[initialScope.work] != nil }
    private var updateTask: Task<Void, Never>? {
        get { store.runningTasks[initialScope.work] }
        nonmutating set { store.runningTasks[initialScope.work] = newValue }
    }
    private var enrichmentKey: String { initialScope.work + "|detail|" + id }
    private var enrichmentTask: Task<Void, Never>? {
        get { store.runningTasks[enrichmentKey] }
        nonmutating set { store.runningTasks[enrichmentKey] = newValue }
    }
    @State private var updateMessage: String?
    @State private var showingConversation = false
    @State private var conversationIsDetail = true
    @State private var confirmingDelete = false
    @State private var addingFact = false
    private var enriching: Bool { enrichmentTask != nil }
    @State private var updateStarted = Date()
    private var scope: CharacterScope { refreshedScope ?? initialScope }
    private var person: VisibleCharacter? { scope.visible(store.entities).first { $0.id == id } }
    private var confirmedFacts: [CharacterFact] { person?.facts.filter { $0.needsReview != true } ?? [] }
    private var pending: [CharacterFact] { person?.facts.filter { $0.needsReview == true } ?? [] }
    private var portrait: CharacterPortrait? { store.portrait(for: id, scope: scope) }
    private var summary: String {
        let identity = confirmedFacts.last { $0.category == "身份" }?.text
        let goal = confirmedFacts.last { $0.category == "目标" }?.text
        let lines = [identity, goal].compactMap { $0 }
        return lines.isEmpty ? confirmedFacts.first?.text ?? "当前信息仍待核实，可展开下方记录查看依据。" : lines.joined(separator: "。")
    }
    private var caughtUp: Bool {
        let books = scope.booksForScan(series: includeSeries)
        guard !books.isEmpty else { return false }
        return books.allSatisfy { book in
            guard let identity = scope.identities[book], let boundary = scope.readBoundaries?[book], boundary > 0,
                  let signature = try? CharacterAutomaticUpdater.signature(identity: identity, scope: scope, configuration: ai.configuration) else { return false }
            return store.scannedThrough(work: scope.work, book: book, signature: signature) >= boundary
        }
    }
    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if let person {
                    hero(person)
                    let archiveCategories = ["身份", "外貌", "性格", "能力", "目标"].compactMap { category -> (String, [CharacterFact])? in
                        let facts = confirmedFacts.filter { $0.category == category }
                        return facts.isEmpty ? nil : (category, facts)
                    }
                    if !archiveCategories.isEmpty {
                        panel("人物档案", icon: "doc.text") {
                            ForEach(Array(archiveCategories.enumerated()), id: \.element.0) { index, item in
                                archiveRow(item.0, facts: item.1, isLast: index == archiveCategories.count - 1)
                            }
                        }
                    }
                    let relations = confirmedFacts.filter { $0.category == "关系" }
                    if !relations.isEmpty {
                        panel("人物关系", icon: "person.2") {
                            ForEach(Array(relations.enumerated()), id: \.element.id) { index, fact in
                                relationshipRow(fact, isLast: index == relations.count - 1)
                            }
                        }
                    }
                    let events = confirmedFacts.filter { ($0.category ?? "经历") == "经历" }
                    if !events.isEmpty {
                        panel("重要经历", icon: "flag") {
                            ForEach(Array(events.enumerated()), id: \.element.id) { index, fact in
                                eventRow(fact, isLast: index == events.count - 1)
                            }
                        }
                    }
                    if !pending.isEmpty {
                        disclosureCard("待核实 · \(pending.count) 条", icon: "exclamationmark.circle.fill", amber: true) {
                            ForEach(Array(pending.enumerated()), id: \.element.id) { index, fact in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(fact.text)
                                        .font(.system(.body, design: .serif))
                                        .foregroundStyle(NoveliaStyle.ink)
                                        .fixedSize(horizontal: false, vertical: true)
                                    evidenceLink(fact)
                                    HStack(spacing: 10) {
                                        Button {
                                            perform { try store.confirm(fact: fact.id, entity: id, scope: scope) }
                                        } label: {
                                            Label("核对后确认此条", systemImage: "checkmark.circle.fill")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(NoveliaStyle.brandGreen)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 6)
                                                .background(NoveliaStyle.brandGreen.opacity(0.12), in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        Spacer()
                                        Menu { factActions(fact) } label: {
                                            Image(systemName: "ellipsis.circle")
                                                .font(.system(size: 16))
                                                .foregroundStyle(NoveliaStyle.muted)
                                        }
                                    }
                                }
                                .padding(.vertical, 8)
                                if index < pending.count - 1 {
                                    Divider().overlay(NoveliaStyle.hairline)
                                }
                            }
                        }
                    }
                    disclosureCard("出处 · \(person.facts.count) 条", icon: "bookmark.fill") {
                        ForEach(person.facts) { fact in
                            evidenceLink(fact)
                        }
                        NavigationLink {
                            List {
                                ForEach(person.facts) { fact in
                                    evidenceLink(fact)
                                        .listRowBackground(NoveliaStyle.card)
                                }
                            }
                            .compatScrollContentBackgroundHidden()
                            .background(NoveliaStyle.paper.ignoresSafeArea())
                            .navigationTitle("全部出处")
                        } label: {
                            HStack {
                                Text("查看全部出处")
                                    .font(.system(size: 13, weight: .semibold))
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(NoveliaStyle.brandGreen)
                            .padding(.top, 4)
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "person.slash")
                            .font(.system(size: 28))
                            .foregroundStyle(NoveliaStyle.muted.opacity(0.7))
                        Text("此人物在当前阅读范围不可见，或已被合并／移除。")
                            .font(NoveliaStyle.fontBody)
                            .foregroundStyle(NoveliaStyle.muted)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                }
                if let updateMessage = store.runs[enrichmentKey]?.progress ?? store.runs[enrichmentKey]?.message ?? updateMessage {
                    Text(updateMessage)
                        .font(NoveliaStyle.fontFootnote)
                        .foregroundStyle(NoveliaStyle.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let error {
                    Text(error)
                        .font(NoveliaStyle.fontFootnote)
                        .foregroundStyle(NoveliaStyle.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 20)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .navigationTitle("人物卡").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .compatTopBarTrailing) {
                Menu {
                    Button("编辑角色形象") { managingPortrait = true }
                    Menu("合并到另一人物") {
                        ForEach(scope.visible(store.entities).filter { $0.id != id }) { target in
                            Button(target.name + " · " + (target.facts.first.map { bookTitle($0) + " 第 \($0.chapter + 1) 章" } ?? "")) {
                                perform { try store.merge(id, into: target.id, scope: scope); dismiss() }
                            }
                        }
                    }
                    Divider()
                    Button("新增一条事实") { addingFact = true }
                    Button("补充细节") { enrich() }.disabled(enriching || updating || !ai.isReadyForGeneration)
                    if enriching { Button("暂停补充") { store.pause(work: enrichmentKey) } }
                    if store.runs[enrichmentKey] != nil {
                        Button("查看补充对话") { conversationIsDetail = true; showingConversation = true }
                    }
                    if store.runs[initialScope.work] != nil {
                        Button("查看更新对话") { conversationIsDetail = false; showingConversation = true }
                    }
                    Button("删除此人物", role: .destructive) { confirmingDelete = true }
                } label: { Image(systemName: "ellipsis").foregroundStyle(NoveliaStyle.brandGreen) }
            }
        }
        .safeAreaInset(edge: .bottom) { updateBar }
        .compatSheet(item: $editing) { fact in
            CharacterFactEditor(fact: fact) { text in try store.edit(fact: fact.id, entity: id, text: text, scope: scope) }
        }
        .compatSheet(isPresented: $showingConversation) {
            CharacterAILogView(workID: conversationIsDetail ? enrichmentKey : initialScope.work, store: store, ai: ai,
                canContinue: ai.isReadyForGeneration && person != nil,
                onContinue: { if conversationIsDetail { enrich() } else { update() } })
        }
        .compatSheet(isPresented: $managingPortrait) { portraitEditor }
        .compatSheet(isPresented: $addingFact) {
            CharacterFactCreator { text, category in
                try store.addManualFact(to: id, text: text, category: category, scope: scope)
            }
        }
        .alert("删除「\(person?.name ?? "")」？", isPresented: $confirmingDelete) {
            Button("删除", role: .destructive) {
                if (try? store.removeEntity(id, scope: scope)) != nil { dismiss() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("该人物卡及其全部事实会被删除，并在当前正文版本记为已否决，重新扫描不会自动恢复。")
        }
        .compatSheet(isPresented: $showingPortrait) {
            NavigationView {
                CharacterPortraitImage(store: store, id: id, scope: scope, name: person?.name ?? "", compact: false, fits: true)
                    .padding().navigationTitle("角色形象")
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { showingPortrait = false } } }
            }
        }
        .onValueChange(of: ai.configuration) { _, _ in updateTask?.cancel() }
        // 离开卡片（看出处、返回列表）不打断补充细节；图片导入是短任务，仍随页面结束。
        .onDisappear { importTask?.cancel() }
    }
    private func hero(_ person: VisibleCharacter) -> some View {
        let portraitShape = RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium, style: .continuous)
        return VStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Button { if portrait == nil { managingPortrait = true } else { showingPortrait = true } } label: {
                    if portrait != nil {
                        CharacterPortraitImage(store: store, id: id, scope: scope, name: person.name, compact: false)
                            .frame(width: 80, height: 104)
                            .clipShape(portraitShape)
                            .overlay(portraitShape.stroke(NoveliaStyle.hairline, lineWidth: 0.75))
                    } else {
                        ZStack {
                            LinearGradient(
                                colors: [NoveliaStyle.brandGreen.opacity(0.16), NoveliaStyle.brandGreen.opacity(0.06)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            Text(String(person.name.prefix(1)))
                                .font(.system(size: 34, weight: .semibold, design: .serif))
                                .foregroundStyle(NoveliaStyle.brandGreen)
                        }
                        .frame(width: 80, height: 104)
                        .clipShape(portraitShape)
                        .overlay(portraitShape.stroke(NoveliaStyle.brandGreen.opacity(0.28), lineWidth: 1))
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(portrait == nil ? "添加角色形象" : "查看角色形象")
                .overlay {
                    if isPortraitDropTargeted {
                        portraitShape.stroke(NoveliaStyle.brandGreen, lineWidth: 2.5)
                    }
                }
                .onDrop(of: [.image], isTargeted: $isPortraitDropTargeted, perform: handleDroppedPortrait)

                Button { managingPortrait = true } label: {
                    Image(systemName: "camera.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(NoveliaStyle.brandGreen)
                        .frame(width: 24, height: 24)
                        .background(NoveliaStyle.card, in: Circle())
                        .overlay(Circle().stroke(NoveliaStyle.hairline, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .padding(4)
                .accessibilityLabel("编辑角色形象")
            }

            VStack(spacing: 5) {
                Text(person.name)
                    .font(.system(.title, design: .serif).weight(.bold))
                    .foregroundStyle(NoveliaStyle.ink)
                    .multilineTextAlignment(.center)
                Text(workTitle.isEmpty ? "人物档案" : "《\(workTitle)》 · 人物档案")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(NoveliaStyle.muted)
                    .multilineTextAlignment(.center)
                if !person.aliases.isEmpty {
                    Text("别名：" + person.aliases.joined(separator: " · "))
                        .font(NoveliaStyle.fontFootnote)
                        .foregroundStyle(NoveliaStyle.muted)
                        .multilineTextAlignment(.center)
                }
            }

            HStack(spacing: 8) {
                Text(scope.currentChapter > 0 ? "截至第\((scope.volumes.firstIndex(of: scope.currentBook) ?? 0) + 1)卷 · 第\(scope.currentChapter)章" : "当前卷尚无已读完整章节")
                    .font(NoveliaStyle.fontCaption)
                    .foregroundStyle(NoveliaStyle.muted)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(NoveliaStyle.paper, in: Capsule())
                    .overlay(Capsule().stroke(NoveliaStyle.hairline, lineWidth: 0.75))

                HStack(spacing: 5) {
                    Circle()
                        .fill(updating ? NoveliaStyle.warning : NoveliaStyle.brandGreen)
                        .frame(width: 6, height: 6)
                    Text(updating ? "正在更新…" : caughtUp ? "已同步进度" : "当前已知")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(updating ? NoveliaStyle.warning : NoveliaStyle.brandGreen)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background((updating ? NoveliaStyle.warning : NoveliaStyle.brandGreen).opacity(0.10), in: Capsule())
            }

            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(NoveliaStyle.brandGreen.opacity(0.6))
                    .frame(width: 3)
                Text(summary)
                    .font(.system(.body, design: .serif))
                    .foregroundStyle(NoveliaStyle.ink)
                    .lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .background(NoveliaStyle.paper, in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium, style: .continuous))
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
    }

    private func panel<Content: View>(_ title: String, icon: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.brandGreen)
                Text(title)
                    .font(.system(.title3, design: .serif).weight(.semibold))
                    .foregroundStyle(NoveliaStyle.ink)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0, content: content)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
    }

    private func archiveRow(_ category: String, facts: [CharacterFact], isLast: Bool) -> some View {
        VStack(spacing: 0) {
            if sizeCategory.isAccessibilityCategory {
                VStack(alignment: .leading, spacing: 8) {
                    fieldTag(category)
                    Text(facts.last?.text ?? "")
                        .font(.system(.body, design: .serif))
                        .foregroundStyle(NoveliaStyle.ink)
                    evidencePill(facts, category: category)
                }
                .padding(.vertical, 10)
            } else {
                HStack(alignment: .top, spacing: 10) {
                    fieldTag(category).frame(width: 48)
                    Text(facts.last?.text ?? "")
                        .font(.system(.body, design: .serif))
                        .foregroundStyle(NoveliaStyle.ink)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    evidencePill(facts, category: category)
                }
                .padding(.vertical, 10)
            }
            if !isLast {
                Divider().overlay(NoveliaStyle.hairline)
            }
        }
        .contextMenu { if let fact = facts.last { factActions(fact) } }
    }

    private func fieldTag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold, design: .serif))
            .foregroundStyle(NoveliaStyle.brandGreen)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .background(NoveliaStyle.brandGreen.opacity(0.10), in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall, style: .continuous))
    }

    private func evidencePill(_ facts: [CharacterFact], category: String) -> some View {
        NavigationLink {
            List {
                ForEach(facts) { fact in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(fact.text)
                            .font(.system(.body, design: .serif))
                            .foregroundStyle(NoveliaStyle.ink)
                        evidenceLink(fact)
                        Menu("修改此条事实") { factActions(fact) }
                            .font(NoveliaStyle.fontFootnote)
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(NoveliaStyle.card)
                }
            }
            .compatScrollContentBackgroundHidden()
            .background(NoveliaStyle.paper.ignoresSafeArea())
            .navigationTitle(category + " · 出处")
        } label: {
            HStack(spacing: 3) {
                Text("\(facts.count)条出处")
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(NoveliaStyle.muted)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(NoveliaStyle.paper, in: Capsule())
            .overlay(Capsule().stroke(NoveliaStyle.hairline, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(category + "出处，\(facts.count)条")
    }

    private func relationshipRow(_ fact: CharacterFact, isLast: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(fact.relatedName ?? "关系")
                    .font(.system(size: 13, weight: .semibold, design: .serif))
                    .foregroundStyle(NoveliaStyle.ink)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(NoveliaStyle.brandGreen.opacity(0.10), in: Capsule())
                Image(systemName: "arrow.left.and.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.brandGreen.opacity(0.75))
                    .accessibilityHidden(true)
                Spacer(minLength: 4)
                NavigationLink {
                    List {
                        evidenceLink(fact).listRowBackground(NoveliaStyle.card)
                        Menu("修改此条事实") { factActions(fact) }.listRowBackground(NoveliaStyle.card)
                    }
                    .compatScrollContentBackgroundHidden()
                    .background(NoveliaStyle.paper.ignoresSafeArea())
                    .navigationTitle("关系出处")
                } label: {
                    HStack(spacing: 3) {
                        Text("出处")
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(NoveliaStyle.muted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(NoveliaStyle.paper, in: Capsule())
                    .overlay(Capsule().stroke(NoveliaStyle.hairline, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看关系出处")
            }
            Text(fact.text)
                .font(.system(.body, design: .serif))
                .foregroundStyle(NoveliaStyle.ink)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) {
            if !isLast {
                Divider().overlay(NoveliaStyle.hairline)
            }
        }
        .contextMenu { factActions(fact) }
    }

    private func eventRow(_ fact: CharacterFact, isLast: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                Circle()
                    .fill(NoveliaStyle.brandGreen)
                    .frame(width: 8, height: 8)
                    .padding(.top, 6)
                if !isLast {
                    Rectangle()
                        .fill(NoveliaStyle.brandGreen.opacity(0.22))
                        .frame(width: 1.5)
                        .frame(maxHeight: .infinity)
                        .padding(.top, 4)
                }
            }
            .frame(width: 10)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                NavigationLink {
                    List {
                        evidenceLink(fact).listRowBackground(NoveliaStyle.card)
                        Menu("修改此条事实") { factActions(fact) }.listRowBackground(NoveliaStyle.card)
                    }
                    .compatScrollContentBackgroundHidden()
                    .background(NoveliaStyle.paper.ignoresSafeArea())
                    .navigationTitle("经历出处")
                } label: {
                    HStack(spacing: 4) {
                        Text("第\((scope.volumes.firstIndex(of: fact.book) ?? 0) + 1)卷 · 第\(fact.chapter + 1)章")
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.brandGreen)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(NoveliaStyle.brandGreen.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)

                Text(fact.text)
                    .font(.system(.subheadline, design: .serif))
                    .foregroundStyle(NoveliaStyle.ink)
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.bottom, isLast ? 2 : 14)
        }
        .contextMenu { factActions(fact) }
    }

    private func disclosureCard<Content: View>(_ title: String, icon: String, amber: Bool = false, @ViewBuilder content: @escaping () -> Content) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10, content: content)
                .padding(.top, 12)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(amber ? NoveliaStyle.warning : NoveliaStyle.brandGreen)
                Text(title)
                    .font(.system(.body, design: .serif).weight(.semibold))
                    .foregroundStyle(NoveliaStyle.ink)
            }
        }
        .tint(amber ? NoveliaStyle.warning : NoveliaStyle.brandGreen)
        .padding(16)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
    }

    private var updateBar: some View {
        let disabled = !ai.isReadyForGeneration || person == nil || importing
        let buttonShape = RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium, style: .continuous)
        return VStack(spacing: 0) {
            Divider().overlay(NoveliaStyle.hairline)
            Group {
                if updating {
                    Button { store.pause(work: initialScope.work) } label: {
                        VStack(spacing: 3) {
                            HStack(spacing: 8) {
                                ProgressView().tint(.white)
                                Text("暂停更新").font(.system(size: 15, weight: .semibold))
                            }
                            // 等待时长只表示经过时间；是否收到数据由请求进度另行反馈。
                            TimelineView(.periodic(from: updateStarted, by: 1)) { context in
                                Text((store.runs[initialScope.work]?.progress ?? updateMessage ?? "正在处理新增章节…")
                                    + (ai.streamedCharacters > 0 ? " · 已接收\(ai.streamedCharacters)字" : "")
                                    + " · 已等待\(Int(max(0, context.date.timeIntervalSince(updateStarted))))秒")
                                .font(NoveliaStyle.fontCaption)
                                .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .padding(.horizontal, 12)
                        .foregroundStyle(.white)
                        .background(NoveliaStyle.brandGreen, in: buttonShape)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button { update() } label: {
                        VStack(spacing: 3) {
                            Label("更新人物卡", systemImage: "arrow.clockwise")
                                .font(.system(size: 15, weight: .semibold))
                            Text(ai.isReadyForGeneration ? "仅处理新增已读章节 · \(includeSeries ? "系列" : "本书")" : "请先配置并启用 AI 服务")
                                .font(NoveliaStyle.fontCaption)
                                .opacity(0.9)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundStyle(.white)
                        .background(NoveliaStyle.brandGreen.opacity(disabled ? 0.45 : 1), in: buttonShape)
                    }
                    .buttonStyle(.plain)
                    .disabled(disabled)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(NoveliaStyle.paper.opacity(0.98))
    }
    private var portraitEditor: some View {
        NavigationView {
            Form {
                Section {
                    CharacterPortraitImage(store: store, id: id, scope: scope, name: person?.name ?? "", compact: false, fits: true).frame(height: 200)
                        .onDrop(of: [.image], isTargeted: $isPortraitDropTargeted, perform: handleDroppedPortrait)
                    CompatPhotosPickerButton(isDisabled: importing, onData: importPortrait) {
                        Label(portrait == nil ? "从相册添加角色形象" : "从相册更换角色形象", systemImage: "photo")
                    }
                    Button { importingPortrait = true } label: { Label("从文件选择角色图片", systemImage: "folder") }.disabled(importing)
                    if portrait != nil {
                        Button("移除角色形象", role: .destructive) { perform { try store.setPortrait(nil, entity: id, scope: scope) } }.disabled(importing)
                    }
                    if importing { ProgressView("正在处理角色图片…") }
                } footer: {
                    Text("仅用于展示，不发送给AI；随人物卡WebDAV选项同步。图片缩小并移除原图元数据，以添加时的阅读位置为可见起点。图片内容请自行避免剧透。")
                }
                if let error { Text(error).foregroundStyle(NoveliaStyle.danger) }
            }.navigationTitle("角色形象").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { managingPortrait = false } } }
                .fileImporter(isPresented: $importingPortrait, allowedContentTypes: [.image]) { result in
                    do {
                        let url = try result.get()
                        let accessed = url.startAccessingSecurityScopedResource()
                        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
                        guard size <= 20 * 1_024 * 1_024 else { throw CharacterPortraitImportError.invalid }
                        importPortrait(try Data(contentsOf: url))
                    } catch { self.error = error.localizedDescription }
                }
        }
    }
    private func importPortrait(_ data: Data) {
        importTask?.cancel(); importing = true; error = nil
        importTask = Task {
            defer { importing = false }
            let result = await Task.detached(priority: .userInitiated) { CharacterPortraitCodec.jpeg(data, maximumPixels: 1_024) }.value
            guard !Task.isCancelled else { return }
            do { guard let result else { throw CharacterPortraitImportError.invalid }; try store.setPortrait(result, entity: id, scope: scope) }
            catch { self.error = error.localizedDescription }
        }
    }
    private func handleDroppedPortrait(_ providers: [NSItemProvider]) -> Bool {
        guard !importing, let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) else {
            return false
        }
        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, loadError in
            Task { @MainActor in
                if let loadError {
                    self.error = loadError.localizedDescription
                    return
                }
                guard let data, data.count <= 20 * 1_024 * 1_024 else {
                    self.error = CharacterPortraitImportError.invalid.localizedDescription
                    return
                }
                self.importPortrait(data)
            }
        }
        return true
    }
    /// 建档阶段每人只有一条事实；想看更多就在这里对这个人单独补一次。
    private func enrich() {
        guard let person, !enriching else { return }
        var seen = Set<String>(), picks: [(book: String, chapter: Int)] = []
        for fact in person.facts.reversed() {
            if seen.insert("\(fact.book)#\(fact.chapter)").inserted { picks.append((fact.book, fact.chapter)) }
            if picks.count >= 3 { break }
        }
        guard !picks.isEmpty else {
            self.error = CharacterLexiconError.missing.localizedDescription; return
        }
        error = nil; updateMessage = nil
        store.runs[enrichmentKey] = .init(progress: "准备补充细节…", userRequest: "请补充「\(person.name)」在已读章节中的人物资料。")
        let detailToken = store.runs[enrichmentKey]!.token
        store.runs[enrichmentKey]?.replySession = detailToken
        conversationIsDetail = true; showingConversation = true
        enrichmentTask = Task {
          await ReadingAIStore.$conversationID.withValue(detailToken.uuidString) {
            defer {
                if store.runs[enrichmentKey]?.token == detailToken {
                    enrichmentTask = nil; store.runs[enrichmentKey]?.progress = nil
                }
            }
            do {
                var added = 0, requested = 0
                for key in Array(Set(picks.map(\.book))).sorted() {
                    try Task.checkCancellation()
                    guard let selectedBook = books.first(where: { $0.key == key }) else { throw CharacterLexiconError.missing }
                    let volume = try await CharacterVolumeLoader.load(selectedBook, settings: settings)
                    var chapters = [RecapChapter]()
                    for pick in picks where pick.book == key {
                        chapters += try await volume.source.load(pick.chapter..<(pick.chapter + 1))
                    }
                    guard !chapters.isEmpty else { throw CharacterLexiconError.changed }
                    added += try await CharacterDetailUpdater.enrich(
                        name: person.name, entityID: id, book: key, identity: volume.source.identity,
                        chapters: chapters, scope: scope, store: store, ai: ai, beforeRequest: {
                            guard requested < 6 else { throw CharacterLexiconError.requestBudget }
                            requested += 1
                        }) {
                            if store.runs[enrichmentKey]?.token == detailToken { store.runs[enrichmentKey]?.progress = $0 }
                        }
                }
                if store.runs[enrichmentKey]?.token == detailToken {
                    store.runs[enrichmentKey]?.message = added > 0 ? "已补充\(added)条细节。" : "这几章没有新的细节。"
                }
            } catch is CancellationError {
            } catch {
                if store.runs[enrichmentKey]?.token == detailToken {
                    store.runs[enrichmentKey]?.message = error.localizedDescription + " 已保存的细节保留，可重试。"
                }
            }
          }
        }
    }
    private func update() {
        guard !updating else { return }
        error = nil; updateStarted = Date(); updateMessage = nil
        store.runs[initialScope.work] = .init(progress: "准备生成…",
            userRequest: "请更新\(includeSeries ? "系列" : "本书")已读范围内的人物资料。")
        let runToken = store.runs[initialScope.work]!.token
        store.runs[initialScope.work]?.replySession = runToken
        conversationIsDetail = false; showingConversation = true
        updateTask = Task {
          await ReadingAIStore.$conversationID.withValue(runToken.uuidString) {
            defer {
                if store.runs[initialScope.work]?.token == runToken {
                    store.runningTasks[initialScope.work] = nil
                    store.runs[initialScope.work]?.progress = nil
                }
            }
            do {
                var identities = [String: String](), boundaries = [String: Int]()
                for key in initialScope.booksForScan(series: true) {
                    guard let book = books.first(where: { $0.key == key }) else { continue }
                    if let value = try? await CharacterVolumeLoader.load(book, settings: settings) {
                        try Task.checkCancellation(); identities[key] = value.source.identity; boundaries[key] = value.boundary
                    }
                }
                let fresh = CharacterScope(work: initialScope.work, volumes: initialScope.volumes, currentBook: initialScope.currentBook,
                    currentChapter: boundaries[initialScope.currentBook] ?? 0, identities: identities, readBoundaries: boundaries)
                try Task.checkCancellation(); refreshedScope = fresh
                let result = try await CharacterBookUpdater.run(books: books, scope: fresh, selection: fresh.booksForScan(series: includeSeries),
                    settings: settings, store: store, ai: ai, limit: requestLimit, concurrency: concurrency) {
                        if store.runs[initialScope.work]?.token == runToken {
                            store.runs[initialScope.work]?.progress = $0
                            store.runs[initialScope.work]?.events.append($0)
                            if let count = store.runs[initialScope.work]?.events.count, count > 80 {
                                store.runs[initialScope.work]?.events.removeFirst(count - 80)
                            }
                        }
                    }
                updateMessage = "完成\(result.completed)章，新增\(result.requests)次请求。"
                    + String(format: "耗时：模型 %.0f 秒、本地 %.1f 秒。",
                             Double(result.modelMilliseconds) / 1_000, Double(result.localMilliseconds) / 1_000)
                    + "缺书或无进度的卷未纳入。"
                if store.runs[initialScope.work]?.token == runToken { store.runs[initialScope.work]?.message = updateMessage }
            } catch is CancellationError { updateMessage = "已暂停，完成章节已保存。" }
            catch {
                self.error = error.localizedDescription + " 完成章节已保存，可继续更新。"
                if store.runs[initialScope.work]?.token == runToken { store.runs[initialScope.work]?.message = self.error }
            }
          }
        }
    }
    @ViewBuilder private func factActions(_ fact: CharacterFact) -> some View {
        Button("编辑描述") { editing = fact }
        Button("拆分为独立人物") { perform { try store.split(fact: fact.id, from: id, scope: scope) } }.disabled((person?.facts.count ?? 0) < 2)
        Button("删除事实", role: .destructive) { perform { try store.remove(fact: fact.id, entity: id, scope: scope) } }
    }
    private func bookTitle(_ fact: CharacterFact) -> String { books.first { $0.key == fact.book }?.title ?? "缺失的卷" }
    private func evidenceLink(_ fact: CharacterFact) -> some View {
        NavigationLink { CharacterEvidenceView(fact: fact, scope: scope, books: books) } label: {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(NoveliaStyle.brandGreen.opacity(0.45))
                    .frame(width: 2.5)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text("\(bookTitle(fact)) · 第\(fact.chapter + 1)章")
                            .font(NoveliaStyle.fontCaption)
                            .foregroundStyle(NoveliaStyle.muted)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(NoveliaStyle.muted.opacity(0.7))
                    }
                    if !fact.quote.isEmpty {
                        Text(fact.quote)
                            .font(NoveliaStyle.fontFootnote)
                            .foregroundStyle(NoveliaStyle.ink)
                            .lineSpacing(2)
                            .multilineTextAlignment(.leading)
                    }
                    if let anchor = fact.attribution {
                        Text("人名关联依据 · \(books.first { $0.key == (anchor.book ?? fact.book) }?.title ?? "缺失的卷") · 第\(anchor.chapter + 1)章：\(anchor.quote)")
                            .font(NoveliaStyle.fontCaption)
                            .foregroundStyle(NoveliaStyle.muted)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(NoveliaStyle.paper, in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall, style: .continuous))
        }
        .buttonStyle(.plain)
    }
    private func perform(_ action: () throws -> Void) { do { try action() } catch { self.error = error.localizedDescription } }
}

/// 只展开中心人物的一层关系，按证据逐条选择，避免多条线在窄屏上相交。
@MainActor
private struct CharacterGraphView: View {
    let scope: CharacterScope
    let books: [LibraryBook]
    @ObservedObject var store: CharacterLexiconStore
    @ObservedObject var world: WorldviewLexiconStore
    @State private var focus = ""
    @State private var selection = ""
    @State private var editing: CharacterGraph.Link?

    var body: some View {
        let graph = CharacterGraph(scope: scope, entities: store.entities, entries: world.entries(for: scope.work))
        List {
            if let person = graph.people.first(where: { $0.id == focus }) ?? graph.people.first(where: { $0.id == graph.links.first?.owner }) {
                let links = graph.adjacent(person.id)
                let selected = links.first(where: { $0.id == selection }) ?? links.first
                Section {
                    Menu {
                        ForEach(graph.people) { p in
                            Button(p.name) { focus = p.id; selection = "" }
                        }
                    } label: {
                        HStack {
                            Image(systemName: "person.circle.fill").font(.title)
                            Text(person.name).font(.headline)
                            Image(systemName: "chevron.down").font(.caption)
                        }.padding(.horizontal, 18).padding(.vertical, 10)
                            .background(NoveliaStyle.brandGreen.opacity(0.13), in: Capsule())
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.borderless).accessibilityLabel("切换中心人物，当前为" + person.name)
                    ForEach(links) { edge in
                        branch(edge, person: person, active: selected?.id == edge.id, last: edge.id == links.last?.id)
                    }
                } header: {
                    Text("已读范围 · \(links.count) 条关系")
                } footer: {
                    Text("只显示各卷已读完整章节中的人物关系。点人物名切换中心，点连线旁的关系查看出处。")
                }.listRowSeparator(.hidden)
                if let selected { evidence(selected, person: person, graph: graph) }
            } else {
                Section {
                    Label("当前进度内还没有关系", systemImage: "person.2")
                    Text("请先阅读完整章节并更新人物卡，再到人物详情点「补充细节」。有原文引证的关系会在这里显示。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("人物关系图谱").navigationBarTitleDisplayMode(.inline)
        .tint(NoveliaStyle.brandGreen)
        .compatSheet(item: $editing) { edge in
            RelationEditor(link: edge) { name, text in
                try store.correctRelation(edge, name: name, text: text, scope: scope)
            }
        }
    }

    private func branch(_ edge: CharacterGraph.Link, person: VisibleCharacter, active: Bool, last: Bool) -> some View {
        let other = edge.owner == person.id ? edge.label : edge.fact.name
        return Button { selection = edge.id } label: {
            HStack(spacing: 0) {
                Color.clear.frame(width: 38)
                    .overlay {
                        GeometryReader { proxy in
                            let middle = proxy.size.height / 2
                            Path { path in
                                path.move(to: CGPoint(x: 12, y: 0))
                                path.addLine(to: CGPoint(x: 12, y: middle))
                                path.addLine(to: CGPoint(x: 38, y: middle))
                                if !last {
                                    path.move(to: CGPoint(x: 12, y: middle))
                                    path.addLine(to: CGPoint(x: 12, y: proxy.size.height))
                                }
                            }.stroke(NoveliaStyle.brandGreen.opacity(0.5), lineWidth: 1.5)
                        }
                    }
                HStack {
                    Text(other).font(.headline).lineLimit(1)
                    Spacer()
                    Text(edge.fact.text).font(.subheadline).lineLimit(2).foregroundStyle(.secondary)
                    if edge.fact.needsReview == true { Image(systemName: "questionmark.circle") }
                    if active { Image(systemName: "checkmark.circle.fill").foregroundStyle(NoveliaStyle.brandGreen) }
                }.padding(.horizontal, 12).frame(minHeight: 44)
                    .background(active ? NoveliaStyle.brandGreen.opacity(0.13) : Color.secondary.opacity(0.07),
                                in: RoundedRectangle(cornerRadius: 12))
                    .padding(.vertical, 5)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
            .listRowInsets(EdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18))
            .accessibilityAddTraits(active ? .isSelected : [])
    }

    @ViewBuilder private func evidence(_ edge: CharacterGraph.Link, person: VisibleCharacter, graph: CharacterGraph) -> some View {
        let fact = edge.fact
        let other = edge.owner == person.id ? edge.target : edge.owner
        let terms = graph.mentions(edge)
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(fact.name + " → " + edge.label).font(.headline)
                Text(verbatim: fact.text)
                Text(verbatim: fact.quote).font(.callout).foregroundStyle(.secondary)
                    .padding(.leading, 12).overlay(alignment: .leading) {
                        Capsule().fill(NoveliaStyle.brandGreen).frame(width: 3)
                    }
                if !terms.isEmpty { Text("世界观 · " + terms.joined(separator: "、")).font(.footnote) }
                if other == nil { Text("暂未匹配到唯一人物卡").font(.caption).foregroundStyle(.secondary) }
            }.padding(.vertical, 6)
            NavigationLink {
                CharacterEvidenceView(fact: fact, scope: scope, books: books)
            } label: {
                Label("查看原文 · 第\((scope.volumes.firstIndex(of: fact.book) ?? 0) + 1)卷 第\(fact.chapter + 1)章", systemImage: "book")
            }
            if let other, let target = graph.people.first(where: { $0.id == other }) {
                Button("以\(target.name)为中心") { focus = other; selection = edge.id }
            }
            Button("修正关系") { editing = edge }
        } header: {
            Text(fact.needsReview == true ? "关系证据 · 待确认" : (fact.manual ? "关系证据 · 手工修订" : "关系证据"))
        }
    }
}

private struct RelationEditor: View {
    let link: CharacterGraph.Link
    let save: (String?, String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var text = ""
    @State private var error: String?
    @State private var removing = false

    var body: some View {
        CompatNavigationStack {
            Form {
                Section("原文依据") { Text(verbatim: link.fact.quote) }
                Section("关系对象 · 使用原文中的名字") { TextField("对方姓名", text: $name) }
                Section("关系描述") { TextEditor(text: $text).frame(minHeight: 72) }
                if let error { Text(error).foregroundStyle(NoveliaStyle.danger) }
                Button("解除关联", role: .destructive) { removing = true }
            }
            .navigationTitle("修正关系").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { apply(name) } }
            }
            .alert("解除这条关联？", isPresented: $removing) {
                Button("解除关联", role: .destructive) { apply(nil) }
                Button("取消", role: .cancel) {}
            } message: { Text("原有描述和引文将保留在人物卡的经历中。") }
            .onAppear { name = link.fact.relatedName ?? ""; text = link.fact.text }
        }
    }

    private func apply(_ target: String?) {
        do { try save(target, text); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}
