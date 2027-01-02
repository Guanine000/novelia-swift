import Foundation
import SwiftSoup

/// Resource discovery uses the engine's SVG renderability rules, without exposing a DOM/tree.
public enum HTMLResourceReferences {
    /// The pictures a chapter shows. `includingFallbackPictures: false` leaves out an
    /// `object`'s, which has its fallback content to show when the picture is missing:
    /// what is left is what layout cannot do without.
    public static func imageSources(in html: String, includingFallbackPictures: Bool = true) throws -> Set<String> {
        let document = try SwiftSoup.parse(html)
        var sources = Set<String>()
        for image in (try? document.select("img").array()) ?? [] {
            let source = (try? image.attr("src")) ?? ""
            if !source.isEmpty { sources.insert(source) }
        }
        // An `object` or `embed` of a picture shows it (`EmbeddedContent.picture`).
        for element in (try? document.select(includingFallbackPictures ? "object, embed" : "embed").array()) ?? [] {
            if let source = EmbeddedContent.picture(SwiftSoupHTMLSemanticAdapter.snapshot(element)) {
                sources.insert(source)
            }
        }
        for svg in (try? document.select("svg").array()) ?? [] {
            if let source = BoxTreeBuilder.svgWrappedImageSource(SwiftSoupHTMLSemanticAdapter.snapshot(svg)) {
                sources.insert(source)
            }
        }
        return sources
    }
}
