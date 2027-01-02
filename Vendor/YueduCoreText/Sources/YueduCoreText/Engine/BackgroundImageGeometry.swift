import CoreGraphics

/// Where a CSS background image is painted: its first tile, the axes it
/// repeats along and the area that clips it (CSS Backgrounds 3 §3.3–§3.9).
public struct BackgroundTiling: Equatable, Sendable {
    /// The positioned tile; every other tile is this one stepped by its own
    /// width or height.
    public let tile: CGRect
    public let repeatsX: Bool
    public let repeatsY: Bool
    /// The background painting area. Nothing is drawn outside it.
    public let clip: CGRect

    public init(tile: CGRect, repeatsX: Bool, repeatsY: Bool, clip: CGRect) {
        self.tile = tile
        self.repeatsX = repeatsX
        self.repeatsY = repeatsY
        self.clip = clip
    }

    public func offsetBy(dx: CGFloat, dy: CGFloat) -> BackgroundTiling {
        BackgroundTiling(tile: tile.offsetBy(dx: dx, dy: dy), repeatsX: repeatsX, repeatsY: repeatsY,
                         clip: clip.offsetBy(dx: dx, dy: dy))
    }

    /// The most tiles one layer draws. Only a size an author made vanishingly
    /// small reaches it (a 1pt tile over a 1024 × 1024 area is a million); such
    /// a layer draws nothing, rather than count more tiles than an `Int` holds
    /// or walk them for minutes.
    public static let maximumTileCount = 1 << 20

    /// Every tile that shows inside `bounds` (the painting area when nil), in
    /// reading order. Tiles are whole: one that crosses the edge is returned
    /// unclipped, for the caller to clip. Empty when more than
    /// `maximumTileCount` would show.
    public func tiles(in bounds: CGRect? = nil) -> [CGRect] {
        var result: [CGRect] = []
        forEachTile(in: bounds) { result.append($0) }
        return result
    }

    /// `tiles(in:)` one at a time, without collecting them: what a drawing pass
    /// uses, for a dense texture over a page is tens of thousands of tiles.
    public func forEachTile(in bounds: CGRect? = nil, _ body: (CGRect) -> Void) {
        let visible = (bounds ?? clip).intersection(clip)
        guard !visible.isNull, visible.width > 0, visible.height > 0, tile.width > 0, tile.height > 0 else { return }
        func steps(_ repeats: Bool, origin: CGFloat, size: CGFloat, from: CGFloat, to: CGFloat) -> ClosedRange<Int>? {
            guard repeats else { return origin < to && origin + size > from ? 0...0 : nil }
            // Counted in floating point first: only a bounded range becomes `Int`.
            let first = ((from - origin) / size).rounded(.down)
            let last = ((to - origin) / size).rounded(.up) - 1
            guard first.isFinite, last.isFinite, first <= last, last - first < CGFloat(Self.maximumTileCount),
                  abs(first) < 1e12, abs(last) < 1e12 else { return nil }
            return Int(first)...Int(last)
        }
        guard let columns = steps(repeatsX, origin: tile.minX, size: tile.width, from: visible.minX, to: visible.maxX),
              let rows = steps(repeatsY, origin: tile.minY, size: tile.height, from: visible.minY, to: visible.maxY),
              columns.count * rows.count <= Self.maximumTileCount else { return }
        for row in rows {
            for column in columns {
                body(tile.offsetBy(dx: CGFloat(column) * tile.width, dy: CGFloat(row) * tile.height))
            }
        }
    }
}

enum BackgroundImageGeometry {
    /// Sizes and places `style`'s image in `area`, the positioning area, and
    /// clips it to `clip`, the painting area (`area` when nil). nil when there
    /// is nothing to paint (an empty image or area, or a size that resolves to zero).
    static func tiling(for imageSize: CGSize, style: BackgroundImageStyle, area: CGRect,
                       emBase: CGFloat, remBase: CGFloat, clip: CGRect? = nil) -> BackgroundTiling? {
        guard imageSize.width > 0, imageSize.height > 0, area.width > 0, area.height > 0 else { return nil }
        let size = tileSize(for: imageSize, size: style.size, area: area.size, emBase: emBase, remBase: remBase)
        guard size.width > 0, size.height > 0 else { return nil }
        func origin(_ position: BackgroundImageStyle.BackgroundPosition, room: CGFloat) -> CGFloat {
            switch position {
            case .percent(let fraction):
                return fraction * room
            case .length(let length, let fromEnd):
                let offset = CSSLengthResolver.resolve(length, emBase: emBase, remBase: remBase, percentBase: room,
                                                       viewportHeight: area.height, viewportWidth: area.width) ?? 0
                return fromEnd ? room - offset : offset
            }
        }
        let x = origin(style.positionX, room: area.width - size.width)
        let y = origin(style.positionY, room: area.height - size.height)
        return BackgroundTiling(tile: CGRect(x: area.minX + x, y: area.minY + y, width: size.width, height: size.height),
                                repeatsX: style.repeatsX, repeatsY: style.repeatsY, clip: clip ?? area)
    }

    private static func tileSize(for image: CGSize, size: BackgroundImageStyle.BackgroundSize, area: CGSize,
                                 emBase: CGFloat, remBase: CGFloat) -> CGSize {
        switch size {
        case .auto:
            return image
        case .cover:
            let scale = max(area.width / image.width, area.height / image.height)
            return CGSize(width: image.width * scale, height: image.height * scale)
        case .contain:
            let scale = min(area.width / image.width, area.height / image.height)
            return CGSize(width: image.width * scale, height: image.height * scale)
        case .explicit(let width, let height):
            func resolve(_ length: CSSLength, against extent: CGFloat) -> CGFloat? {
                CSSLengthResolver.resolve(length, emBase: emBase, remBase: remBase, percentBase: extent,
                                          viewportHeight: area.height, viewportWidth: area.width).map { max(0, $0) }
            }
            switch (resolve(width, against: area.width), resolve(height, against: area.height)) {
            case (let w?, let h?): return CGSize(width: w, height: h)
            case (let w?, nil): return CGSize(width: w, height: w * image.height / image.width)
            case (nil, let h?): return CGSize(width: h * image.width / image.height, height: h)
            case (nil, nil): return image
            }
        }
    }
}
