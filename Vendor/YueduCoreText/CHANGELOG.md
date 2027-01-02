# Changelog

All notable changes to YueduCoreText are documented in this file.

## [0.55.3] - 2026-12-25

### Fixed

- A justified line keeps each of its characters whole. Its gaps grew by a kern on a character's last UTF-16 unit, which split a character of several: 𠮷 (U+20BB7) and an emoji before a Han character drew as two missing glyphs, a variation selector or the last of a joined emoji as two more after its character, and the line ran past its end by their width. The kern goes on the whole character, in both writing modes; half-width ｶﾞ, one character of two glyphs, still takes it once. か゚ (U+304B U+309A) and ❤️ (U+2764 U+FE0F) had lost the kern, which left their line short.
- A line that ends with such a character, set with letter spacing or in vertical writing, reaches its end: the character was split to be measured, and the line was left ragged.

### Changed

- Line and page breaks are unchanged. Where a justified line held a character of several units, its characters are placed anew.

## [0.55.2] - 2026-12-24

### Fixed

- A floated first letter belongs to the paragraph it opens in `paragraphRanges`: a drop cap was a paragraph of its own, so selecting the paragraph left it out, and VoiceOver and a host that reads aloud by paragraph said the letter apart from its word. It is a float of one letter, with the punctuation about it, that the text beside it follows directly: a `::first-letter` or an element. Any other float is still a paragraph of its own. Layout and the source text are unchanged.

## [0.55.1] - 2026-12-23

### Fixed

- A layout owner holds no thread between steps. The layout thread of a `BrowserPageLayoutOwner` or `BrowserViewportLayoutOwner` waited for the next step until the owner was released, so a host that keeps an owner for every chapter it has scrolled through kept a thread for each: 212 threads in a process with 200 chapters, now 10 to 17. Where the system has no thread left to give, a new chapter's layout never started. The thread now ends when the owner has no step left to run, and the next step starts another. Steps still run one at a time, in order, at their task's priority, on an 8 MB stack.

### Changed

- A step that starts a thread costs its caller about 0.01 ms more (Xcode 27.3, release build, iPhone 18 Pro simulator). Layout itself is unchanged.

## [0.55.0] - 2026-12-22

### Added

- Author page breaks after a box: with `BrowserLayoutConfig.honorsPageBreaks`, the box that follows one with `break-after: page` (the values `break-before` takes, and `page-break-after`) starts a new page, as one with `break-before` does, its own block-start margin kept. A break after a box's last child is the box's too (CSS Fragmentation §3.1): its padding and border end on the page the child ends. A break after one box and before the next ends one page; one after a box nothing follows ends none. An empty box breaks (`<div style="page-break-after: always"></div>`), and a table breaks after its bottom caption.

### Fixed

- With `honorsPageBreaks`:
  - A block-start margin that leaves what follows the break no room on the new page is dropped, as after an unforced break. Kept, it carried the content to the page after and left a page with nothing on it (a title lowered by a share of the page's width, on a page wider than tall).
  - `centersSinglePage` leaves a chapter that a break divides at the page's top, as it does one longer than a page. It was centred as one page on each page its breaks made.
  - A break before a box's first child is the box's too when an absolutely positioned box comes before that child.
  - Not yet: a margin about as tall as the page still leaves a page with nothing on it when what it goes before is a float its box starts with, a paragraph whose own margin padding keeps from its box's, or a box outside the parent whose last boxes after the break are empty; a chapter that ends with a break and then an empty float inside a box with a background gets a page of that background.

### Changed

- Nothing is laid out differently with `honorsPageBreaks` off: of 41,523 page layouts of 13,841 test chapters, measured on 0.53.0 with this change, none changes. On, of the 16,011 page layouts of chapters whose markup or styles write a page break, 281 in 95 chapters change, and none gains a page a break left with nothing on it.

## [0.54.0] - 2026-12-22

### Added

- `BrowserLayoutConfig.letterSpacesTextIndent` counts the host's `letterSpacing` in a `text-indent` of characters: each `em` or `rem` of a positive indent, the book's own or the host's, takes the spacing of one character with it, so an indent of two characters sits on the third character of the lines below. It is counted once, on the element that declares the indent, before the value inherits. An element with a `letter-spacing` of the author's, a hanging (negative) indent, and `px`, `pt` and percentage indents are laid out as written.

### Changed

- Nothing is laid out differently with `letterSpacesTextIndent` off, the default, or with a `letterSpacing` of 0.

### Migration

- A host that sums its spacing into its own indent (`calc(2em + 6px)`, 0.52.0) goes back to the plain `em` when it turns the option on, or the spacing counts twice.

## [0.53.0] - 2026-12-22

### Added

- Author page breaks: with `BrowserLayoutConfig.honorsPageBreaks`, a box in the flow of the page with `break-before: page` (also `always`, `left`, `right`, `recto`, `verso`, or the CSS 2.1 `page-break-before: always`, `left`, `right`) starts a new page when content is on the page in progress. Its own block-start margin stays above it on the new page, and the margins before the break go with the page left (CSS Fragmentation §5.2); with paragraphs that have no margin of their own, its first line sits where the first line after a full page does.
  - A break never ends a page with nothing on it: one before the chapter's first content, one right after another and one with nothing after it end no page, nor does an empty box's background. The page a break ends is not stretched by 底部對齊.
  - The break is the box's own: a break before a box's first child is the box's too (CSS Fragmentation §3.1), so its background, borders and list marker go to the new page with the child; a box that starts its parent, both breaking, breaks once; the boxes the engine makes inside it (a paragraph split around a block or a 對話氣泡) do not break again; a table breaks with its caption.
  - Only in the flow of the page: a box in a float, a positioned box, a flex container, a table or an inline-block, or beside a float taller than a page or inside a box's overflow, breaks no page. A box below such a float or overflow does.
  - Paged layout only, horizontal and vertical; scroll layout ignores it. Off, the default, the property is read and lays out nothing.
  - Not yet: `break-after`; a chapter `centersSinglePage` centres is centred as one page on each page its breaks make; a kept margin that leaves the box's first line no room on the new page carries the line to the page after; a positioned box after a break inside its containing block moves with the break.

### Changed

- Nothing is laid out differently with `honorsPageBreaks` off: of 41,523 page layouts of 13,841 test chapters, measured on 0.51.0 with this change, none changes (one chapter reports another of its missing pictures first, as it already varied). The computed style holds the new property out of line, as `caption-side`.

## [0.52.0] - 2026-12-22

### Added

- `text-indent` lays out a `calc()` sum of lengths and percentages (`calc(2em + 6px)`), the terms `CSSLengthResolver.parseCalc` reads. Its `em` and `rem` terms resolve against the declaring element's font size before the value inherits, as a plain `em` indent does; a percentage term resolves against the line's width. A host that spaces every character by a letter spacing of its own (`BrowserLayoutConfig.letterSpacing`) indents N characters with `calc(Nem + N×spacing px)`, which keeps the first line on the grid of the lines below it. Before, any `calc()` in `text-indent` was reported as unsupported and indented nothing.

### Changed

- A `text-indent` without `calc()` is laid out exactly as in 0.51.0.

## [0.51.0] - 2026-12-21

### Fixed

- A chapter whose markup nests deeply no longer overflows the stack of the thread that lays it out. Styling, the box tree and layout recurse once per level of nesting, and in a release build a level costs up to 33 KB of stack (an unclosed `<font>` per paragraph). The Swift concurrency threads layout ran on have 512 KB, so about a dozen such levels killed the process, and markup that never closes an element nests one level deeper per paragraph; the deepest chapter of the 36-book fidelity corpus nests 10.
  - The parse bounds the tree at 64 levels below `<body>` (`HTMLNestingLimit`): a deeper subtree is rebuilt flat, in document order, each run of text and pictures in a copy of its element (tag and attributes). What is lost is inheritance between the levels past the limit.
  - Layout runs on threads with an 8 MB stack (`LayoutStack`): `BrowserChapterDocument.parse(input:)` and `evaluate(_:configuration:writingMode:)`, and every step of `BrowserPageLayoutOwner` and `BrowserViewportLayoutOwner`, whose actors run on a layout thread of their own. A task that awaits them keeps its cancellation, its task-local values and its priority.

### Added

- `LayoutStack.run(_:_:)` and `perform(_:_:)` run work on a layout thread and hand the result back to the caller, for the synchronous entry points: `HTMLLayoutDocument(evaluation:)` with `prepareContinuous`, `BrowserContinuousLayout.makeDocument`, and a `BrowserViewportLayoutOwner`'s creation.

### Changed

- No chapter nested within the limit is laid out differently: of 41,523 page layouts of 13,841 test chapters, none changes (one chapter reports another of its missing pictures first, as it already varied), and the render fidelity measurement (36 books, 567 chapters) scores exactly as 0.50.1.
- An owner's layout thread starts with its first step and ends when the owner is released; each `LayoutStack` call has a thread of its own for as long as it runs.

### Migration

- A host that calls the synchronous entry points from a Swift concurrency thread or the main thread moves those calls into `LayoutStack.run(_:_:)` or `perform(_:_:)`. Called outside them they still recurse on the caller's stack, which a chapter nested about a dozen levels deep overflows.

## [0.50.1] - 2026-12-21

### Fixed

- An `id` on an element that holds no text before a block now resolves (`anchorOffsets`, `charOffset(forSpine:fragment:)`) to where the next content starts: a block whose content is all in child blocks (`<div class="chapter" id="…"><p>…</p></div>`, as Project Gutenberg marks its sections), an empty block, and an empty inline element (`<p><a id="…"></a></p><h2>…`). These ids were missing from the map, so a table of contents entry, link or note back-reference that named one went to the top of its chapter. An id with nothing after it in the chapter resolves to the end of the source text.
- `BrowserScrollDocument.documentY(forCharOffset:)` for an offset past the chapter's last item, such as the end of the source text, is the last line's position instead of 0, the top of the chapter.

### Changed

- Nothing is laid out differently: the first fix adds entries to the anchor map and the second changes only the value `documentY(forCharOffset:)` returns.

## [0.50.0] - 2026-12-20

### Added

- `CSSFrontendInput.userStylesheet` is the host's user stylesheet, the CSS user origin (CSS Cascade 4 §6.1): a reading app's own defaults for a document whose styling it leaves to the author. Its declarations come after the UA's and before the HTML presentational hints and every author rule, so whatever the document declares wins over them — a `*` rule, or a type selector against the host's class — and a value the author sets on an ancestor wins by inheritance only where the user sheet declares nothing on the element. It takes plain rules with normal declarations: a rule inside `@media`, a `::first-letter` rule and `!important` are left out, each reported through `onDiagnostic`, and so is a normal declaration of a property its rule also declares `!important`. It comes with a four-argument initializer; the three-argument one is kept. Its rules do not decide an element's `direction`, and admission does not scan them for CSS it cannot lay out.
- Known limits of the user origin, for a host that puts more in it than layout defaults: an author's `display` other than `none` does not show again an element the user sheet hid, an author's `color: inherit` does not undo a user `color`, an author's `revert` goes back to the initial value rather than the user sheet's, and the box tree admission looks at has the user sheet's declarations in it (a user `list-style-position: inside` reports a list marker).

### Changed

- Without a user stylesheet nothing is laid out differently: of 41,523 page layouts of 13,841 test chapters, none changes (one chapter reports another of its missing pictures first, as it already varied), and the render fidelity measurement (36 books, 56 gap chapters) scores exactly as 0.49.0.

## [0.49.0] - 2026-12-20

### Added

- `CJKTypography.compressPunctuation(in:range:by:style:vertical:)` shortens a line by the blank space around its full-width punctuation (CLREQ and JLREQ line adjustment): at most half an em a mark, keeping 0.08 em of each blank, and nothing a mark's style holds fixed, an adjacent pair already took, or a box the host sized, whose advance a kern does not shorten. When the marks cannot give the whole amount it changes nothing.

### Changed

- An inline picture the host adds (`BrowserAddedContent`) never starts a line alone: it stays on the line of the character before it, or of the atomic unit there — a picture of the book, a ruby, a 縦中横 cell — in horizontal and vertical text. A character of a word with no break inside it brings the whole word; a word that fills its line keeps it while the picture starts the next, and a word too long for any line breaks as it would without the picture. Pictures added one after another stay with the text before the first, and a line may still end between one picture's text and the next's.
- When a horizontal line has no room for the picture and its character and the picture ends its paragraph's text, the line gives up blank space around its punctuation to keep them (`compressPunctuation`). Otherwise the character goes down with the picture, and the line it leaves is set as a paragraph's last line is, by `text-align-last`, never spread by `text-align: justify`. With a badge 1 em wide and a 0.15 em margin after each of 6,211 paragraphs of five web novels, 253 badges started a line alone in 0.48.0 and 8 do now, each after the `<br>` of an otherwise empty paragraph; of the 288 badges that needed room, 276 kept their line by giving up punctuation space in Simplified Chinese and 263 in Traditional, and the rest took their character down.
- Without added pictures nothing is laid out differently: 41,523 page layouts of 13,841 test chapters are laid out as in 0.48.0; one chapter reports another of its missing pictures first, as it already varied.

## [0.48.0] - 2026-12-20

### Added

- Paragraphs with inline pictures and ruby are offered to the paragraph segmenter (`BrowserLayoutConfig.paragraphSegmenter`), not only paragraphs of plain text. A picture or a ruby is a unit no piece edge cuts: it goes whole into the piece holding its character (a ruby's base), and a picture the host added, which has no character, goes with the character before it. An edge inside a ruby's base leaves the paragraph whole, and a hidden range over a picture or a ruby's base leaves it shown; both are reported through `onDiagnostic`. The offered range runs from the paragraph's first character of text to its last, and what lies beyond at either end — a picture, a ruby over nothing but a picture, a space a missing picture would drop — goes with the piece beside it, so whether a picture loads changes nothing the host is asked. A piece's text declarations restyle a ruby's base as any text; its reading takes the colour, family and weight and keeps its size against the base piece it stands over.
- `DisplayTextItem.isCombinedUpright` says a text item is a 縦中横 cell: horizontal text standing upright in a vertical column.
- `BrowserTextConversion.textRuns(under:)` gives the runs of text nodes a text conversion reads — joined across inline elements, split at every other element, a ruby's reading apart — so a host that rewrites a chapter's text itself reads it across the same context. The package's conversion uses the same function.

### Changed

- A 縦中横 cell is selected, highlighted and hit as one character of its column: its selection rects, hit testing and carets use the column's width, where they used the cell's glyphs, a short piece in the middle of the column. A scroll tile the column reaches holds the cell, and `DisplayList.hasSameContents` compares the column.
- Without a segmenter or the host's text styling nothing is laid out differently: 41,523 page layouts of 13,841 test chapters are laid out as in 0.47.0; one chapter reports another of its missing pictures first, as it already varied.

### Fixed

- A box that shrinks to fit its content — a float, an inline-block, a table cell, a split paragraph's piece — measures a ruby in the host's text styling (`BrowserLayoutConfig.textTransform`), as its line shapes it. Measured in the book's own style, a base the styling made larger left the box too narrow, and its last character wrapped.

## [0.47.0] - 2026-12-20

### Added

- A host can lay out text of its own with a chapter's units of text — a translation, say — without taking any character of the source text (`BrowserLayoutConfig.textSupplements`). Once the boxes are built and the paragraphs split, the engine offers the host the chapter's units (`BrowserTextUnit`): the text of each leaf block, cut at `<br>` and at the line feeds a box keeps (`pre`, `pre-wrap`, `pre-line`). A floated `::first-letter` belongs to the unit it starts, the blocks of an inline-block are units of their own, and so is each piece of a split paragraph. The host answers with a `BrowserTextSupplement` for each unit it adds text to, placed after the unit in a block of its own or in place of the unit's text. The source text, every offset, the paragraph ranges and the pronunciation hints stay the book's, so positions, bookmarks, highlights and speech do not move when the text is turned on or off.
- Added text stands where its unit ends, set in the look of the unit's main text and inside the inline boxes the unit is in. Text added after a piece of a split paragraph is a block in the piece's box style, drawn with the decoration the host gives. Display text items say whether they are added text (`DisplayTextItem.isAddedContent`). A replaced unit keeps every character before its text, each with no width and drawn as nothing, so any place in the unit — a bookmark, a search hit, a scroll position — is on the page and the line the text starts on. A replaced list item keeps its inside number.
- A place read off a line of added text is the last character of its unit, in the viewport's positions and in the whole scroll document, so a scroll position saved partway through the text comes back to the unit, not to the next one.
- A page that shows nothing but added content is a reading position of its own (`BrowserPageGeometry.buildPageAddedStarts`), found by how far into the added content at its place it starts. A picture counts 1 and text counts its UTF-16 length. A page with added content at more than one place — two table cells' translations side by side — counts through the first.
- VoiceOver's page text (`spokenText`) reads added text where it stands, after its unit, and says nothing of what the host hid: a replaced unit's text, and the quotation marks a bubble hides.
- The units the host was offered are published: `textUnits` on the page facts, on the viewport facts and on the continuous layout. Without a supplier nothing is collected and the boxes stay as built.

### Changed

- A character a host hides is no longer limited to one per run: a hidden run of any length is shaped as boxes of no size, one per character.
- Without a supplier nothing changes: 41,523 page layouts of 13,841 test chapters are laid out as in 0.46.1.

## [0.46.1] - 2026-12-20

### Fixed

- The reader's paragraph spacing (`BrowserLayoutConfig.paragraphSpacing`) is a gap between paragraphs like the margin it joins: an unforced page break that falls in it discards the rest of it, so what comes next starts at the next page's top (CSS Fragmentation §5.2). Kept, it set the next page's first line the spacing lower, and once 0.46.0 moved a padded box to the next page with its first line, the box after it no longer fitted its first line under its top there and left a page holding only the two backgrounds. Only spacing right under a box's last line counts — not a height the box is stretched to — and only in the flow the cursor follows: a float, a positioned box, boxes beside others or beside a float, and the walk gathered over overflow keep their own breaking. A box whose background covers its spacing ends with the page its text ends on.
- A box placed whole in the flow — a flex line, a table row, an inline-block's line — settles the margin before it at its top when it moves to the next page, so the line starts there with its leading, as WebKit pushes a line. Settled only at its first line, the margin was taken again from a line its row set lower than its top, and a flex line aligned to its end lifted its taller items above the page. A float moved to the next page leaves that margin to the flow's next content, as before.
- An absolutely positioned box neither discards nor forgets the margin of the flow it stands in: the margin under the paragraph before it lifted its label off its place, or was kept across a break.
- Of 41,523 page layouts of 13,841 test chapters, 2,702 change. In the shape with the app's paragraph spacing (13.6), 2,698: the page after a break in the spacing starts at its top, and what follows moves up with it; 78 chapters are a page shorter and none longer. In the two shapes without spacing, 4: a box set whole moving to the next page with its line's leading at the top. In vertical text the first column now meets the page's right edge, and in 5 chapters more of its ruby readings stand past that edge, in 6 fewer: the shapes without spacing already showed it, since a break does not count a reading that reaches past its column. One chapter reports another of its missing pictures first, as it already varied.

## [0.46.0] - 2026-12-19

### Added

- A host can split a paragraph into pieces, and style and paint each piece itself (`BrowserLayoutConfig.paragraphSegmenter`). Once per layout the engine offers the host the chapter's paragraphs of plain text (`BrowserParagraph`), in horizontal text. Each paragraph the host answers for (`BrowserParagraphSegmentation`) is laid out as one anonymous block per piece (`BrowserParagraphPiece`). A piece takes the host's CSS declarations for its box and for its text, and shrinks to fit its text when asked. The source text and every offset into it stay as they were: a piece holds the very characters it covers. A character the host hides (`hiddenRanges`) keeps its offset, takes no room, draws nothing and grows no line. A split paragraph is still one paragraph to selection and speech (`paragraphRanges`). It keeps its own background across its pieces, and takes the reader's paragraph spacing once, below its last piece. Pieces that do not cover their paragraph in order, or that cut a character as the reader sees it, leave the paragraph whole, as does a second answer for the same paragraph; each case is reported through `onDiagnostic`. Vertical text offers nothing.
- A piece's `decoration` (`BrowserHostDecoration`) comes out of layout on its box's fill (`DisplayFillItem.hostDecoration`), one per page slice, whether or not the box has a background. `DisplayList.draw(in:…hostDecoration:)` hands it to the host, which paints it over the box's background and under its text. Its `inkOutset` says how far the host's painting reaches past the box; a scroll document's tiles, its paint fragments and its height all take that reach in.

### Fixed

- A box goes to the next page with its first line. No break falls between a box's content edge and its first line (CSS Fragmentation §4.1), but a box whose first line did not fit under its top left that top on the page, a strip of background or border with nothing in it, while the line went on to the next. Such a box now goes to the next page whole when its top and first line fit a page, as WebKit moves it. It moves only from a page that already shows something (a page holding nothing keeps the box, and an inline picture in it still shrinks to the room left), and the page it leaves is not stretched by bottom justification. A table cell, a box out of the flow or inside one, an inline-block's content, a box beside others, text running past a box held shorter than it, and a first line pushed below a float keep their own breaking. Of 41,523 page layouts of 13,841 test chapters, 93 change, each a box's top no longer left behind and what moves after it; two gain a last page holding only the chapter's closing rule, as WebKit would set it.
- A ruby's elements no longer overrun a test thread's stack in unoptimized builds. Each element of a reading used to cost 270 KB of stack, so an `<a><span>` in an `rt` went past 512 KB.

## [0.45.0] - 2026-12-19

### Changed

- Layout lays out every chapter that has a body; admission's report is a diagnostic. What admission reports — a construct the engine sets with less than its CSS asks — is laid out by the closest rule the engine has, every character of the source drawn and in order, so a host need not hand the chapter to another renderer. `makeLayout` and `renderPages` no longer throw `BrowserLayoutFailure.unsupportedVerticalFeatures`, `.exceedsLayoutLimits`, `.unsupportedRuby` or `.unsupportedTextIndent`; the cases stay for source compatibility. A CSS frontend injected for evaluation that reports gaps still stops layout with `.unsupportedFrontendCapabilities`; the package's own frontend reports none. In particular:
  - a table past the nesting limit (`TableSupport.maximumTableNesting`) or the grid budget is one block holding its cells and captions as blocks, in source order; its rows give way to what they hold and its columns show nothing, so it stands no deeper than the elements it is written with;
  - a root (`body`) of a table role is a block, its content laid out as a block's;
  - a positioned box the engine does not place stays where it stands in the flow;
  - a ruby the engine does not set as ruby runs on the line: its base is the source text, an `rp` shows nothing and a reading follows its base in its own small type, holding no source text, whatever the reading's `display`;
  - `text-indent` values outside the subset are laid out as no indent;
  - in vertical text, what the vertical path does not set as WKWebView does (a box of the other writing mode, a vector picture) is laid out by that path all the same.
- An inside list marker (`list-style-position: inside`) opens its item's first line as generated text: the counter and its suffix, or a bullet and a space. It was not drawn. White space that would lead the item's text is dropped after it as before an outside marker, so the source text is the same whatever the marker's position.
- Admission judges a horizontal chapter's writing mode by what the cascade leaves: a vertical declaration that loses the cascade is no longer reported; a vertical element still is.
- `margin` and `padding` take `calc()` on their left and right sides (two, three or four values), as the longhands do.

### Fixed

- Measured against WKWebView iOS 27.2 (the app's fidelity scorer 6, reference extractor 5): the app's ten test books of what admission reports, 130 chapters, all on this engine, where 41 were on the legacy renderer before: horizontal blocks in vertical text from 38.1 to 48.4, vertical blocks in horizontal text from 53.6 to 59.1 and their column length from 47.8 to 51.9 (the orthogonal flow itself is not done); positioned boxes from 87.0 to 88.2; grid and reversed flex from 74.2 to 81.9; math functions from 76.4 to 84.7; floats in floats, `text-indent` keywords and inside markers from 78.5 to 93.6; ruby outside the subset from 71.7 to 87.7; the rest of vertical text from 67.1 to 85.7 (the video chapter from 60.6 to 93.3); table limits and anonymous boxes from 58.6 to 87.1. Three chapters stay a little under the legacy renderer, the degraded constructs they test: a fixed box (1.5), a box positioned among a paragraph's lines (3.1) and `clamp()` (1.9). Across the app's corpus of 567 chapters only one changes, by 1.27 up, the `background` shorthand above; a census of 13,841 chapters at three page sizes keeps 41,522 of 41,523 layouts page for page, the other a page break 3.75 points lower beside the same background.
- Content a table, row group or row holds that is not a part of it — text, an inline or a block, as a `display: table` box may hold — gets the anonymous cell and row CSS 2.1 §17.2.1 puts there, and rows, row groups, captions and columns outside a table get an anonymous table. Such content was dropped. A `colspan` of 0 is 1, as HTML says.
- A picture given a table role is no table part, in a table or an inline-table: it keeps its picture and its place in the source. A ruby's `rt` or `rp` given a table role stays its reading, holding no source text. A no-break or ideographic space, or a line feed `pre-line` keeps, between table parts is content, not white space an anonymous table passes by.
- A table in an `object`'s fallback content counts the tables around it and is laid out as blocks past the limit, as anywhere else.
- A `video` with nothing to play — no source, or a host that plays no video — is an empty box of its `width` and `height`, 300 by 150 by default, in either writing mode, as WKWebView shows it. Its fallback content was laid out. The box holds one character of the source text, as a picture does.
- A box pinned in a box the layout puts in the flow goes in the flow too, rather than out of it over what follows.
- VoiceOver reads an inside list counter where its item starts, as an outside one; an inside bullet, a `q`'s marks and a ruby's reading laid out on the line say nothing.
- A shorthand (`margin`, `padding`, `gap`, `border-spacing`, `flex`, `border-width`, `background`) keeps a function's arguments in one value; `margin: 0 calc(10% + 2px)` was split at its spaces, and `background: rgba(255, 255, 255, 0.8)` painted nothing.
- A page of nothing but generated text (a list marker, a ruby's reading laid out as text, a `q`'s marks) starts where that text stands, not at the chapter's end, so the page after it does not start before it.

## [0.44.0] - 2026-12-19

### Added

- Gaiji pictures in a ruby, as Japanese books draw characters no font has. An `img` in a ruby's base is set on the base's line at its used size, the reading over it, and keeps its one character of the source text as every picture does, so the ruby's range takes it in whether or not it loads; one in a reading is sized by the reading's font and has none, as WKWebView (iOS 27.2) sets them. In vertical text both stand upright. A reading a picture stands in for, or one whose picture did not load, is no pronunciation hint, and the scroll reader's estimate of a box not laid out yet counts a ruby's pictures. A MathML or SVG picture drawn by the host is not taken in a ruby. Such a chapter used to be turned away.
- 縦中横 in a ruby's base and in its reading, in vertical text: each authored cell is one cell of its line, a reading's in the reading's font, and a base's cell takes one emphasis mark. A ruby element that combines is still turned away.
- What follows a ruby's last `rt`, an `rtc` among it, runs on the line as base text with no reading, as WKWebView sets an `rtc`; an ideographic or no-break space there is a character of the source. An `rtc` before an `rt`, and an inner ruby with text after its reading, are still turned away.
- Flex containers in vertical text, laid out on the transposed axes with the item rules of horizontal text: a row runs down the column and a column from right to left.
- `flex-basis` along a column whose height is not its own, in either writing mode: it is the item's size, its content the least it takes. It was ignored there.
- Absolutely positioned boxes in vertical text, judged and laid out on the transposed axes: `right` and `left` are across the page, `top` and `bottom` down it. A box pinned by one side shrinks to its text there too.
- A box pinned by `bottom` (in vertical text by `left`) is placed once its containing block's height is known, in either writing mode, when it is the last box shown in its block. A box pinned by `top` and `bottom` with no height spans between them (in vertical text by `right` and `left`), and places its own boxes pinned by `bottom` against that height.

### Changed

- Admission turns away a wrapping flex column whose height is definite (in vertical text, its width), which layout sets on one line, in horizontal text too; a percentage, alone or in `calc()`, on either of a positioned box's `top` and `bottom`, where only a bare percentage on the side layout used was checked; and a box pinned by `bottom` alone that is not the last box shown in its block.
- A positioned box with no width shrinks within what its containing block leaves after the side it is pinned by (CSS 2.1 §10.3.7), in horizontal text too; it could take the whole width.

### Fixed

- Measured against WKWebView iOS 27.2 (the app's fidelity scorer 6, reference extractor 5): the app's test book of ruby pictures goes from 75.9 on the legacy renderer to 96.4 on this engine; its vertical one, with 縦中横 in bases and readings, from 74.2 to 97.5; and its book of flex and positioned boxes in vertical text from 60.6 to 83.6 (chapter by chapter 44.5 to 71.2 and 76.8 to 95.9). A census of the app's corpus, 41,523 layouts of 13,841 chapters, is page for page the same as with 0.43.0, and turns no chapter away.

## [0.43.0] - 2026-12-19

### Added

- Tables in vertical text. A table lays out on the transposed axes as a horizontal one does, as WKWebView (iOS 27.2) sets it: its rows run from right to left and each row's cells from top to bottom, their text in vertical lines; `border-spacing` takes its first length down the page and its second across it; `vertical-align` places a cell's content across the page (`top` at the right) and `text-align` down it; a caption sits on the right, or on the left with `caption-side: bottom`; a header group comes first and a footer group last; down the page a percentage size resolves and across it it is auto; a table longer than a page goes on to the next page by whole rows. Separated and collapsed borders, column and row spans, captions, column elements, a table in a cell and `display: table` all take this path. Such a chapter used to be turned away.

### Changed

- Layout turns away a table nested past the limit or over the grid budget (`HTMLLayoutError.unsupported([.table])`) even when the capability check is skipped, in either writing mode.
- In vertical text, a block picture in a shrink-to-fit box (a float, an inline-block, a table cell) counts its height across the column when the box measures its content; it counted its width.
- Admission turns away a table the box tree does not build: a `body` or root laid out as a table, a picture given a table role, and a caption with a `text-indent` the engine does not lay out. They were laid out with nothing in them.

### Fixed

- Viewport units in `border-spacing` resolve against the viewport; they counted as 0 before, in horizontal text too.
- A captioned table's margins in viewport units resolve against the viewport, as the table's own do.
- Measured against WKWebView iOS 27.2 (the app's fidelity scorer 6, reference extractor 5): the app's test book of vertical tables goes from 28.0 on the legacy renderer to 79.3 on this engine (36.9 to 89.3, 27.5 to 57.4 and 19.6 to 91.2 by chapter). The second chapter draws as WebKit does; its score is held down by the scorer, which pairs text that moved only in runs of six characters or more, while that table's cells, read in a different order from WebKit's (a caption at the bottom, the footer group written first), hold three to five. All 13,841 chapters of the app's test library lay out page for page as with 0.42.0 in three page shapes.

## [0.42.0] - 2026-12-19

### Added

- Vertical text takes sizes across the page, the block axis there: `width`, `min-width` and `max-width` as lengths, percentages, viewport units and sums of a percentage, on blocks and pictures. A `max-width` holds a block and its text runs on past it, under the next block, as WKWebView (iOS 27.2) sets it. A percentage across the page resolves against a block of a definite width for a picture (`max-width: 100%` in a block 200px wide is 200) and leaves the property auto otherwise (`img { max-width: 100% }` in a paragraph keeps the picture's own size), as in WKWebView. Such a chapter used to be turned away.
- `max-height` on a block: the box is held at it and its content runs on past it. A percentage leaves it none, against a containing block whose height normal flow leaves indefinite.

### Fixed

- Viewport units resolve on the axis they name in vertical text: `height: 50vh` is half the page's height, where it was taken against its width or left unresolved.
- `vw` and `vh` on a width, a minimum or maximum width, a side margin or a side padding resolve, while the box tree is built and while it is laid out alike; they were left unresolved (`width: 50vw` came out the container's whole width).
- `max-width: none` lifts an earlier `max-width`; `max-height`, `min-height`, `min-width` and `max-width` ignore a value they cannot read, and the earlier one stands, where an unreadable `max-height` or `min-height` used to wipe it out. `inherit`, `initial` and `unset` are read.
- Text that runs past a box held shorter than it, by a `height` or a `max-height`, stays in sight. What follows the box starts at its end, under that text, as WKWebView draws it; walked in order, it met a walker already on the page the text had run on to and was put above that page's top edge, out of sight (`div { height: 40px }` around three pages of text left the next paragraph 2,660 points above the last page). Pagination gathers that text and what it overlaps, from the box holding it until the walk has left the box and reached a step below the text's end, and places them from the top down, as beside a float taller than a page; a float, flex line or table row taller than a page met there is gathered whole with it. The document's extent takes such text in, so document positions across a vertical chapter whose last box is held short stay positive, and a lazily laid out chapter looking for a position goes on past a page that holds text from further on while gathered text before that position waits to be placed.
- The reader's paragraph spacing under a box with a `max-height` it does not reach is a gap at a page break again, as without the limit.
- The scroll reader's viewport session resolves the `html` element's viewport units as the paged layout does (`padding-left: 10vh` was 0 there).
- A picture in an inline-block or a shrink-to-fit box counts its own lengths and viewport units, on the axes layout runs on, when the box is measured; a percentage of the container counts as auto there. `width: 50vw` on a 100 by 100 picture in vertical text made the box 100 long, and the picture was held to it.
- Steps gathered beside a float or a side-by-side line are taken from the end of an array held in reverse instead of removed from its front.
- Measured against WKWebView iOS 27.2 (the app's fidelity scorer 6, reference extractor 5): the app's test book of sizes across the page in vertical text goes from 64.2 on the legacy renderer to 96.6 on this engine (60.1 to 94.2 and 68.3 to 98.9 by chapter); its vertical book of user-agent rules, which an `hr` with `width="50%"` used to keep on the legacy renderer, from 49.4 to 99.1; and its book of block limits and viewport units from 90.8 to 99.8. All 13,841 chapters of the app's test library lay out page for page as with 0.41.0 in three page shapes, text and pictures at the same places, except that on two table-of-contents pages in the reader's own spacing a float's text and the text beside it, in a box held shorter than them, come in top-down order.

## [0.41.0] - 2026-12-19

### Added

- `text-orientation`, and its `-webkit-` and `-epub-` spellings, in vertical text: `upright` stands every character of a run, Latin letters and digits one em each; `sideways` lays every character on its side, ideographs too, centred on the column. Ruby text and the length an inline-block is measured at follow it. The prefixed spellings also take the earlier draft's `sideways-right`, as `sideways`, and `vertical-right`, as `mixed`, which `text-orientation` itself drops, as WKWebView (iOS 27.2) reads them. Inherited. A vertical chapter that declares one is no longer turned away.
- A vertical chapter takes `video` and `audio` with controls: the audio bar stands at 250 by 31, centred on its column, as WKWebView sets it; the video's card is the block it is in horizontal writing. A video with nothing to play still keeps a vertical chapter away.

### Changed

- `text-combine-upright` and its spellings drop a value they do not know, and the value before it stands (`all` then `digits 5` combines, as in WKWebView); a spelling the cascade does not read, such as `-moz-text-combine-upright`, is ignored. Either used to turn a vertical chapter away. `TextCombineUpright.parse` still returns `.unsupported` for such a value, for callers that read it themselves.
- A declaration block drops a `text-combine-upright` or `text-orientation` value its property does not take as it is read, as it drops a `text-indent` it cannot take, so an earlier declaration in the same block stands.

### Fixed

- An embedding element inside a ruby is judged by admission as layout meets it: a `video`, `audio`, `iframe`, `embed` or `canvas`, and an `object` of a picture type or with no fallback, are pictures a ruby does not hold, after its last annotation too; an `object` that shows its fallback is that fallback, laid out as the base's text. Admission took a chapter with such a picture in a ruby and layout then refused it.
- A combining mark that starts a run of another `text-orientation` than its base's is turned with its base.
- `revert` and `revert-layer` on `text-combine-upright` and `text-orientation` take the parent's value, as `unset` does.
- Measured against WKWebView iOS 27.2 (the app's fidelity scorer 6, reference extractor 5): the app's test book of vertical declarations goes from 62.1 on the legacy renderer to 88.5 on this engine, one chapter each for `text-orientation` (79.0 to 99.4), `text-combine-upright` (74.7 to 99.6), and audio and video (32.5 to 66.3; the book packs no media files). All 13,841 chapters of the app's test library lay out page for page as with 0.40.0 in three page shapes.

## [0.40.0] - 2026-12-18

### Added

- `audio`, `iframe`, `object`, `embed` and `canvas` are laid out as WKWebView lays them out with content scripts off (iOS 27.2), none of them showing its children except an `object` that loads nothing:
  - an `audio` with controls is WebKit's 250 by 31 control bar (a gray bar with a play button, the times, and an empty track with its knob), with a source or without;
  - an `iframe` is a box with html.css's 2px inset border in the text colour (`frameborder="0"` or `"no"` takes it off), its content 300 by 150 unless `width`, `height` or CSS size it; the border is added to the size it is given, and not again under `box-sizing: border-box`;
  - an `object` or `embed` of a picture type (its `type`, or without one its address's extension) is that picture; any other `object` shows its fallback content, as does one whose picture is missing, and with none is an empty box, as is any other `embed`;
  - a `canvas` is an empty box; an empty box is 300 by 150 unless sized, each dimension taken on its own.
- `BrowserLayoutConfig.supportedMediaKinds` (default `[.video]`) says what the host plays when the reader taps a card (`EPUBMediaAttachment`). An `audio` with a source becomes a `.audio` card, an `iframe` whose `src` is a video file a `.video` card and one whose `src` is an `http`, `https` or `data:text/html` page a `.webPage` card (`EPUBMediaKind.webPage`; a frame a pixel or less across is a tracker, an empty box, and one with `srcdoc` loads nothing); a `video` with a source is a `.video` card as before. A chapter with a card of a kind the host does not list is turned away (`scriptedInteractive`), read from the tree layout meets: a hidden element, or one inside an element that stands in for its children, asks nothing.
- `MediaPlaceholderRenderer.audioImage()`, `webPageImage(size:title:address:)`, `emptyImage(size:)` and `frameSize` draw those cards and boxes.
- `HTMLResourceReferences.imageSources(in:includingFallbackPictures:)` lists the pictures `object` and `embed` show; a document that lays out validates without an `object`'s picture, which then shows its fallback.

### Changed

- A block formula the host draws (`<math display="block">`, or one CSS makes a block) is as wide as its line with its picture centred, scaled down only when wider than the line; an svg the host draws without `width` and `height` attributes is as wide as its line, its height in the picture's proportions. Horizontal writing only, and only where the author's CSS sets no size.
- An `inset` or `outset` border in a colour too dark to darken (at or below rgb(32,32,32)) is lightened once for its dark sides and twice for its light sides, as WebKit paints it: black is 84 and 168, an `iframe`'s default border included. It was left as it was on the dark sides and lightened once on the light ones.
- A book's `width` and `height` on these elements are kept finite and within 20,000 points, and a placeholder is drawn within 4 million pixels.
- Measured against WKWebView iOS 27.2 (the app's fidelity scorer 6, reference extractor 5): the app's test book of embedded content, one chapter each for audio bars, a frame holding a video, frames holding a page and a tracker, objects and embeds, and a canvas, goes from 46.2 on the legacy renderer to 99.9 (the chapters from 19.1–65.4 to 99.8–100.0). The 567 chapters of the 36-book corpus lay out and paint as with 0.39.0, every page alike.
- With `supportedMediaKinds` and `supportedExternalEmbeds` at their defaults, all 13,841 chapters of the app's test library lay out page for page as with 0.39.0 in three page shapes (measured before the border colour and audio bar changes, which paint and lay out nothing else); one chapter fails on a missing picture both times.

## [0.39.0] - 2026-12-18

### Added

- Formulas and vector pictures the host draws. A host that can draw MathML or vector SVG into pictures lists the kinds in `BrowserLayoutConfig.supportedExternalEmbeds` (`BrowserExternalEmbedKind`: `mathML`, `vectorSVG`); admission then takes chapters with them, a prefixed `<m:math>` included. `BrowserChapterEvaluation.externalRenderRequests` lists each displayed element to draw (`BrowserExternalRenderRequest`): a key, its markup as written, its font size and text colour (and whether the colour is the theme's, so a theme change redraws only what uses it), block or inline, its alternative text (`alttext` or `aria-label` for a formula, `aria-label` or `<title>` for an svg, none when it or an ancestor is hidden from assistive technology) and its `width` and `height` attributes. The same formula drawn and read the same way has one key, so a host draws it once. An element displayed as a table part has no picture to stand for it: its chapter is turned away. Layout takes each element as the picture the image loader returns for its key, at the picture's size: one U+FFFC in the source text whether the host drew it or not, nothing drawn without a picture, and the collapsible space after it kept either way, so no offset after it moves. Admission judges the tree layout builds, with each element as its picture: a vector svg in a vertical chapter is accepted, and a formula inside a ruby base is turned away.
- An inline picture that carries a baseline offset (UIKit `withBaselineOffset(fromBottom:)`) keeps that share of its height below the line's baseline, at the size it is laid out at, as a formula's depth below its baseline. Horizontal writing only.
- `DisplayList.spokenText(pageText:pageRange:paragraphRanges:alternatives:)` reads the text a host names for a picture's source in place of its U+FFFC, so a formula is read aloud by its alternative text.
- `<math display="block">` is a block (mathml.css), a default the author's CSS overrides.

### Changed

- A prefixed `<m:math>` is MathML to admission, as `<math>` is: without `.mathML` in `supportedExternalEmbeds` it keeps the chapter off the engine, where its text was laid out before.
- `::first-letter` stops at a formula or a vector svg the host draws, as at a picture, instead of cutting into it, and stops at the first atomic box at any depth, not only at one among its own children.
- `HTMLLayoutDocument` made without an evaluation judges admission with its own configuration (its supported embeds, media and fonts), as one made from an evaluation does.
- With `supportedExternalEmbeds` empty, as by default, 13,841 chapters of the app's test library lay out page for page as with 0.38.0 in three page shapes (41,523 layouts).

## [0.38.0] - 2026-12-18

### Added

- `direction` and the HTML `dir` attribute (`rtl`, `ltr`; `auto` keeps the inherited direction) make a block's lines right to left in horizontal writing. Its text is laid out in that base direction, so a line that starts with Latin letters or digits still reads from the right, and its runs follow one another from the right; a line too long for its box keeps its right edge and overflows past the left. `start`, a justified paragraph's last line and lines with no `text-align` sit at the right; `end` is inherited as the keyword and each element takes its own end; `text-indent` is taken at the right; the spaces a line ends with take no room, so its text meets the right edge. An element's direction is decided before its declarations apply, so logical sides follow it wherever `direction` is declared: the UA list indent and `dd` margin, author `margin-inline-*`, `padding-inline-*` and `border-inline-*`, and an inline box's start and end edges, whose background leaves its margins bare. A list item's marker sits past its right edge and reads from the right (`1.` puts its period towards the text), and a narrower block sits at the right of a right-to-left containing block; an absolutely positioned box keeps its offsets. A vertical chapter ignores `direction` and `dir`. Runs of a mixed-direction phrase are not reordered across one another, an inline box with a direction of its own opens no embedding, so its start and end edges follow its paragraph's direction as its text does, and tables keep their column order.

### Fixed

- A forced break (`<br>`, a preserved line feed) always ends its line (CSS Text 3 §5.1). Core Text's line breaker ran past one at the end of a language-tagged run followed by a run with no language, such as a picture's: two `<br/>` before a picture in a `lang="he"` document made one line, and everything after moved up a line.
- Measured against WKWebView iOS 27.2 (the app's fidelity scorer 4): a Hebrew book's copyright page, right to left by `dir` alone, goes from 38.2 to 99.5, and its ten other chapters, already right-aligned by their CSS, rise by 0.2–1.2. The app's test book of the `dir` attribute goes from 67.5 and 80.8 to 92.2 and 96.4, and its test book of a break before a picture from 86.2 to 95.1. The other 556 chapters of the 36-book corpus score as before.

## [0.37.0] - 2026-12-18

### Added

- A picture's percentage height and percentage `max-height`, alone or in `calc()`, resolve against its containing block's height when that height is a length (CSS 2.1 §10.5), as a cover page's `img { height: 100% }` inside a `98vh` block has it; an anonymous block that text beside the picture makes is passed over. Elsewhere they stay auto, as before, and the result is clamped as every length is.
- `object-fit` (`fill`, `contain`, `cover`, `none`, `scale-down`) paints a picture inside its box, centred (CSS Images 3 §5.5; no `object-position`), in paged and scroll layout alike: `DisplayImageItem.tiling` carries the picture's tile and its box as the clip. A page fit keeps a fitted picture's box width and clamps only its height. Horizontal writing only: a vertical chapter's pictures fill their boxes.

### Changed

- A height from CSS stays when `max-width` or the container's width clamps a picture's width, and a specified width stays when `max-height` clamps its height (CSS 2.1 §10.4): the picture fills its box as `object-fit` says, stretched by default, as WebKit draws it. With only a height kept, its maximum applies first and the width follows from it. A height from an HTML attribute still scales with a clamped width, as the reader's `img { height: auto }` has it, and every height in vertical writing does. A block picture's box is as tall as the picture its clamps leave.

### Fixed

- Scroll mode (`BrowserViewportSession`, which `BrowserViewportLayoutOwner` runs) resolves heights and widths in `vh` and `vw` against its column, as a page resolves them against itself. They fell back to auto there, so a cover's `98vh` box kept its picture's ratio in scroll mode.
- A block's `min-height` in `vh` or `vw` resolves as its `height` does, on a page and in scroll mode; it was ignored. Horizontal writing only: a vertical chapter lays out transposed, and its viewport units in a minimum stay unresolved.
- Scroll mode estimates a picture's line it has not laid out yet at the picture's height, pictures side by side counting once, so a first window inside a tall picture's box draws the picture instead of nothing.
- Measured against WKWebView iOS 27.2 (the app's fidelity scorer 4): in the app's test book of picture heights, a publisher's cover page and title page go from 70.5 to 100.0, the five `object-fit` values from 79.8 to 96.7 and kept heights from 91.9 to 97.3. In the app's 36-book corpus, the five cover pages written this way go from 58.9–77.1 to 99.7–100.0; the other 562 chapters score as before, and every chapter stays on the engine.

## [0.36.0] - 2026-12-18

### Added

- A table in a cell is laid out in it: a cell holds block flow of its own, so a table, or a cell standing alone, inside it starts a table of its own (an anonymous one around the stray cell). A table's width is decided where it is laid out, against its containing block's real width, so an auto or percentage table in a padded block or a narrow cell fits it; a table in a cell measures as its columns' preferred width. A table goes at most one table deep: a third table inside keeps the chapter off the engine (`TableSupport.maximumTableNesting`), which bounds the stack and the re-layout nested cells take.
- An inline-table holding rows, row groups, columns or captions of its own is laid out as a table and placed on its line as one box, on its first row's baseline (CSS 2.1 §10.8.1; WebKit `RenderTableSection::firstLineBaseline`). Cells standing alone in it get their row. Around plain content it stays an inline-block.
- Cells aligned on the baseline, as cells of rows made with `display` are and `super` and `sub` cells, put their first line's baseline on the row's, the row tall enough for the deepest of them below it (CSS 2.1 §17.5.3). They were centred. A cell whose content starts with a table takes that table's first row's baseline. In scroll mode such a cell is laid out whole, so its row's height does not depend on which of its lines are in view.

### Fixed

- `valign` on `thead`, `tbody`, `tfoot`, `tr`, `td` and `th` aligns its cells (HTML §15.3.8). Rows and cells inherit `vertical-align` from their parent, as WebKit's html.css makes them: a row group's middle, or a row's own value, reaches its cells. A row written straight in a table, as XHTML leaves it with no `tbody`, is middle-aligned (`table > tr`).
- An anonymous box no longer inherits the inline-table flag, which made an inline-table's anonymous row another inline-table.
- An unoptimized build takes about 130 KB less stack on the deepest path of a paragraph: trimming a line's spaces no longer copies its runs at every read (measured on CI's Xcode 16.4; 39 KB to 4 KB a trim on Xcode 27). Content nested as deep as the engine takes keeps within a 512 KB thread.
- Measured against WKWebView iOS 27.2 (the app's fidelity scorer 4): in the app's test book of table structures, a table in a cell goes from 26.8 to 100.0 and an inline-table with rows of its own from 48.9 to 98.2, both laid out by the app's legacy engine before. One chapter of the app's 36-book corpus gains 0.1, the other 566 score as before, and every chapter stays on the engine.

## [0.35.0] - 2026-12-17

### Added

- Captions (`<caption>`, `display: table-caption`) are laid out above or below their table by `caption-side`, at the table's width, inside an anonymous wrapper that takes the table's margins; the table box keeps its border, padding and background. A table is at least as wide as its captions' longest unbreakable piece, the extra going to its content-sized columns by their content (WebKit `RenderTable::computePreferredLogicalWidths`). `caption-side` is inherited.
- Column elements (`<col>`, `<colgroup>`, `display: table-column` and `table-column-group`): `span` counts columns, a `width` sizes its column's cells, never narrower than a word they cannot break, and a column's and its group's backgrounds paint under its cells.
- Cells spanning rows (`rowspan`). A span ends with its row group; `rowspan="0"` is 1, as WebKit takes it. A cell taller than its rows makes the last of them taller (webkit.org/b/52185); cells are aligned once in their rows' final height. A row whose only cell spans has no height of its own. Rows tied by a span page as one band: moved whole when they fit a page, walked side by side when taller. A spanning cell shows its first row's background; collapsed borders find a spanning cell's neighbours by the rows it covers.

### Changed

- A table's text is built in the order its parts are drawn: top captions, header groups, bodies and bare rows, footer groups, bottom captions. A footer group or bottom caption written first had its text on the table's last page ahead of every page before it.
- A page starts at its first source at or after where the page before it starts, in `BrowserPageGeometry.buildPageRanges` and in a session alike: a spanning cell aligned to the bottom of a band crossing a page break draws its earlier text on the later page. A page holding only such text starts where the page before does.
- colspan is 1 to 1000, as HTML and WebKit cap it. A table whose cells cover more than a million row slots together, or reach more than a hundred thousand columns, keeps the chapter off the engine (`TableSupport.maximumCoveredRowSlots`, `maximumColumns`).

### Fixed

- Row and row-group backgrounds paint under each cell, as WebKit paints them (`RenderTableSection::paintCell`): the spacing between cells shows only the table's background, and a later row's background no longer covers a cell spanning into it.
- An auto-width table with a percentage column is as wide as WebKit makes it: the column holding its content is its share, and the other columns fit in what the percentages leave.
- A cell's own width in an earlier row no longer keeps a later row's content out of its column's width. A cell's height under `box-sizing: border-box` is its border box. A table's `max-width` and `min-width` are applied before its captions take its width.
- Measured against WKWebView iOS 27.2 (the app's fidelity scorer 4, which pairs text drawn in another order than the reference's): chapter 43 of 洪武大帝 goes from 67.2 to 88.4 and Georgia from 97.7 to 98.5, two other chapters of the app's 36-book corpus gain less than 0.1, no chapter scores lower, and all 567 stay on the engine. Test books: S025's columns go from 71.3 to 100.0, its captions from 24.7 to 99.9, its row spans from 35.1 to 99.9 and its collapsed and striped row spans from 36.1 to 94.5, and S006's table from 36.6 to 85.9, all but the columns laid out by the app's own paginator before. In the corpus laid out as three page shapes (41,523 layouts), the release against 0.34.0 leaves 41,503 unchanged, moves content within the same pages in 17 and a page start in one (洪武大帝 chapter 43); no page count changes, and two layouts keep their missing-picture failure under another picture's name.

## [0.34.0] - 2026-12-16

### Added

- `BrowserLayoutConfig.textConversion` (`BrowserTextConversion`): rewrites a chapter's text before layout, as a reader's 繁簡轉換 does. The conversion gets the body's text in one call: each paragraph, forced line or other block apart, with a line feed between them, and the text across inline elements joined, so a conversion reading context sees `复<b>制</b>` as one word; a ruby annotation reads alone and leaves its base text joined. The result is cut back into the text nodes. Every character must keep its UTF-16 width and every space its place, since positions, anchors and highlights are offsets into the text as written: a result that does not lays the chapter out as written and is reported through `onDiagnostic`. Footnotes shown in place are converted with the text. The conversion's `identifier` is one of the cascade inputs, so `BrowserChapterEvaluation.accepts(_:)` refuses a configuration with another conversion or none.

### Fixed

- An inline box's horizontal margins take room on its line (CSS 2.1 §10.3.1) and paint nothing. They were ignored: verse set as `<span class="num">1.1</span><span class="lin">…</span>` with `margin-left: 2em` and `5em` started every line at the left edge. Negative margins count as zero, as before.
- Collapsible spaces beside an inline box's edges at a line's ends are removed (CSS Text 3 §4.1.2), as WKWebView iOS 27.2 removes them: spaces after a box that opens a line, and spaces before a box's end at a line's end, the box's margin, padding and border staying with its text. A chapter title set as `<br/> <span class="img0"> <img/> </span>` with a margin on `.img0` kept the space before the picture on a line of its own, which stayed on the page before while the picture moved to the next; a centred `<span style="padding-right: 20px">centred </span>` sat half a space off centre with the space inside its padding.
- An inline box's padding and border are measured as the room they take where a box shrinks to fit its content (a float, an inline-block, a first-letter float) and in a flex item's min-content width, where the edge was measured as U+FFFC's glyph.
- An inline box's edge inside a word opens no line break, so `foo<span style="padding-left: 4px">bar</span>` no longer wraps between foo and bar; an edge inside text that does not wrap opens none either. Whitespace, CJK text, a dash, a picture or an inline-block beside the edge keep their break.
- A picture counts with the text beside it in a shrink-to-fit width: `aa<img/>bb` in a float was as wide as its widest piece, and a box's margin around the picture was left out.
- Measured against WKWebView iOS 27.2, Mahabharata goes from 78.8 to 99.0 and test book S002 from 61.4 to 81.9 (its text breaks where WebKit's does not: the reference sets this English text in PingFang SC, the engine in the system font); the other 35 books of the app's corpus score as before, one chapter of one 0.1 lower. In the corpus laid out as three page shapes (13,841 chapters, 41,523 layouts), the release against 0.33.0 leaves 34,680 layouts unchanged and moves content within the same pages in 3,087. Mahabharata's 3,744 others each gain pages, every one holding content: its verse lines are indented now and wrap again. Twelve of Harry Potter's lose a page, and 35 pieces of text it drew outside the page under 0.33.0 are inside it.

## [0.33.0] - 2026-12-16

### Added

- An element's own `background-image` is drawn. Only the page's (html/body) was; every other element's image was dropped. A block's or an inline box's image is positioned in its padding box, sized and repeated as authored, and clipped to its border box and corner radius, over its background colour and under its border. A block that a page break slices keeps one image, cut at the break; an inline box that wraps starts it again on each line. In a continuous chapter a `fixed` image is placed against the element's own box, as `scroll` places it: the display list is made before there is a screen to fix it to. The bitmap comes from the image loader; a source the loader does not return leaves the element its colour.
- `BrowserChapterEvaluation.backgroundImageSources`: every background image source a chapter's displayed elements name, the `html` element's included, in document order, so a host loads them before making the session.
- `BackgroundTiling.forEachTile(in:_:)` walks the tiles without collecting them, and `BackgroundTiling.maximumTileCount` (1,048,576) is the most one layer draws.

### Changed

- `BackgroundTiling.tiles(in:)` returns no tiles when more than `maximumTileCount` would show: a vanishingly small `background-size` asked for more than an `Int` counts. A 4pt texture over a phone page is about twenty thousand.
- A resolved CSS length is clamped to WebKit's longest, 33,554,431px, as a browser clamps it. `height: 1e24px` overflowed the page index of the content after it.

### Fixed

- A page break discards the previous box's block-end margin as well as the next box's block-start margin (CSS Fragmentation §4.2). Only the block-start margin was discarded, so a page after a break began with the gap the previous box left under itself: a paragraph styled `margin: 0 0 1em`, or Yesteryear's `hr.transition` once it drew its image. The margins discarded are those between the page top and the first border, padding or box reaching onto the page: the next box's padding stays, and a box of fixed height keeps its last child's margin inside it. The reader's paragraph spacing under a paragraph, and at the bottom of a box that ends with that paragraph (a blockquote around a letter's last line), is a gap like the margin it joins. In the app's corpus, laid out as three page shapes (13,841 chapters, 41,523 layouts), the release against 0.32.0 leaves 32,362 layouts unchanged, moves content within the same number of pages in 8,965 (in 2,609 a page starts elsewhere), and takes a page from 179. Sixteen gain a page, each because something the page before slices onto this one — a box's bottom padding or background, the rest of a picture — keeps the margin after it: a margin is cut at a break only where it crosses the break, as WebKit cuts it.
- Content that margins carry past the page in progress starts the next page. The margin went on being counted from the page the content would have reached, so a margin taller than a page left a page that held nothing.
- A page session delivers every page. When one step carried the walk over several pages (a box of fixed height with nothing in it, taller than a page), the session returned the first and skipped the rest; `PageFragmentation`'s batch result had them.
- An absolutely positioned box with a background that ends below the page no longer carries the page cursor past the text after it, which was drawn above the next page.
- A float moved to the next page keeps its picture. The picture landed a rounding error above that page's top (2099.99999 on 700pt pages), was counted on the page before, found no room left there and shrank to a point, and the text beside it was drawn above the page by the picture's height. A step within 0.001pt of a page's top now lands on that page. Six layouts in the corpus drew text outside the page this way under 0.32.0; none do.

## [0.32.0] - 2026-12-14

### Added

- The helpers that bridge UIKit and AppKit are public, so an app draws through the same ones as the package: `PlatformFont.resolving(_:size:)`, `PlatformColor.platformRGBA()`, `PlatformFontDescriptor.platformPostscriptName` and `withSymbolicTraitsIfAvailable(_:)`, `PlatformRectCorner`, and `PlatformGraphics.withCurrentContext(_:_:)`, `image(size:scale:opaque:draw:)` and `image(_:scale:)`. On macOS also UIKit's names for AppKit's: `NSEdgeInsets.zero`, `NSBezierPath(roundedRect:cornerRadius:)`, `NSBezierPath(roundedRect:byRoundingCorners:cornerRadii:)`, `NSBezierPath.addLine(to:)`, the `traitBold` and `traitItalic` symbolic traits, and the `type` and `selector` feature keys. On iOS each helper is the UIKit call itself.
- `PlatformGraphics.image(_:scale:)` keeps an image's orientation and rescales one backed by Core Image too. On macOS, `image(size:scale:opaque:draw:)` with no scale draws at 2 pixels per point: pass the window's.

## [0.31.0] - 2026-12-14

### Added

- macOS 14 support: both products build for macOS with AppKit. Drawing, pagination and geometry are the same code as on iOS.

### Changed

- The public API spells UIKit types through aliases from `YueduCoreTextTypography`: `PlatformColor`, `PlatformFont`, `PlatformFontDescriptor`, `PlatformImage`, `PlatformBezierPath` and `PlatformEdgeInsets`. On iOS they are `UIColor`, `UIFont`, `UIFontDescriptor`, `UIImage`, `UIBezierPath` and `UIEdgeInsets`, so iOS code compiles and behaves as before; on macOS they are the AppKit types.

### Migration

- None on iOS. A file that names one of the aliases imports `YueduCoreTextTypography`.

## [0.30.1] - 2026-11-23

### Fixed

- A chapter whose content is lowered by more than a page no longer opens on a blank page. A title page lowers its title with a percentage margin (`margin-top: 40%`), which resolves against the page's width: held sideways (a 760 × 300 page) that is more than a page, and the first page held nothing but the background. In the app's 35-book corpus that was 157 chapters of six books, each the page before a title; in vertical text an upright page does the same. Such a page also reported the chapter's end as its position, so the next page's start found it. The first page now keeps the margins before its content only while that content starts on it; otherwise they are discarded as after a page break, and the content starts the first page. A first page left empty by something other than a margin, such as a box of fixed height painted with a background, is unchanged.
- A margin that a page discards — on the first page as above, or on a page after a break — is discarded before the content after it picks its page. It was discarded only once the page was picked, so a margin taller than the room left could carry that content on to the following page first. In the corpus this changes no page after a break.

## [0.30.0] - 2026-11-23

### Changed

- A float taller than a page is paginated instead of refused. Its lines and pictures break across pages as a block's do, and the text beside it runs down the same pages beside it; when its first piece (a figure's picture) does not fit under the text above it, the float starts the next page and that text goes with it. Before, any such float threw `unsupportedFloatFragmentation`, and on a short page that was most figures: a picture fitted to the page with a caption under it, floated beside the text, is taller than the page whenever it has a caption. Held sideways (a 760 × 300 page), 269 of the 739 chapters with a float in the app's 35-book corpus were refused; none now.
- **Breaking:** `BrowserLayoutFailure.unsupportedFloatFragmentation(nodeID:)` is removed; nothing throws it.

### Fixed

- A page's start finds that page again (`BrowserPageGeometry.pageIndex(forCharOffset:ranges:sourceText:)`) where boxes taller than a page sit side by side: a flex line, a table row, and now a float and the text beside it. Such a page holds an earlier box's text and the later text beside it, so its range reaches past where the next page starts, and the next page's start found this one: a turn by position went back a page.

## [0.29.1] - 2026-11-22

### Fixed

- A box sized to its text is measured the way its line is shaped. 0.29.0 set vertical text without pair kerning and still measured an inline-block's or a float's text with it: a vertical inline-block holding どか、 was 0.9px narrower than its text and broke it over two columns. A ruby inside such a box is now measured as the room its line gives it (it was measured as one placeholder character), and the text either side of it is not kerned across it.

## [0.29.0] - 2026-11-22

### Added

- In vertical text: floats (`float: left` is the top of the column, `right` its bottom), inline-blocks, and `min-width` and `min-height`. Layout already ran on the canonical axes, so they are the ones horizontal text has, turned; they were turned away as `vertical-writing-mode` for want of a reference. Measured against WKWebView on the app's fixture S020. A `max-width`, a width that depends on the container, tables, media, vector SVG and flex containers of several items are still reported.
- `min-width` is applied. Only `min-inline-size` was parsed.
- The `<html>` element's background is the page's (CSS Backgrounds §2.11.2): `pageBackground` and the page's background fill come from it. `<body>`'s takes that place only when `<html>` has none; beside one, `<body>` paints its own box. `html { background-color }` used to paint nothing.

### Fixed

- Vertical text, and ruby text in either direction, is set without the font's pair kerning, as WebKit sets it. Hiragino Mincho kerns kana pairs (く before つ, か before 、); Core Text applied that down a column, so a column held a character more than WebKit's, and a ruby annotation of four kana was 37.05px where WebKit's is 37.33.
- A `line-height` given as a number or a percentage is computed as WebKit computes it: the font size and the product are each held in 1/64 px. At 14pt a line-height of 1.75 is 32.640625px, not 32.6667; over 250 columns the difference was 6.5px.
- A ruby's annotation counts as a box of whole 1/64 px. One exactly as wide as its base makes the ruby a sliver wider, and on a line the text fills exactly, two such slivers send a character to the next line, as in WebKit (the app's fixture S021).

## [0.28.0] - 2026-11-22

### Added

- The `<html>` element's own box shapes the page: its margins (`auto` ones too), borders, padding, `width`, `max-width` and `min-width`, and in vertical text their counterparts (`max-height` caps the length of every column). They were ignored, as the box tree's root is `<body>`: a book whose template writes `html { margin: auto 1em; padding: 1em 0; max-height: 28em }` had its vertical text run the page's full height where a browser sets columns of 28em centred on the page.
  - `<html>` is still not a box in the tree. Its box is resolved once against the page; `<body>` is laid out in the content width that leaves, and what surrounds that content is added to `<body>`'s margins. Its borders take their room and are not painted; its `height` and `min-height` are not applied.

## [0.27.2] - 2026-11-22

### Changed

- An `audio` element without `controls` displays nothing, as html.css has it (`audio:not([controls]) { display: none !important }`), and no longer reports `scripted-interactive`: a book's soundtrack, or the hook a reading app hangs its own player on. Its fallback content is not shown. An `audio` that shows its controls is still reported.

## [0.27.1] - 2026-11-22

### Fixed

- A table row that crossed a page break lost the text of its later cells. The cells sit side by side and the page walker fills pages forwards only: once the first cell had reached the next page, the second cell's lines were put above that page's top edge. A row of several cells now moves to the next page whole when it fits one, and a taller row is placed from its top down, as a flex line of several items is since 0.27.0. Paged layout only; continuous layout was never affected.

## [0.27.0] - 2026-11-22

### Added

- Flex containers holding more than one item are laid out, in horizontal text (CSS Flexbox Level 1). Each child element of a `display: flex` or `inline-flex` box is an item, made a block whatever its `display`, and so is each run of text between them; white space between items takes no room.
  - Rows and columns, `flex-wrap: wrap`, `gap`, `row-gap` and `column-gap`.
  - `flex`, `flex-grow`, `flex-shrink` and `flex-basis` along a row (§9.7), within `min-width` and `max-width`; an item that shrinks beside another stops at its longest unbreakable piece (the content-based minimum of §4.5).
  - `justify-content` (`flex-start`, `center`, `flex-end`, `space-between`, `space-around`, `space-evenly`), `align-items`, `align-self` and `auto` margins. A single line is as tall as a container that declares a height.
  - In a column with a height of its own, `justify-content`, `auto` margins and `flex-grow` share out what the items leave.
  - A line of several items is moved to the next page whole when it does not fit what is left of the current one, and one taller than a page breaks across pages with its items still side by side; a column breaks between and inside its items like any block.
- The container around text only, laid out since 0.23.0 as an inline-block on an aligned line, is one item of this layout. Its item is now placed across a container that declares a height (`align-items: center` centres a label in a fixed-height bar).

### Fixed

- Max-content widths are measured in the fonts the text is shaped in. With a CJK typography style set, Han text is set in its language's font, whose advances differ from the font the run asked for; a shrink-to-fit box measured in the latter came out a fraction of a pixel narrower than its text and broke two characters over two lines. This is the width of inline-blocks, floats, absolutely positioned boxes and table columns as well as flex items.

### Changed

- `flexGrid` is reported for what the layout does not place: `flex-direction: *-reverse`, `flex-wrap: wrap-reverse`, an item with `order`, a `<br>` or an absolutely positioned child straight inside a flex container, table rows or cells as items, any flex container in vertical text other than a stretched column around text, and every `grid-*` property. Baseline alignment aligns to the line's start, `align-content` is not applied (the lines of a wrapping container are packed at the start), and items of a column do not shrink.

## [0.26.0] - 2026-11-22

### Added

- `calc()` whose terms are lengths and percentages added and subtracted, on `width`, `max-width`, `margin-left`, `margin-right`, `padding-left`, `padding-right`, `left` and `right`. `CSSLength` gains the case `calc(CSSCalc)`, stored out of line. Products, quotients, nested functions, `min()`, `max()` and `clamp()`, any other property, and vertical text are still reported as `calc-modern-functions`.

## [0.25.1] - 2026-11-22

### Fixed

- An unoptimized build no longer overflows a 512 KB thread's stack a few blocks deep. 0.25.0 stored `position`, the insets, `z-index` and `box-sizing` inline in the computed style, which is copied by value throughout layout's recursion; they are kept out of line. Building the box tree takes 2 KB of stack per level of nesting where it took 57 KB, and block layout 20 KB where it took 36 KB.

## [0.25.0] - 2026-11-22

### Added

- `position: absolute` for a block pinned by `top` and `left` or `right` inside a positioned block made of blocks: out of the flow, its containing block the parent's padding box, shrunk to its content when it declares no width. `position: relative` makes a block that containing block; its own offsets are not applied. Boxes are painted in document order (`z-index` is parsed, not applied). Any other use of `absolute`, and `fixed` and `sticky`, is still reported as `positioned`.
- `box-sizing: border-box`: a declared width, height, minimum or maximum measures the border box.

## [0.24.1] - 2026-11-22

### Fixed

- A picture in continuous layout of vertical text is no wider than the screen it scrolls across. It was fitted to the column's height alone, so a portrait cover came out wider than the screen and showed in two halves.

## [0.24.0] - 2026-11-21

### Added

- An `<svg>` with nothing to draw is laid out: a blank picture of the viewBox's size (300×150 without one), fitted to the column like any picture, in both writing modes. It owns one character of the source text, as every picture does. Converters leave these where a cover used to be; they reported `unsupportedSVG`. An svg with vector content of its own still does.
  - `SVGRenderability.empty` names the case.

### Fixed

- A block with nothing in it has one margin, not two (CSS 2.1 §8.3.1): its block-start and block-end margins adjoin and join the margins either side. They were stacked, so an empty `<h1>` above a picture pushed it down by both margins (45.6 for WebKit's 22.8), and an empty `<div>` or `<p>` with margins between two paragraphs opened twice its gap. A box with a line, a picture, a list marker, a height or minimum height, a border or padding, or a formatting context of its own keeps both.

## [0.23.0] - 2026-11-21

### Added

- A flex container whose content is text and nothing else is laid out. `display: flex` or `inline-flex` around text has one flex item (CSS Flexbox §4): a box as wide as the text, placed along the line by `justify-content`, or across a column (`flex-direction: column`) by `align-items`. The text keeps the container's own `text-align`. Books centre a heading or a label this way.
  - A container holding an element has more than one item to place and still reports `flexGrid`, as do `flex-direction: *-reverse` and every `grid-*` property; `display: grid` still reports `unknownBlockDisplay`. The cross-axis alignment of a container with a fixed height is not applied.

### Fixed

- The standalone consumer example expected a collapsed table to be unsupported, which 0.22.0 made false; its test failed in CI. It uses a table with a caption.
- The READMEs' list of what is unsupported matches 0.21.0–0.23.0.

## [0.22.0] - 2026-11-21

Tables the capability scan used to turn away.

### Added

- `border-collapse: collapse` is laid out (CSS 2.1 §17.6.2). Every edge of the cell grid has one border, the winner among the cells, rows, row groups and the table that meet there: the widest, then the more prominent style, then the box closer to the content, then the one further up or to the left. It is centred on the grid line. Each cell holds half of its edges for layout; the table holds half of its widest outer edge on each side and has no padding; there is no border-spacing.
  - `BorderEdge.isCentredOnEdge` marks such a border. A cell's fill carries the edges that cell paints: its top and left, its bottom in the table's last row, its right at the end of its row, so every edge is painted once. `DisplayListDrawer` draws the cell's background in its rect and these borders half a width further out.
- A `display: table-cell` box whose parent is not a row gets the anonymous row and table of §17.2.1; cells next to each other share one row. The table is as wide as its content.
- `display: inline-table` around content that holds no rows or cells is laid out as an inline-block, which is what its one anonymous cell amounts to. One with table structure of its own still reports `table`.
- `<colgroup>` and `<col>` no longer reject a table. They take no part in the layout: cells size the columns.

### Fixed

- A column a cell gave a `width` keeps it when the table is wider or narrower than its content, and the other columns take up the difference. All columns used to scale together, so a `width: 25%` column beside a long text column shrank to a character or two.
- A cell's own `width` is not applied again inside its column: `width: 25%` made the cell's content a quarter of the column.

### Unchanged

- Row spans, nested tables and `<caption>` still report `table`. A table in the separated model lays out and paints as in 0.21.0.

## [0.21.0] - 2026-11-21

Chapters the capability scan used to turn away: a stylesheet with `@media`, and three shapes of vertical chapter.

### Added

- `@media` is evaluated against the reader's page instead of rejecting the chapter. `CSSMediaQuery.matches(_:in:)` answers a media query list for a `CSSMediaEnvironment` (the viewport in CSS px and the appearance):
  - `all` and `screen` match; `print` and vendor types such as `amzn-kf8` do not; `not` and `only` are honoured.
  - `width`, `height`, `device-width` and `device-height` with their `min-`/`max-` forms, `orientation`, `prefers-color-scheme`, `hover`, `any-hover`, `pointer`, `any-pointer` and `color` are evaluated. A query the evaluator does not understand is false.
  - Layout asks about the page, margins included (`renderWidth`/`renderHeight` plus `contentInsets`), with the light appearance. A rule inside a block that matches applies in its source order; one inside a block that does not match is left out. Blocks may be nested.
  - The parse does not depend on the page: rules keep the queries around them and the cascade filters them for each configuration, so a parsed chapter still serves every page size.
- `CSSParser.parse(css:orderOffset:media:)` and `parseWithFirstLetter(css:orderOffset:media:)` take the environment. Without one, no viewport is known and every size feature is false: they return what they did before, plus the rules of blocks that need no viewport (`@media screen`).

### Fixed

- A vertical chapter is admitted by the `writing-mode` that wins the cascade on each element. Any matched declaration other than `vertical-rl` used to reject it, so a book built on the template that writes `html { writing-mode: horizontal-tb }` and overrides it with a class on the same element was rejected chapter by chapter. A horizontal block inside a vertical chapter, a chapter laid out vertically against its own declaration and `vertical-lr` still fall back.
- A vertical chapter accepts a `width` in `em`, `rem` or `pt` as it does one in `px`: an inline mark sized `width: 1em`. Percentages and viewport units still fall back.
- A vertical chapter accepts an `svg` that only wraps one picture (a cover page) as the picture it is, as a horizontal chapter does.
- `-webkit-text-combine-upright` is read as `text-combine-upright`, which it is an alias of. In a vertical chapter the prefixed spelling used to reject the chapter.
- A `<script>` element no longer rejects a chapter. Scripts are not run, by this engine or by a host's fallback, and the element displays nothing; a book whose every chapter links an empty script file was rejected whole. `iframe`, `object`, `embed`, `canvas` and `audio` still report `scriptedInteractive`.

### Changed

- `UnsupportedFeature.mediaQueries` is no longer reported. The case remains for hosts that switch over the reasons.
- `PrincipalWritingMode` reads only rules that hold whatever the page's size: those outside `@media` or inside a block that needs no viewport.

## [0.20.0] - 2026-11-21

A page's background image is sized, placed and repeated as its CSS says.

### Fixed

- The html/body `background-image` was painted as `cover` whatever the book declared, and `background-repeat` was parsed and never read. A 1024×57 ornament strip declared `background-size: contain; background-repeat: repeat-y; background-position: left` was scaled about fifteen times to fill the page's height. Paged layout, the whole-chapter document and `BrowserPageBackground` now resolve the image in one place, by CSS Backgrounds 3 §3:
  - `background-size`: `auto` (the image's own size), `cover`, `contain`, and one or two lengths or percentages, where one `auto` keeps the image's proportions.
  - `background-position`: the one- to four-value forms. One value leaves the other axis centred; `top` and `bottom` name the vertical axis wherever they stand; a keyword may carry an offset from its edge (`right 1em bottom 10%`).
  - `background-repeat`: `repeat`, `no-repeat`, `repeat-x`, `repeat-y` and the two-value form. `space` and `round` tile as `repeat`.
- With `cover`, the axis that overflows is placed by `background-position`: `center` crops it evenly on both sides. It used to stay at the start edge whatever the position.
- `background-size`, `background-position`, `background-repeat` and `background-attachment` apply whether they are written above or below `background-image` in a rule. Written above it, they used to be dropped.
- The `background` shorthand sets every longhand of the image: what it leaves out returns to its initial value. `background-image: none` and `background: none` remove the image.

### Added

- `BackgroundTiling`: a background image's first tile, the axes it repeats along and the area that clips it; `tiles(in:)` lists the tiles that show in a rect.
- `DisplayImageItem.tiling`: set on a page background. `rect` is the first tile, and `DisplayListDrawer` paints every tile inside `tiling.clip`.
- `BrowserPageBackground.imageTiling(for:onPageOf:)`: the placement a host that draws the page background itself needs. `imageRect(for:onPageOf:)` remains and returns the first tile, which is the whole placement of an image that does not repeat.

### Changed

- A page background with no `background-size` keeps the image's own size and repeats, as CSS says. It used to be scaled to cover the page.

## [0.19.0] - 2026-11-16

Pictures a client adds to a chapter that are not part of the book: a comment badge at the end of a paragraph, a card under one or after the chapter.

### Added

- `BrowserAddedContent.attributeName` (`data-added-content`): an `<img>` carrying the attribute, inline or `display: block`, is laid out and drawn as any picture, and owns no character of the chapter's source text.
  - The source text, every offset in it, `pictureOffsets` and the paragraph ranges are what they are without the picture: a reading position, a bookmark or a highlight made with it there means the same place once it is gone, and the other way round. An added picture's `sourceRange` is empty, at the place of the character after it.
  - Inside an `<a href>` it is a link region like any other picture, so a tap reaches the client with the `href` as written.
  - One that does not load draws nothing and takes nothing.
  - `ImageFragment.isAddedContent` tells such a picture from the book's own, which each take one character.
- `BrowserPageGeometry.buildPageAddedStarts(_:sourceText:)` and `BrowserPageGeometry.pageIndex(forCharOffset:addedIndex:ranges:addedStarts:sourceText:)`: a page that shows nothing but added pictures shares its range's location with the page after it, or with the chapter's end, so it is found by the picture it starts with as well. The picture is named by its index among the added pictures at its place in the source, in document order: the same picture however the chapter is paginated. A host that turns pages by position carries that index beside the offset; without one, or once the pictures are gone, the position is the source character's own page.

### Unchanged

- A chapter with no added picture lays out, paginates and reports its positions exactly as in 0.18.1. Every picture of the book still takes its one U+FFFC.
- Scroll layout places an offset as before: an added picture standing before the paragraph at that offset is where the offset lands.

## [0.18.1] - 2026-11-05

### Fixed

- `centersSinglePage` sets what the page paints in the middle: the chapter's line boxes and block images, from the first to the last. 0.18.0 centred the chapter's whole box, so whatever comes before its first line or after its last without painting, such as the reader's paragraph spacing (`paragraphSpacing`) or a block's own margins, pushed the lines off the middle: by 4 points in a chapter as the app's Aozora converter writes one, at 8 points of spacing. A line with nothing on it has no say. The page still never moves the chapter further than its whole box leaves room for, so it stays on one page.

## [0.18.0] - 2026-11-04

A title page, as Aozora Bunko marks one with ページの左右中央.

### Added

- `BrowserLayoutConfig.centersSinglePage`: a chapter that fits on one page sits in the middle of the page's block axis, top to bottom in horizontal writing and right to left in vertical writing.
  - The page grows its block-start inset by half the spare block extent, the page's content extent less the chapter's (its root box with its margins). Lines keep their inline positions, and every fragment, so everything a host paints and hit-tests, moves with them.
  - A chapter longer than a page, or one that would move less than a point, lays out as without it.
  - Paged layout only, in both the session and the batch path. Continuous (scroll) layout ignores it.
  - Geometry, not a cascade input: a host may turn it on for a chapter it has already evaluated.

## [0.17.0] - 2026-11-04

A ruby whose base holds rubies beside its text, as Aozora Bunko writes a reading over a phrase when one of its characters carries a note of its own. Annotations sit, and lines grow, as WebKit sets them (measured in a WKWebView, iOS 26.5: the app's fixtures S001o and S001p).

### Added

- A ruby's base may hold inner rubies beside its text and inline elements: `<ruby>辞<ruby>義<rt>ママ</rt></ruby><rt>じぎ</rt></ruby>`. Each inner ruby has one base and one `rt`.
  - An inner ruby is as wide as the wider of its base and its annotation, its base centred in it. The outer base runs on past it.
  - The outer annotation spans the whole base, inner rubies and all. On a side it shares with an inner annotation it stands beyond it: in 17px PingFang at 1.5, 35 over the base's baseline, or 32 from the column's centre. On a side of its own it sits where a single annotation does: 22 over or 16 under, 19 either side of the column.
  - Lines grow as for the nested ruby of 0.15.
  - The pronunciation hint is the outer annotation. When one inner ruby holds the whole base, the 0.15 rule still applies.
  - A ruby nested deeper, an inner ruby with more than one pair, and an `rtc` are still not laid out.
- `VerticalAlignShift` in YueduCoreTextTypography: how far WebKit moves a box's baseline for `vertical-align: super` (the parent's font size / 3 + 1) and `sub` (/ 5 + 1), whatever the box's own size. The engine uses it.

### Unchanged

- `vertical-align: super` and `sub` already set as WebKit does. `ScriptShiftReferenceTests` pins 上付き, 下付き, 訓点 and 割り注 as the Aozora converter writes them, in both writing modes (the app's fixtures S013 and S013a).

### Known issues

- WebKit spaces a base around under a wider annotation (`ruby-align: space-around`); the engine centres it, its characters together.
- An inner annotation wider than its base overhangs the outer base's text beside it in WebKit, by up to half its font size; the engine keeps it within the inner ruby. A base character after such a ruby sits 4.25 further along than in WebKit.
- Kana annotations fall back to Hiragino Sans, whose kerning narrows pairs such as ハイ and ザイ; WebKit sets them unkerned. A 14-kana annotation is 118.15 long, where WebKit's is 119.
- A superscript in `vertical-rl` widens its column by 4.28; WebKit on iOS 26.5 widens it by 3.66.

## [0.16.1] - 2026-11-04

A chapter of thousands of rubies styles and lays out several times faster. Layout is unchanged: every fragment of the measured chapter lands where it did.

### Fixed

- **Styling was quadratic in an element's siblings.** Each element's semantic path was worked out from the element, which lists the element siblings of it and of every ancestor. The style tree now builds each path from its parent's as it walks down. On a chapter of 400 KB with 13 489 rubies in 413 blocks (Aozora Bunko 1323, chapter 3), styling took 3.4–4.5 s and now 0.62–0.73 s; the capability scan, which styles the chapter too, 3.9–4.9 s and now 1.0 s.
- **Line layout was quadratic in a block's runs.** Each line's metrics and its runs read every run of the block, and the metrics were taken twice per line. A line now reads only the runs it holds, once. A ruby's base and annotations take their fonts from the line's font cache, as the line's text does. On the same chapter, layout took 3.3–4.3 s and now 1.47–1.88 s, in both writing modes.

All timings are from a Debug build on an iOS 26.5 simulator.

## [0.16.0] - 2026-11-04

Images in vertical writing: inline and as blocks, as WebKit sets them (measured in a WKWebView, iOS 26.5). A vertical chapter with an image used to be reported unsupported.

### Added

- An `img` in `vertical-rl`, inline or as a block. It stays upright at its used size: its height runs down the column, its width lies across it.
  - An inline image is centred on the column's central baseline, and the column widens to hold it: it is as wide as its widest box. A 40-wide image widens a 25.5 column to 40; a 17-wide one leaves it alone.
  - A block image is a block as wide as the image. `text-align` centres an inline image down its column, as horizontally it centres one across the line.
  - `width` and `height`, as attributes or CSS, keep their physical meaning: `width` is across the column.

### Unchanged

- An image longer than its column scales to it, as one wider than its line does horizontally. WebKit lets it overflow the column.
- Still unsupported in vertical writing: a floated image, an image as a ruby's base, `svg`, `video`, `audio`, an inline-block that is not an image, and `max-width`.

### Known issues

- WebKit on iOS 26.5 sets a plain 17px column at line-height 1.5 25 wide, where iOS 27.2 sets 25.5. The engine follows 27.2. The image measurements are pinned relative to the text beside them, so they hold on either.

## [0.15.0] - 2026-11-04

Ruby on either side of its base, and on both: `ruby-position: under` and nested ruby, as Aozora Bunko writes its 左ルビ and its readings on both sides of a word. Annotations sit, and lines grow, as WebKit sets them (measured in a WKWebView, iOS 27.2).

### Added

- `ruby-position: under`, and WebKit's `-webkit-ruby-position: after` (`before` is `over`): the annotation under the base, or on its left in `vertical-rl`. The property is inherited. A ruby at `under` used to be left unlaid.
- A nested ruby, `<ruby><ruby>base<rt>inner</rt></ruby><rt>outer</rt></ruby>`, is one ruby with two annotations. The inner one sits next to the base on its own side. The outer one sits on its own side, beyond the inner one when they share a side.
  - Only that shape is laid out: an inner ruby with one base and one `rt`, and one outer `rt`.
  - A ruby with an `rtc` is still not laid out: WebKit lays an `rtc`'s text inline, as base text.
- A nested ruby's pronunciation hint is the annotation over the base, or right of it: the inner one when both or neither are. A left reading is often a gloss.

### Fixed

- **Where annotations sit.** An annotation stands on the base's content box, each font's ascent and descent rounded up, as WebKit rounds them. In 17px PingFang at 1.5, an 8.5px annotation's baseline is 22 over the base's (19.04 before), or 16 under it. In `vertical-rl` it is 19 either side of the line's centre (12.75 before). A second annotation on the same side sits 13 further.
- **How lines grow for ruby.**
  - A block's first line holds the base's half-leading box and its annotations. A 1.5 line with one annotation is 38.25 tall, and 51.25 with readings on both sides.
  - Every later line follows CSS Ruby 1 §4.4. Leading is added on the annotation's side until three such lines would not overlap. That makes a later line 38 tall with one annotation, and 63.5 with readings on both sides, since the outer annotation's leading counts the inner one's annotation too.
  - At `line-height: normal`, the base's inline box holds the fonts its text falls back to, as a text box does.
- A ruby's placeholder reports only the base's inline box to Core Text. The line box adds the annotations' room for the line the ruby is on.

### Known issues

- An annotation wider than its base does not overhang its neighbours. WebKit lets it overhang by half the annotation's font size (4.25 at 8.5px).
- Two annotations on the same side of a later line take CSS Ruby's leading for both together, as two sides do. This is not measured.

### Migration

Pages and scroll heights move in books with ruby: a line with ruby is a little taller or shorter, a later line in a paragraph by a quarter point. Chapters with `ruby-position: under` or nested ruby now lay out. Offsets into `sourceText` do not change.

## [0.14.1] - 2026-11-04

The emphasis-mark values are public, so an app's own text engine can read the properties and pick the characters that take a mark exactly as this one does. Nothing is laid out or drawn differently.

### Added

- In `YueduCoreTextTypography`: `TextEmphasisValue` parses `text-emphasis-style`, `text-emphasis-position` and the `text-emphasis` shorthand; `TextEmphasisStyle`, `TextEmphasisShape` and `TextEmphasisPosition` hold the values; `TextEmphasisStyle.mark(vertical:)` gives the mark's characters, and `TextEmphasisPosition.isOver(language:)` resolves `auto`. `TextEmphasisCharacters.receivesMark(_:)` says whether a character takes a mark (CSS Text Decoration 3 §3.4, as measured against WebKit).

## [0.14.0] - 2026-11-04

Emphasis marks: `text-emphasis` is drawn as WebKit draws it, in both writing modes, and lines grow to hold the marks (measured in a WKWebView, iOS 27.2). Aozora Bunko's 傍点 use it. Separately, the normal line spacing now rounds as WebKit rounds it on iOS.

### Added

- `text-emphasis-style`, `text-emphasis-color`, `text-emphasis-position` and the `text-emphasis` shorthand, with their `-webkit-` and `-epub-` forms. All three are inherited.
  - Styles: `filled` or `open` with `dot`, `circle`, `double-circle`, `triangle` or `sesame`, or a string such as `"×"`.
  - Without a shape, a horizontal line gets a circle and a vertical one sesame.
  - `text-emphasis-position: auto` and the initial value put the marks over the text for Japanese and Korean and under it otherwise. Vertical text takes them on the right unless the position says `left`.
- Which characters take a mark:
  - one per character, on the first of its cluster;
  - none on spaces, word separators or control characters;
  - none on punctuation, except the symbols CSS Text Decoration 3 lists.
- How a mark is drawn:
  - Its size is half the text's.
  - It is drawn upright, in the font the text's own cascade draws it in: the publication's fallbacks, then the system's. The reader's Georgia fallback is not used. In 17px PingFang the filled dot is Helvetica's (11 tall), the sesame Hiragino's (10).
  - Horizontally it is centred on its character's ink; vertically, on its character's advance.
  - Horizontally, an `under` mark's baseline is the text's descent plus the mark's ascent below the text's baseline. An `over` mark sits the text's ascent plus the mark's descent above it.
  - Vertically, its centre is half the text's content area and half its own height from the central baseline.
- Lines grow to hold the marks. A 17px PingFang line at 1.5 is 35.25 tall with sesame marks (25.5 without) and 36.25 with dots. A run whose style asks for marks grows its line even where none of its characters takes one.
- A ruby takes its side. Marks on the side of a ruby are not drawn on its base, so horizontally (zh: marks under, ruby over) both are drawn, and vertically (both right) the base goes unmarked.
- A `text-combine-upright` cell takes one mark, centred on its em square, even when the cell holds punctuation (`!?`).
- Marks in `currentColor` follow a theme change with their text, as decorations do; marks in a colour of their own keep it.
- Marks add no text: `sourceText` and every offset into it are unchanged.

### Fixed

- The normal line spacing adds the ascent and descent each rounded up, as the content box does, and the line gap rounded. At `line-height: normal`, 17px PingFang SC lines are 25 apart, as in WebKit; they were 24. The system font's stay 22.

### Known issues

- In vertical writing WebKit draws a `filled circle` mark at the text's full size, unlike every other mark, giving a 46.25 column. The engine draws it at half size (36.25) and does not copy this.
- WebKit's horizontal filled triangle is a device pixel smaller each way, and up to a point higher, than Hiragino's ▲. WebKit draws Hiragino's ▲ in vertical writing and for the open triangle. The engine draws Hiragino's in both modes; no installed font explains the difference.

### Performance

Measured on the iOS 27.2 simulator: 300 paragraphs of 61 Han characters, each wrapped in a span, with and without sesame marks, medians of 15 runs. The machine was loaded, so the figures are approximate.

| | Layout stage | Drawing one 800pt page at 3x |
|---|---|---|
| Horizontal | 248.6 → 288.9 ms | 35.9 → 41.3 ms |
| Vertical | 107.6 → 144.2 ms | 25.7 → 32.9 ms |

Part of the layout time is the extra height of the marked lines. The mark's font is looked up once per style, in the inline font cache. All of an item's marks are drawn in one call; one call per mark had cost 0.1 ms each.

### Migration

Pages and scroll heights move in two kinds of book:
- books that use `text-emphasis`, since their marked lines are taller;
- books whose PingFang text is at `line-height: normal`, by a point a line.

Offsets into `sourceText` do not change.

## [0.13.2] - 2026-11-04

An inline box at `line-height: normal` is sized by its own fonts, and font metrics round as WebKit rounds them on iOS (measured in a WKWebView, iOS 27.2).

### Fixed

- An inline element at `line-height: normal` inside a block with a line-height of its own took its block's line-height. Its box is its fonts' content area: in vertical writing the tallest of its font and the fonts that fall back for its text, half either side of the central baseline; horizontally its font's normal box with its fallbacks. A `sup` at `normal` in a 160% vertical column widened it to 33.87 where WebKit's is 28.26 (0.13.1 regression).
- A vertical block at `line-height: normal` took its font size as its column width; it takes its font's content area (25 for 17px PingFang, where it was 17).
- Times and Helvetica gain their 15% above rounded up, not to the nearest pixel: a Helvetica content box is 20 at 16px and 18 at 14px, where both were a pixel short.
- A Hiragino face keeps its own descent; it was given 3 below at small sizes, a pixel too tall from 8.5px to 16px.

### Migration

Lines with an inline element at `line-height: normal`, vertical blocks at `normal`, and lines in Times, Helvetica or a small Hiragino face change height, so pages and scroll heights move. Offsets into `sourceText` do not.

## [0.13.1] - 2026-11-04

Line boxes and the spaces at a line's edges, as WebKit sizes and places them (measured in a WKWebView, iOS 27.2). 0.13.0's rounding made both visible: a book in the system font gained half a point a line, and a centred picture between spaces moved.

### Fixed

- A CJK stand-in font no longer grows a line at a fixed `line-height`. A text's inline box is sized from the font the text asked for; the fonts Core Text falls back to count only at `line-height: normal`, each with its own content area, and Han in the system font falls back through the system's cascade, not the stand-in. In the system font at 1.5 a line with Han was 26 tall where WebKit's is 25.5; at `normal`, Han in Georgia now takes PingFang TC's 25 and in the system font 22, where both were 20.
- Collapsible spaces at the start of a line are removed. A line after a `<br>` followed by a space or a line break in the source started a space in.
- Collapsible spaces at the end of a line, before a `<br>` or at the block's end, take no part in aligning it. A centred line that ended in one sat half a space left of centre, a right-aligned one a whole space.
- A collapsible space right after another across an element's boundary (`甲乙 <span> 丙丁</span>`) takes no room (CSS Text 3 §4.1.1). It stays in `sourceText`.

### Migration

Lines after a `<br>` move left by a space where the source has whitespace after it, centred and right-aligned lines move by their trailing spaces, and lines in a font without CJK glyphs change height, so pages and scroll heights move. Offsets into `sourceText` do not.

## [0.13.0] - 2026-11-04

List items draw their markers, and the user-agent stylesheet is WebKit's html.css (iOS 27.2) wherever the engine lays the element out: block margins, headings, `hr`, monospace, inline elements, `big`/`small`/`sup`/`sub`, text decorations, `q`'s quotation marks and `<font>`. The positions, sizes and colours were measured in a WKWebView; the wavy, dotted, dashed and double decoration lines follow WebKit's source and were not measured. The one deliberate difference is that `medium` is the reader's root font size where WebKit's is a fixed 16px. Most chapters lay out differently: see Migration.

### Added

- **List markers.** A `display: list-item` box draws an `outside` marker in horizontal and vertical-rl writing, numbered by the HTML ordinal value (`ol start`, `reversed`, `li value`, and items wrapped in other elements). `list-style-type` takes `decimal`, `decimal-leading-zero`, `lower-alpha`/`-latin`, `upper-alpha`/`-latin`, `lower-roman`, `upper-roman`, `disc`, `circle`, `square`, `cjk-decimal`, `trad-chinese-informal`, `cjk-ideographic`, `simp-chinese-informal` and `none`; an unknown name draws `decimal`. `list-style-position`, the `list-style` shorthand and the `ol`/`ul`/`li` `type` attributes apply. A counter is text with no source characters of its own (a zero-length range), so offsets, search, selection and listening never meet it; a bullet is a fill.
- `UnsupportedFeature.listMarker` (`list-marker`): a chapter that draws an `inside` marker is refused by admission.
- `DisplayList.spokenText(pageText:pageRange:paragraphRanges:)`: what VoiceOver reads for a page or scroll tile. Each paragraph that starts on it starts a line, and an ordered list's counter is read where its item starts ("1.", "一、"); bullets say nothing. For speech only.
- `FillFragment.followsTextColor` and `DisplayFillItem.followsTextColor`: a list marker's bullet, or a box whose border is `currentColor`, follows a theme change that recolours text. Code that copies a fill must pass it on.
- `BorderStyle.inset` and `.outset`, painted dark and light by physical side as WebKit does.
- Text decorations: `text-decoration` and its longhands (`-line`, `-style`, `-color`, `-thickness`), `text-underline-offset`, `text-underline-position` and `text-decoration-skip-ink`, placed and snapped to device pixels as WebKit places them. Skip-ink breaks a line around Latin glyphs, not ideographs, and not in vertical writing. Images, ruby, tate-chu-yoko, inline-blocks and list markers draw none.
- `q` prints the quotation marks of its content language and nesting depth (WebKit's table: 「」 for `zh-Hant` and `ja`, “” for `zh-TW`, `zh-HK`, `ko` and `en`, straight quotes for no language), as generated text with no source characters. `quotes` (`auto`, `none`, string pairs) applies.
- The CSS generic families (`serif`, `sans-serif`, `cursive`, `fantasy`, `monospace`, `system-ui`) resolve to the face WebKit picks for the content language.
- `CSSNamedColors` (the 148 CSS named colours and the HTML legacy colour parser) and `CSSRGB`.
- `<font color size face>`, `<hr noshade size color width align>`, and logical border properties (`border-block-end` and the rest); per-side border colours, with `currentColor` as the initial value.
- `HTMLPresentationalHintProperty` gains `listStyleType`, `color`, `fontSize`, `fontFamily`, `backgroundColor`, `borderColor`, `borderStyle`, `borderBottomWidth`, `marginLeft` and `marginRight`; `HTMLPresentationalHintValue` gains `listStyleType(_:)`, `color(_:)`, `fontSize(_:)`, `fontFamily(_:)`, `solidBorderStyle` and `auto`, with the new `HTMLListStyleType` and `HTMLFontSizeKeyword`. A host that switches over either enum exhaustively must handle them.

### Changed

- The user-agent margins are logical, so vertical-rl spaces them between columns: `ul`, `ol`, `menu`, `dir` and `dl` have 1em above and below (none when nested in a list) and `padding-inline-start: 40px` (on top in vertical-rl, where it was the physical left); `p` 1em; headings 0.67–2.33em of their own size; `blockquote` and `figure` 1em and 40px either side; `pre` 1em; `dd` 40px at its start; `hr` 0.5em.
- Headings without an authored size are relative (`h1` is 2em), so they follow the reader's font size.
- `hr` is a 1px inset gray border with an auto width (it had `width: 100%`). A side with `border-style: none` or `hidden` takes no width. Vertical chapters holding an `hr` are now laid out by the engine; one whose `hr` has an authored percentage width is still refused.
- `pre`, `code`, `tt`, `kbd`, `samp`, `xmp`, `plaintext` and `listing` are monospace (Menlo).
- An element html.css does not make a block is inline (CSS's initial value): `font`, `big`, `var`, `del`, `tt`, `kbd`, `samp` and custom tags were each laid out as a block. `noscript`, `datalist` and the other elements html.css hides are not drawn. `video` stays a block, as its placeholder image always was. Ruby whose base sits in such an element is now admitted.
- `big` and `small` are ×1.2 and ÷1.2 of the parent's size; `sup` and `sub` are `smaller` and shifted, the shift now carried into inline children (`<sup><a>1</a></sup>`) and applied in vertical writing.
- `cite`, `var`, `dfn` and `address` are italic; `center` centres its text and blocks (`-webkit-center`); `nobr` does not wrap; `u` and `ins` are underlined, `s`, `strike` and `del` struck through.
- Absolute font-size keywords keep WebKit's proportions about the reader's root size (WebKit: 9, 10, 13, 16, 18, 24, 32, 48 at a 16px `medium`); `larger` and `smaller` are ×1.2 and ÷1.2.
- Every inline box's ascent and descent are rounded up, and Times and Helvetica gain 15% above, as WebKit takes font metrics. A line's baseline moves down about 0.38 in PingFang, and a line mixing faces takes WebKit's height (26.5 with Menlo).
- Named colours are CSS's (`green` is rgb(0, 128, 0), `gray` 128).
- Solid border sides meet on the diagonal and keep rounded corners when their colours or widths differ, as WebKit's `BorderPainter` draws them.

### Fixed

- A block's last child's bottom margin passes out of a parent with no padding, border or height there (CSS 2.1 §8.3.1); a `<div><p>…</p></div>` before an element with no top margin lost the paragraph's margin.
- `display: initial` and `unset` are inline; a `dialog` without `open` is not drawn.
- A vertical line's first run no longer measures half an em too wide.

### Migration

Chapters with lists, headings, paragraphs in vertical writing, `blockquote`, `figure`, `pre`, `hr`, inline elements such as `font` or `sup`, or mixed fonts lay out differently, so pages and scroll heights move; offsets into `sourceText` do not (counters and quotation marks own no characters). A host that measured layout against 0.12 measures again. Chapters with an `inside` marker now go to the host's fallback, and vertical chapters with an `hr` or with ruby inside `font` come to the engine, so reading positions saved in them map to a different layout.

## [0.12.1] - 2026-11-03

A paged chapter can be laid out off the main thread, and a cancelled layout stops part-way.

### Added

- `BrowserPageLayoutOwner`: an actor that owns one paged chapter's `BrowserLayoutSession` and runs every step on itself, the counterpart of `BrowserViewportLayoutOwner` for paged reading. `prepare()` builds the box tree and lays the chapter out (seconds for a chapter of a few MB, which a host running the session on the main actor spent with its UI frozen) and returns the chapter's facts as a `BrowserPageChapterFacts` value; `layoutNextPage()`, `layout(untilSourceOffset:)` and `finish()` return pages. `cancel()` stops the owner from any thread.
- `PageFragments` is `Sendable`: a finished page is immutable, so it can cross from the owner to the thread that draws it.

### Changed

- `BrowserLayoutSession` is no longer `@MainActor`. It is not Sendable: use it on one serial executor. Its async steps run on the caller's actor, so existing callers are unchanged. `HTMLLayoutDocument.makePageSession(generation:)` is no longer `@MainActor` either.
- A session step in a cancelled task stops at the next block instead of laying the rest of the chapter out first, and the session then reports `HTMLLayoutError.cancelled` and ends. Layout outside a session (the scroll viewport, batch pagination) still runs to completion when cancelled.

## [0.12.0] - 2026-11-02

A host can lay each document out in its own writing mode instead of once per book.

### Added

- `BrowserChapterDocument.principalWritingMode`: the document's principal writing mode (CSS Writing Modes 3 §8), `<body>`'s `writing-mode` inherited from `<html>`, as WebKit lays the document out; `nil` when no `writing-mode` declaration (or its `-webkit-` / `-epub-` alias) reaches either element. It follows the cascade's order (specificity, source order, the `style` attribute, `!important`), reads the SVG 1.1 spellings (`tb-rl`, `lr-tb`), ignores values the engine cannot lay out (`vertical-lr`, `sideways-lr`) as a user agent ignores an unsupported declaration, and does not look at inner elements: a vertical poem class does not make a document vertical. It reads no configuration, so a host can ask before it chooses the mode to pass to `evaluate(configuration:writingMode:)`.

  The case it is for: a Calibre conversion of a vertical book appends a generated table of contents that declares no writing mode, between chapters that are `html.calibre { writing-mode: vertical-rl }`. A browser lays that page out horizontally.

## [0.11.0] - 2026-11-01

Every picture takes one character of the chapter's source text, so a page of pictures has a position of its own. This moves the offsets after a picture: a host that saved offsets against 0.10 maps them once (see Migration). Also the layout work merged since 0.10.1: inline-blocks, separated-borders tables, viewport units, letter-spacing, `vertical-align: super/sub` and `rotate()`.

### Changed

- **Every picture takes one U+FFFC of `sourceText`.** An `<img>` (inline, block or floated), an SVG wrapping one image, and a video's placeholder each append one U+FFFC where they stand, whether or not the image loads, so a load failure never moves the offsets after it. A CSS background takes none. Up to 0.10 a picture had a place in the source text but no extent: its place was the offset of whatever followed it. An illustration page between two paragraphs (the white space between the blocks collapses away) therefore shared the next page's position, and a page turn or a restore on it resolved to the page after it. Each picture page now resolves to itself, in paged and in scroll mode.
- A picture's line run, page fragment and display item carry that character's range (length 1). An id on a picture resolves to its character.
- Paragraph ranges hold text only, as before: a picture's character is never part of a paragraph that text selection extends to.
- An inline-block is an atomic box on its line (CSS 2.1 §9.2.2). It was laid out as an ordinary inline box, so a chat bubble written as an inline-block holding a `<p>` lost its background, border, padding and rounded corners. A vertical chapter holding a non-replaced inline-block is refused by admission.
- A block inside an inline box splits it into anonymous blocks instead of vanishing (CSS 2.1 §9.2.1.1); `<span><p>…</p></span>` used to lose the paragraph.

### Added

- `BrowserPictureOffsets`: a chapter's picture characters (`offsets`), and the map from offsets saved against 0.10 (`migrated(_:)` for an offset or a range) and back (`unmigrated(_:)`). Available as `BrowserLayoutSession.pictureOffsets`, `BrowserViewportChapterFacts.pictureOffsets` and `BrowserContinuousLayout.pictureOffsets`.
- Separated-borders table layout (CSS 2.1 §17): row groups with `thead`/`tfoot` reordering, shrink-to-fit width, column sizing with colspan distribution, `border-spacing`, and cell `vertical-align`. Rowspan, nested tables, `border-collapse: collapse` and vertical tables still fall back.
- `vh`/`vw` units, in replaced sizes and in explicit block, table-cell and table heights; CSS `max-height` on replaced elements.
- Authored `letter-spacing`, negative values included; it wins over the reader-configured default.
- `vertical-align: super/sub` as baseline shifts of inline and inline-block boxes, computed from the parent's font size as WebKit does.
- Paint-time `transform: rotate()`.
- `width: auto` floats shrink to fit.

### Fixed

- Floats are placed against their containing block's inline range; a floated parent keeps its first child's margin inside it; a parent's float and margins no longer leak into anonymous blocks.
- Explicit block heights beyond px literals resolve; an inline image's used size resolves against the fragment height; first-child margin folds are re-accounted after child layout.
- Synthetic bold uses a WebKit-style offset second pass and widens glyph advances for it.

### Migration

Offsets into `sourceText` (reading positions, highlights, bookmarks, anchors a host stored) saved against 0.10 or earlier point one character early for every picture before them. Map each one once, with the pictures of the layout that will read it:

```swift
let pictures = session.pictureOffsets              // after the session has laid out a page
let offset = pictures.migrated(savedOffset)
let highlight = pictures.migrated(savedRange)
```

An offset at a picture's 0.10 place named the text after the picture — 0.10 resolved it there — and still does. A range keeps every character it had and takes in the pictures inside it; a picture at either end stays out. Record that an offset has been mapped: mapping it twice moves it again. A host that must keep writing 0.10 offsets for older readers gets them with `unmigrated(_:)`; only an offset on a picture does not round-trip.

### Compatibility

- Source text, page source ranges and every offset after a picture change. Chapters with no pictures are unaffected.
- No API is removed or renamed. `BrowserViewportChapterFacts` gained a stored property; hosts never construct it.

## [0.10.2] - 2026-11-01

Pages of pictures: no blank page in front of a full-page picture, and a picture page no longer reports the chapter's end as its position.

### Fixed

- A picture that does not fit the room left on a page no longer moves to the next page when nothing has been drawn on its page yet. Moving it only left that page blank — a full-page map under the 8pt body margin was preceded by an empty page. The picture stays and is scaled, aspect kept, into the room the page has left (CSS Fragmentation §4.4: no break before a fragmentainer's first content). Pages that already carry content still move it as before.
- A page's source range counts its pictures, not only its text. A page holding nothing but pictures had no range and reported the chapter's end, so every picture page of a chapter shared one position with the page after it, and a page turn or a restore resolved to the wrong page. `BrowserPageGeometry.buildPageRanges` and the page session's offset-targeted layout now share one implementation; CSS background paint is left out, as in scroll mode.
- A block-level picture (`display: block`, or floated) carries its place in the source text, as an inline picture does. It was always offset 0, so its page claimed the chapter's first position in paged and in scroll mode.

### Compatibility

- No API changes, and the source text is unchanged, so saved character offsets keep their meaning. A page that held only pictures now resolves to the place of its first picture instead of the chapter's end.

### Known issues

- A picture has a place in the source text but no extent. When a page of pictures is followed directly by text — an illustration between two paragraphs, where the white space between the blocks collapses away — the picture's place is the next paragraph's first character, and the two pages share one position: such a page resolves to the page after it. Telling them apart needs every picture to take up source text, which moves the offsets after it; that is planned for 0.11, with a migration for saved offsets. `ImagePagePaginationTests` records the case as a known issue.

## [0.10.1] - 2026-10-16

Documentation: what a host must hand `BrowserChapterDocument.evaluate(_:configuration:writingMode:)`.

### Documentation

- The configuration parameter is `sending`, so the configuration must be disconnected. A configuration returned by an actor-isolated method is not, because the closures that method forms (`fontResolver`, `textTransform`, `onDiagnostic`) belong to its actor. Swift 6 rejects that call with "sending 'configuration' risks causing data races", and marking the method `-> sending` is refused as well. Build the configuration in a nonisolated function from Sendable inputs, with `@Sendable` resolvers. The 0.10.0 migration note and the integration guide's example now say so.
- An evaluation kept in an actor-isolated property belongs to that actor, even after it is removed, and can no longer be sent. Hand it from `evaluate` straight to the code that lays it out.

### Compatibility

- No code changes; 0.10.0 and 0.10.1 build and lay out identically.

## [0.10.0] - 2026-10-16

A chapter's document and evaluation move between isolation domains (Yuedu Reader's Swift 6 concurrency cleanup).

### Added

- `BrowserChapterDocument.parse(input:)` and `BrowserChapterDocument.evaluate(_:configuration:writingMode:)`: async forms of `init(input:)` and `evaluate(configuration:writingMode:)` that run on the global concurrent executor and return their result as `sending`. A host on the main actor parses and evaluates a chapter off it and receives the document and the evaluation back with no Sendable wrapper; the compiler checks that nothing else still holds them.
- `CSSFrontendInput`, `AuthorStylesheet`, `StylesheetIdentity` and `CSSFrontendDiagnostic` are `Sendable`. They are plain values.

### Not Sendable, by design

- `BrowserChapterDocument` and `BrowserChapterEvaluation` stay non-Sendable. The document keeps the SwiftSoup DOM, which writes its own indexes while it is read, so two threads reading it race. An evaluation keeps that document and a `BrowserLayoutConfig` whose closures (`fontResolver`, `textTransform`, `onDiagnostic`) belong to the host. Both are used on one executor at a time and move between isolation domains as `sending` values. A document and every evaluation made from it, `rebound(to:)` included, share the DOM and move together.

### Migration

- A host that moved them out of `Task.detached` through an `@unchecked Sendable` box can drop the box: `let document = try await BrowserChapterDocument.parse(input: input)`, read `document.bodyInlineStyle` if it needs it, then `let evaluation = await BrowserChapterDocument.evaluate(document, configuration: configuration)`. After that call, reach the document and the configuration only through the evaluation.
- The configuration passed to `evaluate` must be disconnected (see 0.10.1). One returned by an actor-isolated method is not: build it in a nonisolated function from Sendable inputs, with `@Sendable` resolvers.
- The new functions run at the caller's task priority, where `Task.detached(priority:)` set its own.

### Compatibility

- `init(input:)` and `evaluate(configuration:writingMode:)` are unchanged, and evaluations lay out exactly as before.
- iOS 17, Swift tools 6.0 (Xcode 16) and SwiftSoup 2.13.7 requirements are unchanged.

## [0.9.0] - 2026-10-12

Bottom-justified pages (Yuedu Reader's 底部對齊).

### Added

- `BrowserLayoutConfig.bottomJustify`: on a page that ends because its next text line no longer fits, the space left below the last line is spread evenly over the page's line gaps — line k moves down by k × leftover ÷ (lines − 1) — so the first line keeps its place and the last line's ink sits on the content bottom. The page's fragments carry the moved geometry, so painting, hit testing, selection, links and highlights need no change. Decoration boxes follow the lines they hold.
- A page keeps its lines when it ends at a forced break, an image, a float or a box start; when it is the document's last page; when the line that moved on is more than twice the last line's box (a display-size heading); when its last line is a block image; and when a box opens below its last line. Horizontal pages only: vertical writing and continuous scrolling are never justified.

### Compatibility

- Off by default; with `bottomJustify` false, pages lay out exactly as before.
- Not a cascade input: a configuration that adds it to an evaluation's configuration is still accepted.
- iOS 17, Swift tools 6.0 and SwiftSoup 2.13.7 requirements are unchanged.

## [0.8.0] - 2026-10-08

CSS logical properties (Yuedu Reader's `docs/superpowers/plans/2026-10-07-aozora-complete-support.md`, Phase 2a).

### Added

- `margin-inline-start`, `margin-inline-end`, `margin-block-start`, `margin-block-end`, the matching `padding-` properties, `inline-size`, `max-inline-size` and `min-inline-size`, as CSS Logical Properties 1 has them with `direction: ltr`. Inline-start is the left edge in horizontal-tb and the top in vertical-rl; block-start the top and the right. The cascade maps each declaration to its physical side for `BrowserLayoutConfig.writingMode` when it applies it, so a logical and a physical declaration of the same side resolve by the cascade, the later one winning. One stylesheet written with them is right in both writing modes.
- `min-inline-size` sets a minimum inline size that wins over the maximum (CSS 2 §10.4). Physical `min-width` is still not parsed, and vertical admission still refuses physical `min-height` and `min-width`.

### Changed

- The writing mode is a cascade input. `BrowserChapterDocument.evaluate(configuration:writingMode:)` styles the chapter for the writing mode it judges, and the evaluation's `configuration` carries that mode; `BrowserChapterEvaluation.accepts(_:)` and `rebound(to:)` refuse a configuration in the other writing mode, which needs a new evaluation. Hosts that already evaluate with their configuration's writing mode see no difference.

### Compatibility

- Chapters without logical properties lay out exactly as before.
- iOS 17, Swift tools 6.0 and SwiftSoup 2.13.7 requirements are unchanged.

## [0.7.0] - 2026-10-07

W3C vertical typography (Yuedu Reader's `docs/superpowers/plans/2026-10-06-vertical-typography.md`).

### Added

- `VerticalOrientation`: each character's UAX #50 `Vertical_Orientation`, from a table generated out of the Unicode Character Database 18.0.0 by `scripts/vertical_orientation.py`. The data's license is in `NOTICE`.
- `ChineseScript` and `CJKTypographyStyle`: whether text is Traditional or Simplified Chinese, or Japanese, read from its characters; each style's language tag and reference font.
- `BrowserLayoutConfig.cjkTypographyStyle`, the style a host decided for the chapter's text. nil keeps the previous behaviour.
- `CJKTypography.applyOrientation(to:in:)` and `centreSideways(_:in:)`: vertical text set as CSS Writing Modes 3 `text-orientation: mixed` sets it.
- `CJKTypographyStyle.korean`, from Hangul text or a declared `ko`.
- `CJKTypography.applyPositions(to:style:vertical:in:)`: 、。，．：；？！ moved to where the style's system font sets them — centred for Taiwan and Hong Kong, after the text for the Mainland (CLREQ), JLREQ's places for Japanese — when the font that draws them puts them elsewhere. Both fonts are measured from drawings; the mark moves by baseline offset and a pair of opposite kerns, so every advance stays. `CJKTypography.apply(to:style:vertical:in:)` runs fonts, then positions.
- `CJKTypography.applyFonts(to:style:in:)`: CJK text tagged with its language and drawn in that language's font — PingFang TC, PingFang SC, Hiragino Sans or Apple SD Gothic Neo for Han; Hiragino Sans for kana; Apple SD Gothic Neo for Hangul. Dashes, ellipses, quotation marks and middle dots next to CJK text go with it, as do symbols the text's fonts lack. A character the font or its cascade has keeps that font. `CJKTypography.replacedFontAttribute` records the font a range had before.
- `CJKTypography.applySpacing(to:style:vertical:in:)`: a pair of adjacent marks involving a bracket takes 1.5 em instead of 2 (CLREQ), the space coming first from between them, then for Chinese from the bracket's far side, so the bracket stays against its text. ：；？！ in vertical text, and ？！ in Taiwan and Hong Kong's horizontal text, keep their squares. Japanese squeezes only between the marks and keeps middle dots and dividing marks whole (JLREQ §3.1.4), so ？」 stays 2 em. The blanks come from each mark's measured ink, each spent once, and the squeeze is kerning, so ink never meets ink. `apply` runs fonts, positions, then spacing.
- Authored `text-combine-upright` (縦中横) in vertical text: `all`, `digits` / `digits 2`–`4`, and the prefixed `-webkit-text-combine: horizontal`, `-epub-text-combine(-horizontal)` and `-ms-text-combine-horizontal`. Each text node, or each short digit run of it, is one upright em square on the column, its characters kept in `sourceText` and drawn horizontally in the square. `TextCombineUpright` (parsing and digit segmentation) and `CombinedUpright.line` (the composition: letter-spacing ignored, scaled horizontally into the em when wider) are public, so the reader's legacy engine sets cells by the same rules. The capability scanner no longer rejects these values; it still rejects unknown ones, and 縦中横 inside or around ruby.
- `GlyphBoundary.offset(_:at:)` and `index(_:at:)`: the boundaries between characters along a CTLine as the glyphs stand. After a negative kern — a squeezed or moved mark — `CTLineGetOffsetForStringIndex` puts the boundary half the kern inside the next glyph (國？」國: glyph at 50 pt, boundary at 54.9 pt); here it is where that glyph starts. Other boundaries are CoreText's.
- `ReaderPerfStage.cjkTypographyPrepare` (`cjk.typography.prepare`): a Points of Interest interval around inline layout's CJK pass, with the text's length and writing mode.

### Changed

- Vertical lines no longer set every character upright. Latin letters, ASCII digits and other `R` characters lie on their side, centred on the column; `Tr` characters such as brackets and ー use the font's vertical alternate, or lie on their side when it has none.
- `CJKTypography.centreSideways` adds to a run's existing baseline offset instead of replacing it.
- With a `cjkTypographyStyle`, inline layout and ruby run `apply` (fonts, punctuation positions and spacing) in both writing modes. A range's CJK stand-in does not count as a font of its own when line boxes are sized.
- Text without a family that resolves is set in the system font, not PingFang SC, and `ReaderFontCascade` no longer names PingFang SC or STHeiti SC. On iOS the system font's own fallback follows the device's languages, so CJK text should come with a `cjkTypographyStyle`.
- The kern `applyPositions` and `applySpacing` put on the character before a mark covers the whole character. On half of a surrogate pair it split the glyph (𠀀 drew as two missing glyphs, 0.6 em wider); a combining sequence, which CoreText kerns by no consistent rule, is left alone.
- `BrowserTextGeometry` rects, carets and hits, fragment advances inside a run, and ruby base extents use `GlyphBoundary`: selections, highlights and narration no longer cut a quarter em off the character after a squeezed mark.
- `CJKTypographyProcessor.apply` no longer compresses punctuation: it converts quotes and nothing else. Its own rules took up to an em between a closing and an opening mark, and spacing now belongs to `CJKTypography.applySpacing`. The processor's lists stay for line breaking.

## [0.6.2] - 2026-10-06

### Added

- `BrowserChapterDocument` and `BrowserChapterEvaluation`: a chapter's markup and stylesheets are parsed once, styled once for a configuration, and that one evaluation carries both the admission verdict (`capabilities`, with font requests) and the style tree a session lays out from. `HTMLLayoutDocument(evaluation:)` and `BrowserLayoutSession(evaluation:)` start from it instead of parsing the chapter again; `bodyInlineStyle` lets a host read its font-scale policy from the same parse.
- `BrowserChapterEvaluation.accepts(_:)` / `rebound(to:)`: a session may add geometry, a font resolver or a diagnostic sink to the configuration after admission, but never change the cascade inputs the tree was computed for; a mismatch is refused, never laid out from stale values.

### Changed

- Admission judges matched declarations from the cascade's own rule matching (plus the elements the cascade never styles) rather than matching every rule against every element a second time. The verdict, its order, text-indent usage and font requests are unchanged; `BrowserLayoutCapabilityScanner` keeps its entry points as thin wrappers over the shared evaluation.
- Pipeline metrics of a reused evaluation carry its `htmlParse` / `cssCollect` / `cssParse` / `styleTree` stage times.

### Compatibility

- Existing scanner, `HTMLLayoutDocument(input:configuration:)` and `BrowserLayoutSession(input:config:)` entry points are unchanged and still parse on their own.
- iOS 17, Swift tools 6.0 and SwiftSoup 2.13.7 requirements are unchanged.

## [0.6.1] - 2026-09-30

### Added

- `BrowserFontRequest` and capability-result `fontRequests`, collected from the existing computed-style tree, including inherited struts, visible descendants, ruby and materialized first-letter styles.
- A configuration-aware capability scan for effective font family, weight and italic demand. Hosts can prepare only referenced faces after accepting a chapter and before capturing their font resolver.

### Compatibility

- Existing ordered-input and HTML/CSS scanner entry points remain available, including the original two-argument function signature.
- Font registration, EPUB resource ownership and fallback policy remain host responsibilities; the scanner performs no resource I/O.
- iOS 17, Swift tools 6.0 and SwiftSoup 2.13.7 requirements are unchanged.

## [0.6.0] - 2026-09-23

### Added

- Demand-driven continuous layout through `BrowserViewportSession`, with retained geometry, bounded drawing resources, source-position lookup and immutable published snapshots.
- `BrowserViewportLayoutOwner` for serialized background layout and resource retirement, plus transaction diagnostics.
- Stable `BrowserPaintFragment` identities, separate text paint phases and independently owned Core Text lines for background drawing.
- `BrowserPageBackground` metadata so continuous hosts can draw authored canvas backgrounds at viewport size, including fixed attachment.

### Fixed

- Reuse final resolved fonts, measured line geometry and unchanged display items during viewport layout.
- Use one half-leading calculation for paragraph struts and text runs, removing floating-point differences between equivalent line boxes.
- Discard the part of an inline image's line box below the image that crosses a page break, so consecutive page-tall images no longer leave an empty page between them.
- Apply reader rule line-heights to ruby and vertical lines again, and let a rule that only enlarges the font grow its line box, so enlarged glyphs no longer overlap the previous line.
- Preserve reader line-height decorations, source indices and drawing bounds while retaining or retiring viewport resources.

### Migration

- Existing paged and prepared continuous APIs remain available. See [viewport integration](docs/ViewportIntegration.md) before adopting the new continuous API.
- Viewport geometry can contain estimated offscreen extents. Hosts must preserve the canonical UTF-16 source anchor when committing updated geometry.
- Draw `facts.pageBackground` behind the chapter; viewport display lists omit the propagated canvas background. Keep layout, hit-testing and drawing ownership separate as described in the migration guide.
- iOS 17, Swift tools 6.0 and SwiftSoup 2.13.7 requirements are unchanged.

## [0.5.1] - 2026-09-13

### Fixed

- Avoid a short-circuit autoclosure in diagnostic fragment traversal so Swift 6.3 Release builds compile without sending-data-race errors.
- Add a Release build for iOS devices to CI alongside Simulator regression tests.

## [0.5.0] - 2026-09-13

### Fixed

- Honor authored first-letter styles through the normal frontend, float/inline layout and drawing pipeline.
- Preserve root inheritance, global stylesheet ordering, signed and pt indentation, explicit horizontal line heights and absolute minimum block heights.
- Connect language-aware automatic/manual hyphenation to line selection and painting while preserving UTF-16 source and selection geometry.
- Preserve author alignment, paragraph-tail alignment and source whitespace around overflowing words.

### Added

- Adjacent/general sibling selectors and first-of-type matching.
- Ordered-input capability scanner overload and optional local typography diagnostics.
- English publishing regression fixtures, actual Reader corpus integration, and an independent public API consumer test.

### Migration

- Selector combinators gain two enum cases; clients with exhaustive switches must handle them.
- See [English typography migration](docs/EnglishTypography.md#migration-from-04x) for source order and geometry changes.
- iOS 17, Swift tools 6.0 and SwiftSoup 2.13.7 requirements are unchanged. This remains a supported CSS subset.

## [0.4.0] - 2026-09-12

### Added

- Basic normal-flow `vertical-rl` text layout through the existing logical-axis
  pipeline, including native Core Text vertical glyph forms and pagination.
- Shared horizontal/vertical ruby measurement, styling and source mapping.
- Continuous vertical document geometry, including public
  `BrowserScrollDocument.documentPoint(forCharOffset:)`, physical content size,
  selection and hit testing for right-to-left hosts.
- Compiled public-API vertical consumer and bitmap, ruby, geometry, reflow and
  cancellation regressions. Unsupported vertical content remains explicit;
  this release does not claim full CSS Writing Modes or EPUB compatibility.

### Changed

- English, Traditional Chinese and Simplified Chinese integration guides now
  describe the released engine, resources, drawing and coordinate contracts.
- CI validates both the package and independent consumer. Typography tests now
  cover valid full-em punctuation compression using actual glyph geometry.
- iOS 17, Swift tools 6.0, SwiftSoup 2.13.7 and existing utility products remain.

## [0.3.0] - 2026-09-12

### Added

- Standalone native HTML/XHTML and CSS parsing, style computation, box layout,
  Core Text shaping, incremental pagination, continuous layout and drawing.
- Public HTMLLayoutDocument, configuration/resource inputs, display lists,
  UTF-16 source mapping, link/anchor/selection geometry and semantic descriptors.
- Existing BrowserLayout float/ruby, images, backgrounds, borders and inline
  decoration support, with explicit unsupported/resource/cancellation results.
- A separately compiled public-only iOS consumer example and engine regressions.

### Changed

- The main product now depends on YueduCoreTextTypography and SwiftSoup 2.13.7.
- Existing typography, selection, content-metrics and tracing APIs are retained.
- Reader-specific EPUB container management, fallback policy, settings, storage,
  navigation and playback remain outside the package. This is not full CSS/EPUB
  compatibility, vertical HTML layout, or DTCoreText feature equivalence.
- Minimum declared requirements remain iOS 17 and Swift tools 6.0.

## [0.2.1] - 2026-08-01

### Fixed

- Bound adjacent CJK punctuation compression to the shaped glyphs' actual ink
  gap, preventing combinations such as `……】` from overlapping across system,
  EPUB, and fallback fonts.

## [0.2.0] - 2026-07-28

### Added

- `ReaderContentMetrics` and `ReaderContentUnitMap` for overflow-safe,
  chapter-local to book-wide content progress.
- `TextSelectionManager` and `TextSelectionEndpoint` for mutable UTF-16
  selection state using stable endpoint tokens while visual handles cross.
- `ReaderPerfTrace` for content-free, local Points of Interest intervals.

### Changed

- Hardened content metrics and selection operations at integer extremes,
  invalid ranges, `NSNotFound`, and empty content boundaries.

## [0.1.0]

### Added

- `YueduCoreTextTypography`, including CJK punctuation processing, vertical
  normalization and glyph classification, language-aware hyphenation, and Core
  Text framesetter creation.
