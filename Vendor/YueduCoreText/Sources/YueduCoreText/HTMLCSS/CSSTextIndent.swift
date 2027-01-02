import CoreGraphics
import Foundation

/// Single-value CSS text indentation. CSS-wide values resolve in the cascade.
///
/// Keep unsupported authored values in the computed style instead of silently
/// dropping them: the layout capability scanner and the document admission
/// gate both consume this exact representation, so an unsupported declaration
/// can never leak into geometry as an accidental zero indent.
public enum CSSTextIndent: Equatable, Sendable {
    case length(CSSLength)
    case unsupported

    public static let initial = CSSTextIndent.length(.px(0))

    /// Parses signed zero/px/pt/em/rem/percentage values, and a `calc()` sum of them
    /// (`CSSLengthResolver.parseCalc`): a host indents N characters spaced by its own letter
    /// spacing with `calc(Nem + N×spacing px)`. Other multi-token extensions remain
    /// explicitly unsupported.
    public static func parse(_ raw: String) -> CSSTextIndent {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("calc(") {
            guard let sum = CSSLengthResolver.parseCalc(value) else { return .unsupported }
            return .length(sum)
        }
        guard !value.isEmpty,
              value.split(whereSeparator: { $0.isWhitespace }).count == 1 else {
            return .unsupported
        }

        if let number = numericValue(value), number == 0,
           !value.contains(where: { $0.isLetter }),
           !value.hasSuffix("%") {
            return .length(.px(0))
        }

        let parsed: CSSLength?
        if value.hasSuffix("rem") {
            parsed = numericLength(value, suffixCount: 3, make: CSSLength.rem)
        } else if value.hasSuffix("px") {
            parsed = numericLength(value, suffixCount: 2, make: CSSLength.px)
        } else if value.hasSuffix("pt") {
            parsed = numericLength(value, suffixCount: 2, make: CSSLength.pt)
        } else if value.hasSuffix("em") {
            parsed = numericLength(value, suffixCount: 2, make: CSSLength.em)
        } else if value.hasSuffix("%") {
            parsed = numericLength(value, suffixCount: 1) { .percent($0 / 100) }
        } else {
            parsed = nil
        }

        guard let parsed else {
            return .unsupported
        }
        return .length(parsed)
    }

    /// Invalid declarations do not replace earlier valid declarations. Legal
    /// extensions outside this engine's subset remain visible to admission.
    static func declaration(_ raw: String) -> CSSTextIndent? {
        let parsed = parse(raw)
        if parsed != .unsupported { return parsed }
        let v = raw.lowercased()
        if v == "revert" || v == "revert-layer" || v.contains("hanging") || v.contains("each-line") || v.contains("calc(")
            || v.range(of: #"^[+-]?[0-9.]+(ex|ch|vw|vh|cm|mm|in|pc)$"#, options: .regularExpression) != nil {
            return .unsupported
        }
        return nil
    }

    public var hasPositiveSpecifiedValue: Bool {
        guard case .length(let length) = self,
              let magnitude = length.nonNegativeMagnitude else {
            return false
        }
        return magnitude > 0
    }

    private static func numericValue(_ token: String) -> CGFloat? {
        guard let value = Double(token), value.isFinite else { return nil }
        return CGFloat(value)
    }

    private static func numericLength(
        _ token: String,
        suffixCount: Int,
        make: (CGFloat) -> CSSLength
    ) -> CSSLength? {
        let numberToken = String(token.dropLast(suffixCount))
        guard let value = numericValue(numberToken) else { return nil }
        return make(value)
    }
}

private extension CSSLength {
    var nonNegativeMagnitude: CGFloat? {
        let value: CGFloat
        switch self {
        case .px(let candidate), .pt(let candidate), .em(let candidate),
             .rem(let candidate), .percent(let candidate),
             .vh(let candidate), .vw(let candidate):
            value = candidate
        case .auto, .calc:
            return nil
        }
        return value >= 0 && value.isFinite ? value : nil
    }
}

extension CSSTextIndent {
    /// The computed value: `em`, `rem` and `pt` become px against the declaring element's font
    /// size, as CSS computes a length before it inherits; in a `calc()` sum a percentage stays
    /// for layout, which knows the line's width.
    ///
    /// `characterSpacing` is the host's letter spacing when the indent counts it
    /// (`BrowserLayoutConfig.letterSpacesTextIndent`), else 0: each character of a positive
    /// indent then advances its em plus the spacing.
    func resolvedAtElement(fontSize: CGFloat, rootFontSize: CGFloat, characterSpacing: CGFloat = 0) -> CSSTextIndent {
        guard case .length(let length) = self else { return self }
        func spacing(over characters: CGFloat) -> CGFloat {
            characters > 0 && fontSize > 0 ? characters * characterSpacing : 0
        }
        let clamp = { (value: CGFloat) in
            min(max(value, -CSSLengthResolver.maximumLength), CSSLengthResolver.maximumLength)
        }
        switch length {
        case .em, .rem, .pt:
            guard let pixels = CSSLengthResolver.resolve(length, emBase: fontSize, remBase: rootFontSize,
                                                         percentBase: 0) else { return self }
            if case .pt = length { return .length(.px(pixels)) }
            return .length(.px(clamp(pixels + spacing(over: pixels / fontSize))))
        case .calc(var sum):
            let characters = sum.em * fontSize + sum.rem * rootFontSize
            sum.px += characters + spacing(over: characters / fontSize)
            sum.em = 0
            sum.rem = 0
            if sum.percent == 0, sum.vh == 0, sum.vw == 0 { return .length(.px(clamp(sum.px))) }
            return .length(.calc(sum))
        default:
            return self
        }
    }
}
