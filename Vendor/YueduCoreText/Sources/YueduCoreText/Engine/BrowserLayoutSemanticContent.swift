import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// Adds speech/media semantics to the existing resolved tree. DOM parsing and
/// source-text construction still have exactly one owner each.
enum BrowserLayoutSemanticContent {
    /// Inline formatting contexts retain paragraph boundaries independently of
    /// the collapsed source text. Never insert separators into persisted offsets
    /// just to let NSString discover paragraphs for selection.
    ///
    /// A floated first letter (a drop cap) is the start of the paragraph it opens, though its
    /// box is its own. Any other float is a paragraph of its own: a note beside the text.
    static func paragraphRanges(in root: BlockBox) -> [NSRange] {
        var ranges: [NSRange] = []
        func walk(_ box: BlockBox, letter: NSRange?) {
            var letter = letter
            var opening: BlockBox?
            let text = textRange(of: box)
            if let text {
                // A float beside the box's own text is a child of the box.
                if letter == nil, !box.isSplitParagraph,
                   let child = box.children.first(where: { opensParagraph($0, at: text) }) {
                    opening = child
                    letter = textRange(of: child)
                }
                ranges.append(letter.map { NSUnionRange($0, text) } ?? text)
            }
            guard !box.isSplitParagraph else { return }
            var pending: NSRange?
            for (index, child) in box.children.enumerated() where child !== opening {
                // Beside a block, the text is an anonymous box after the float; one before it
                // too, and the float is in the middle of a paragraph.
                if index == 0 || box.children[index - 1].boxType != .anonymous,
                   index + 1 < box.children.count, box.children[index + 1].boxType == .anonymous,
                   let next = textRange(of: box.children[index + 1]), opensParagraph(child, at: next) {
                    pending = textRange(of: child)
                    continue
                }
                walk(child, letter: pending)
                pending = nil
            }
        }
        walk(root, letter: nil)
        return ranges.sorted { $0.location < $1.location }
    }

    /// A paragraph is the text selection reaches; a picture's character is not text.
    /// One the client split is still one, its pieces' runs together.
    @inline(never)
    private static func textRange(of box: BlockBox) -> NSRange? {
        let runs = box.isSplitParagraph ? box.children.flatMap(\.inlineRuns) : box.inlineRuns
        let content = runs.filter { $0.atomic == nil }.map(\.sourceRange).filter { $0.length > 0 }
        guard let start = content.map(\.location).min(), let end = content.map(NSMaxRange).max() else { return nil }
        return NSRange(location: start, length: end - start)
    }

    /// Whether `box` is a float of one letter and nothing else but the punctuation about it,
    /// and `text` goes on right after it.
    @inline(never)
    private static func opensParagraph(_ box: BlockBox, at text: NSRange) -> Bool {
        // What the host added (`BrowserAddedContent`) takes no source text and does not count.
        let runs = box.inlineRuns.filter { $0.sourceRange.length > 0 }
        guard box.isFloated, box.children.isEmpty, runs.allSatisfy({ $0.atomic == nil }),
              let letter = textRange(of: box), NSMaxRange(letter) == text.location else { return false }
        var letters = 0
        for character in runs.lazy.flatMap(\.text) {
            if character.isLetter || character.isNumber {
                letters += 1
            } else if !character.isPunctuation, !character.isWhitespace {
                return false
            }
        }
        return letters == 1
    }

    struct MediaTree {
        let root: ComputedStyleNode
        let attachments: [Int: EPUBMediaAttachment]
        let images: [String: PlatformImage]
    }

    /// `length` with `extra` points added: a frame's border, around its content size. A
    /// length of the font stays a length (`em`, `rem` in points), so a vertical chapter,
    /// which takes no `calc()` width (`VerticalTextSupport`), still takes it; one of the
    /// container or the viewport becomes `calc()`, which only horizontal writing admits.
    static func grown(_ length: CSSLength, by extra: CGFloat, fontSize: CGFloat, rootFontSize: CGFloat) -> CSSLength {
        guard extra != 0 else { return length }
        var sum = CSSCalc()
        switch length {
        case .auto: return .auto
        case .px(let value): return .px(value + extra)
        case .pt(let value): return .px(value * 4 / 3 + extra)
        case .em(let value): return .px(value * fontSize + extra)
        case .rem(let value): return .px(value * rootFontSize + extra)
        case .percent(let value): sum.percent = value
        case .vh(let value): sum.vh = value
        case .vw(let value): sum.vw = value
        case .calc(let value): sum = value
        }
        sum.px += extra
        return .calc(sum)
    }

    /// `hasPicture` tells whether the image loader has a picture at an address: an
    /// `object` whose picture is missing shows its fallback content instead.
    static func prepareMedia(in root: ComputedStyleNode, renderWidth: CGFloat,
                             mediaKinds: Set<EPUBMediaKind> = [.video],
                             textColor: PlatformColor = .black, rootFontSize: CGFloat = 16,
                             hasPicture: (String) -> Bool = { _ in true }) -> MediaTree {
        var attachments: [Int: EPUBMediaAttachment] = [:]
        var images: [String: PlatformImage] = [:]
        /// The element as a picture at `src`, keeping its style and attributes.
        func picture(_ node: ComputedStyleNode, _ element: HTMLDOMElementSnapshot, src: String) -> ComputedStyleNode {
            var attributes = element.attributes
            attributes["src"] = src
            return ComputedStyleNode(
                tag: "img",
                semanticElement: HTMLDOMElementSnapshot(
                    semanticPath: element.semanticPath, tagName: "img", namespace: element.namespace,
                    attributes: attributes, svgRenderability: nil
                ),
                style: node.style, children: [], nodeID: node.nodeID,
                linkTarget: node.linkTarget, anchorID: node.anchorID,
                listItemOrdinal: node.listItemOrdinal
            )
        }
        /// A card the reader starts: the media goes to the host, the card is a
        /// picture under a synthetic key (the real href stays in the media registry
        /// and is resolved by the publication adapter).
        func card(_ node: ComputedStyleNode, _ element: HTMLDOMElementSnapshot, media: EPUBMediaAttachment,
                  image: PlatformImage) -> ComputedStyleNode {
            attachments[node.nodeID] = media
            let key = "browser-\(media.kind.rawValue)-placeholder:\(node.nodeID)"
            images[key] = image
            return picture(node, element, src: key)
        }
        /// A `width` or `height` attribute in CSS pixels. A book can write any number: it
        /// is kept finite and within `MediaPlaceholderRenderer.maxDimension`.
        func dimension(_ element: HTMLDOMElementSnapshot, _ name: String) -> CGFloat? {
            guard let value = element.attribute(name).flatMap({ Double($0.lowercased()
                .replacingOccurrences(of: "px", with: "").trimmingCharacters(in: .whitespaces)) }),
                  value.isFinite else { return nil }
            return min(max(0, CGFloat(value)), MediaPlaceholderRenderer.maxDimension)
        }
        /// Both `width` and `height`, when both are positive (a video's placeholder).
        func size(_ element: HTMLDOMElementSnapshot) -> CGSize? {
            guard let width = dimension(element, "width"), let height = dimension(element, "height"),
                  width > 0, height > 0 else { return nil }
            return CGSize(width: width, height: height)
        }
        /// A replaced box's size: each of `width` and `height`, else html's 300 by 150.
        func box(_ element: HTMLDOMElementSnapshot) -> CGSize {
            CGSize(width: dimension(element, "width") ?? MediaPlaceholderRenderer.frameSize.width,
                   height: dimension(element, "height") ?? MediaPlaceholderRenderer.frameSize.height)
        }
        /// A picture with nothing to start, under a synthetic key.
        func still(_ node: ComputedStyleNode, _ element: HTMLDOMElementSnapshot, image: PlatformImage) -> ComputedStyleNode {
            let key = "browser-\(node.tag)-box:\(node.nodeID)"
            images[key] = image
            return picture(node, element, src: key)
        }
        /// A frame's picture, its border drawn in (`MediaPlaceholderRenderer.framed`):
        /// the node's border goes, and the lengths it is sized by grow by the border
        /// (with `box-sizing: border-box` they already hold it). The picture is drawn
        /// at the frame's size in pixels when it has one, else at its attributes'; a
        /// frame sized in percentages scales it, border and all.
        func framed(_ node: ComputedStyleNode, attributes frame: CGSize,
                    inner: (CGSize) -> PlatformImage?) -> (ComputedStyleNode, PlatformImage) {
            var style = node.style
            let currentColor = style.color ?? textColor
            func edge(_ width: CGFloat, _ borderStyle: BorderStyle, _ color: PlatformColor?) -> BorderEdge {
                BorderEdge(width: borderStyle == .none ? 0 : width, color: color ?? currentColor, style: borderStyle)
            }
            let top = edge(style.borderTopWidth, style.borderTopStyle, style.borderTopColor)
            let right = edge(style.borderRightWidth, style.borderRightStyle, style.borderRightColor)
            let bottom = edge(style.borderBottomWidth, style.borderBottomStyle, style.borderBottomColor)
            let left = edge(style.borderLeftWidth, style.borderLeftStyle, style.borderLeftColor)
            let across = left.width + right.width, down = top.width + bottom.width
            let inBorderBox = style.boxSizingBorderBox
            func pixels(_ length: CSSLength, _ border: CGFloat) -> CGFloat? {
                guard case .px(let value) = length, value.isFinite else { return nil }
                return min(max(0, inBorderBox ? value - border : value), MediaPlaceholderRenderer.maxDimension)
            }
            let content = CGSize(width: pixels(style.width, across) ?? frame.width,
                                 height: pixels(style.height, down) ?? frame.height)
            let image = MediaPlaceholderRenderer.framed(inner(content), content: content, top: top, right: right,
                                                        bottom: bottom, left: left)
            // Each axis on its own (WebKit): one CSS leaves unset keeps the frame's
            // default rather than following the picture's proportions.
            let bound = MediaPlaceholderRenderer.maxDimension
            if style.width == .auto { style.width = .px(min(bound, frame.width + across)) }
            else if !inBorderBox {
                style.width = Self.grown(style.width, by: min(bound, across), fontSize: style.fontSize,
                                         rootFontSize: rootFontSize)
            }
            if style.height == .auto { style.height = .px(min(bound, frame.height + down)) }
            else if !inBorderBox {
                style.height = Self.grown(style.height, by: min(bound, down), fontSize: style.fontSize,
                                          rootFontSize: rootFontSize)
            }
            style.borderTopWidth = 0; style.borderRightWidth = 0; style.borderBottomWidth = 0; style.borderLeftWidth = 0
            style.borderTopStyle = .none; style.borderRightStyle = .none
            style.borderBottomStyle = .none; style.borderLeftStyle = .none
            let restyled = ComputedStyleNode(tag: node.tag, semanticElement: node.semanticElement, style: style,
                                             children: node.children, nodeID: node.nodeID, linkTarget: node.linkTarget,
                                             anchorID: node.anchorID, listItemOrdinal: node.listItemOrdinal)
            return (restyled, image)
        }
        func title(_ element: HTMLDOMElementSnapshot) -> String? {
            element.attribute("title") ?? element.attribute("aria-label")
        }
        func transform(_ node: ComputedStyleNode) -> ComputedStyleNode {
            guard !node.style.isHidden, node.style.display != .none else { return node }
            if let element = node.semanticElement {
                switch node.tag {
                case "video":
                    if mediaKinds.contains(.video),
                       let source = EmbeddedContent.videoSource(element, sources: EmbeddedContent.sources(of: node)),
                       let href = source.attribute("src") {
                        let media = EPUBMediaAttachment(
                            kind: .video, sourceHref: href,
                            mediaType: source.attribute("type"), title: element.attribute("title"),
                            posterHref: element.attribute("poster")
                        )
                        return card(node, element, media: media, image: MediaPlaceholderRenderer.videoImage(
                            maxWidth: renderWidth, intrinsicSize: size(element)))
                    }
                    // WebKit lays out none of a video's children: one with nothing to play (no
                    // source, or a host that plays no video) is an empty box of its `width` and
                    // `height`, as a canvas is. Measured, WKWebView iOS 27.2 (GAPS S045).
                    return still(node, element, image: MediaPlaceholderRenderer.emptyImage(size: box(element)))
                case "audio":
                    // html.css shows an audio only with controls (`ComputedStyleTreeBuilder`
                    // hides the rest): a control bar, never its children.
                    let source = EmbeddedContent.audioSource(element, sources: EmbeddedContent.sources(of: node))
                    let image = MediaPlaceholderRenderer.audioImage()
                    if mediaKinds.contains(.audio), let source, let href = source.attribute("src") {
                        let media = EPUBMediaAttachment(kind: .audio, sourceHref: href,
                                                        mediaType: source.attribute("type"), title: title(element))
                        return card(node, element, media: media, image: image)
                    }
                    // No source: the bar shows, with nothing to play. With one, admission
                    // turns the chapter away unless the host plays audio.
                    return still(node, element, image: image)
                case "iframe":
                    let frame = box(element)
                    switch EmbeddedContent.frame(element) {
                    case .video(let src) where mediaKinds.contains(.video):
                        let media = EPUBMediaAttachment(kind: .video, sourceHref: src, title: title(element))
                        let (restyled, image) = framed(node, attributes: frame) {
                            MediaPlaceholderRenderer.videoImage(maxWidth: $0.width, intrinsicSize: $0)
                        }
                        return card(restyled, element, media: media, image: image)
                    case .webPage(let src) where mediaKinds.contains(.webPage):
                        let media = EPUBMediaAttachment(kind: .webPage, sourceHref: src, title: title(element))
                        let (restyled, image) = framed(node, attributes: frame) {
                            MediaPlaceholderRenderer.webPageImage(size: $0, title: media.title, address: src)
                        }
                        return card(restyled, element, media: media, image: image)
                    default:
                        let (restyled, image) = framed(node, attributes: frame) { _ in nil }
                        return still(restyled, element, image: image)
                    }
                case "object", "embed":
                    if let src = EmbeddedContent.picture(element), node.tag == "embed" || hasPicture(src) {
                        return picture(node, element, src: src)
                    }
                    // An object that loads nothing shows its fallback content (below)
                    // when it has any.
                    if node.tag == "embed" || !EmbeddedContent.hasFallbackContent(node) {
                        return still(node, element, image: MediaPlaceholderRenderer.emptyImage(size: box(element)))
                    }
                case "canvas":
                    // Nothing draws on it: an empty box of its `width` and `height`
                    // (its own size, not presentational hints), never its children.
                    return still(node, element, image: MediaPlaceholderRenderer.emptyImage(size: box(element)))
                default:
                    break
                }
            }
            var changed = false
            let children = node.children.map { child -> StyleTreeChild in
                guard case .element(let element) = child else { return child }
                let transformed = transform(element)
                changed = changed || transformed !== element
                return .element(transformed)
            }
            guard changed else { return node }
            return ComputedStyleNode(
                tag: node.tag, semanticElement: node.semanticElement, style: node.style,
                children: children, nodeID: node.nodeID,
                linkTarget: node.linkTarget, anchorID: node.anchorID,
                listItemOrdinal: node.listItemOrdinal
            )
        }
        let transformed = transform(root)
        return MediaTree(root: transformed, attachments: attachments, images: images)
    }

    static func pronunciationHints(root: ComputedStyleNode, box: BlockBox, sourceText: String) -> [TTSPronunciationHint] {
        var ipaByNode: [Int: String] = [:]
        func visit(_ node: ComputedStyleNode, inheritedIPA: String?) {
            let alphabet = node.semanticElement?.attribute("ssml:alphabet")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let authored = node.semanticElement?.attribute("ssml:ph")?.trimmingCharacters(in: .whitespacesAndNewlines)
            let ipa = (alphabet == nil || alphabet == "ipa") && authored?.isEmpty == false ? authored : inheritedIPA
            ipaByNode[node.nodeID] = ipa
            for child in node.children {
                if case .element(let element) = child { visit(element, inheritedIPA: ipa) }
            }
        }
        visit(root, inheritedIPA: nil)
        let attributed = ipaByNode.isEmpty ? nil : NSMutableAttributedString(string: sourceText)
        var rubyHints: [TTSPronunciationHint] = []
        func record(_ range: NSRange, nodeID: Int) {
            guard let attributed, range.length > 0, NSMaxRange(range) <= attributed.length,
                  let ipa = ipaByNode[nodeID] else { return }
            attributed.addAttribute(BrowserTextAttributes.ipaPronunciation, value: ipa, range: range)
        }
        func walk(_ box: BlockBox) {
            for run in box.inlineRuns {
                if let unit = run.inlineBlock {
                    walk(unit)
                } else if let ruby = run.ruby {
                    for piece in ruby.base { record(piece.sourceRange, nodeID: piece.nodeID) }
                    // A reading a picture stands in for is not text a voice can say.
                    let reading = ruby.reading.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !reading.isEmpty, ruby.reading.isSpeakable {
                        rubyHints.append(TTSPronunciationHint(range: ruby.sourceRange, reading: reading))
                    }
                } else { record(run.sourceRange, nodeID: run.nodeID) }
            }
            for child in box.children { walk(child) }
        }
        walk(box)
        let ipaHints = attributed.map {
            AuthoredPronunciation.hints(in: $0)
        } ?? []
        return (ipaHints + rubyHints.filter { ruby in
            !ipaHints.contains { NSIntersectionRange($0.range, ruby.range).length > 0 }
        }).sorted { $0.range.location < $1.range.location }
    }
}

extension DisplayTextItem {
    /// A list item's counter, outside (`listMarkerStep`) or inside: text that owns no
    /// source characters, placed at a zero-length range where its item's first line starts.
    /// Other generated text at such a range says nothing here: an inside bullet, a `q`'s
    /// marks, a reading of a ruby laid out on the line.
    var isListMarker: Bool { isListCounter }
}

extension DisplayList {
    /// What VoiceOver reads for a page or scroll tile that draws this list.
    /// `pageText` is the source text at `pageRange`, and `paragraphRanges` the
    /// chapter's (`BrowserContinuousLayout.paragraphRanges`), as the host
    /// already holds both for selection.
    ///
    /// - The source has nothing between two blocks ("序幕" and "那天" run
    ///   together), so each paragraph that starts on the page starts a line.
    /// - A counter drawn here is read where its item starts, as "1." or "一、"
    ///   (list-marker design §14, decision 1): on a line of its own start,
    ///   without the suffix's trailing space, a space before the text. Bullets
    ///   are shapes and say nothing.
    /// - What starts at the end of `pageRange` belongs to the next page. A
    ///   scroll tile also draws the edge lines of its neighbours, so counting
    ///   the end would read the next tile's first number twice. An item with no
    ///   text at the very end of a page therefore goes unread; it has nothing
    ///   to say.
    /// - A picture's U+FFFC says nothing, unless `alternatives` names its source:
    ///   then it reads that text. A host passes the alternative texts of what it drew
    ///   (`BrowserExternalRenderRequest.sourceKey` → `altText`), so a formula is read.
    /// - Text the client added (`BrowserTextSupplement`) is read where it stands,
    ///   after its unit, on a line of its own — at the end of `pageRange` too,
    ///   where a unit ending with the page leaves it. What the client hid says
    ///   nothing: a replaced unit's text, a quotation mark a bubble hides.
    ///
    /// For speech only. Offsets, search and listening (TTS) use the source
    /// text, which this leaves alone.
    public func spokenText(pageText: String, pageRange: NSRange, paragraphRanges: [NSRange],
                           alternatives: [String: String] = [:]) -> String {
        let page = pageText as NSString
        func offset(_ location: Int) -> Int? {
            let offset = location - pageRange.location
            return offset >= 0 && offset < page.length ? offset : nil
        }
        // What the source does not say, by where it is said: a line break, and
        // the numbers of the items starting there. Two can start at one place
        // (`<li><ol><li>`, or an empty item and the next); markers are drawn in
        // document order, and each place keeps it.
        var breaks: [Int: [Substring]] = [:]
        for paragraph in paragraphRanges {
            if let offset = offset(paragraph.location), breaks[offset] == nil { breaks[offset] = [] }
        }
        for case .text(let text) in items where text.isListMarker {
            guard let drawn = text.renderedTextOverride, let offset = offset(text.sourceRange.location) else { continue }
            var number = Substring(drawn)
            while number.last?.isWhitespace == true { number.removeLast() }
            breaks[offset, default: []].append(number)
        }
        // A named picture's text stands for its U+FFFC.
        var spokenPictures: [Int: String] = [:]
        if !alternatives.isEmpty {
            for case .image(let image) in items where !image.isBackgroundPaint {
                guard let alt = alternatives[image.source], !alt.isEmpty,
                      let offset = offset(image.sourceRange.location),
                      page.character(at: offset) == 0xFFFC else { continue }
                spokenPictures[offset] = alt
            }
        }
        // Text the client added is said where it stands, after its unit (`BrowserTextSupplement`);
        // what the client hid, a replaced unit's text among it, is not said.
        var addedText: [Int: [String]] = [:]
        var hiddenEnds: [Int: Int] = [:]
        for case .text(let text) in items {
            if text.isAddedContent {
                let anchor = text.sourceRange.location - pageRange.location
                guard let drawn = text.renderedTextOverride, !drawn.isEmpty, anchor >= 0, anchor <= page.length
                else { continue }
                addedText[anchor, default: []].append(drawn)
            } else if text.isHiddenText, let start = offset(text.sourceRange.location) {
                hiddenEnds[start] = max(hiddenEnds[start] ?? start, min(page.length, NSMaxRange(text.sourceRange) - pageRange.location))
            }
        }
        var spoken = ""
        var cursor = 0
        let places = Set(breaks.keys).union(spokenPictures.keys).union(addedText.keys).union(hiddenEnds.keys)
        for offset in places.sorted() where offset >= cursor {
            spoken += page.substring(with: NSRange(location: cursor, length: offset - cursor))
            cursor = offset
            if let texts = addedText[offset] {
                spoken += "\n" + texts.joined(separator: " ") + "\n"
            }
            if let numbers = breaks[offset] {
                spoken += "\n" + numbers.map { "\($0) " }.joined(separator: "\n")
            }
            if let alt = spokenPictures[offset] {
                spoken += " \(alt) "
                cursor = offset + 1
            }
            if let end = hiddenEnds[offset] { cursor = max(cursor, end) }
        }
        spoken += page.substring(from: cursor)
        return spoken.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
