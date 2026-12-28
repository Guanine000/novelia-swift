import SwiftUI
import UIKit

// MARK: - 全书阅读完读卡片

/// 完读分享卡预览与导出：4:5 封面海报，支持米白书纸／夜读墨纸。
/// 预览与分享图走同一套 UIGraphicsImageRenderer 绘制，保证衬线字体与版式一致，兼容 iOS 15+。
struct LibraryCompletionCardSheet: View {
    enum CardTheme: String, CaseIterable, Identifiable {
        case paper
        case ink
        var id: String { rawValue }
        var title: String { self == .paper ? "米白书纸" : "夜读墨纸" }
    }

    let book: LibraryBook
    let hash: String?
    let readingStatus: LibraryReadingStatus
    let bookStatus: LibraryBookStatus
    let coverFitMode: LibraryBookCoverFitMode
    let wordCount: Int?
    let statistics: ReadingBookStatistics?
    var allowsMarkAsRead: Bool = false
    var onMarkAsRead: (() -> Void)? = nil
    var secondaryActionTitle: String? = nil
    var onSecondaryAction: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var theme: CardTheme = .paper
    @State private var markedRead = false
    @State private var loadedCover: UIImage?
    @State private var exportedImage: UIImage?

    private var isCompleted: Bool {
        markedRead || bookStatus == .completed
            || (book.format == .txt ? readingStatus.hasReachedTXTEnd : (readingStatus.fraction ?? 0) >= 0.98)
    }

    private var readingTimeSummary: String? {
        guard let statistics else { return nil }
        let total = statistics.seconds
        guard total >= 60 else { return nil }
        let hours = Int(total) / 3600
        let minutes = (Int(total) % 3600) / 60
        let days = statistics.days.values.filter { $0 >= 60 }.count
        let durationText = hours > 0 ? "\(hours) 小时 \(minutes) 分钟" : "\(minutes) 分钟"
        return days > 1 ? "\(durationText) · \(days) 天" : durationText
    }

    private static let recordDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy.MM.dd"
        return formatter
    }()

    private var recordDateText: String {
        let date = readingStatus.lastReadAt ?? Date()
        return Self.recordDateFormatter.string(from: date)
    }

    var body: some View {
        CompatNavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    cardPreview
                        .padding(.horizontal, 20)
                        .padding(.top, 12)

                    Picker("卡片风格", selection: $theme) {
                        ForEach(CardTheme.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 20)

                    if allowsMarkAsRead {
                        markAsReadControl
                            .padding(.horizontal, 20)
                    }

                    if let secondaryActionTitle, let onSecondaryAction {
                        Button(action: onSecondaryAction) {
                            Label(secondaryActionTitle, systemImage: "arrow.triangle.2.circlepath")
                                .font(.body)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 20)
                    }

                    Button {
                        exportedImage = renderCardImage()
                    } label: {
                        Label("分享或保存完读卡", systemImage: "square.and.arrow.up")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(NoveliaStyle.brandGreen, in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                }
            }
            .background(NoveliaStyle.paper.ignoresSafeArea())
            .navigationTitle("阅读完读卡")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                if let url = book.coverURL {
                    loadedCover = await CoverImageLoader.shared.image(for: url)
                }
            }
            .compatSheet(isPresented: Binding(get: { exportedImage != nil }, set: { if !$0 { exportedImage = nil } })) {
                if let exportedImage {
                    LibraryShareActivityView(items: [exportedImage])
                }
            }
        }
    }

    private var markAsReadControl: some View {
        Group {
            if markedRead || bookStatus == .completed {
                Label("已标记为“读过”", systemImage: "checkmark.circle.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(NoveliaStyle.brandGreen)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Button {
                    markedRead = true
                    onMarkAsRead?()
                } label: {
                    Label("标记为“读过”", systemImage: "checkmark.circle")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(NoveliaStyle.brandGreen)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .tint(NoveliaStyle.brandGreen)
            }
        }
        .accessibilityLabel((markedRead || bookStatus == .completed) ? "已标记为读过" : "标记为读过")
    }

    /// 预览直接使用导出图，避免 SwiftUI 与 Core Graphics 两套版式或字体不一致。
    private var cardPreview: some View {
        Image(uiImage: renderCardImage())
            .resizable()
            .aspectRatio(Self.canvasSize.width / Self.canvasSize.height, contentMode: .fit)
            .shadow(color: Color.black.opacity(theme == .ink ? 0.35 : 0.12), radius: 16, x: 0, y: 8)
            .accessibilityLabel(previewAccessibilityLabel)
    }

    private var previewAccessibilityLabel: String {
        let author = book.author.isEmpty ? "未知作者" : book.author
        let status = isCompleted ? "已读完" : "阅读记录"
        return "\(book.title)，\(author)，\(status) \(recordDateText)"
    }

    // MARK: - 导出绘制（1080 × 1350，4:5）

    private static let canvasSize = CGSize(width: 1080, height: 1350)

    /// 使用 CoreGraphics / UIKit 渲染高清分享图，iOS 15 与 iOS 17 输出一致。
    private func renderCardImage() -> UIImage {
        let width = Self.canvasSize.width
        let height = Self.canvasSize.height
        let isDark = theme == .ink
        let bgColor = isDark
            ? UIColor(red: 28 / 255, green: 28 / 255, blue: 31 / 255, alpha: 1)
            : UIColor(red: 247 / 255, green: 242 / 255, blue: 232 / 255, alpha: 1)
        let fgColor = isDark
            ? UIColor(red: 240 / 255, green: 240 / 255, blue: 240 / 255, alpha: 1)
            : UIColor(red: 36 / 255, green: 33 / 255, blue: 31 / 255, alpha: 1)
        let mutedColor = isDark
            ? UIColor(red: 158 / 255, green: 158 / 255, blue: 158 / 255, alpha: 1)
            : UIColor(red: 115 / 255, green: 110 / 255, blue: 102 / 255, alpha: 1)
        let accentColor = UIColor(red: 56 / 255, green: 143 / 255, blue: 107 / 255, alpha: 1)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        return renderer.image { context in
            let cg = context.cgContext
            bgColor.setFill()
            cg.fill(CGRect(x: 0, y: 0, width: width, height: height))

            if isDark {
                drawInkVignette(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            } else {
                drawPaperTexture(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            }

            let margin: CGFloat = 48
            let borderRect = CGRect(x: margin, y: margin, width: width - margin * 2, height: height - margin * 2)
            let borderPath = UIBezierPath(roundedRect: borderRect, cornerRadius: 36)
            let borderBlend: CGFloat = isDark ? 0.28 : 0.22
            mutedColor.withAlphaComponent(borderBlend).setStroke()
            borderPath.lineWidth = 2
            borderPath.stroke()

            let coverSize = CGSize(width: 460, height: 690)
            let coverRect = CGRect(
                x: (width - coverSize.width) / 2,
                y: 88,
                width: coverSize.width,
                height: coverSize.height
            )
            drawCover(in: coverRect, context: cg, isDark: isDark)

            let centerPara = NSMutableParagraphStyle()
            centerPara.alignment = .center
            centerPara.lineBreakMode = .byTruncatingTail
            centerPara.lineSpacing = 4

            let titleFont = Self.serifFont(ofSize: 48, weight: .bold)
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: titleFont,
                .foregroundColor: fgColor,
                .paragraphStyle: centerPara,
            ]
            let textWidth: CGFloat = width - 192
            let titleMaxHeight: CGFloat = titleFont.lineHeight * 2 + 8
            let titleBound = (book.title as NSString).boundingRect(
                with: CGSize(width: textWidth, height: titleMaxHeight),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: titleAttrs,
                context: nil
            )
            let titleHeight = min(titleMaxHeight, ceil(titleBound.height))
            let titleRect = CGRect(x: 96, y: 834, width: textWidth, height: titleHeight)
            (book.title as NSString).draw(in: titleRect, withAttributes: titleAttrs)

            let author = book.author.isEmpty ? "未知作者" : book.author
            let authorFont = Self.serifFont(ofSize: 28, weight: .regular)
            let authorY = max(890, titleRect.maxY + 12)
            let authorAttrs: [NSAttributedString.Key: Any] = [
                .font: authorFont,
                .foregroundColor: mutedColor,
                .paragraphStyle: centerPara,
            ]
            let authorRect = CGRect(x: 96, y: authorY, width: textWidth, height: ceil(authorFont.lineHeight))
            (author as NSString).draw(in: authorRect, withAttributes: authorAttrs)

            let statusText = isCompleted
                ? "已读完  ·  \(recordDateText)"
                : "阅读记录  ·  \(recordDateText)"
            let statusFont = UIFont.monospacedDigitSystemFont(ofSize: 24, weight: .medium)
            let statusAttrs: [NSAttributedString.Key: Any] = [
                .font: statusFont,
                .foregroundColor: accentColor,
                .paragraphStyle: centerPara,
            ]
            let statusY = max(935, authorRect.maxY + 22)
            let statusRect = CGRect(x: 96, y: statusY, width: textWidth, height: ceil(statusFont.lineHeight))
            (statusText as NSString).draw(in: statusRect, withAttributes: statusAttrs)

            var cursorY = statusRect.maxY
            if !isCompleted, !readingStatus.detail.isEmpty {
                let progressFont = UIFont.systemFont(ofSize: 22, weight: .regular)
                let progressAttrs: [NSAttributedString.Key: Any] = [
                    .font: progressFont,
                    .foregroundColor: mutedColor,
                    .paragraphStyle: centerPara,
                ]
                let progressRect = CGRect(x: 96, y: cursorY + 8, width: textWidth, height: ceil(progressFont.lineHeight))
                (readingStatus.detail as NSString).draw(in: progressRect, withAttributes: progressAttrs)
                cursorY = progressRect.maxY
            }

            var stats: [(String, String)] = []
            if let wordCount {
                stats.append(("全书字数", BookWordCount.format(wordCount)))
            }
            if let readingTimeSummary {
                stats.append(("阅读时长", readingTimeSummary))
            }
            if !stats.isEmpty {
                let statsY = max(994, cursorY + 30)
                drawStats(stats, y: statsY, canvasWidth: width, fg: fgColor, muted: mutedColor)
            }

            let footerY: CGFloat = 1194
            mutedColor.withAlphaComponent(0.28).setFill()
            cg.fill(CGRect(x: 96, y: footerY, width: width - 192, height: 2))

            let wordmarkColor = mutedColor.blend(with: accentColor, fraction: 0.35)
            let wordmarkAttrs: [NSAttributedString.Key: Any] = [
                .font: Self.serifFont(ofSize: 32, weight: .regular),
                .foregroundColor: wordmarkColor,
            ]
            let wordmark = "Novelia" as NSString
            let wordmarkSize = wordmark.size(withAttributes: wordmarkAttrs)
            wordmark.draw(
                at: CGPoint(x: (width - wordmarkSize.width) / 2, y: 1220),
                withAttributes: wordmarkAttrs
            )
        }
    }

    private func drawCover(in rect: CGRect, context cg: CGContext, isDark: Bool) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 16)
        cg.saveGState()
        let shadowColor = UIColor.black.withAlphaComponent(isDark ? 0.55 : 0.28).cgColor
        cg.setShadow(offset: CGSize(width: 0, height: 18), blur: 28, color: shadowColor)
        (isDark ? UIColor.black : UIColor(white: 0.25, alpha: 1)).setFill()
        path.fill()
        cg.restoreGState()

        cg.saveGState()
        path.addClip()
        if let cover = loadedCover {
            let fill = isDark ? UIColor(white: 0.12, alpha: 1) : UIColor(red: 236 / 255, green: 230 / 255, blue: 218 / 255, alpha: 1)
            fill.setFill()
            cg.fill(rect)
            let drawRect = aspectRect(imageSize: cover.size, in: rect, fit: coverFitMode == .fit)
            cover.draw(in: drawRect)
        } else {
            UIColor(red: 52 / 255, green: 86 / 255, blue: 72 / 255, alpha: 1).setFill()
            cg.fill(rect)
            let glyph = typographicGlyph(for: book.title)
            if !glyph.isEmpty {
                let font = Self.serifFont(ofSize: 220, weight: .regular)
                let para = NSMutableParagraphStyle()
                para.alignment = .center
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: UIColor(red: 236 / 255, green: 230 / 255, blue: 218 / 255, alpha: 1),
                    .paragraphStyle: para,
                ]
                let size = (glyph as NSString).size(withAttributes: attrs)
                let origin = CGPoint(
                    x: rect.midX - size.width / 2,
                    y: rect.midY - size.height / 2
                )
                (glyph as NSString).draw(at: origin, withAttributes: attrs)
            }
        }
        cg.restoreGState()
    }

    private func typographicGlyph(for title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "" }
        return String(first)
    }

    private func drawStats(
        _ stats: [(String, String)],
        y: CGFloat,
        canvasWidth: CGFloat,
        fg: UIColor,
        muted: UIColor
    ) {
        let labelFont = UIFont.systemFont(ofSize: 24, weight: .regular)
        let valueFont = UIFont.monospacedDigitSystemFont(ofSize: 36, weight: .semibold)
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: labelFont,
            .foregroundColor: muted,
        ]
        let valueAttrs: [NSAttributedString.Key: Any] = [
            .font: valueFont,
            .foregroundColor: fg,
        ]
        let measured: [(String, String, CGFloat)] = stats.map { label, value in
            let width = max(
                (label as NSString).size(withAttributes: labelAttrs).width,
                (value as NSString).size(withAttributes: valueAttrs).width
            )
            return (label, value, width)
        }
        let contentLeft: CGFloat = 96
        let contentWidth = canvasWidth - 192
        let slotWidth = contentWidth / CGFloat(measured.count)
        for (index, item) in measured.enumerated() {
            let slotMid = contentLeft + slotWidth * (CGFloat(index) + 0.5)
            let x = slotMid - item.2 / 2
            (item.0 as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: labelAttrs)
            (item.1 as NSString).draw(at: CGPoint(x: x, y: y + 34), withAttributes: valueAttrs)
        }
    }

    private func drawPaperTexture(_ cg: CGContext, in rect: CGRect) {
        // 极淡的暖色罩，避免纯平色块。
        UIColor(red: 1, green: 0.97, blue: 0.90, alpha: 0.06).setFill()
        cg.fill(rect)
        Self.paperGrain.draw(in: rect, blendMode: .softLight, alpha: 0.22)
    }

    private func drawInkVignette(_ cg: CGContext, in rect: CGRect) {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let endRadius = hypot(rect.width, rect.height) / 2
        let colors = [
            UIColor.black.withAlphaComponent(0).cgColor,
            UIColor.black.withAlphaComponent(0.18).cgColor,
        ] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.35, 1]) else {
            return
        }
        cg.saveGState()
        cg.drawRadialGradient(
            gradient,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: endRadius,
            options: [.drawsAfterEndLocation]
        )
        cg.restoreGState()
    }

    private func aspectRect(imageSize: CGSize, in container: CGRect, fit: Bool) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return container }
        let sx = container.width / imageSize.width
        let sy = container.height / imageSize.height
        let scale = fit ? min(sx, sy) : max(sx, sy)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(
            x: container.midX - w / 2,
            y: container.midY - h / 2,
            width: w,
            height: h
        )
    }

    private static func serifFont(ofSize size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(.serif) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }

    /// 固定种子的细纸纹，导出结果可复现，幅度控制在约 ±3/255。
    private static let paperGrain: UIImage = {
        let width = 1080
        let height = 1350
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var seed: UInt32 = 0x4E564C41
        for i in 0..<(width * height) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let delta = Int((seed >> 24) % 7) - 3
            let gray = UInt8(clamping: 128 + delta)
            let o = i * 4
            pixels[o] = gray
            pixels[o + 1] = gray
            pixels[o + 2] = UInt8(clamping: 128 + delta - 1)
            pixels[o + 3] = 255
        }
        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData),
              let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else {
            return UIImage()
        }
        return UIImage(cgImage: cgImage)
    }()
}

private extension UIColor {
    func blend(with other: UIColor, fraction: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        guard getRed(&r1, green: &g1, blue: &b1, alpha: &a1),
              other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2) else {
            return self
        }
        let t = max(0, min(1, fraction))
        return UIColor(
            red: r1 + (r2 - r1) * t,
            green: g1 + (g2 - g1) * t,
            blue: b1 + (b2 - b1) * t,
            alpha: a1 + (a2 - a1) * t
        )
    }
}

struct LibraryShareActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
