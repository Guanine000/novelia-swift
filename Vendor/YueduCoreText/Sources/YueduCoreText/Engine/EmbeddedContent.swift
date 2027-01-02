import Foundation

/// What an embedding element shows, decided in one place for admission
/// (`BrowserChapterAdmission`) and for the media pass
/// (`BrowserLayoutSemanticContent.prepareMedia`), so the two never disagree.
///
/// Measured in WKWebView on iOS 27.2 with content scripts off, as the reader and
/// the fidelity reference read a book: none of these elements ever shows its
/// children except an `object` that loads nothing.
/// - `audio` with controls: a 250 by 31 control bar, with a source or without.
///   The host plays one with a source (`.audio`).
/// - `iframe`: a box with a 2px inset border, 300 by 150 unless sized. A video file
///   plays as a `video`; a web page (`http`, `https`, or a page a book source built
///   as `data:text/html`) is a card the host loads live (`.webPage`); anything else,
///   and a tracker of a pixel or less, is an empty box.
/// - `object` and `embed` of a picture type show the picture. Any other type has no
///   player: an `object` shows its fallback content, or with none an empty box, as
///   does an `object` whose picture is missing; an `embed` is an empty box.
/// - `canvas`: an empty box (no script draws on it).
/// - An empty box, an `embed`'s and an `object`'s included, is 300 by 150 unless
///   sized, its `width` and `height` each taken on its own.
enum EmbeddedContent {
    enum Frame: Equatable {
        case video(src: String)
        case webPage(src: String)
        case empty
    }

    /// File extensions that mean a frame's `src` is the video itself.
    static let videoExtensions: Set<String> = ["mp4", "m4v", "mov", "webm", "m3u8"]
    static let pictureExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "tif", "tiff", "heic"]

    /// What a frame shows. One with `srcdoc` shows that document in WebKit, whatever its
    /// `src`; it is not laid out here, so it is an empty box and never loads its `src`.
    static func frame(_ element: HTMLDOMElementSnapshot) -> Frame {
        guard element.attribute("srcdoc") == nil else { return .empty }
        let src = (element.attribute("src") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty else { return .empty }
        let lower = src.lowercased()
        let web = lower.hasPrefix("https://") || lower.hasPrefix("http://")
        if !lower.hasPrefix("data:"), let ext = pathExtension(src), videoExtensions.contains(ext) { return .video(src: src) }
        guard web || lower.hasPrefix("data:text/html"), !isTracker(element) else { return .empty }
        return .webPage(src: src)
    }

    /// The source an `audio` plays: its `src`, else its first `source` child's.
    static func audioSource(_ element: HTMLDOMElementSnapshot, sources: [HTMLDOMElementSnapshot]) -> HTMLDOMElementSnapshot? {
        if !(element.attribute("src") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return element }
        return sources.first { !($0.attribute("src") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// A `video`'s source, as an `audio`'s.
    static func videoSource(_ element: HTMLDOMElementSnapshot, sources: [HTMLDOMElementSnapshot]) -> HTMLDOMElementSnapshot? {
        audioSource(element, sources: sources)
    }

    /// The `source` children of a media element.
    static func sources(of node: ComputedStyleNode) -> [HTMLDOMElementSnapshot] {
        node.children.compactMap { child -> HTMLDOMElementSnapshot? in
            guard case .element(let source) = child, source.tag == "source" else { return nil }
            return source.semanticElement
        }
    }

    /// The picture an `object` (`data`) or `embed` (`src`) shows, when its type,
    /// or without one the address's extension, is a picture.
    static func picture(_ element: HTMLDOMElementSnapshot) -> String? {
        let key = element.tagName == "object" ? "data" : "src"
        let address = (element.attribute(key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return nil }
        let type = (element.attribute("type") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !type.isEmpty { return type.hasPrefix("image/") ? address : nil }
        guard let ext = pathExtension(address), pictureExtensions.contains(ext) else { return nil }
        return address
    }

    /// Whether layout meets an `object` as a picture, its own or an empty box: one of a
    /// picture type (which shows its fallback instead only when the picture is missing,
    /// and only layout knows that), or one with no fallback. Any other shows its fallback.
    static func objectIsPicture(_ node: ComputedStyleNode) -> Bool {
        node.semanticElement.map { picture($0) != nil } == true || !hasFallbackContent(node)
    }

    /// An `object` that loads nothing shows its children when they hold anything but
    /// white space; one without is an empty box.
    static func hasFallbackContent(_ node: ComputedStyleNode) -> Bool {
        node.children.contains { child in
            switch child {
            case .element: return true
            case .text(let text): return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
    }

    /// What the host has to play for the chapter to lay out here: one kind per element
    /// that becomes a card. Read from the tree layout meets, as
    /// `BrowserLayoutSemanticContent.prepareMedia` walks it: displayed elements only,
    /// and never into an element that stands in for its children. An `object`'s
    /// fallback counts even when its picture may be there.
    static func requiredMediaKinds(in root: ComputedStyleNode) -> Set<EPUBMediaKind> {
        var kinds: Set<EPUBMediaKind> = []
        func visit(_ node: ComputedStyleNode) {
            guard !node.style.isHidden, node.style.display != .none else { return }
            if let element = node.semanticElement {
                switch node.tag {
                case "video":
                    // Its children are never laid out (`prepareMedia`).
                    if videoSource(element, sources: sources(of: node)) != nil { kinds.insert(.video) }
                    return
                case "audio":
                    if audioSource(element, sources: sources(of: node)) != nil { kinds.insert(.audio) }
                    return
                case "iframe":
                    switch frame(element) {
                    case .video: kinds.insert(.video)
                    case .webPage: kinds.insert(.webPage)
                    case .empty: break
                    }
                    return
                case "canvas", "embed":
                    return
                case "object":
                    // Its fallback is laid out when its picture is missing, which only layout
                    // knows: it counts whenever there is one.
                    if !hasFallbackContent(node) { return }
                default:
                    break
                }
            }
            for case .element(let child) in node.children { visit(child) }
        }
        visit(root)
        return kinds
    }

    /// A frame whose `width` or `height` attribute is a pixel or less: a tracker,
    /// an empty box rather than a card.
    private static func isTracker(_ element: HTMLDOMElementSnapshot) -> Bool {
        ["width", "height"].contains { key in
            guard let raw = element.attribute(key)?.lowercased().replacingOccurrences(of: "px", with: ""),
                  let value = Double(raw.trimmingCharacters(in: .whitespaces)) else { return false }
            return value <= 1
        }
    }

    private static func pathExtension(_ address: String) -> String? {
        let path = (URL(string: address)?.path ?? address).lowercased()
        guard let dot = path.lastIndex(of: "."), path[dot...].count > 1 else { return nil }
        let ext = String(path[path.index(after: dot)...])
        return ext.contains("/") ? nil : ext
    }
}
