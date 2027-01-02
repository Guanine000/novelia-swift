import Foundation

/// A paragraph the client may split and restyle (`BrowserLayoutConfig.paragraphSegmenter`):
/// a block of text, inline pictures and ruby in the chapter's normal flow, in horizontal
/// writing.
///
/// Blocks that hold an inline-block, generated text (a `q`'s marks) or an inline box with its
/// own padding, border or background, list items, and blocks inside a float, a positioned box,
/// a table or a flex container are not offered.
public struct BrowserParagraph: Equatable, Sendable {
    /// The paragraph's characters in the chapter's source text, from its first character of
    /// text to its last: a picture at either end is not in it (whether it loads changes
    /// nothing here) and is laid out with the piece beside it.
    public let sourceRange: NSRange
    /// Its text, as `sourceText` holds it: white space collapsed, the text converted, a
    /// picture's U+FFFC, a ruby's base without its reading.
    public let text: String
    /// The element it is the content of, lowercased (`p`, `h1`, `div`); empty for an
    /// anonymous block.
    public let tag: String

    public init(sourceRange: NSRange, text: String, tag: String) {
        self.sourceRange = sourceRange
        self.text = text
        self.tag = tag
    }
}

/// What the client makes of one paragraph: consecutive pieces, each laid out as a block of
/// its own, and characters laid out with no width.
///
/// The chapter's source text is unchanged: reading positions, anchors, selection, search
/// and speech see the paragraph as written.
public struct BrowserParagraphSegmentation: Equatable, Sendable {
    /// The paragraph's index in the list the segmenter was given.
    public var paragraph: Int
    /// The pieces, in order. Together they cover the paragraph's characters, each piece
    /// starting where the one before it ended. Empty leaves the paragraph whole, and so do
    /// pieces with an edge inside a ruby's base: a ruby stays in one piece, with its reading.
    /// A picture goes with the piece holding its character; one the client added
    /// (`BrowserAddedContent`) with the piece holding the character before it.
    public var pieces: [BrowserParagraphPiece]
    /// Characters that keep their place in the source text but take no width and draw
    /// nothing: quotation marks a bubble stands in for, say. A character outside the Basic
    /// Multilingual Plane, a picture's and a ruby's base stay shown.
    public var hiddenRanges: [NSRange]

    public init(paragraph: Int, pieces: [BrowserParagraphPiece], hiddenRanges: [NSRange] = []) {
        self.paragraph = paragraph
        self.pieces = pieces
        self.hiddenRanges = hiddenRanges
    }
}

/// One piece of a split paragraph: an anonymous block inside the paragraph's own box,
/// inheriting from it.
public struct BrowserParagraphPiece: Equatable, Sendable {
    public var sourceRange: NSRange
    /// CSS declarations for the piece's box: `margin`, `padding`, `max-width`, `text-align`,
    /// `text-indent`. A piece is as wide as its text needs, up to the width it has, when
    /// `shrinksToFit` is set; auto inline margins then place it (`margin-left: auto` puts
    /// it at the end of the line).
    public var boxDeclarations: String
    /// CSS declarations for the text in the piece: `color`, `font-size`, `font-family`,
    /// `font-weight`, `letter-spacing`. Applied to every run, over what the book set, a ruby's
    /// base included; its reading takes the colour, family and weight and keeps its size
    /// against the base and its own letter spacing.
    public var textDeclarations: String
    public var shrinksToFit: Bool
    /// What the client draws for the piece's border box (`BrowserHostDecoration`).
    public var decoration: BrowserHostDecoration?

    public init(sourceRange: NSRange, boxDeclarations: String = "", textDeclarations: String = "",
                shrinksToFit: Bool = false, decoration: BrowserHostDecoration? = nil) {
        self.sourceRange = sourceRange
        self.boxDeclarations = boxDeclarations
        self.textDeclarations = textDeclarations
        self.shrinksToFit = shrinksToFit
        self.decoration = decoration
    }
}

/// A box the client paints itself. Its fill comes out of layout like a background's: one
/// `DisplayFillItem` per page the box is on (`fragmentPosition` says which slice), carrying
/// this, drawn through `DisplayList.draw`'s `hostDecoration` before the box's text.
///
/// `value` is the client's own description of what to draw; layout never reads it. A
/// class, so the fill fragments and display items that carry it grow by one pointer.
public final class BrowserHostDecoration: Hashable, Sendable {
    public let value: any Hashable & Sendable
    /// How far past the box the client may paint (an avatar beside it, a sticker on its
    /// corner): a scroll tile or a paint fragment that the box's ink reaches draws it
    /// (`DisplayFillItem.inkRect`).
    public let inkOutset: CGFloat

    public init(_ value: any Hashable & Sendable, inkOutset: CGFloat = 0) {
        self.value = value
        self.inkOutset = max(0, inkOutset)
    }

    public static func == (lhs: BrowserHostDecoration, rhs: BrowserHostDecoration) -> Bool {
        lhs === rhs || (lhs.inkOutset == rhs.inkOutset && AnyHashable(lhs.value) == AnyHashable(rhs.value))
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(AnyHashable(value))
        hasher.combine(inkOutset)
    }
}
