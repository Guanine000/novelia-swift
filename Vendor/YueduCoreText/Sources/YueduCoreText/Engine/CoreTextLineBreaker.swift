import CoreFoundation
import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// The ONLY place the browser engine touches CoreText for text in Phase 1:
/// shaping + line breaking + typographic metrics. Glyph drawing is explicitly
/// out of scope (DisplayList carries text ranges; a future draw phase renders them).
final class CoreTextLineBreaker {

    /// The CJK typography whose punctuation a horizontal line gives up blank space from to keep
    /// a picture the client added with its text (`keptPictureBreak`); nil keeps it by moving
    /// the text down instead.
    let compressionStyle: CJKTypographyStyle?

    init(compressionStyle: CJKTypographyStyle? = nil) {
        self.compressionStyle = compressionStyle
    }

    struct LineBreak {
        let range: NSRange          // into the input attributed string
        let width: CGFloat          // typographic width (max coordinate)
        let ascent: CGFloat
        let descent: CGFloat
        var presentation: NSAttributedString? = nil
        var generatedHyphen = false
        /// The line ends before a picture the client added because the picture took its
        /// paragraph's last character down, though the paragraph's text alone fits here
        /// (`keptPictureBreak`): it is set as a paragraph's last line is.
        var leftShortByKeptPicture = false
        let line: CTLine            // the shaped line, retained for precise
                                    // string-index → typographic-offset mapping
    }

    func breakLines(attributed: NSAttributedString, maxWidth: CGFloat) -> [LineBreak] {
        let typesetter = CTTypesetterCreateWithAttributedString(Self.shapingText(attributed))
        let nsString = attributed.string as NSString
        var lines: [LineBreak] = []
        var charIndex = 0
        let total = attributed.length
        var index = 0
        while charIndex < total {
            guard let lineBreak = breakNextLine(
                typesetter: typesetter,
                charIndex: &charIndex,
                maxWidth: maxWidth,
                attributed: attributed,
                nsString: nsString,
                total: total
            ) else {
                break
            }
            lines.append(lineBreak)
            index += 1
            if index > 10_000 { break } // defensive: never infinite-loop on glyph-less input
        }
        return lines
    }

    func breakNextLine(
        typesetter: CTTypesetter,
        charIndex: inout Int,
        maxWidth: CGFloat,
        attributed: NSAttributedString,
        nsString: NSString,
        total: Int,
        recordMemory: Bool = true
    ) -> LineBreak? {
        guard charIndex < total else { return nil }
        if recordMemory {
            MemoryTracker.record(.ctLineRun, bytes: 192)  // ~192B per retained CTLine (estimate)
        }
        // Half a layout unit of room (`LayoutUnit`): a line whose text is its box's width
        // plus the sliver one ruby adds still fits, as it does in WebKit; two do not.
        let count = Self.endingAtForcedBreak(
            CTTypesetterSuggestLineBreak(typesetter, charIndex, maxWidth + LayoutUnit.fitTolerance),
            in: nsString, from: charIndex)

        var keptTail: NSRange?
        switch keptPictureBreak(attributed: attributed, nsString: nsString, typesetter: typesetter,
                                start: charIndex, suggested: count, maxWidth: maxWidth) {
        case .pulledIn(let line)?:
            charIndex = NSMaxRange(line.range)
            return line
        case .pushedOut(let tail)?:
            keptTail = tail
        case nil:
            break
        }
        guard var line = suggestedLine(typesetter: typesetter, charIndex: &charIndex, count: count,
                                       maxWidth: maxWidth, attributed: attributed, nsString: nsString,
                                       total: total) else { return nil }
        if let keptTail, NSMaxRange(line.range) <= keptTail.location {
            line.leftShortByKeptPicture = true
        }
        return line
    }

    /// The line CoreText's suggested break gives, held off `nowrap` text, hyphenated, kept off
    /// the inside of a word and of a grapheme cluster, and trimmed to fit.
    private func suggestedLine(
        typesetter: CTTypesetter,
        charIndex: inout Int,
        count suggested: Int,
        maxWidth: CGFloat,
        attributed: NSAttributedString,
        nsString: NSString,
        total: Int
    ) -> LineBreak? {
        var count = suggested
        if let held = noWrapBreak(attributed: attributed, nsString: nsString, typesetter: typesetter,
                                  start: charIndex, suggested: count) {
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: charIndex, length: held))
            let (width, ascent, descent) = metrics(for: line)
            charIndex += held
            return LineBreak(range: NSRange(location: charIndex - held, length: held),
                             width: width, ascent: ascent, descent: descent, line: line)
        }
        if let hyphenated = hyphenatedLine(attributed: attributed, start: charIndex, suggested: count, maxWidth: maxWidth) {
            charIndex = NSMaxRange(hyphenated.range)
            return hyphenated
        }
        // Normal wrapping must not silently become break-all for a long word.
        // Explicit overflow-wrap/word-break emergency behavior remains opt-in.
        let end = charIndex + count
        if end > charIndex, end < total,
           isWordUnit(nsString.character(at: end - 1)), isWordUnit(nsString.character(at: end)),
           (attributed.attribute(TextBreakingAttributes.emergency, at: charIndex, effectiveRange: nil) as? Bool) != true {
            var wordEnd = end
            while wordEnd < total && isWordUnit(nsString.character(at: wordEnd)) { wordEnd += 1 }
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: charIndex, length: wordEnd - charIndex))
            let (width, ascent, descent) = metrics(for: line)
            // Collapsible trailing whitespace belongs to this source slice even
            // though it paints no ink. Otherwise the next line's leading-space
            // collapse would drop it from fragment/copy geometry entirely.
            var sourceEnd = wordEnd
            while sourceEnd < total && [0x20, 0x09].contains(nsString.character(at: sourceEnd)) { sourceEnd += 1 }
            let result = LineBreak(range: NSRange(location: charIndex, length: sourceEnd - charIndex), width: width, ascent: ascent, descent: descent, line: line)
            charIndex = sourceEnd
            return result
        }

        // CTTypesetter can suggest a break inside a grapheme cluster
        // (emoji ZWJ sequences, combining marks) when the cluster is wider
        // than maxWidth. Snap the suggested count DOWN to the cluster
        // boundary so lines never cut a cluster.
        count = snapToCluster(nsString, count: count, charIndex: charIndex)
        if count <= 0 {
            // Nothing (or no whole cluster) fits: force the first grapheme
            // cluster onto the line — overflow accepted (CSS overflow).
            let cluster = nsString.rangeOfComposedCharacterSequence(at: charIndex)
            count = min(cluster.location + cluster.length, total) - charIndex
            guard count > 0 else { return nil }
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: charIndex, length: count))
            let (width, ascent, descent) = metrics(for: line)
            charIndex += count
            return LineBreak(
                range: NSRange(location: charIndex - count, length: count),
                width: width, ascent: ascent, descent: descent,
                line: line
            )
        }

        var line = CTTypesetterCreateLine(typesetter, CFRange(location: charIndex, length: count))
        var (width, ascent, descent) = metrics(for: line)
        // CTTypesetterSuggestLineBreak fits glyphs up to the last
        // non-whitespace glyph, but the returned count can include a
        // trailing space whose advance pushes CTLineGetTypographicBounds
        // past maxWidth (measured 103.6 at maxWidth 100 for SF 16pt).
        // Trim until the line truly fits: the breaker's contract is that
        // returned lines never exceed maxWidth.
        let originalCount = count
        while width > maxWidth + LayoutUnit.fitTolerance && count > 1 {
            count -= 1
            line = CTTypesetterCreateLine(typesetter, CFRange(location: charIndex, length: count))
            (width, ascent, descent) = metrics(for: line)
        }
        // The trim above can land inside a grapheme cluster — snap down again.
        let snapped = snapToCluster(nsString, count: count, charIndex: charIndex)
        if snapped <= 0 {
            // The trim cut into a cluster wider than the line: force the
            // whole cluster onto the line (overflow accepted).
            let cluster = nsString.rangeOfComposedCharacterSequence(at: charIndex)
            count = min(cluster.location + cluster.length, total) - charIndex
            guard count > 0 else { return nil }
            line = CTTypesetterCreateLine(typesetter, CFRange(location: charIndex, length: count))
            (width, ascent, descent) = metrics(for: line)
        } else if snapped != count {
            count = snapped
            line = CTTypesetterCreateLine(typesetter, CFRange(location: charIndex, length: count))
            (width, ascent, descent) = metrics(for: line)
        }
        // If the trim removed ONLY trailing whitespace, keep it in the
        // RANGE (the space is part of the line's rendered advance and keeps
        // source parity exact) — WITHOUT re-measuring, so the width stays
        // within maxWidth.
        if count < originalCount {
            let removed = nsString.substring(
                with: NSRange(location: charIndex + count, length: originalCount - count)
            )
            if removed.allSatisfy({ $0 == " " || $0 == "\t" }) {
                count = originalCount
            }
        }
        guard count > 0 else { return nil }
        charIndex += count
        return LineBreak(
            range: NSRange(location: charIndex - count, length: count),
            width: width, ascent: ascent, descent: descent,
            line: line
        )
    }

    private enum KeptPicture {
        /// The line, its punctuation shortened, keeps the picture.
        case pulledIn(LineBreak)
        /// The picture and its character (this range) go down to the next line; the paragraph's
        /// text before the picture would have fit on this one.
        case pushedOut(NSRange)
    }

    /// A line with no room for a picture the client added and the character kept with it
    /// (`InlineLayout.keepAddedPicturesWithText`), when the picture ends its paragraph's text and
    /// the text before it fits: the line is shortened by the blank around its punctuation
    /// (`CJKTypography.compressPunctuation`) to keep them, as the Reader app's own engine did for
    /// its comment badges (`ReviewBubbleLineFit`). When that is not enough, or the line is
    /// vertical, they go down together and leave this line short, set as a last line.
    ///
    /// The shortened line is shaped from its own substring, as a hyphenated one is, and ends at
    /// the picture: the paragraph's typesetter is never rebuilt. Followed by more text, a
    /// picture is left to `noWrapBreak`, as ending a line at it could leave a mark that cannot
    /// start a line at the next one's start.
    @inline(never)
    private func keptPictureBreak(attributed: NSAttributedString, nsString: NSString, typesetter: CTTypesetter,
                                  start: Int, suggested: Int, maxWidth: CGFloat) -> KeptPicture? {
        let end = start + suggested
        let total = nsString.length
        // The point first: most lines meet no kept picture, and the longest effective range
        // walks the rest of the paragraph to say so.
        guard end > start, end < total, maxWidth.isFinite,
              attributed.attribute(TextBreakingAttributes.keepsWithText, at: end, effectiveRange: nil) != nil,
              !Self.isForcedBreak(nsString.character(at: end - 1))
        else { return nil }
        var kept = NSRange()
        // `picture`: where the picture's part of the stretch starts, its inline boxes' edges first.
        guard let picture = attributed.attribute(TextBreakingAttributes.keepsWithText, at: end,
                                                 longestEffectiveRange: &kept,
                                                 in: NSRange(location: start, length: total - start)) as? Int,
              kept.location > start, picture > start, picture < NSMaxRange(kept) else { return nil }
        func usedWidth(_ line: CTLine) -> CGFloat {
            CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
        }
        let text = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: picture - start))
        guard usedWidth(text) <= maxWidth + LayoutUnit.fitTolerance else { return nil }
        var lineEnd = NSMaxRange(kept)
        while lineEnd < total, [0x20, 0x09].contains(nsString.character(at: lineEnd)) { lineEnd += 1 }
        if lineEnd < total {
            switch nsString.character(at: lineEnd) {
            case 0x0A, 0x2028, 0x2029:
                lineEnd += 1
            case 0x0D:
                lineEnd += lineEnd + 1 < total && nsString.character(at: lineEnd + 1) == 0x0A ? 2 : 1
            default:
                return nil
            }
        }
        let range = NSRange(location: start, length: lineEnd - start)
        let whole = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: range.length))
        // Only whether the line fits leaves its trailing spaces out; its width, as every line's,
        // holds them (`InlineLayout` hangs them).
        if usedWidth(whole) <= maxWidth + LayoutUnit.fitTolerance {
            let (width, ascent, descent) = metrics(for: whole)
            return .pulledIn(LineBreak(range: range, width: width, ascent: ascent, descent: descent, line: whole))
        }
        guard let style = compressionStyle else { return .pushedOut(kept) }
        let slice = NSMutableAttributedString(attributedString: Self.shapingText(attributed.attributedSubstring(from: range)))
        let overflow = usedWidth(CTLineCreateWithAttributedString(slice)) - maxWidth
        guard CJKTypography.compressPunctuation(in: slice, range: NSRange(location: 0, length: picture - start),
                                                by: overflow, style: style, vertical: false) else {
            return .pushedOut(kept)
        }
        let line = CTLineCreateWithAttributedString(slice)
        guard usedWidth(line) <= maxWidth + LayoutUnit.fitTolerance else { return .pushedOut(kept) }
        let (width, ascent, descent) = metrics(for: line)
        return .pulledIn(LineBreak(range: range, width: width, ascent: ascent, descent: descent,
                                   presentation: slice, line: line))
    }

    /// A forced break ends its line (CSS Text 3 §5.1). CoreText can suggest a line that
    /// runs past one when a run with a language attribute is followed by one without:
    /// measured, `"\n\n "` in Hebrew followed by an image's U+FFFC gets 3, all three on
    /// one line, where WebKit gives each `<br/>` its own line (israelsailing's copyright
    /// page). The line then ends just after the first forced break, a CR LF pair whole.
    static func endingAtForcedBreak(_ count: Int, in text: NSString, from start: Int) -> Int {
        var index = start
        let end = min(start + count, text.length)
        while index < end - 1 {
            switch text.character(at: index) {
            case 0x0A, 0x2028, 0x2029:
                return index + 1 - start
            case 0x0D:
                return (text.character(at: index + 1) == 0x0A ? index + 2 : index + 1) - start
            default:
                index += 1
            }
        }
        return count
    }

    /// Preserve UTF-16 indices while preventing CoreText from independently
    /// deciding whether soft hyphens are visible. This breaker owns that choice.
    static func shapingText(_ attributed: NSAttributedString) -> NSAttributedString {
        guard attributed.string.contains("\u{00AD}") else { return attributed }
        let result = NSMutableAttributedString(attributedString: attributed)
        result.mutableString.replaceOccurrences(of: "\u{00AD}", with: "\u{2060}", range: NSRange(location: 0, length: result.length))
        return result
    }

    /// The line's length when the suggested break falls between two
    /// characters of `nowrap` text, nil otherwise. The line then ends before
    /// that text, at the last opportunity preceding it, so the text starts the
    /// next line; when it already starts this one, it overflows it whole, up to
    /// a forced break (measured, WebKit iOS 27.2: `丁七<nobr>…17 characters…</nobr>尾。`
    /// in 200px is three lines, the nobr 289 wide on the second).
    ///
    /// A picture the client added and the text kept with it (`keepsWithText`) are a stretch of
    /// their own, which a line may end before even when other `nowrap` text runs into it. When
    /// they start the line and do not fit, the picture starts the next one, with the inline boxes
    /// it opens in: a word is not taken past the line's edge to keep a badge. When the text alone
    /// does not fit either, it breaks as it would without the picture.
    private func noWrapBreak(attributed: NSAttributedString, nsString: NSString, typesetter: CTTypesetter,
                             start: Int, suggested: Int) -> Int? {
        let end = start + suggested
        let total = nsString.length
        guard end > start, end < total else { return nil }
        func held(_ index: Int) -> Bool {
            attributed.attribute(TextBreakingAttributes.noWrap, at: index, effectiveRange: nil) as? Bool == true
        }
        guard held(end - 1), held(end), !Self.isForcedBreak(nsString.character(at: end - 1)) else { return nil }
        var held = NSRange()
        _ = attributed.attribute(TextBreakingAttributes.noWrap, at: end,
                                 longestEffectiveRange: &held, in: NSRange(location: start, length: total - start))
        var text = NSRange()
        let picture = attributed.attribute(TextBreakingAttributes.keepsWithText, at: end,
                                           longestEffectiveRange: &text, in: held) as? Int
        guard text.location < end else { return nil }
        if text.location > start {
            let before = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: text.location - start))
            let width = CTLineGetTypographicBounds(before, nil, nil, nil)
            let count = CTTypesetterSuggestLineBreak(typesetter, start, width + 0.01)
            if count > 0, count <= text.location - start { return count }
        }
        if let picture, picture > start { return end < picture ? nil : picture - start }
        var stop = NSMaxRange(text)
        for index in end..<stop where Self.isForcedBreak(nsString.character(at: index)) {
            stop = index + 1
            break
        }
        return stop - start
    }

    private static func isForcedBreak(_ unit: unichar) -> Bool { [0x0A, 0x0D, 0x2028, 0x2029].contains(Int(unit)) }

    private func isWordUnit(_ unit: unichar) -> Bool {
        guard let scalar = UnicodeScalar(unit) else { return false }
        // CJK has inter-character line opportunities, unlike alphabetic words.
        return unit == 0x00AD || (CharacterSet.letters.contains(scalar) && unit < 0x2E80)
    }

    private func hyphenatedLine(attributed: NSAttributedString, start: Int, suggested: Int, maxWidth: CGFloat) -> LineBreak? {
        let ns = attributed.string as NSString
        let naturalEnd = start + suggested
        guard naturalEnd < ns.length, maxWidth.isFinite else { return nil }
        var wordStart = naturalEnd
        while wordStart < ns.length && isWordUnit(ns.character(at: wordStart)) && wordStart > start && isWordUnit(ns.character(at: wordStart - 1)) { wordStart -= 1 }
        while wordStart < ns.length && !isWordUnit(ns.character(at: wordStart)) {
            if ns.character(at: wordStart) == 10 { return nil }
            wordStart += 1
        }
        var wordEnd = wordStart
        while wordEnd < ns.length && isWordUnit(ns.character(at: wordEnd)) { wordEnd += 1 }
        guard wordEnd > wordStart else { return nil }
        let policy = attributed.attribute(TextBreakingAttributes.hyphens, at: wordStart, effectiveRange: nil) as? String ?? "manual"
        guard policy != "none" else { return nil }
        var candidates: [Int] = []
        for i in wordStart..<wordEnd where ns.character(at: i) == 0x00AD { candidates.append(i + 1) }
        if policy == "auto", candidates.isEmpty,
           let language = attributed.attribute(TextBreakingAttributes.language, at: wordStart, effectiveRange: nil) as? String {
            let locale = CFLocaleCreate(nil, CFLocaleCreateCanonicalLocaleIdentifierFromString(nil, language as CFString))!
            if CFStringIsHyphenationAvailableForLocale(locale) {
                var location = wordEnd
                while location > wordStart {
                    let candidate = CFStringGetHyphenationLocationBeforeIndex(ns as CFString, location, CFRange(location: wordStart, length: wordEnd - wordStart), 0, locale, nil)
                    guard candidate != kCFNotFound, candidate > wordStart else { break }
                    candidates.append(candidate); location = candidate
                }
            }
        }
        for end in candidates.sorted(by: >) where end > start && end < wordEnd {
            // A nested language or hyphens override is a real word boundary for
            // this operation, never an invitation to use the parent's dictionary.
            var allowed = true
            attributed.enumerateAttribute(TextBreakingAttributes.hyphens, in: NSRange(location: wordStart, length: end - wordStart)) { value, _, _ in
                if (value as? String ?? "manual") != policy { allowed = false }
            }
            let language = attributed.attribute(TextBreakingAttributes.language, at:wordStart,effectiveRange:nil) as? String
            attributed.enumerateAttribute(TextBreakingAttributes.language, in:NSRange(location:wordStart,length:end-wordStart)) { value, _, _ in
                if (value as? String) != language { allowed = false }
            }
            guard allowed else { continue }
            let range = NSRange(location: start, length: end - start)
            let display = NSMutableAttributedString(attributedString: Self.shapingText(attributed.attributedSubstring(from: range)))
            let soft = ns.character(at: end - 1) == 0x00AD
            if soft { display.replaceCharacters(in: NSRange(location: display.length - 1, length: 1), with: "-") }
            else { display.append(NSAttributedString(string: "-", attributes: attributed.attributes(at: end - 1, effectiveRange: nil))) }
            display.addAttribute(TextBreakingAttributes.visibleHyphen, value:true, range:NSRange(location:display.length - 1,length:1))
            let line = CTLineCreateWithAttributedString(display)
            let (width, ascent, descent) = metrics(for: line)
            guard width <= maxWidth else { continue }
            return LineBreak(range: range, width: width, ascent: ascent, descent: descent,
                             presentation: display, generatedHyphen: !soft, line: line)
        }
        return nil
    }

    /// Snaps a (suggested or trimmed) line length down to a grapheme-cluster
    /// boundary. Returns <= 0 when the last kept character sits inside a
    /// cluster that starts at or before `charIndex` (nothing kept whole).
    private func snapToCluster(_ ns: NSString, count: Int, charIndex: Int) -> Int {
        guard count >= 1 else { return count }
        let lineEnd = charIndex + count
        let cluster = ns.rangeOfComposedCharacterSequence(at: lineEnd - 1)
        if cluster.location + cluster.length > lineEnd {
            return cluster.location - charIndex
        }
        return count
    }

    private func metrics(for line: CTLine) -> (CGFloat, CGFloat, CGFloat) {
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        // CoreText can return the same shaped line with sub-nanopoint advance
        // drift between consecutive CTLine instances (observed delta:
        // 6.984919309616e-10pt). `LineBreak.width` is authoritative horizontal
        // used geometry, so retaining that process noise makes fragments and
        // hit geometry nondeterministic even though line/source ranges are
        // equal. Normalize only the affected advance at the CoreText -> layout
        // boundary; ascent/descent remain untouched. Clearing 16 low mantissa
        // bits absorbs the measured 49,152-ULP drift while retaining roughly
        // 36 bits of relative precision, far below visible geometry.
        return (stableLayoutAdvance(width), ascent, descent)
    }

    private func stableLayoutAdvance(_ value: CGFloat) -> CGFloat {
        guard value.isFinite, value >= 0 else { return value }
        let canonicalBits = Double(value).bitPattern & ~UInt64(0xFFFF)
        return CGFloat(Double(bitPattern: canonicalBits))
    }
}
