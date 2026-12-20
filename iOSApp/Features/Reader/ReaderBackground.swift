import SwiftUI
import UIKit
import UniformTypeIdentifiers
import ImageIO

@MainActor
final class ReaderBackgroundStore: ObservableObject {
    private enum CachedImage {
        case image(UIImage)
        case missing
    }

    @Published private(set) var revision = 0
    private var images: [String: CachedImage] = [:]
    private let defaults: UserDefaults
    private let directory: URL
    init(defaults: UserDefaults = .standard, directory: URL? = nil) {
        self.defaults = defaults
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ReaderBackgrounds", isDirectory: true)
    }
    private func key(_ dark: Bool, _ field: String) -> String { "readerBackground.\(dark ? "dark" : "light").\(field)" }
    func mode(dark: Bool) -> String { defaults.string(forKey: key(dark, "mode")) ?? "default" }
    func hex(dark: Bool) -> String { defaults.string(forKey: key(dark, "color")) ?? (dark ? "19191C" : "FAF7F0") }
    func color(dark: Bool, fallback: Color) -> Color { mode(dark: dark) == "default" ? fallback : AppThemeColor.color(fromHex: hex(dark: dark)) }
    func setMode(_ mode: String, dark: Bool) { defaults.set(mode, forKey: key(dark, "mode")); defaults.set(Date(), forKey: key(dark, "updatedAt")); revision += 1 }
    func setColor(_ color: Color, dark: Bool) { defaults.set(AppThemeColor.hex(from: color), forKey: key(dark, "color")); setMode("color", dark: dark) }
    func imageURL(dark: Bool, landscape: Bool = false) -> URL {
        directory.appendingPathComponent("\(dark ? "dark" : "light")\(landscape ? "-landscape" : "").jpg")
    }
    func image(dark: Bool, landscape: Bool = false) -> UIImage? {
        guard mode(dark: dark) == "image" else { return nil }
        let cacheKey = "\(dark)-\(landscape)"
        if let cached = images[cacheKey] {
            switch cached {
            case .image(let image): return image
            case .missing: return nil
            }
        }
        if let image = UIImage(contentsOfFile: imageURL(dark: dark, landscape: landscape).path) {
            images[cacheKey] = .image(image)
            return image
        }
        // 缓存缺失结果，避免仅配置单向背景图时在横竖屏重绘期间反复于主线程读盘。
        images[cacheKey] = .missing
        return nil
    }
    func importImage(_ data: Data, dark: Bool, landscape: Bool = false) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048
              ] as CFDictionary),
              let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.9) else {
            throw NSError(domain: "ReaderBackground", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法读取这张图片，请选择其他图片。"])
        }
        let url = imageURL(dark: dark, landscape: landscape)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jpeg.write(to: url, options: .atomic)
        images["\(dark)-\(landscape)"] = .image(UIImage(cgImage: cg))
        setMode("image", dark: dark)
    }
    func restoreDefaultColor(dark: Bool) {
        defaults.removeObject(forKey: key(dark, "color"))
        setMode(mode(dark: dark) == "color" ? "default" : mode(dark: dark), dark: dark)
    }
    func restoreDefaults(dark: Bool) throws {
        for landscape in [false, true] {
            let url = imageURL(dark: dark, landscape: landscape)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
        defaults.removeObject(forKey: key(dark, "color"))
        images.removeAll()
        setMode("default", dark: dark)
    }
    func removeImage(dark: Bool, landscape: Bool = false) throws {
        let url = imageURL(dark: dark, landscape: landscape)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        images["\(dark)-\(landscape)"] = .missing
        defaults.set(Date(), forKey: key(dark, "updatedAt")); revision += 1
    }
}

struct ReaderBackgroundView: View {
    @EnvironmentObject private var store: ReaderBackgroundStore
    let dark: Bool
    let fallback: Color
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                store.color(dark: dark, fallback: fallback)
                if let image = store.image(dark: dark, landscape: geometry.size.width > geometry.size.height) {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct ReaderBackgroundSettingsView: View {
    @EnvironmentObject private var store: ReaderBackgroundStore
    @State private var dark = false
    @State private var landscape = false
    @State private var importing = false
    @State private var error: String?
    @State private var busy = false

    private var hasCurrentImage: Bool {
        store.image(dark: dark, landscape: landscape) != nil
    }

    private var currentHexText: String {
        "#\(store.hex(dark: dark).uppercased())"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                MeCardSection(title: "实时预览") {
                    VStack(spacing: 10) {
                        ReaderBackgroundView(dark: dark, fallback: dark ? .black : NoveliaStyle.paper)
                            .overlay {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("第一章 · 序曲")
                                        .font(.system(size: 11, weight: .semibold))
                                        .opacity(0.6)
                                    Text("阅读背景预览")
                                        .font(.system(size: 16, weight: .semibold, design: .serif))
                                    Text("晨光穿过长廊，正文在此呈现清晰舒适的对比。")
                                        .font(.system(size: 12, design: .serif))
                                        .lineSpacing(3)
                                        .opacity(0.88)
                                }
                                .foregroundStyle(dark ? Color(white: 0.92) : Color(red: 0.15, green: 0.17, blue: 0.20))
                                .padding(14)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            }
                            .frame(width: landscape ? 256 : 152, height: landscape ? 152 : 232)
                            .clipShape(RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium, style: .continuous)
                                    .strokeBorder(NoveliaStyle.hairline, lineWidth: 0.75)
                            )

                        Text("\(dark ? "深色模式" : "浅色模式") · \(landscape ? "横屏" : "竖屏")")
                            .font(NoveliaStyle.fontCaption)
                            .foregroundStyle(NoveliaStyle.muted)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .padding(.horizontal, 14)
                }

                MeCardSection(title: "模式与类型") {
                    VStack(spacing: 12) {
                        Picker("配置模式", selection: $dark) {
                            Text("浅色模式").tag(false)
                            Text("深色模式").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .disabled(busy)

                        Picker("背景类型", selection: Binding(
                            get: { store.mode(dark: dark) },
                            set: { store.setMode($0, dark: dark) }
                        )) {
                            Text("默认").tag("default")
                            Text("自定义颜色").tag("color")
                            Text("图片").tag("image")
                        }
                        .pickerStyle(.segmented)
                        .disabled(busy)
                    }
                    .padding(14)
                }

                MeCardSection(title: "自定义颜色") {
                    HStack(spacing: 12) {
                        MeIconBadge(systemImage: "paintpalette", tint: .teal)
                        ColorPicker(selection: Binding(
                            get: { AppThemeColor.color(fromHex: store.hex(dark: dark)) },
                            set: { store.setColor($0, dark: dark) }
                        ), supportsOpacity: false) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("自定义背景颜色")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(NoveliaStyle.ink)
                                Text(currentHexText)
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundStyle(NoveliaStyle.muted)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)

                    MeRowDivider()

                    Button {
                        NoveliaHaptics.light()
                        store.restoreDefaultColor(dark: dark)
                        error = nil
                    } label: {
                        MeNavigationRow(
                            title: "恢复默认颜色",
                            systemImage: "arrow.counterclockwise",
                            iconTint: NoveliaStyle.muted,
                            showsChevron: false
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                }

                MeCardSection(title: "背景图片") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("图片方向", selection: $landscape) {
                            Text("竖屏").tag(false)
                            Text("横屏").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .disabled(busy)

                        Text(hasCurrentImage ? "当前方向已设置自定义背景图片" : "当前方向未设置图片，将回退使用背景颜色")
                            .font(NoveliaStyle.fontCaption)
                            .foregroundStyle(hasCurrentImage ? NoveliaStyle.brandGreen : NoveliaStyle.muted)
                    }
                    .padding(14)

                    MeRowDivider()

                    CompatPhotosPickerButton(isDisabled: busy, onData: { data in
                        let target = dark
                        let targetLandscape = landscape
                        busy = true
                        error = nil
                        Task {
                            defer { busy = false }
                            do { try store.importImage(data, dark: target, landscape: targetLandscape) }
                            catch { self.error = error.localizedDescription }
                        }
                    }) {
                        MeNavigationRow(
                            title: "从照片选择图片",
                            systemImage: "photo.on.rectangle",
                            iconTint: NoveliaStyle.brandGreen
                        )
                    }
                    .buttonStyle(.plain)

                    MeRowDivider()

                    Button {
                        importing = true
                    } label: {
                        MeNavigationRow(
                            title: "从文件导入图片",
                            systemImage: "folder",
                            iconTint: .blue
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)

                    MeRowDivider()

                    Button(role: .destructive) {
                        do {
                            try store.removeImage(dark: dark, landscape: landscape)
                            error = nil
                        } catch {
                            self.error = error.localizedDescription
                        }
                    } label: {
                        HStack(spacing: 12) {
                            MeIconBadge(systemImage: "trash", tint: NoveliaStyle.danger)
                            Text("移除当前方向图片")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(NoveliaStyle.danger)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(busy || !hasCurrentImage)
                }

                VStack(alignment: .leading, spacing: 10) {
                    MeCardSection(title: "重置") {
                        Button(role: .destructive) {
                            do {
                                try store.restoreDefaults(dark: dark)
                                error = nil
                            } catch {
                                self.error = error.localizedDescription
                            }
                        } label: {
                            HStack(spacing: 12) {
                                MeIconBadge(systemImage: "arrow.uturn.backward.circle", tint: NoveliaStyle.danger)
                                Text("恢复当前模式默认背景")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(NoveliaStyle.danger)
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                    }

                    if busy {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在导入…")
                                .font(NoveliaStyle.fontCaption)
                                .foregroundStyle(NoveliaStyle.muted)
                        }
                        .padding(.horizontal, 8)
                    }
                    if let error {
                        Text(error)
                            .font(NoveliaStyle.fontCaption)
                            .foregroundStyle(NoveliaStyle.danger)
                            .padding(.horizontal, 8)
                    }

                    MeSectionFooter(text: "默认：使用阅读器内置底色，不显示自定义颜色或图片，已导入图片仍保留。恢复默认颜色只重置颜色；恢复当前模式默认背景会清除该模式的颜色和两张图片。浅色和深色分别保存，随阅读器外观切换。竖屏与横屏图片分别保存；未设置当前方向图片时使用背景颜色。图片居中裁剪填满阅读区域；请选择与文字有足够对比的背景。设置应用于在线小说、TXT和EPUB，保存在本机。")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 28)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .compatNavigationBarPaperBackground(NoveliaStyle.paper)
        .navigationTitle("阅读背景")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            do {
                let url = try result.get()
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                try store.importImage(Data(contentsOf: url), dark: dark, landscape: landscape)
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

@MainActor
extension ReaderBackgroundStore {
    func syncSnapshot(dark: Bool) throws -> SyncedReaderBackground {
        func hash(_ landscape: Bool) throws -> String? {
            let url = imageURL(dark: dark, landscape: landscape)
            return FileManager.default.fileExists(atPath: url.path) ? try FileContentHash.sha256(url) : nil
        }
        return try SyncedReaderBackground(mode: mode(dark: dark), color: hex(dark: dark), portraitHash: hash(false), landscapeHash: hash(true), updatedAt: defaults.object(forKey: key(dark, "updatedAt")) as? Date ?? .distantPast)
    }
    func applySync(_ value: SyncedReaderBackground, dark: Bool, files: [String: URL]) throws {
        guard value.updatedAt > (defaults.object(forKey: key(dark, "updatedAt")) as? Date ?? .distantPast) else { return }
        guard ["default", "color", "image"].contains(value.mode), value.color.count == 6, value.color.allSatisfy(\.isHexDigit) else { return }
        for (landscape, hash) in [(false, value.portraitHash), (true, value.landscapeHash)] {
            let target = imageURL(dark: dark, landscape: landscape)
            if let hash {
                guard let file = files[hash], UIImage(contentsOfFile: file.path) != nil else { throw CocoaError(.fileReadCorruptFile) }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data(contentsOf: file).write(to: target, options: .atomic)
            } else if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        }
        defaults.set(value.mode, forKey: key(dark, "mode")); defaults.set(value.color, forKey: key(dark, "color"))
        defaults.set(value.updatedAt, forKey: key(dark, "updatedAt")); images.removeAll(); revision += 1
    }
}
