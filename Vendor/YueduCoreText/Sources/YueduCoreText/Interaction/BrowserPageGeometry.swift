#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import CoreText

public enum BrowserPageGeometry {
    public static func buildPageRanges(_ pages: [PageFragments], sourceText: String) -> [NSRange] {
        var previousStart: Int?
        return pages.map { page in
            let range = sourceRange(of: page, sourceText: sourceText, after: previousStart)
            if hasSource(range, sourceText: sourceText) { previousStart = range.location }
            return range
        }
    }

    /// Whether a page's range holds any of the source: a page of nothing is at
    /// the chapter's end with no length.
    static func hasSource(_ range: NSRange, sourceText: String) -> Bool {
        range.length > 0 || range.location < (sourceText as NSString).length
    }

    /// The source a page shows: its text and its pictures. A picture has a place in the
    /// source but no extent, so a page of nothing but pictures used to have no range at
    /// all and reported the chapter's end: every map page of a chapter, and the page after
    /// it, became one reading position, and a page turn resolved to the wrong page or to
    /// none. A CSS background is paint on every page, not content, and is left out —
    /// the same rule `BrowserScrollDocument` places offsets with in scroll mode.
    ///
    /// Generated text (a list marker, a ruby's reading laid out as text, a `q`'s marks) has a
    /// place in the source but no extent, as a picture does: a page of nothing else starts
    /// there, not at the chapter's end, so the page after it does not start before it.
    ///
    /// A page starts at its first source at or after where the page before it
    /// starts (`previousStart`), so pages start in order. A table cell spanning
    /// rows sits beside its later rows' cells, and its text, written first, can
    /// land on a page after theirs: bottom-aligned in a band crossing a page
    /// break, the page it lands on started before the page before it, and a
    /// position on it found the page before.
    static func sourceRange(of page: PageFragments, sourceText: String, after previousStart: Int? = nil) -> NSRange {
        let ns = sourceText as NSString
        var minLocation = ns.length
        var minInOrder: Int?
        var maxEnd = 0
        func include(_ range: NSRange) {
            minLocation = min(minLocation, range.location)
            if range.location >= previousStart ?? 0 { minInOrder = min(minInOrder ?? range.location, range.location) }
            maxEnd = max(maxEnd, range.location + range.length)
        }
        func walk(_ fragments: [Fragment]) {
            for fragment in fragments {
                switch fragment {
                // Added text stands where its unit ends, the chapter's end too, as an
                // added picture does.
                case .text(let t) where t.sourceRange.length > 0 || t.isAddedContent
                    || (t.sourceRange.location != NSNotFound && t.sourceRange.location < ns.length):
                    include(t.sourceRange)
                case .image(let i) where !i.isBackgroundPaint: include(i.sourceRange)
                case .group(let children): walk(children)
                default: break
                }
            }
        }
        walk(page.fragments)
        if let minInOrder {
            minLocation = minInOrder
        } else if let previousStart, minLocation < ns.length {
            // Nothing at or after the page before's start: the page holds only
            // text that start passed (a cell spanning rows, its text drawn at the
            // foot of a band beside an empty cell). It starts where the page
            // before does, holding nothing of its own, so pages still start in
            // order and that start still finds the page before.
            return NSRange(location: previousStart, length: 0)
        }
        guard maxEnd > minLocation else { return NSRange(location: minLocation, length: 0) }
        return NSRange(location: minLocation, length: maxEnd - minLocation)
    }

    /// For each page, where in the added content it starts when it shows nothing of the source —
    /// a page of nothing but pictures (`BrowserAddedContent`) or text (`BrowserTextSupplement`)
    /// the client added, its own or beside other added content — and nil for every other page. A
    /// page that goes on from added text into the source after it is found by that source, as
    /// before: added text stands where its unit ends, and a replaced unit keeps its characters
    /// before its text, so the page the text starts on holds the unit's place and the page it
    /// ends on the next unit's.
    ///
    /// The place is counted through the added content at its place in the source, in document
    /// order from 0: a picture counts 1, text its UTF-16 length, as drawn. A page with added
    /// content at more than one place (two table cells' translations side by side) counts
    /// through the first, where its range starts. That names the same
    /// place however the chapter is paginated, which is what lets such a page be a reading
    /// position: a page turn, a restore and the reader's progress resolve `(page range's
    /// location, this index)` back to the page through
    /// `pageIndex(forCharOffset:addedIndex:ranges:addedStarts:sourceText:)`. Without it the page
    /// shares its location with the page before or after it, or with the chapter's end, and a
    /// turn resolves to the wrong page or to none.
    public static func buildPageAddedStarts(_ pages: [PageFragments], sourceText: String) -> [Int?] {
        var seen: [Int: Int] = [:]
        let ranges = buildPageRanges(pages, sourceText: sourceText)
        return zip(pages, ranges).map { page, range in
            var added: [(location: Int, extent: Int)] = []
            var showsSource = false
            func walk(_ fragments: [Fragment]) {
                for fragment in fragments {
                    switch fragment {
                    case .image(let image) where image.isAddedContent: added.append((image.sourceRange.location, 1))
                    case .image(let image) where !image.isBackgroundPaint && image.sourceRange.length > 0: showsSource = true
                    case .text(let text) where text.isAddedContent:
                        added.append((text.sourceRange.location, (text.renderedTextOverride ?? "").utf16.count))
                    case .text(let text) where text.sourceRange.length > 0: showsSource = true
                    case .group(let children): walk(children)
                    default: break
                    }
                }
            }
            walk(page.fragments)
            let start = !showsSource && added.contains(where: { $0.location == range.location })
                ? seen[range.location, default: 0] : nil
            for item in added { seen[item.location, default: 0] += item.extent }
            return start
        }
    }

    /// The page a reading position is on. With `addedIndex`, the position is inside the added
    /// content at `charOffset` (`buildPageAddedStarts`): the page of nothing but added content
    /// that starts in it at or before that place. Without one, or when no such page is there any
    /// more (the additions are gone, or now share a page with the source), the page of the source
    /// character itself.
    public static func pageIndex(forCharOffset charOffset: Int, addedIndex: Int?, ranges: [NSRange],
                                 addedStarts: [Int?], sourceText: String) -> Int {
        if let addedIndex, ranges.count == addedStarts.count {
            var found: Int?
            for (page, start) in addedStarts.enumerated() {
                guard let start, ranges[page].location == charOffset, start <= addedIndex else { continue }
                found = page
            }
            if let found { return found }
        }
        return pageIndex(forCharOffset: charOffset, ranges: ranges, sourceText: sourceText)
    }

    public static func rects(pages: [PageFragments], sourceText: String, range: NSRange) -> [(page: Int, rects: [CGRect])] {
        let length = (sourceText as NSString).length
        guard range.location >= 0, range.length >= 0, NSMaxRange(range) <= length else { return [] }
        return pages.enumerated().compactMap { index, page in
            let rects = DisplayListBuilder.build(for: page, sourceText: sourceText).selectionRects(for: range)
            return rects.isEmpty ? nil : (page: index, rects: rects)
        }
    }

    public static func pageIndex(forCharOffset charOffset: Int, ranges: [NSRange], sourceText: String) -> Int {
        guard !ranges.isEmpty else { return 0 }
        let nsLength = (sourceText as NSString).length
        let target = min(max(charOffset, 0), nsLength)
        // A page's own start is that page. Side by side — beside a float, or in a flex
        // line, taller than a page — a page holds the text beside as well as the earlier
        // text it is beside, so its range reaches past where the next page starts, and
        // the search below found it for the next page's start: a turn by position went
        // back a page instead of forwards.
        if let page = lastPage(startingAtOrBefore: target, ranges: ranges),
           ranges[page].location == target, ranges[page].length > 0 {
            return page
        }
        var low = 0
        var high = ranges.count - 1
        var best = 0
        while low <= high {
            let mid = (low + high) / 2
            let range = ranges[mid]
            if range.location > target {
                high = mid - 1
            } else if range.location + range.length <= target {
                // Source ranges are half-open: the next page's first offset
                // must never resolve back to the preceding page on a tap turn.
                best = mid
                low = mid + 1
            } else {
                return mid
            }
        }
        return best
    }

    /// The last page that starts at or before `target`; pages start in source order.
    private static func lastPage(startingAtOrBefore target: Int, ranges: [NSRange]) -> Int? {
        var low = 0
        var high = ranges.count - 1
        var found: Int?
        while low <= high {
            let mid = (low + high) / 2
            if ranges[mid].location <= target {
                found = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return found
    }

}
