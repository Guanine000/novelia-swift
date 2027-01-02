import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

extension CJKTypography {
    /// Squeezes adjacent punctuation as CLREQ and JLREQ allow.
    ///
    /// CLREQ ("Adjustment of adjacent punctuation marks",
    /// #h-adjustment_of_adjacent_punctuation_marks): whatever the text's overall style,
    /// when a bracket meets another punctuation mark, or brackets repeat, the pair's 2 em
    /// shrink to 1.5 em, and the squeeze keeps each bracket against the text it encloses.
    /// Fixed marks never shrink ("Punctuation width adjustment",
    /// #punctuation_width_adjustment): ：；？！ in vertical text everywhere, and ？！ in
    /// Taiwan and Hong Kong's horizontal text.
    ///
    /// The half em comes first from the blank between the two marks, then, for Chinese,
    /// from the bracket's far side: ？」 loses 」's trailing blank, as nothing may push
    /// into a fixed ？. JLREQ §3.1.4 squeezes only between the marks, and keeps its middle
    /// dots and dividing marks whole: ？」 stays 2 em, while 。」 and ：「 lose the blank
    /// between them.
    ///
    /// Blanks come from the ink of the font that draws each mark, where the position
    /// pass leaves it, so a squeeze never overlaps ink. The squeeze is kerning: an
    /// advance shrinks, no ink moves within its square. Line start and end trimming
    /// (CLREQ allows it) is not done.
    public static func applySpacing(to text: NSMutableAttributedString, style: CJKTypographyStyle,
                                    vertical: Bool, in range: NSRange? = nil) {
        let whole = range ?? NSRange(location: 0, length: text.length)
        for squeeze in adjacentPairs(in: text, range: whole, style: style, vertical: vertical).squeezes {
            CJKTypography.addKern(-squeeze.amount, to: squeeze.range, in: text)
        }
    }

    /// Gives up blank space around the punctuation of `range` so that a line that is
    /// `overflow` points too long fits, and answers whether it did. Nothing changes when the
    /// punctuation cannot give that much.
    ///
    /// CLREQ and JLREQ (§3.8, "Line Adjustment") both shorten a line by reducing the blank
    /// half of its punctuation before anything else. Each mark keeps 0.08 em of each blank
    /// and gives up at most 0.5 em in all, the amounts the Reader app's own engine settled on
    /// for its comment badges (`ReviewBubbleLineFit`); every mark gives the same share of
    /// what it can. Blank an adjacent pair already took (`applySpacing`) is not given twice,
    /// and fixed marks give none. A mark's leading blank is taken from the character before
    /// it, so the first character of `range` keeps its own.
    ///
    /// For a client that must keep something on a line, such as a badge after a paragraph's
    /// last character; a line breaker never shortens lines this way on its own.
    @discardableResult
    public static func compressPunctuation(in text: NSMutableAttributedString, range: NSRange,
                                           by overflow: CGFloat, style: CJKTypographyStyle,
                                           vertical: Bool) -> Bool {
        guard overflow > 0 else { return true }
        guard range.length > 0, NSMaxRange(range) <= text.length else { return false }
        // The pairs a mark at either edge forms with text outside the range spent blank too.
        let context = NSRange(location: max(0, range.location - 2),
                              length: min(text.length, NSMaxRange(range) + 2) - max(0, range.location - 2))
        let pairs = adjacentPairs(in: text, range: context, style: style, vertical: vertical)
        var units = [unichar](repeating: 0, count: range.length)
        (text.string as NSString).getCharacters(&units, range: range)
        var rooms: [(range: NSRange, amount: CGFloat)] = []
        for offset in units.indices {
            guard let mark = CJKSpacing.punctuationClass(units[offset]),
                  !mark.isFixed(style: style, vertical: vertical) else { continue }
            let index = range.location + offset
            guard let body = CJKSpacing.body(at: index, in: text, style: style, vertical: vertical) else { continue }
            let keep = 0.08 * body.size
            var left = 0.5 * body.size
            let trailing = min(left, max(0, body.trailing - pairs.usedTrailing[index, default: 0] - keep))
            if trailing > 0 {
                rooms.append((NSRange(location: index, length: 1), trailing))
                left -= trailing
            }
            if let before = CJKTypography.characterBefore(index, in: text), before.location >= range.location,
               Self.kernShortens(before, in: text) {
                let leading = min(left, max(0, body.leading - pairs.usedLeading[index, default: 0] - keep))
                if leading > 0 { rooms.append((before, leading)) }
            }
        }
        let total = rooms.reduce(CGFloat(0)) { $0 + $1.amount }
        guard total >= overflow else { return false }
        let share = overflow / total
        for room in rooms {
            CJKTypography.addKern(-room.amount * share, to: room.range, in: text)
        }
        return true
    }

    /// Whether a kern on `range` shortens the line: not on a box the client sized (a picture's
    /// or a ruby's U+FFFC, its run delegate's width) nor on a format character, which has no
    /// advance to give.
    private static func kernShortens(_ range: NSRange, in text: NSAttributedString) -> Bool {
        let unit = (text.string as NSString).character(at: range.location)
        guard unit != 0xFFFC,
              text.attribute(NSAttributedString.Key(kCTRunDelegateAttributeName as String), at: range.location,
                             effectiveRange: nil) == nil,
              let scalar = Unicode.Scalar(unit) else { return range.length == 2 }
        return ![.format, .control].contains(scalar.properties.generalCategory)
    }

    /// The squeezes adjacent punctuation takes in `whole`, and the blank before and after
    /// each mark's ink they spend. A blank can serve two pairs: 「's leading blank in 。「？ is
    /// first part of the gap after 。, then the room 「 moves back into, so it is spent once.
    static func adjacentPairs(in text: NSAttributedString, range whole: NSRange, style: CJKTypographyStyle,
                              vertical: Bool)
        -> (squeezes: [(range: NSRange, amount: CGFloat)], usedLeading: [Int: CGFloat], usedTrailing: [Int: CGFloat]) {
        var usedLeading: [Int: CGFloat] = [:], usedTrailing: [Int: CGFloat] = [:]
        // Each squeeze: the character whose advance shrinks, by how much.
        var squeezes: [(range: NSRange, amount: CGFloat)] = []
        guard whole.length > 1 else { return (squeezes, usedLeading, usedTrailing) }
        var units = [unichar](repeating: 0, count: whole.length)
        (text.string as NSString).getCharacters(&units, range: whole)
        guard units.contains(where: { CJKSpacing.punctuationClass($0)?.isBracket == true }) else {
            return (squeezes, usedLeading, usedTrailing)
        }
        for offset in 0..<(units.count - 1) {
            guard let a = CJKSpacing.punctuationClass(units[offset]),
                  let b = CJKSpacing.punctuationClass(units[offset + 1]),
                  a.isBracket || b.isBracket else { continue }
            let index = whole.location + offset
            guard let first = CJKSpacing.body(at: index, in: text, style: style, vertical: vertical),
                  let second = CJKSpacing.body(at: index + 1, in: text, style: style, vertical: vertical)
            else { continue }
            let fixedFirst = a.isFixed(style: style, vertical: vertical)
            let fixedSecond = b.isFixed(style: style, vertical: vertical)
            let em = max(first.size, second.size)
            // Never ink against ink.
            let margin = 0.02 * em
            var need = max(0, first.advance + second.advance - 1.5 * em)
            guard need > 0.01 * em else { continue }
            let trailingRoom = fixedFirst ? 0 : max(0, first.trailing - usedTrailing[index, default: 0])
            let leadingRoom = fixedSecond ? 0 : max(0, second.leading - usedLeading[index + 1, default: 0])
            let between = min(need, max(0, trailingRoom + leadingRoom - margin))
            if between > 0 {
                squeezes.append((NSRange(location: index, length: 1), between))
                // The first mark's blank first: no later pair can use it.
                let fromTrailing = min(between, trailingRoom)
                usedTrailing[index, default: 0] += fromTrailing
                usedLeading[index + 1, default: 0] += between - fromTrailing
                need -= between
            }
            guard need > 0.01 * em, style != .japanese else { continue }
            if b == .closing, !fixedSecond {
                let far = min(need, max(0, second.trailing - usedTrailing[index + 1, default: 0] - margin))
                if far > 0 {
                    squeezes.append((NSRange(location: index + 1, length: 1), far))
                    usedTrailing[index + 1, default: 0] += far
                }
            } else if a == .opening, !fixedFirst, let before = CJKTypography.characterBefore(index, in: text),
                      before.location >= whole.location {
                let far = min(need, max(0, first.leading - usedLeading[index, default: 0] - margin))
                if far > 0 {
                    squeezes.append((before, far))
                    usedLeading[index, default: 0] += far
                }
            }
        }
        return (squeezes, usedLeading, usedTrailing)
    }
}

/// The classes CLREQ and JLREQ squeeze by, and each mark's blank sides.
enum CJKSpacing {
    enum PunctuationClass: Equatable {
        case opening, closing, stop, comma, middle, dividing

        var isBracket: Bool { self == .opening || self == .closing }

        /// CLREQ's fixed marks, and JLREQ's middle dots and dividing marks, which keep
        /// their spaces in these pairs.
        func isFixed(style: CJKTypographyStyle, vertical: Bool) -> Bool {
            switch self {
            case .middle: return vertical || style == .japanese
            case .dividing: return vertical || style == .traditional || style == .japanese
            default: return false
            }
        }
    }

    /// JLREQ's classes (Appendix A): cl-01 opening brackets, cl-02 closing brackets,
    /// cl-04 dividing punctuation, cl-05 middle dots, cl-06 full stops, cl-07 commas.
    /// Quotation marks are brackets; set in a proportional font they are too narrow to
    /// need a squeeze, and in a full-width one they squeeze like 「」.
    static func punctuationClass(_ unit: unichar) -> PunctuationClass? {
        switch unit {
        // 「『（【〔〖《〈［｛〘〚｟ ‘“«〝
        case 0x300C, 0x300E, 0xFF08, 0x3010, 0x3014, 0x3016, 0x300A, 0x3008, 0xFF3B, 0xFF5B, 0x3018, 0x301A, 0xFF5F,
             0x2018, 0x201C, 0x00AB, 0x301D:
            return .opening
        // 」』）】〕〗》〉］｝〙〛｠ ’”»〞〟
        case 0x300D, 0x300F, 0xFF09, 0x3011, 0x3015, 0x3017, 0x300B, 0x3009, 0xFF3D, 0xFF5D, 0x3019, 0x301B, 0xFF60,
             0x2019, 0x201D, 0x00BB, 0x301E, 0x301F:
            return .closing
        case 0x3002, 0xFF0E: return .stop
        case 0x3001, 0xFF0C: return .comma
        case 0xFF1A, 0xFF1B, 0x30FB: return .middle
        case 0xFF1F, 0xFF01: return .dividing
        default: return nil
        }
    }

    /// A mark's square and the blanks either side of its ink, in points.
    struct Body {
        let size: CGFloat
        let advance: CGFloat
        let leading: CGFloat
        let trailing: CGFloat
    }

    /// The mark at `index` as it will be drawn: in the font that draws it, in its
    /// language, upright or on its side as the orientation pass will set it, and where
    /// the position pass puts it.
    static func body(at index: Int, in text: NSAttributedString, style: CJKTypographyStyle, vertical: Bool) -> Body? {
        let attributes = text.attributes(at: index, effectiveRange: nil)
        guard attributes[CJKTypography.runDelegate] == nil,
              let font = attributes[.font].flatMap(CJKTypography.ctFont) else { return nil }
        let unit = (text.string as NSString).character(at: index)
        guard let drawing = CJKPunctuation.drawingFont(for: unit, in: font) else { return nil }
        let language = attributes[CJKTypography.language] as? String
        let character = String(utf16CodeUnits: [unit], count: 1)
        // A mark on its side keeps its horizontal glyph, turned with the line: its
        // extent along the column is its horizontal one.
        let upright = vertical && CJKTypography.isUpright(character, at: index, in: text)
        guard let ink = PunctuationPlacement.position(of: character, in: drawing, language: language ?? "",
                                                      vertical: upright) else { return nil }
        let moved = CJKPunctuation.placedMarks.contains(unit)
            ? CJKPunctuation.correction(for: unit, in: drawing, language: language, style: style, vertical: vertical)?.along ?? 0
            : 0
        let size = CTFontGetSize(drawing)
        return Body(size: size, advance: ink.advance * size,
                    leading: max(0, ink.inkStart + moved) * size,
                    trailing: max(0, ink.advance - ink.inkEnd - moved) * size)
    }
}
