//
//  PlatformGraphics.swift
//  YueduCoreText
//
//  The two places where drawing differs between UIKit and AppKit: making a bitmap image and
//  making a CGContext the current context for UIKit/AppKit drawing calls (color fills, paths,
//  attributed strings). On iOS each is the UIKit call the package made before.
//

import CoreGraphics
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

public enum PlatformGraphics {
    /// Runs `body` with `context`, in top-left, y-down coordinates, as the current context.
    public static func withCurrentContext(_ context: CGContext, _ body: () -> Void) {
        #if canImport(UIKit)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        body()
        #else
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        body()
        #endif
    }

    /// An image of `size` points drawn by `draw` in top-left, y-down coordinates. `scale` is
    /// pixels per point; nil is the screen's on iOS, as `UIGraphicsImageRendererFormat()` has
    /// it, and 2 on macOS, which has no one screen scale: pass the window's there.
    public static func image(size: CGSize, scale: CGFloat? = nil, opaque: Bool = false, draw: () -> Void) -> PlatformImage {
        #if canImport(UIKit)
        let format = UIGraphicsImageRendererFormat()
        if let scale { format.scale = scale }
        format.opaque = opaque
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in draw() }
        #else
        let scale = scale ?? 2
        let width = max(1, Int((size.width * scale).rounded(.up)))
        let height = max(1, Int((size.height * scale).rounded(.up)))
        let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: alpha.rawValue) else { return NSImage(size: size) }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        withCurrentContext(context, draw)
        guard let cgImage = context.makeImage() else { return NSImage(size: size) }
        return NSImage(cgImage: cgImage, size: size)
        #endif
    }

    /// `image` with its pixels standing for `scale` pixels per point, so its size in points
    /// is its pixel size divided by `scale`. Its orientation is kept.
    public static func image(_ image: PlatformImage, scale: CGFloat) -> PlatformImage {
        #if canImport(UIKit)
        if let cgImage = image.cgImage {
            return PlatformImage(cgImage: cgImage, scale: scale, orientation: image.imageOrientation)
        }
        guard let ciImage = image.ciImage else { return image }
        return PlatformImage(ciImage: ciImage, scale: scale, orientation: image.imageOrientation)
        #else
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        return NSImage(cgImage: cgImage, size: CGSize(width: CGFloat(cgImage.width) / scale,
                                                      height: CGFloat(cgImage.height) / scale))
        #endif
    }
}
