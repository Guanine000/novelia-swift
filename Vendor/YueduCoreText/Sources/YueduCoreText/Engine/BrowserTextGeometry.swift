import CoreText
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// Selection, annotations and narration all consume the shaped display text.
/// No second layout is performed for hit testing.
public enum BrowserTextGeometry {
    public static func rects(in list: DisplayList, range: NSRange) -> [CGRect] {
        list.items.compactMap { item in
            guard case .text(let text) = item else { return nil }
            let part = NSIntersectionRange(text.sourceRange, range)
            guard part.length > 0 else { return nil }
            // A 縦中横 cell reads as one character of its column: any of it is the cell, as
            // wide as the column.
            if let column = text.columnOfCell { return column }
            return glyphRect(of: text, part: part)
        }
    }

    /// The glyphs of `part`, a range inside `text`: as tall as the text's line and as long as
    /// the glyphs along it.
    private static func glyphRect(of text: DisplayTextItem, part: NSRange) -> CGRect? {
        guard case .linear(let shapedRange) = text.sourceMapping,
              let line = text.ctLine else { return text.rect.rawValue }
        let start = shapedRange.location + part.location - text.sourceRange.location
        let end = start + part.length
        let lineRange = CTLineGetStringRange(line)
        guard start >= lineRange.location, end <= lineRange.location + lineRange.length else { return nil }
        let origin = physicalOrigin(line, shapedRange: shapedRange)
        let a = GlyphBoundary.offset(line, at: start) - origin
        let b = GlyphBoundary.offset(line, at: end) - origin
        if text.writingMode == .verticalRTL {
            return CGRect(x: text.rect.minX, y: text.rect.minY + min(a, b),
                          width: text.rect.width, height: max(1, abs(b - a)))
        }
        return CGRect(x: text.rect.minX + min(a, b), y: text.rect.minY,
                      width: max(1, abs(b - a)), height: text.rect.height)
    }

    public static func range(at point: CGPoint, in list: DisplayList, source: NSString, nearest: Bool = false) -> NSRange? {
        let texts = list.items.compactMap { item -> DisplayTextItem? in
            guard case .text(let text) = item, text.sourceRange.length > 0 else { return nil }
            return text
        }
        let target = texts.reversed().first { $0.hitRect.contains(point) } ?? (nearest ? texts.min {
            distance(point, to: $0.hitRect) < distance(point, to: $1.hitRect)
        } : nil)
        guard let text = target else { return nil }
        guard case .linear(let shapedRange) = text.sourceMapping,
              let line = text.ctLine else { return text.sourceRange }
        let origin = physicalOrigin(line, shapedRange: shapedRange)
        // Across a 縦中横 cell's column, the cell's glyphs are what is under the finger.
        let column = text.columnOfCell
        let finger = column == nil ? point
            : CGPoint(x: min(max(point.x, text.rect.minX), text.rect.maxX), y: text.rect.midY)
        let along = text.writingMode == .horizontal ? finger.x - text.rect.minX : finger.y - text.rect.minY
        let shaped = GlyphBoundary.index(line, at: along + origin)
        guard shaped != kCFNotFound else { return nil }
        let offset = min(NSMaxRange(text.sourceRange) - 1,
                         max(text.sourceRange.location, text.sourceRange.location + shaped - shapedRange.location))
        guard offset >= 0, offset < source.length else { return nil }
        // CTLine returns an insertion position (often the next character in
        // the right half of a glyph). Selection needs the glyph under the
        // finger, including the complete UTF-16 cluster for emoji.
        let candidate = source.rangeOfComposedCharacterSequence(at: offset)
        let previous = source.rangeOfComposedCharacterSequence(at: max(0, offset - 1))
        for range in [candidate, previous] {
            if column != nil {
                // A cell's every character is selected as the whole column: which one is under
                // the finger is told by its glyphs.
                let part = NSIntersectionRange(text.sourceRange, range)
                if part.length > 0, glyphRect(of: text, part: part)?.contains(finger) == true { return range }
            } else if rects(in: list, range: range).contains(where: { $0.contains(point) }) {
                return range
            }
        }
        return candidate
    }

    public static func caret(at offset: Int, isEnd: Bool, in list: DisplayList) -> CGPoint? {
        let character = max(0, offset - (isEnd ? 1 : 0))
        for item in list.items {
            guard case .text(let text) = item,
                  NSLocationInRange(character, text.sourceRange),
                  case .linear(let shapedRange) = text.sourceMapping,
                  let line = text.ctLine else { continue }
            let index = shapedRange.location + offset - text.sourceRange.location
            if let column = text.columnOfCell {
                // A caret in a 縦中横 cell is one of its column's: across it, at the cell's
                // characters' share of its height.
                let share = CGFloat(offset - text.sourceRange.location) / CGFloat(max(1, text.sourceRange.length))
                return CGPoint(x: isEnd ? column.minX : column.maxX, y: column.minY + share * column.height)
            }
            if text.writingMode == .verticalRTL {
                return CGPoint(x: isEnd ? text.rect.minX : text.rect.maxX,
                    y: text.rect.minY + GlyphBoundary.offset(line, at: index) - physicalOrigin(line, shapedRange: shapedRange))
            }
            return CGPoint(x: text.rect.minX + GlyphBoundary.offset(line, at: index) - physicalOrigin(line, shapedRange: shapedRange),
                           y: isEnd ? text.rect.maxY : text.rect.minY)
        }
        return nil
    }

    private static func physicalOrigin(_ line: CTLine, shapedRange: NSRange) -> CGFloat {
        // Logical start is the RIGHT edge of an RTL run. Display fragments
        // store their physical left edge, independent of text direction.
        min(GlyphBoundary.offset(line, at: shapedRange.location),
            GlyphBoundary.offset(line, at: NSMaxRange(shapedRange)))
    }

    private static func distance(_ p: CGPoint, to r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX)
        let dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return dx * dx + dy * dy
    }
}

extension DisplayTextItem {
    /// A 縦中横 cell's column (`CombinedUprightColumn`); nil for any other text.
    var columnOfCell: CGRect? {
        guard let rect = combinedUpright?.rect, !rect.isNull else { return nil }
        return rect
    }

    /// Where the text is found and selected: a 縦中横 cell's column, the text's rect otherwise.
    var hitRect: CGRect { columnOfCell ?? rect.rawValue }
}
