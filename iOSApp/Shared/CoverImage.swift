import CryptoKit
import ImageIO
import SwiftUI
import UIKit

/// 轻小说封面同时缓存在内存（缩小采样用于显示）和磁盘中，
/// 避免列表滚动时重复下载或闪现占位图。
final class CoverImageLoader: @unchecked Sendable {
    static let shared = CoverImageLoader()

    /// 最大封面显示尺寸为 112 × 154 pt；480 px 足以覆盖 3× 分辨率。
    private static let maxPixelSize: CGFloat = 480
    private static let maxDiskBytes = 150 * 1024 * 1024
    private static let maxDiskAge: TimeInterval = 30 * 24 * 60 * 60

    private let memory = NSCache<NSURL, UIImage>()
    private let directory: URL
    private let session: URLSession
    private let lock = NSLock()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    init(directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CoverImages", isDirectory: true),
         session: URLSession = NoveliaECHController.shared.session) {
        self.directory = directory
        self.session = session
        memory.totalCostLimit = 48 * 1024 * 1024
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Task.detached(priority: .background) { Self.prune(directory) }
    }

    /// 同步查询内存缓存，使已缓存的封面在首帧即可显示。
    func cachedImage(for url: URL) -> UIImage? {
        memory.object(forKey: memoryKey(url, maxPixelSize: Self.maxPixelSize))
    }

    /// 同步查询内存与磁盘缓存（不发起网络请求），供分页阅读器首屏零延迟出图。
    func cachedImage(for url: URL, maxPixelSize: CGFloat) -> UIImage? {
        let key = memoryKey(url, maxPixelSize: maxPixelSize)
        if let cached = memory.object(forKey: key) { return cached }
        guard !url.isFileURL else {
            guard let image = Self.downsampledFile(url, maxPixelSize: maxPixelSize) else { return nil }
            store(image, for: url, maxPixelSize: maxPixelSize)
            return image
        }
        let file = directory.appendingPathComponent(Self.filename(for: url))
        guard FileManager.default.fileExists(atPath: file.path),
              let image = Self.downsampledFile(file, maxPixelSize: maxPixelSize) else { return nil }
        store(image, for: url, maxPixelSize: maxPixelSize)
        return image
    }

    /// 获取远程图片的原始字节与推断 MIME 类型，复用 ECH 会话、Pixiv Referer 与磁盘缓存。
    func rawData(for url: URL) async -> (data: Data, mediaType: String)? {
        if url.isFileURL {
            guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
            return (data, Self.sniffMediaType(data))
        }
        let file = directory.appendingPathComponent(Self.filename(for: url))
        if let cached = try? Data(contentsOf: file), !cached.isEmpty {
            return (cached, Self.sniffMediaType(cached))
        }
        var request = URLRequest(url: url)
        if let referer = ChapterIllustration.referer(for: url) {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        guard let (downloaded, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              !downloaded.isEmpty else { return nil }
        try? downloaded.write(to: file, options: .atomic)
        return (downloaded, Self.sniffMediaType(downloaded))
    }

    private static func sniffMediaType(_ data: Data) -> String {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 8, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 { return "image/png" }
        if bytes.count >= 3, bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46 { return "image/gif" }
        if bytes.count >= 12, bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 { return "image/webp" }
        return "image/jpeg"
    }

    func image(for url: URL) async -> UIImage? {
        await image(for: url, maxPixelSize: Self.maxPixelSize)
    }

    /// 封面与正文插图共用磁盘上的原始字节和 ECH 会话。内存按显示尺寸分开。
    /// 只有 `i.pximg.net` 会附带 Pixiv Referer。
    func image(for url: URL, maxPixelSize: CGFloat) async -> UIImage? {
        let key = memoryKey(url, maxPixelSize: maxPixelSize)
        if let cached = memory.object(forKey: key) { return cached }
        let flightKey = "\(url.absoluteString)#\(Int(maxPixelSize.rounded()))"
        let task: Task<UIImage?, Never> = lock.withLock {
            if let existing = inFlight[flightKey] { return existing }
            let task = Task.detached(priority: .userInitiated) { [self] in
                await load(url, maxPixelSize: maxPixelSize)
            }
            inFlight[flightKey] = task
            return task
        }
        let image = await task.value
        lock.withLock { inFlight[flightKey] = nil }
        return image
    }

    private func load(_ url: URL, maxPixelSize: CGFloat) async -> UIImage? {
        if url.isFileURL {
            guard let image = Self.downsampledFile(url, maxPixelSize: maxPixelSize) else { return nil }
            store(image, for: url, maxPixelSize: maxPixelSize)
            return image
        }
        let file = directory.appendingPathComponent(Self.filename(for: url))
        var data = try? Data(contentsOf: file)
        if data == nil {
            var request = URLRequest(url: url)
            if let referer = ChapterIllustration.referer(for: url) {
                request.setValue(referer, forHTTPHeaderField: "Referer")
            }
            guard let (downloaded, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  !downloaded.isEmpty else { return nil }
            data = downloaded
            try? downloaded.write(to: file, options: .atomic)
        }
        guard let data, let image = Self.downsampled(data, maxPixelSize: maxPixelSize) else { return nil }
        store(image, for: url, maxPixelSize: maxPixelSize)
        return image
    }

    private func store(_ image: UIImage, for url: URL, maxPixelSize: CGFloat) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        memory.setObject(image, forKey: memoryKey(url, maxPixelSize: maxPixelSize), cost: cost)
    }

    private func memoryKey(_ url: URL, maxPixelSize: CGFloat) -> NSURL {
        guard Int(maxPixelSize.rounded()) != Int(Self.maxPixelSize.rounded()) else { return url as NSURL }
        var parts = URLComponents()
        parts.scheme = "novelia-image"
        parts.host = "cache"
        parts.queryItems = [
            URLQueryItem(name: "u", value: url.absoluteString),
            URLQueryItem(name: "s", value: String(Int(maxPixelSize.rounded())))
        ]
        return (parts.url ?? url) as NSURL
    }

    private static func filename(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func downsampled(_ data: Data, maxPixelSize: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return thumbnail(source, maxPixelSize: maxPixelSize)
    }

    private static func downsampledFile(_ url: URL, maxPixelSize: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return thumbnail(source, maxPixelSize: maxPixelSize)
    }

    private static func thumbnail(_ source: CGImageSource, maxPixelSize: CGFloat) -> UIImage? {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    /// 先移除超过 30 天的封面，再按从旧到新淘汰，直到文件夹不超过 150 MB。
    private static func prune(_ directory: URL) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        var entries = files.compactMap { url -> (url: URL, date: Date, size: Int)? in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
        }.sorted { $0.date < $1.date }
        let cutoff = Date().addingTimeInterval(-maxDiskAge)
        var total = entries.reduce(0) { $0 + $1.size }
        while let oldest = entries.first, oldest.date < cutoff || total > maxDiskBytes {
            try? FileManager.default.removeItem(at: oldest.url)
            total -= oldest.size
            entries.removeFirst()
        }
    }
}

/// 从 `CoverImageLoader` 加载封面，加载中或失败时显示 `placeholder`。
struct CoverImage<Placeholder: View>: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var loaded: (url: URL, image: UIImage)?

    var body: some View {
        // 用 Color.clear 锁定布局尺寸，避免宽图或方图经 scaledToFill() 撑破网格列宽并挤占邻列点击热区。
        Color.clear
            .overlay {
                if let image = currentImage {
                    Group {
                        if contentMode == .fit {
                            Image(uiImage: image).resizable().scaledToFit()
                        } else {
                            Image(uiImage: image).resizable().scaledToFill()
                        }
                    }
                    .transition(.opacity)
                } else {
                    placeholder()
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .task(id: url) {
                guard let url, loaded?.url != url else { return }
                if let image = await CoverImageLoader.shared.image(for: url) {
                    withAnimation(.easeOut(duration: 0.16)) {
                        loaded = (url, image)
                    }
                }
            }
    }

    private var currentImage: UIImage? {
        guard let url else { return nil }
        if let loaded, loaded.url == url { return loaded.image }
        return CoverImageLoader.shared.cachedImage(for: url)
    }
}
