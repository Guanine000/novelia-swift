import Foundation

/// A run of a chapter's text the client may lay out more text after, or in place of
/// (`BrowserLayoutConfig.textSupplements`): the text of one block, or of one of its lines that
/// a `<br>` or a line feed the text keeps (`white-space: pre`, `pre-wrap`, `pre-line`) ends.
/// Every block that draws text has its units, in document order: a paragraph, a heading, a
/// list item, a table cell, a block inside an inline-block, each piece of a split paragraph
/// (`BrowserLayoutConfig.paragraphSegmenter`). A floated `::first-letter` is part of the unit
/// of the text it starts. Units are offered only to a layout with a supplier.
public struct BrowserTextUnit: Equatable, Sendable {
    /// The unit's characters in the chapter's source text, from its first character of text
    /// to its last. The line break that ends it is not in it.
    public let sourceRange: NSRange
    /// Its text, as `sourceText` holds it: white space collapsed, the text converted, a
    /// picture's U+FFFC where it stands.
    public let text: String
    /// The element whose content it is, lowercased (`p`, `li`, `td`); a piece of a split
    /// paragraph has its paragraph's.
    public let tag: String
    /// What the client draws for a piece of a split paragraph (`BrowserParagraphPiece.decoration`).
    public let decoration: BrowserHostDecoration?

    public init(sourceRange: NSRange, text: String, tag: String, decoration: BrowserHostDecoration? = nil) {
        self.sourceRange = sourceRange
        self.text = text
        self.tag = tag
        self.decoration = decoration
    }
}

/// Text the client lays out with one unit of the chapter (`BrowserTextUnit`): a translation,
/// say. It takes no character of the chapter's source text, as an added picture does not
/// (`BrowserAddedContent`): the source text, every offset in it, the paragraph ranges and the
/// pronunciation hints are the book's. Its fragments are `TextFragment.isAddedContent`, at an
/// empty range where the unit ends. A page that starts partway through added text is a reading
/// position by how far into the added content at that place it starts
/// (`BrowserPageGeometry.buildPageAddedStarts`).
///
/// It is set in the look of the unit's main text — the run covering most of it — inside the
/// inline boxes that text is in, edges and all, without the book's emphasis marks, upright
/// digits or letter spacing. Text after a piece of a split paragraph is a block beside the
/// piece, in the piece's box style, the texts of the piece's units one line each. Text inside a
/// float, a table cell, an inline-block or a positioned box keeps the width measured from the
/// book's text, and wraps in it.
public struct BrowserTextSupplement: Equatable, Sendable {
    public enum Placement: Equatable, Sendable {
        /// In a block of its own under the unit's text.
        case after
        /// In place of the unit's text, which keeps its characters in the source text and is
        /// not drawn; a picture among them, or a floated first letter, goes with it. Its
        /// characters stay before the text, each with no width, so any place in the unit (a
        /// bookmark, a search hit, the scroll position) is on the page and the line the text
        /// starts on.
        case replace
    }

    /// The unit's index in the list `textSupplements` was given.
    public var unit: Int
    public var text: String
    public var placement: Placement
    /// The text's language (BCP 47, `en`, `zh-Hant`); nil keeps the unit's.
    public var language: String?
    /// CSS declarations for the text: `color`, `font-size`, `font-family`, `font-weight`,
    /// `letter-spacing`. Applied over the style of the unit's text.
    public var textDeclarations: String
    /// CSS declarations for the block the text is laid out in, under the unit (`.after`):
    /// `margin`, `padding`, `text-align`, `text-indent`.
    public var boxDeclarations: String
    /// What the client draws for the text's block, as for a piece of a split paragraph; nil
    /// draws nothing. A unit's own decoration is not carried over unless given here.
    public var decoration: BrowserHostDecoration?

    public init(unit: Int, text: String, placement: Placement, language: String? = nil,
                textDeclarations: String = "", boxDeclarations: String = "",
                decoration: BrowserHostDecoration? = nil) {
        self.unit = unit
        self.text = text
        self.placement = placement
        self.language = language
        self.textDeclarations = textDeclarations
        self.boxDeclarations = boxDeclarations
        self.decoration = decoration
    }
}
