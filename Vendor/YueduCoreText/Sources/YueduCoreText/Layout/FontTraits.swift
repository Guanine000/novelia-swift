import CoreText
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

public enum FontTraits {
    public static func syntheticBoldAttributes(
        for font: PlatformFont,
        isBoldRequested: Bool
    ) -> [NSAttributedString.Key: Any] {
        guard isBoldRequested,
              !font.fontDescriptor.symbolicTraits.contains(.traitBold),
              !supportsVariableWeight(font)
        else { return [:] }
        // A uniform stroke thickens horizontal strokes as well, which reads
        // far heavier on CJK than WebKit's horizontal-offset double draw.
        return [BrowserTextAttributes.syntheticBoldOffset: font.pointSize / 36 as NSNumber]
    }

    public static func boldVersion(of font: PlatformFont, size: CGFloat) -> PlatformFont {
        if font.fontDescriptor.symbolicTraits.contains(.traitBold) {
            return font
        }
        if let descriptor = font.fontDescriptor.withSymbolicTraitsIfAvailable(.traitBold) {
            return preservingFamily(font, resolved: PlatformFont.resolving(descriptor, size: size))
        }
        // Synthetic bold for fonts without native bold face
        let attrs: [PlatformFontDescriptor.AttributeName: Any] = [
            .traits: [PlatformFontDescriptor.TraitKey.weight: PlatformFont.Weight.bold]
        ]
        return preservingFamily(
            font,
            resolved: PlatformFont.resolving(font.fontDescriptor.addingAttributes(attrs), size: size)
        )
    }

    private static func preservingFamily(_ requested: PlatformFont, resolved: PlatformFont) -> PlatformFont {
        resolved.familyName == requested.familyName ? resolved : requested
    }

    private static func supportsVariableWeight(_ font: PlatformFont) -> Bool {
        guard let axes = CTFontCopyVariationAxes(font as CTFont) as? [[CFString: Any]] else {
            return false
        }
        return axes.contains { axis in
            guard let identifier = axis[kCTFontVariationAxisIdentifierKey] as? NSNumber else {
                return false
            }
            // OpenType `wght` is encoded as the four-character tag 0x77676874.
            return identifier.uint32Value == 0x7767_6874
        }
    }

    public static func synthesizedObliqueFont(from font: PlatformFont, slant: CGFloat = 0.2) -> PlatformFont {
        var matrix = CGAffineTransform(a: 1, b: 0, c: slant, d: 1, tx: 0, ty: 0)
        let ctFont = CTFontCreateWithFontDescriptor(
            font.fontDescriptor as CTFontDescriptor, font.pointSize, &matrix
        )
        return ctFont as PlatformFont
    }
}
