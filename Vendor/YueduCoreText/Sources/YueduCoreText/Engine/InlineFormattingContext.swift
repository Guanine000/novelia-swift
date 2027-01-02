import CoreGraphics
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// Used first-line constraints after BlockLayout resolves authored values.
/// The full positive indent is preserved even when it exhausts the interval;
/// InlineLayout then emits one overflowing atomic/grapheme unit to progress.
struct InlineFirstLineConstraint: Equatable {
    let textIndent: CGFloat
    /// The block's lines start at the right: the indent is taken there.
    var rightToLeft = false

    static let none = InlineFirstLineConstraint(textIndent: 0)

    var isActive: Bool { textIndent != 0 }

    func apply(to interval: InlineInterval) -> InlineInterval {
        guard isActive else { return interval }
        return InlineInterval(
            lineX: interval.lineX + (rightToLeft ? 0 : textIndent),
            lineWidth: max(0, interval.lineWidth - textIndent),
            leftIntrusion: interval.leftIntrusion,
            rightIntrusion: interval.rightIntrusion
        )
    }
}

/// Immutable inputs for one inline formatting context. The containing inline
/// size is resolved by the block-formatting owner before InlineLayout shapes or
/// breaks any content. Phase 4E0 intentionally has no first-line modifier;
/// text-indent is introduced only after geometry parity is proven.
struct InlineFormattingContext {
    let containingInlineSize: CGFloat
    let rootFontSize: CGFloat
    let lineHeight: CGFloat?
    let writingMode: ReaderWritingMode
    let sourceText: String
    let fontResolver: (([String], Int, Bool, CGFloat) -> PlatformFont?)?
    let floatContext: FloatContext?
    let blockOffsetY: CGFloat
    /// The container content box's inline origin in FloatContext coordinates;
    /// float exclusions are projected into local coordinates from it.
    let inlineOffsetX: CGFloat
    let firstLineConstraint: InlineFirstLineConstraint
    let paragraphStyle: ComputedStyle?
    let fontCache: InlineFontCache?
    /// The book's CJK typography (`BrowserLayoutConfig.cjkTypographyStyle`).
    let cjkTypographyStyle: CJKTypographyStyle?
    /// List markers on this context's first line (`BlockBox.listMarkers`).
    let listMarkers: [ListMarker]

    init(
        containingInlineSize: CGFloat,
        rootFontSize: CGFloat,
        lineHeight: CGFloat?,
        writingMode: ReaderWritingMode,
        sourceText: String,
        fontResolver: (([String], Int, Bool, CGFloat) -> PlatformFont?)?,
        floatContext: FloatContext?,
        blockOffsetY: CGFloat,
        inlineOffsetX: CGFloat = 0,
        firstLineConstraint: InlineFirstLineConstraint = .none,
        paragraphStyle: ComputedStyle? = nil,
        fontCache: InlineFontCache? = nil,
        cjkTypographyStyle: CJKTypographyStyle? = nil,
        listMarkers: [ListMarker] = []
    ) {
        self.containingInlineSize = containingInlineSize
        self.rootFontSize = rootFontSize
        self.lineHeight = lineHeight
        self.writingMode = writingMode
        self.sourceText = sourceText
        self.fontResolver = fontResolver
        self.floatContext = floatContext
        self.blockOffsetY = blockOffsetY
        self.inlineOffsetX = inlineOffsetX
        self.firstLineConstraint = firstLineConstraint
        self.paragraphStyle = paragraphStyle
        self.fontCache = fontCache
        self.cjkTypographyStyle = cjkTypographyStyle
        self.listMarkers = listMarkers
    }

    var baseInterval: InlineInterval {
        InlineInterval(
            lineX: 0,
            lineWidth: containingInlineSize,
            leftIntrusion: 0,
            rightIntrusion: 0
        )
    }

    func baseAvailableInterval(y: CGFloat, height: CGFloat) -> InlineInterval {
        floatContext?.availableInterval(
            y: y, height: height,
            inlineRange: inlineOffsetX ..< (inlineOffsetX + containingInlineSize)
        ) ?? baseInterval
    }

    func availableInterval(
        y: CGFloat,
        height: CGFloat,
        isFirstLine: Bool
    ) -> InlineInterval {
        let interval = baseAvailableInterval(y: y, height: height)
        return isFirstLine ? firstLineConstraint.apply(to: interval) : interval
    }
}
