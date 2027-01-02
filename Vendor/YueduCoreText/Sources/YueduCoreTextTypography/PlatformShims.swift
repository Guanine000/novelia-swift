//
//  PlatformShims.swift
//  YueduCoreTextTypography
//
//  Where UIKit and AppKit spell the same operation differently, the package calls one helper
//  here. On iOS each helper is the UIKit call the code made before, so iOS behaviour does not
//  change; on macOS it is the closest AppKit or Core Text equivalent. They are public so the
//  app's own drawing code bridges UIKit and AppKit through the same helpers.
//

import CoreText
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

extension PlatformFont {
    /// A font for `descriptor` at `size`. `UIFont(descriptor:size:)` never fails; on macOS
    /// `NSFont(descriptor:size:)` can, so Core Text resolves the descriptor there the way
    /// UIKit does, falling back to a substitute font instead of nil.
    public static func resolving(_ descriptor: PlatformFontDescriptor, size: CGFloat) -> PlatformFont {
        #if canImport(UIKit)
        PlatformFont(descriptor: descriptor, size: size)
        #else
        CTFontCreateWithFontDescriptor(descriptor as CTFontDescriptor, size, nil) as PlatformFont
        #endif
    }
}

extension PlatformColor {
    /// The colour's extended-sRGB channels, or nil for a colour that has none (a pattern).
    /// UIKit's `getRed` converts and reports failure; AppKit's raises unless the colour is
    /// converted first.
    public func platformRGBA() -> (red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat)? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        #if canImport(UIKit)
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        #else
        guard let rgb = usingColorSpace(.extendedSRGB) else { return nil }
        rgb.getRed(&r, green: &g, blue: &b, alpha: &a)
        #endif
        return (r, g, b, a)
    }
}

extension PlatformFontDescriptor {
    /// The descriptor's PostScript name; UIKit's is never nil, AppKit's can be.
    public var platformPostscriptName: String {
        #if canImport(UIKit)
        postscriptName
        #else
        postscriptName ?? ""
        #endif
    }

    /// The descriptor with `traits`, or nil where UIKit has no font with them. AppKit always
    /// returns a descriptor and leaves the substitution to font resolution.
    public func withSymbolicTraitsIfAvailable(_ traits: SymbolicTraits) -> PlatformFontDescriptor? {
        withSymbolicTraits(traits)
    }
}

#if !canImport(UIKit) && canImport(AppKit)
extension NSFontDescriptor.SymbolicTraits {
    /// UIKit's names for the traits the package reads.
    public static var traitBold: Self { .bold }
    public static var traitItalic: Self { .italic }
}

extension NSFontDescriptor.FeatureKey {
    /// UIKit's names for the feature keys; the strings are the same Core Text keys.
    public static var type: Self { .typeIdentifier }
    public static var selector: Self { .selectorIdentifier }
}
#endif

#if canImport(UIKit)
public typealias PlatformRectCorner = UIRectCorner
#elseif canImport(AppKit)
/// UIKit's `UIRectCorner`, which AppKit lacks: which corners of a rectangle a path rounds.
public struct PlatformRectCorner: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let topLeft = PlatformRectCorner(rawValue: 1 << 0)
    public static let topRight = PlatformRectCorner(rawValue: 1 << 1)
    public static let bottomLeft = PlatformRectCorner(rawValue: 1 << 2)
    public static let bottomRight = PlatformRectCorner(rawValue: 1 << 3)
    public static let allCorners: PlatformRectCorner = [.topLeft, .topRight, .bottomLeft, .bottomRight]
}

extension NSEdgeInsets {
    /// UIKit's `UIEdgeInsets.zero`.
    public static var zero: NSEdgeInsets { NSEdgeInsetsZero }
}

extension NSBezierPath {
    /// UIKit's `UIBezierPath(roundedRect:cornerRadius:)`.
    public convenience init(roundedRect rect: CGRect, cornerRadius: CGFloat) {
        self.init(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
    }

    /// UIKit's `UIBezierPath(roundedRect:byRoundingCorners:cornerRadii:)`, in the y-down
    /// coordinates the package draws in: `topLeft` is the corner at the smallest x and y.
    public convenience init(roundedRect rect: CGRect, byRoundingCorners corners: PlatformRectCorner, cornerRadii: CGSize) {
        let rx = min(cornerRadii.width, rect.width / 2), ry = min(cornerRadii.height, rect.height / 2)
        func radius(_ corner: PlatformRectCorner) -> CGSize {
            corners.contains(corner) ? CGSize(width: rx, height: ry) : .zero
        }
        let path = CGMutablePath()
        let tl = radius(.topLeft), tr = radius(.topRight), br = radius(.bottomRight), bl = radius(.bottomLeft)
        path.move(to: CGPoint(x: rect.minX + tl.width, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - tr.width, y: rect.minY))
        Self.addCorner(to: path, center: CGPoint(x: rect.maxX - tr.width, y: rect.minY + tr.height), radii: tr, from: -.pi / 2)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br.height))
        Self.addCorner(to: path, center: CGPoint(x: rect.maxX - br.width, y: rect.maxY - br.height), radii: br, from: 0)
        path.addLine(to: CGPoint(x: rect.minX + bl.width, y: rect.maxY))
        Self.addCorner(to: path, center: CGPoint(x: rect.minX + bl.width, y: rect.maxY - bl.height), radii: bl, from: .pi / 2)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl.height))
        Self.addCorner(to: path, center: CGPoint(x: rect.minX + tl.width, y: rect.minY + tl.height), radii: tl, from: .pi)
        path.closeSubpath()
        self.init(cgPath: path)
    }

    /// A quarter ellipse turning clockwise in y-down coordinates from `angle`.
    private static func addCorner(to path: CGMutablePath, center: CGPoint, radii: CGSize, from angle: CGFloat) {
        guard radii.width > 0, radii.height > 0 else { return }
        let transform = CGAffineTransform(translationX: center.x, y: center.y).scaledBy(x: radii.width, y: radii.height)
        path.addArc(center: .zero, radius: 1, startAngle: angle, endAngle: angle + .pi / 2, clockwise: false,
                    transform: transform)
    }

    /// UIKit's `UIBezierPath.addLine(to:)`.
    public func addLine(to point: CGPoint) { line(to: point) }
}
#endif
