import CoreGraphics

/// CSS Images 3 §5.5 `object-fit`: how a picture fills the box layout gave it.
enum ObjectFit {
    /// `size` brought within `width` × `height`. A picture that fills its box (`fill`,
    /// `keepsRatio`) is scaled whole, so the box keeps its shape; any other value paints
    /// the picture inside whatever box it gets, so each side is clamped on its own.
    static func fitted(_ size: CGSize, width: CGFloat, height: CGFloat, keepsRatio: Bool) -> CGSize {
        guard keepsRatio else {
            return CGSize(width: max(1, min(size.width, width)), height: max(1, min(size.height, height)))
        }
        let scale = min(1, width / max(size.width, 0.001), height / max(size.height, 0.001))
        return CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
    }

    /// Where the picture is painted inside `box`: centred, as `object-position`'s initial
    /// `50% 50%` places it (the property is not parsed), and clipped to the box. Nil when
    /// the picture paints the box itself: `fill`, a picture of no size, or one that
    /// already fills the box. A vertical chapter's pictures are always `fill`
    /// (`applyObjectFit`): its pages turn a picture's box, not a painted area inside it.
    static func tiling(_ fit: CSSObjectFit, natural: CGSize, box: CGRect,
                       writingMode: ReaderWritingMode) -> BackgroundTiling? {
        guard writingMode == .horizontal, natural.width > 0, natural.height > 0,
              box.width > 0, box.height > 0 else { return nil }
        let contain = min(box.width / natural.width, box.height / natural.height)
        let scale: CGFloat
        switch fit {
        case .fill: return nil
        case .contain: scale = contain
        case .cover: scale = max(box.width / natural.width, box.height / natural.height)
        case .none: scale = 1
        case .scaleDown: scale = min(1, contain)
        }
        let size = CGSize(width: natural.width * scale, height: natural.height * scale)
        let tile = CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2,
                          width: size.width, height: size.height)
        guard abs(tile.minX - box.minX) > 0.01 || abs(tile.minY - box.minY) > 0.01
                || abs(tile.width - box.width) > 0.01 || abs(tile.height - box.height) > 0.01 else { return nil }
        return BackgroundTiling(tile: tile, repeatsX: false, repeatsY: false, clip: box)
    }
}
