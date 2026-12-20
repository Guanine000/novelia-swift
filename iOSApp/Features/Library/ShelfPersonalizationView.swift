// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import ImageIO

/// RootView 按小说账号切换本机索引，作品页和书架观察同一实例。
@MainActor final class ShelfPreferences: ObservableObject {
    @Published private(set) var value = ShelfPersonalization()
    @Published var error: String?
    private(set) var scope = ""
    private var files: ShelfFiles?
    private let root: URL

    init(root: URL) { self.root = root }

    func activate(_ account: String) {
        guard scope != account || files == nil else { return }
        scope = account
        let next = ShelfFiles(root: root, scope: account)
        error = nil
        do {
            value = try next.load()
            files = next
        } catch {
            // 索引异常时禁止用空书架覆盖用户已有分组。
            files = nil
            value = ShelfPersonalization()
            self.error = "无法读取本机分组与封面：" + error.localizedDescription
        }
    }

    func photoURL(_ id: String) -> URL? {
        guard case let .photo(key) = value.covers[id] else { return nil }
        return files?.photo(key)
    }

    @discardableResult
    func edit(image: (UUID, Data)? = nil, _ change: (inout ShelfPersonalization) -> Void) -> Bool {
        guard let files else { error = "本机书架不可用，请重新载入。"; return false }
        var next = value
        change(&next)
        do {
            try files.save(next, image: image)
            value = next
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func cover(_ book: Novel, palette: Int?, jpeg: Data?) -> Bool {
        let previous = photoURL(book.id)
        let image = jpeg.map { (UUID(), $0) }
        let ok = edit(image: image) {
            $0.covers[book.id] = image.map { .photo($0.0) } ?? palette.map { .palette($0) }
        }
        if ok, let previous { try? FileManager.default.removeItem(at: previous) }
        return ok
    }
}

enum ShelfPanel: Identifiable {
    case groups, filter, batch, cover(Novel)
    var id: String {
        switch self {
        case .groups: return "groups"
        case .filter: return "filter"
        case .batch: return "batch"
        case .cover(let novel): return novel.id
        }
    }
}

struct ShelfEditor: View {
    @EnvironmentObject private var prefs: ShelfPreferences
    @Environment(\.dismiss) private var dismiss
    let panel: ShelfPanel
    let books: [Novel]
    @State private var name = ""
    @State private var renaming: UUID?
    @State private var deleting: ShelfPersonalization.Group?
    @State private var selection = Set<String>()
    @State private var loadedDraft = false
    @State private var draft = ShelfPersonalization.Filter()
    @State private var sort = ShelfPersonalization.Sort.standard

    var body: some View {
        CompatNavigationStack {
            Group {
                switch panel {
                case .cover(let novel): ShelfCoverEditor(novel: novel)
                case .groups: groups.navigationTitle("本机分组")
                case .filter: filters.navigationTitle("筛选与排序")
                case .batch: batch.navigationTitle("已选 \(selection.count) 本")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .alert("保存失败", isPresented: Binding(get: { prefs.error != nil }, set: { if !$0 { prefs.error = nil } })) {
                Button("好") { prefs.error = nil }
            } message: { Text(prefs.error ?? "") }
        }
    }

    private var groups: some View {
        List {
            Section {
                HStack {
                    TextField("分组名称", text: $name)
                    Button(renaming == nil ? "新建" : "保存") {
                        guard let valid = prefs.value.validName(name, except: renaming) else { return }
                        if prefs.edit({ data in
                            if let id = renaming, let i = data.groups.firstIndex(where: { $0.id == id }) {
                                data.groups[i].name = valid
                            } else { data.groups.append(.init(name: valid)) }
                        }) { name = ""; renaming = nil }
                    }
                    .disabled(prefs.value.validName(name, except: renaming) == nil)
                }
                if renaming != nil { Button("取消重命名") { renaming = nil; name = "" } }
            } footer: { Text("仅当前账号在本机可见。拖动排序，点分组旁的菜单修改名称或删除。") }
            Section {
                ForEach(prefs.value.groups) { group in
                    HStack {
                        Text(group.name)
                        Spacer()
                        Text("\(group.members.count)").foregroundStyle(.secondary)
                        Menu {
                            Button("重命名") { renaming = group.id; name = group.name }
                            Button("删除分组", role: .destructive) { deleting = group }
                        } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                    }
                }
                .onMove { from, to in prefs.edit { $0.groups.move(fromOffsets: from, toOffset: to) } }
            }
        }
        .environment(\.editMode, .constant(.active))
        .alert("删除分组？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { group in
            Button("删除", role: .destructive) {
                prefs.edit { $0.removeGroup(group.id) }
                if renaming == group.id { renaming = nil; name = "" }
            }
            Button("取消", role: .cancel) {}
        } message: { group in Text("只删除「\(group.name)」，保留书籍和网站收藏。") }
    }

    private var filters: some View {
        Form {
            Section {
                Picker("排序", selection: $sort) {
                    ForEach(ShelfPersonalization.Sort.allCases, id: \.self) { Text($0.rawValue) }
                }
                Toggle("仅置顶", isOn: $draft.pinnedOnly)
                Toggle("仅未分组", isOn: $draft.ungrouped)
                    .onValueChange(of: draft.ungrouped) { _, enabled in if enabled { draft.group = nil } }
                if !draft.ungrouped {
                    Picker("本机分组", selection: $draft.group) {
                        Text("全部").tag(UUID?.none)
                        ForEach(prefs.value.groups) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
                Picker("来源", selection: $draft.provider) {
                    Text("全部").tag("")
                    ForEach(Set(books.compactMap(\.providerId) + [draft.provider]).subtracting([""]).sorted(), id: \.self) {
                        Text(NovelProviderMetadata.name($0)).tag($0)
                    }
                }
                Picker("连载状态", selection: $draft.publication) {
                    Text("全部").tag("")
                    ForEach(Set(books.map { ShelfPersonalization.publication($0, catalog: nil) } + ["连载中", "已完结", "短篇", "未知", draft.publication]).subtracting([""]).sorted(), id: \.self) { Text($0) }
                }
                Picker("阅读", selection: $draft.reading) {
                    ForEach(ShelfPersonalization.Filter.Reading.allCases, id: \.self) { Text($0.rawValue) }
                }
                Picker("缓存", selection: $draft.cache) {
                    ForEach(ShelfPersonalization.Filter.Cache.allCases, id: \.self) { Text($0.rawValue) }
                }
            } footer: { Text("筛选当前账号已加载的收藏、历史和缓存。置顶作品始终排在前面。") }
            Button("恢复默认") { draft = .init(); sort = .standard }
        }
        .onAppear {
            // 从系统选择器返回时保留尚未应用的组合条件。
            guard !loadedDraft else { return }
            draft = prefs.value.filter
            sort = prefs.value.sort
            loadedDraft = true
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("应用") { if prefs.edit({ $0.filter = draft; $0.sort = sort }) { dismiss() } }
            }
        }
    }

    private var batch: some View {
        List {
            if books.isEmpty { Text("当前列表没有可管理的作品。").foregroundStyle(.secondary) }
            Button(selection.count == books.count ? "取消全选" : "全选当前结果") {
                selection = selection.count == books.count ? [] : Set(books.map(\.id))
            }.disabled(books.isEmpty)
            ForEach(books) { book in
                Button {
                    if !selection.insert(book.id).inserted { selection.remove(book.id) }
                } label: {
                    Label(book.title, systemImage: selection.contains(book.id) ? "checkmark.circle.fill" : "circle")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 26) {
                Button("置顶") { apply { $0.pinned.formUnion(selection) } }
                Button("取消置顶") { apply { $0.pinned.subtract(selection) } }
                Menu("调整分组") {
                    ForEach(prefs.value.groups) { group in
                        Menu(group.name) {
                            Button("加入分组") { membership(group.id, add: true) }
                            Button("移出分组") { membership(group.id, add: false) }
                        }
                    }
                }.disabled(prefs.value.groups.isEmpty)
            }
            .disabled(selection.isEmpty)
            .padding().frame(maxWidth: .infinity).background(.regularMaterial)
        }
    }

    private func apply(_ change: (inout ShelfPersonalization) -> Void) {
        if prefs.edit(change) { dismiss() }
    }

    private func membership(_ id: UUID, add: Bool) {
        apply { data in
            guard let index = data.groups.firstIndex(where: { $0.id == id }) else { return }
            if add { data.groups[index].members.formUnion(selection) }
            else { data.groups[index].members.subtract(selection) }
        }
    }
}

private struct ShelfCoverEditor: View {
    @EnvironmentObject private var prefs: ShelfPreferences
    @Environment(\.dismiss) private var dismiss
    let novel: Novel
    @State private var image: UIImage?
    @State private var zoom = 1.0
    @State private var x = 0.0
    @State private var y = 0.0
    @State private var palette: Int?
    @State private var invalid = false
    @State private var loading = false
    @State private var reset = false

    // 预览与导出使用同一裁切矩形，偏移限制在图片边界，避免露出空白。
    private func rect(_ image: UIImage) -> CGRect {
        let scale = max(180 / image.size.width, 250 / image.size.height) * zoom
        let width = image.size.width * scale, height = image.size.height * scale
        return CGRect(x: (180 - width) * (1 + x) / 2, y: (250 - height) * (1 + y) / 2, width: width, height: height)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                if let image {
                    let frame = rect(image)
                    Color.clear.frame(width: 180, height: 250)
                        .overlay(alignment: .topLeading) {
                            Image(uiImage: image).resizable().frame(width: frame.width, height: frame.height)
                                .offset(x: frame.minX, y: frame.minY)
                        }.clipped().cornerRadius(6)
                    slider("缩放", $zoom, 1...4)
                    slider("水平", $x, -1...1)
                    slider("垂直", $y, -1...1)
                } else {
                    WebNovelCoverView(novel: novel, width: 180, height: 250, previewPalette: palette, previewDefault: reset)
                }
                CompatPhotosPickerButton(isDisabled: loading, onData: load) { Label("从相册选择", systemImage: "photo") }
                if loading { ProgressView() }
                if invalid { Text("无法读取图片，请选择其他图片。").foregroundStyle(.red) }
                Text("文字封面配色").font(.headline)
                HStack {
                    ForEach(WebNovelCoverView.palettes.indices, id: \.self) { index in
                        Button {
                            palette = index; image = nil; reset = false
                        } label: {
                            Circle().fill(WebNovelCoverView.palettes[index].top).frame(width: 36, height: 36)
                                .overlay { if palette == index { Image(systemName: "checkmark").foregroundStyle(.white) } }
                        }.accessibilityLabel("配色 \(index + 1)")
                    }
                }.disabled(loading)
                Button("恢复默认封面") { reset = true; image = nil; palette = nil }.disabled(loading)
            }.padding()
        }
        .navigationTitle("自定义封面")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save() }.disabled(loading || (!reset && palette == nil && image == nil))
            }
        }
    }

    private func slider(_ title: String, _ binding: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack { Text(title); Slider(value: binding, in: range).accessibilityLabel(title) }
    }

    private func load(_ data: Data) {
        loading = true
        Task {
            let decoded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 2048
                      ] as CFDictionary) else { return nil }
                return UIImage(cgImage: cg)
            }.value
            loading = false
            invalid = decoded == nil
            guard let decoded else { return }
            image = decoded; palette = nil; reset = false; zoom = 1; x = 0; y = 0
        }
    }

    private func save() {
        var jpeg: Data?
        if let image {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 250), format: format)
            jpeg = renderer.jpegData(withCompressionQuality: 0.9) { _ in image.draw(in: rect(image)) }
        }
        if prefs.cover(novel, palette: palette, jpeg: jpeg) { dismiss() }
    }
}
