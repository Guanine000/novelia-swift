# Basic vertical-rl and shared ruby (0.4.0)

Available from the published 0.4.0 package. Consumers pass the writing mode
explicitly into capability checks and layout for paged and continuous reading.
Continuous vertical paint windows enter an RTL host in right-to-left order.
What admission reports is reported to the consumer and, since 0.45.0, laid out
all the same (degraded, every character drawn); the package owns no fallback
policy. Yuedu Reader lays out every EPUB chapter with the package; only its
whole-chapter translation uses its legacy renderer.

## Supported scope

Set `BrowserLayoutConfig.writingMode = .verticalRTL`. The explicit document
configuration owns the writing mode. With this configuration, authored
`writing-mode: vertical-rl` (including EPUB/WebKit spelling) is accepted.
Horizontal configuration reports authored vertical layout, and since 0.45.0
lays it out horizontally.

- Normal-flow blocks/inline text; top-to-bottom text and right-to-left columns;
  native Core Text vertical glyph forms, CJK/kana, combining clusters,
  supplementary characters and sideways Latin.
- Existing whitespace, line-height, first-line text-indent and fragmentation;
  CSS physical height/max-height constrain the inline axis. Margin, padding,
  background and border edges retain physical CSS meaning.
- Incremental page emission/cancellation and continuous documents. Continuous
  content grows in physical **width**, with fixed viewport **height**.
- One ruby semantic/measurement model for both modes: group ruby, paired direct
  rt, adjacent ruby, optional rb/rp and styled inline base/annotation spans.
  Annotation size defaults to 50%; authored rt font size, family, weight and
  color pass through the existing cascade.
- Centered, separate ruby over horizontal text or right of vertical text.
  Each group is atomic to the parent line breaker; an oversized group may
  overflow its available inline extent rather than split its reading.
- Authored `text-combine-upright` (縦中横) in vertical text: `all`, `digits`
  (Level 4, 2 to 4 digits), and the prefixed `-webkit-text-combine: horizontal`,
  `-epub-text-combine(-horizontal)`, `-ms-text-combine-horizontal`. Each text
  node, or each short digit run of it, becomes one upright cell: an em along
  the column and an em across, atomic to the line breaker like a ruby group.
  Its characters stay in `sourceText`; the cell is a horizontal text fragment
  inside the vertical page, composed by `CombinedUpright.line` (letter-spacing
  ignored, scaled horizontally to fit when wider than an em) and centred in
  the square. Selection, highlights and carets take the cell as one character
  of its column, as wide as the column (`DisplayTextItem.isCombinedUpright`
  marks the cell). Nothing combines automatically. The property is ignored in
  horizontal text, as CSS has it.
- Images (`img`), inline and as blocks (since 0.16). An image stays upright at
  its used size: its height runs along the column, its width across it, so
  `width` and `height` keep their physical meaning. An inline image is centred
  on the column's central baseline and the column widens to hold it; a block
  image is a block as wide as the image. As in horizontal text, an image longer
  than its column scales to it, where WebKit lets it overflow.

Vertical text also takes floats and inline-blocks (0.29), `audio` and `video`,
widths of any unit with their limits, `text-orientation`, tables, flex,
positioned boxes, and pictures and 縦中横 in a ruby (0.41–0.44). Admission still reports a
vector `svg` the host does not draw, an embedding element in a ruby, a ruby
element that combines upright and an element of another writing mode
(vertical-lr included); since 0.45.0 each is laid out on the vertical path all
the same.
Ruby with an rtc before its rt (since 0.44 one after the last rt runs as base
text), inter-character ruby, nested ruby but one level deep (since
0.17 a ruby's base may hold inner rubies of one base and one rt each beside its
text, under one outer annotation), and alternate alignment/merge are
reported in both modes, and laid out as inline text since 0.45.0. Scripts are
never run. Tables lay out on the transposed axes as horizontal
ones do: rows run from right to left and each row's cells from top to bottom. No full CSS Writing Modes or
EPUB compliance is claimed.

## One pipeline, axis conversion at the boundary

The frontend/cascade is unchanged except for retaining max-height and treating
rb as an inline element. `LogicalFlow` maps computed physical CSS sides into
canonical `(inline, block)` storage before box construction. The same
BlockLayout, InlineLayout, RubyInlineLayout and PageWalker calculate both modes.
Core Text receives vertical forms during shaping; retained metrics, glyph
matrices and source offsets describe the glyphs actually drawn.
`LogicalGeometry.physicalRect` converts logical fragments to physical
page/document coordinates. The painter uses Core Text's vertical run matrices;
it does not rotate Japanese characters independently.

Historical CGRect x/y slots inside the walker are canonical inline/block
coordinates, not physical vertical rectangles. Published results are converted:

- Page-local: top-left origin, x rightward, y downward, including content insets.
- Continuous: physical document coordinates; first column at the right edge.
- Tile: document coordinates translated by both tile-origin components.
- `DisplayTextItem.baselineY` keeps its API name but holds physical baseline
  **x** for vertical text (baseline **y** for horizontal text).
- Paged `documentRect` describes unfragmented flow, anchored at the flow's right
  edge; page relocation is reflected in `rect`. Use page-local geometry for
  page interactions, not a guessed page-index translation of documentRect.

Source indexes remain UTF-16 offsets in collapsed sourceText, never raw HTML
indexes. Readings do not enter sourceText. Base fragments map linearly;
annotation geometry maps atomically to the whole base. Styled annotation slices
retain their own shaped range with that atomic source mapping. Page selection
uses the same display geometry as hit testing. Links/anchors keep node identity.

Continuous vertical hosts use contentSize, documentPoint(forCharOffset:),
displayList.sourceRange(at:sourceText:) and items(in:). The older documentY and
charOffset(atDocumentY:) methods remain horizontal-host helpers.

## Ownership and verification

The serial-executor contract is unchanged. A page session runs on its caller's executor
(or on its `BrowserPageLayoutOwner`).
Continuous preparation/results stay on the consumer's serial executor. Retained
CTLines are used and released on that executor; results are not Sendable.
Resources are explicitly supplied; the engine never probes files or networks.
A new viewport/font requires a new document/session. Cancel the old session and
honor its generation before publishing results.

[VerticalExample.swift](../Examples/StandaloneConsumer/Sources/Consumer/VerticalExample.swift)
is compiled by the independent consumer using only public API.
VerticalLayoutTests checks exact bitmap equality with native CTFrameDraw, ruby
styles/ranges, reflow, pagination, continuous geometry and cancellation.
The Reader's optional corpus tests cover both the direct package/resource adapter
chain and importing the original EPUB into BookStore, opening EPUBPageRenderer,
and using its shared BrowserAuto instance from the scroll engine. Synthetic
Reader route tests also cover RTL tiles, source hits and chapter restoration.
