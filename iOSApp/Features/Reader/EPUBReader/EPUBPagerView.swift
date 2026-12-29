import SwiftUI
import UIKit
import YueduCoreText

// MARK: - 平移翻页视图
//
// 结构：viewport 内一条 strip，从左到右依次放 [上一页 | 当前页 | 下一页]，
// 静止时 strip.x = -W（当前页正对视口）。拖动只改变 strip.x，两张位图一起移动、
// 左右相接。松手吸附动画也只移动 strip；动画结束后 SwiftUI 提交新的当前页，
// 用同一组 PageID 的缓存位图替换内容并把 strip 归零。
// 目标页位图在拖动开始前就已就位；落页即预览，无重排。
//
// 时序规则（修复闪动/跳回）：
// 1. 拖动中或吸附动画中，apply(images:) 一律缓存不应用——SwiftUI 的任何
//    body 重算都不能在翻页过程中重置 strip 位置；
// 2. 内容未变化（三个槽位位图一致，按 CFEqual 判等）时跳过 layoutStripContent，
//    避免“提交窗口内的旧内容重放”把 strip 归零造成视觉跳回；
// 3. 点击先做链接/注脚命中，命中则不进入翻页判定。

/// 点击命中的链接语义（由模型解析为注脚文本或普通链接提示）。
enum EPUBLinkHit: Equatable {
    case footnote(String)
    case plain(String)
}

@available(iOS 17, *)
struct EPUBPagerView: UIViewControllerRepresentable {
    /// 仿真卷页的纸面是位图快照，标注必须画进纸面才能随卷页一起移动。
    struct PageHighlight: Equatable {
        let rect: CGRect
        let color: UIColor
        let style: ReaderAnnotation.MarkStyle
        let vertical: Bool
    }

    struct PageImages: Equatable {
        var previous: CGImage?
        var current: CGImage?
        var next: CGImage?
        var nextAhead: CGImage? = nil
        var size: CGSize = .zero
        var previousHighlights: [PageHighlight] = []
        var currentHighlights: [PageHighlight] = []
        var nextHighlights: [PageHighlight] = []
        var nextAheadHighlights: [PageHighlight] = []
        var previousBookmarked: Bool = false
        var currentBookmarked: Bool = false
        var nextBookmarked: Bool = false
        var nextAheadBookmarked: Bool = false
    }

    /// 返回是否可以朝该方向翻页（目标页必须已排版；动画期间返回 false）。
    var canTurn: (Bool) -> Bool
    /// 完成一次翻页（宿主在动画结束后提交新的当前页并刷新位图）。
    var onCommit: (Bool) -> Void
    /// 翻页动画开始/结束通知；宿主据此在动画期间冻结分页代次。
    var onBlockedTurn: (Bool) -> Void = { _ in }
    var onAnimatingChange: (Bool) -> Void = { _ in }
    /// 点击本地点（当前页本地坐标）的链接/注脚命中测试。
    var linkHitTest: (CGPoint) -> EPUBLinkHit? = { _ in nil }
    /// 页面中部点到图片时打开查看器并返回 true；否则照常显隐工具栏。
    var onImageTap: (CGPoint) -> Bool = { _ in false }
    /// 命中注脚（返回注释正文与注脚标记在窗口坐标系中的锚点矩形）。
    var onNoteTap: (String, CGRect) -> Void = { _, _ in }
    /// 命中普通链接（本轮仅提示，不导航）。
    var onPlainLinkTap: (String) -> Void = { _ in }
    /// 点击页面中部（显隐工具栏）。
    var onCenterTap: () -> Void = {}
    /// 长按并拖动页面文字时，根据页面坐标返回 UTF-16 字符范围。
    var selectionRangeAt: (CGPoint) -> NSRange? = { _ in nil }
    /// 当前页中所选文字的高亮矩形。
    var selectionRects: (NSRange) -> [CGRect] = { _ in [] }
    /// 取得选中文本，供系统复制菜单使用。
    var selectedText: (NSRange) -> String? = { _ in nil }
    /// 取得选中文本前后上下文，供「AI 语境解析」使用。
    var selectedContext: (NSRange) -> String? = { _ in nil }
    /// 当前句高亮独立于选字，不重画分页位图。
    var speechRects: [CGRect] = []
    var onSpeechTap: () -> Void = {}
    var onSpeakSelection: (NSRange) -> Void = { _ in }
    /// 选中菜单里的「翻译」；宿主呈现系统翻译面板（iOS 17.4+）。
    var characterLookup: ((String) -> Void)? = nil
    var aiContextExplain: ((String, String?) -> Void)? = nil
    var selectionTranslate: ((String) -> Void)? = { _ in }
    /// 已保存标注的命中与操作；标注矩形来自模型，不在页面位图上绘制。
    var annotationHitTest: (CGPoint) -> UUID? = { _ in nil }
    var onAnnotationTap: (UUID) -> Void = { _ in }
    var onHighlightSelection: (NSRange, String) -> Void = { _, _ in }
    var onStyleSelection: (NSRange, String) -> Void = { _, _ in }
    var onBookmarkSelection: ((NSRange, String) -> Void)? = nil
    var onNoteSelection: (NSRange, String) -> Void = { _, _ in }
    /// 选区状态变化回调（供外层实时屏蔽下拉书签手势）。
    var onSelectionChange: (Bool) -> Void = { _ in }
    /// 三页位图由宿主从同一份排版缓存派生；每次 SwiftUI 更新都会重放。
    var curlEnabled = false
    var isRightToLeft = false
    var paperInsets: UIEdgeInsets = .zero
    var paperColor: UIColor = .systemBackground
    var paperBackground: UIImage?
    var images: PageImages
    @EnvironmentObject private var autoRead: ReaderAutoSession

    func makeUIViewController(context: Context) -> EPUBPagerContainer {
        let container = EPUBPagerContainer()
        container.loadViewIfNeeded()
        updateUIViewController(container, context: context)
        return container
    }

    func updateUIViewController(_ container: EPUBPagerContainer, context: Context) {
        let view = container.interaction
        autoRead.turnNative = { [weak view] in view?.autoTurn() ?? false }
        view.canTurnProvider = canTurn
        view.commitHandler = onCommit
        view.animatingChangeHandler = onAnimatingChange
        view.blockedTurnHandler = onBlockedTurn
        view.linkHitTestProvider = linkHitTest
        view.imageTapProvider = onImageTap
        view.noteTapHandler = onNoteTap
        view.plainLinkTapHandler = onPlainLinkTap
        view.centerTapHandler = onCenterTap
        view.selectionRangeProvider = selectionRangeAt
        view.selectionRectsProvider = selectionRects
        view.selectedTextProvider = selectedText
        view.selectedContextProvider = selectedContext
        view.speechTapHandler = onSpeechTap
        view.speakSelectionHandler = onSpeakSelection
        view.selectionTranslateHandler = selectionTranslate
        view.characterLookupHandler = characterLookup
        view.aiContextExplainHandler = aiContextExplain
        view.isRightToLeft = isRightToLeft
        view.annotationHitTestProvider = annotationHitTest
        view.annotationTapHandler = onAnnotationTap
        view.highlightSelectionHandler = onHighlightSelection
        view.styleSelectionHandler = onStyleSelection
        view.bookmarkSelectionHandler = onBookmarkSelection
        view.noteSelectionHandler = onNoteSelection
        view.selectionChangeHandler = onSelectionChange
        container.update(images: images, curl: curlEnabled, isRightToLeft: isRightToLeft,
                         insets: paperInsets, color: paperColor, background: paperBackground)
        view.applySpeechRects(speechRects)
    }
}

@available(iOS 17, *)
final class EPUBPagerUIView: UIView, UIGestureRecognizerDelegate {
    var blockedTurnHandler: ((Bool) -> Void)?
    var canTurnProvider: ((Bool) -> Bool)?
    var commitHandler: ((Bool) -> Void)?
    var animatingChangeHandler: ((Bool) -> Void)?
    var linkHitTestProvider: ((CGPoint) -> EPUBLinkHit?)?
    var imageTapProvider: ((CGPoint) -> Bool)?
    var noteTapHandler: ((String, CGRect) -> Void)?
    var plainLinkTapHandler: ((String) -> Void)?
    var centerTapHandler: (() -> Void)?
    var selectionRangeProvider: ((CGPoint) -> NSRange?)?
    var selectionRectsProvider: ((NSRange) -> [CGRect])?
    var selectedTextProvider: ((NSRange) -> String?)?
    var selectedContextProvider: ((NSRange) -> String?)?
    /// 选中菜单里的「翻译」；宿主呈现系统翻译面板（iOS 17.4+）。
    var characterLookupHandler: ((String) -> Void)?
    var aiContextExplainHandler: ((String, String?) -> Void)?
    var selectionTranslateHandler: ((String) -> Void)?
    var isRightToLeft = false {
        didSet {
            if oldValue != isRightToLeft, !isDragActive, !isAnimating {
                layoutStripContent()
            }
        }
    }
    var annotationHitTestProvider: ((CGPoint) -> UUID?)?
    var annotationTapHandler: ((UUID) -> Void)?
    var highlightSelectionHandler: ((NSRange, String) -> Void)?
    var styleSelectionHandler: ((NSRange, String) -> Void)?
    var bookmarkSelectionHandler: ((NSRange, String) -> Void)?
    var noteSelectionHandler: ((NSRange, String) -> Void)?
    private let strip = UIView()
    private let speechLayer = CAShapeLayer()
    private let previousImageView = UIImageView()
    private let currentImageView = UIImageView()
    private let nextImageView = UIImageView()
    private let previousRibbonLayer = CAShapeLayer()
    private let currentRibbonLayer = CAShapeLayer()
    private let nextRibbonLayer = CAShapeLayer()
    private let selectionLayer = CAShapeLayer()
    private let handlesLayer = CAShapeLayer()
    private var adjustingStart = false
    private var selectionBounds: [CGRect] = []
    fileprivate var longPressGesture: UILongPressGestureRecognizer!
    private var panGesture: UIPanGestureRecognizer!
    var curlTurnHandler: ((Bool, CGFloat) -> Void)?
    var curlSelectionHandler: ((Bool) -> Void)?
    var selectionChangeHandler: ((Bool) -> Void)?
    var speechTapHandler: (() -> Void)?
    var speakSelectionHandler: ((NSRange) -> Void)?
    private var spokenRects: [CGRect] = []
    private var editMenuInteraction: UIEditMenuInteraction!

    private var pageSize: CGSize = .zero
    private var images: EPUBPagerView.PageImages = .init(previous: nil, current: nil, next: nil)
    private var pendingImages: EPUBPagerView.PageImages?
    private var isAnimating = false
    private var isDragActive = false
    private var panBaseX: CGFloat = 0
    private var selectionInitialRange: NSRange?
    private var selectionMovingRange: NSRange?
    private var selectedText: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        backgroundColor = .clear

        strip.frame = bounds
        addSubview(strip)

        for (imageView, ribbon) in [
            (previousImageView, previousRibbonLayer),
            (currentImageView, currentRibbonLayer),
            (nextImageView, nextRibbonLayer),
        ] {
            imageView.contentMode = .topLeft
            imageView.clipsToBounds = true
            ribbon.strokeColor = UIColor.white.withAlphaComponent(0.28).cgColor
            ribbon.lineWidth = 0.5
            ribbon.isHidden = true
            imageView.layer.addSublayer(ribbon)
            strip.addSubview(imageView)
        }
        speechLayer.fillColor = UIColor.systemYellow.withAlphaComponent(0.30).cgColor
        currentImageView.layer.addSublayer(speechLayer)
        selectionLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.28).cgColor
        currentImageView.layer.addSublayer(selectionLayer)
        handlesLayer.fillColor = UIColor.systemBlue.cgColor
        currentImageView.layer.addSublayer(handlesLayer)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        panGesture = pan
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        addGestureRecognizer(pan)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        addGestureRecognizer(tap)

        longPressGesture = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPressGesture.minimumPressDuration = 0.35
        longPressGesture.allowableMovement = 14
        longPressGesture.delegate = self
        addGestureRecognizer(longPressGesture)
        tap.require(toFail: longPressGesture)
        // 让明确的长按手势接管本次触摸序列，避免分页拖动手势
        // 在选择焦点移动之前消耗拖动事件；已有选区时长按自动退让，
        // 保证拖动选区前后边界手柄无延迟响应。
        pan.require(toFail: longPressGesture)

        editMenuInteraction = UIEditMenuInteraction(delegate: self)
        addInteraction(editMenuInteraction)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: 内容更新

    func apply(images: EPUBPagerView.PageImages) {
        // 1) 拖动/吸附中不重放内容，暂存到 pendingImages 待动画结束再应用，避免覆盖 self.images 后被 imagesEqual 吞掉。
        if isDragActive || isAnimating {
            pendingImages = images
            return
        }
        // 2) 内容未变化时不触碰布局（提交窗口内的旧内容重放不再重置 strip）。
        if Self.imagesEqual(images, self.images) { return }
        clearSelection()
        self.images = images
        pageSize = images.size
        layoutStripContent()
    }

    func applySpeechRects(_ rects: [CGRect]) {
        spokenRects = rects
        let path = UIBezierPath()
        for rect in rects { path.append(UIBezierPath(rect: rect)) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        speechLayer.frame = currentImageView.bounds
        speechLayer.path = path.cgPath
        CATransaction.commit()
    }

    private static func imagesEqual(_ a: EPUBPagerView.PageImages,
                                    _ b: EPUBPagerView.PageImages) -> Bool {
        sameImage(a.previous, b.previous)
            && sameImage(a.current, b.current)
            && sameImage(a.next, b.next)
            && a.previousBookmarked == b.previousBookmarked
            && a.currentBookmarked == b.currentBookmarked
            && a.nextBookmarked == b.nextBookmarked
            && a.size == b.size
    }

    /// CFEqual 不接受 NULL，空槽位单独比较。
    fileprivate static func sameImage(_ a: CGImage?, _ b: CGImage?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (let x?, let y?): return CFEqual(x, y)
        default: return false
        }
    }

    private func layoutStripContent() {
        let width = max(bounds.width, pageSize.width)
        let height = max(bounds.height, pageSize.height)
        let ribbonColor = (tintColor ?? UIColor(NoveliaStyle.brandGreen)).cgColor
        let ribbonRect = ReaderBookmarkRibbonMetrics.rect(containerWidth: width, topY: 0)
        let ribbonPath = ReaderBookmarkRibbonMetrics.cgPath(in: ribbonRect)
        let imageViews: [(UIImageView, CGImage?, CAShapeLayer, Bool)] = isRightToLeft ? [
            (nextImageView, images.next, nextRibbonLayer, images.nextBookmarked),
            (currentImageView, images.current, currentRibbonLayer, images.currentBookmarked),
            (previousImageView, images.previous, previousRibbonLayer, images.previousBookmarked),
        ] : [
            (previousImageView, images.previous, previousRibbonLayer, images.previousBookmarked),
            (currentImageView, images.current, currentRibbonLayer, images.currentBookmarked),
            (nextImageView, images.next, nextRibbonLayer, images.nextBookmarked),
        ]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, item) in imageViews.enumerated() {
            let frame = CGRect(x: CGFloat(index) * width, y: 0, width: width, height: height)
            item.0.frame = frame
            // 位图以设备像素渲染，按屏幕 scale 还原为点尺寸，避免 3x 放大。
            item.0.image = item.1.map {
                UIImage(cgImage: $0, scale: UIScreen.main.scale, orientation: .up)
            }
            item.2.frame = item.0.bounds
            item.2.fillColor = ribbonColor
            item.2.path = ribbonPath
            item.2.isHidden = curlTurnHandler != nil || !item.3 || item.1 == nil
        }
        CATransaction.commit()
        selectionLayer.frame = currentImageView.bounds
        handlesLayer.frame = currentImageView.bounds
        // 当前页始终位于中间槽位。
        strip.frame = CGRect(x: -width, y: 0, width: width * 3, height: height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 边界变化（旋转/首次布局）时同步槽位尺寸；拖动/动画中不动。
        if !isDragActive, !isAnimating, bounds.width > 0, bounds.size != images.size {
            images.size = bounds.size
            pageSize = bounds.size
            layoutStripContent()
        }
    }

    /// 系统卷页承载纸面，本视图只保留正文坐标内的交互与独立高亮。
    func configureCurl(_ enabled: Bool) {
        for image in [previousImageView, currentImageView, nextImageView] { image.isHidden = enabled }
        // 高亮图层挂在当前位图上，因此隐藏图片时改为只清空 UIImage，保留图层。
        currentImageView.isHidden = false
        if enabled {
            previousImageView.image = nil; currentImageView.image = nil; nextImageView.image = nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            previousRibbonLayer.isHidden = true
            currentRibbonLayer.isHidden = true
            nextRibbonLayer.isHidden = true
            CATransaction.commit()
        }
        else { layoutStripContent() }
        updateCurlSelection()
    }

    private func updateCurlSelection() {
        let selecting = selectionInitialRange != nil
        selectionChangeHandler?(selecting)
        guard curlTurnHandler != nil else { panGesture.isEnabled = true; return }
        panGesture.isEnabled = selecting
        curlSelectionHandler?(selecting)
    }

    func setCurlAnimating(_ active: Bool) {
        isAnimating = active
        animatingChangeHandler?(active)
        // 仅隐藏跟读高亮层而保持视图可命中，使连点快翻在收尾动画期间也能被捕获并加速衔接。
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        speechLayer.isHidden = active
        CATransaction.commit()
    }

    // MARK: 手势

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let width = max(bounds.width, pageSize.width)
        guard width > 0 else { return }

        if selectionInitialRange != nil, gesture.state != .began {
            if gesture.state == .changed, let range = selectionRangeProvider?(gesture.location(in: self)), range.length > 0 {
                if adjustingStart { selectionInitialRange = range }
                else { selectionMovingRange = range }
                updateSelectionHighlight()
            } else if gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed {
                presentCopyMenu(at: gesture.location(in: self))
            }
            return
        }
        switch gesture.state {
        case .began:
            if selectionInitialRange != nil {
                guard let first = selectionBounds.first, let last = selectionBounds.last else { return }
                let point = gesture.location(in: self)
                let start = CGPoint(x: first.minX, y: first.midY)
                let end = CGPoint(x: last.maxX, y: last.midY)
                adjustingStart = hypot(point.x - start.x, point.y - start.y) < hypot(point.x - end.x, point.y - end.y)
                editMenuInteraction.dismissMenu()
                if let range = selectionRangeProvider?(point), range.length > 0 {
                    if adjustingStart { selectionInitialRange = range }
                    else { selectionMovingRange = range }
                    updateSelectionHighlight()
                }
                return
            }
            if isAnimating {
                gesture.state = .cancelled
                return
            }
            isDragActive = true
            panBaseX = -width

        case .changed:
            guard !isAnimating, isDragActive else { return }
            let translation = gesture.translation(in: self).x
            var offset = panBaseX + translation
            // 没有对应页位图（或不可翻）时，该方向停住不动。
            if translation > 0 {
                let forward = isRightToLeft
                let canTurn = (canTurnProvider?(forward) ?? false) && (forward ? images.next : images.previous) != nil
                if !canTurn { offset = -width }
            } else if translation < 0 {
                let forward = !isRightToLeft
                let canTurn = (canTurnProvider?(forward) ?? false) && (forward ? images.next : images.previous) != nil
                if !canTurn { offset = -width }
            }
            offset = min(0, max(-2 * width, offset))
            strip.frame.origin.x = offset

        case .ended, .cancelled, .failed:
            guard !isAnimating, isDragActive else {
                isDragActive = false
                if !isAnimating, let pending = pendingImages {
                    pendingImages = nil
                    apply(images: pending)
                }
                return
            }
            isDragActive = false
            let translation = gesture.translation(in: self).x
            let velocity = gesture.velocity(in: self).x
            let threshold = width / 4
            var forward: Bool?
            if translation < -threshold || velocity < -900 { forward = !isRightToLeft }
            else if translation > threshold || velocity > 900 { forward = isRightToLeft }
            guard let direction = forward,
                  (canTurnProvider?(direction == true) ?? false),
                  (direction == true ? images.next : images.previous) != nil else {
                snapBack()
                if gesture.state == .ended, let direction = forward { blockedTurnHandler?(direction) }
                return
            }
            completeTurn(forward: direction == true)

        default:
            break
        }
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard !isDragActive else { return }
        let location = gesture.location(in: self)
        let width = max(bounds.width, pageSize.width)
        let height = max(bounds.height, pageSize.height)
        if isAnimating {
            // 仿真卷页动画期间允许连点前后翻页热区，交由容器平滑加速当前动画并衔接下一页。
            guard let curlTurnHandler else { return }
            let action = ReaderTapZoneMode.current.action(
                at: location,
                in: CGSize(width: width, height: height),
                isRightToLeft: isRightToLeft
            )
            switch action {
            case .next, .previous:
                let yRatio = height > 0 ? location.y / height : 0.80
                curlTurnHandler(action == .next, yRatio)
            case .menu:
                break
            }
            return
        }

        if selectionInitialRange != nil {
            clearSelection()
            return
        }

        // 已保存的标注优先；点在高亮上打开笔记/颜色菜单，而不是继续命中链接或翻页。
        if let annotation = annotationHitTestProvider?(location) {
            annotationTapHandler?(annotation)
            return
        }

        // 1) 链接/注脚命中优先：当前页槽位与视口重合，视图坐标即页本地坐标。
        if let hit = linkHitTestProvider?(location) {
            switch hit {
            case .footnote(let text):
                let anchor = convert(CGRect(origin: location, size: .zero).insetBy(dx: -8, dy: -10), to: nil)
                noteTapHandler?(text, anchor)
            case .plain(let href):
                plainLinkTapHandler?(href)
            }
            return
        }

        if spokenRects.contains(where: { $0.contains(location) }) { speechTapHandler?(); return }

        // 2) 按用户选择的点击翻页热区决定工具栏显隐或前后翻页。
        let action = ReaderTapZoneMode.current.action(
            at: location,
            in: CGSize(width: width, height: height),
            isRightToLeft: isRightToLeft
        )
        switch action {
        case .menu:
            if imageTapProvider?(location) == true { return }
            centerTapHandler?()
        case .next, .previous:
            let forward = (action == .next)
            guard (canTurnProvider?(forward) ?? false),
                  (forward ? images.next : images.previous) != nil else { blockedTurnHandler?(forward); return }
            let yRatio = height > 0 ? location.y / height : 0.80
            completeTurn(forward: forward, touchYRatio: yRatio)
        }
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard !isAnimating, !isDragActive else { return }
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            guard let range = selectionRangeProvider?(point), range.length > 0 else { return }
            selectionInitialRange = range
            selectionMovingRange = range
            NoveliaHaptics.selection()
            updateSelectionHighlight()
        case .changed:
            guard selectionInitialRange != nil,
                  let range = selectionRangeProvider?(point), range.length > 0 else { return }
            selectionMovingRange = range
            updateSelectionHighlight()
        case .ended:
            presentCopyMenu(at: point)
        case .cancelled, .failed:
            clearSelection()
        default:
            break
        }
    }

    private func updateSelectionHighlight() {
        guard let initial = selectionInitialRange, let moving = selectionMovingRange else {
            selectionLayer.path = nil
            selectedText = nil
            return
        }
        let start = min(initial.location, moving.location)
        let range = NSRange(location: start, length: max(NSMaxRange(initial), NSMaxRange(moving)) - start)
        selectedText = selectedTextProvider?(range)
        let rects = selectionRectsProvider?(range) ?? []
        selectionBounds = rects
        let path = UIBezierPath()
        for rect in rects {
            path.append(UIBezierPath(roundedRect: rect, cornerRadius: 2))
        }
        selectionLayer.path = path.cgPath
        let handles = UIBezierPath()
        if let first = rects.first, let last = rects.last {
            handles.append(UIBezierPath(ovalIn: CGRect(x: first.minX - 6, y: first.minY - 10, width: 12, height: 12)))
            handles.append(UIBezierPath(ovalIn: CGRect(x: last.maxX - 6, y: last.maxY - 2, width: 12, height: 12)))
        }
        handlesLayer.path = handles.cgPath
        updateCurlSelection()
    }

    private var selectedRange: NSRange? {
        guard let initial = selectionInitialRange, let moving = selectionMovingRange else { return nil }
        let start = min(initial.location, moving.location)
        return NSRange(location: start, length: max(NSMaxRange(initial), NSMaxRange(moving)) - start)
    }

    private func presentCopyMenu(at point: CGPoint) {
        guard selectedText?.isEmpty == false else { return }
        if let initial = selectionInitialRange, let moving = selectionMovingRange, initial.location > moving.location {
            selectionInitialRange = moving
            selectionMovingRange = initial
        }
        let configuration = UIEditMenuConfiguration(identifier: nil, sourcePoint: point)
        editMenuInteraction.presentEditMenu(with: configuration)
    }

    fileprivate func clearSelection() {
        editMenuInteraction.dismissMenu()
        selectionInitialRange = nil
        selectionMovingRange = nil
        selectedText = nil
        selectionLayer.path = nil
        handlesLayer.path = nil
        selectionBounds = []
        isDragActive = false
        updateCurlSelection()
    }

    private func snapBack() {
        let width = max(bounds.width, pageSize.width)
        isAnimating = true
        animatingChangeHandler?(true)
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut]) {
            self.strip.frame.origin.x = -width
        } completion: { _ in
            self.isAnimating = false
            self.animatingChangeHandler?(false)
            if let pending = self.pendingImages {
                self.pendingImages = nil
                self.apply(images: pending)
            }
        }
    }

    /// 吸附到目标页：动画只移动 strip，结束后回调宿主提交新页（宿主用同一 PageID 的
    /// 缓存位图刷新，strip 归零后视觉不变）。
    // 复用交互翻页的动画与提交回调，不在动画开始前提前写入阅读位置。
    func autoTurn() -> Bool {
        guard window != nil, !isAnimating, selectionBounds.isEmpty, canTurnProvider?(true) == true else { return false }
        completeTurn(forward: true)
        return true
    }

    private func completeTurn(forward: Bool, touchYRatio: CGFloat = 0.80) {
        if let curlTurnHandler { curlTurnHandler(forward, touchYRatio); return }
        let width = max(bounds.width, pageSize.width)
        isAnimating = true
        animatingChangeHandler?(true)
        let goesLeft = isRightToLeft ? !forward : forward
        let targetX = goesLeft ? -2 * width : 0
        UIView.animate(withDuration: 0.28, delay: 0,
                       options: [.curveEaseOut, .allowUserInteraction]) {
            self.strip.frame.origin.x = targetX
        } completion: { _ in
            self.isAnimating = false
            self.animatingChangeHandler?(false)
            self.commitHandler?(forward)
            // 提交引发的 SwiftUI 更新随后带来新内容；优先消费动画期间暂存的更新，
            // 保证 strip 归零并及时刷新书签丝带／页图（新旧中间槽位像素一致，不会闪）。
            if let pending = self.pendingImages {
                self.pendingImages = nil
                self.apply(images: pending)
            } else {
                self.layoutStripContent()
            }
        }
    }

    private func isNearSelectionHandle(_ point: CGPoint) -> Bool {
        guard let first = selectionBounds.first, let last = selectionBounds.last else { return false }
        let start = CGPoint(x: first.minX, y: first.midY)
        let end = CGPoint(x: last.maxX, y: last.midY)
        let hitRadius: CGFloat = 44
        return hypot(point.x - start.x, point.y - start.y) <= hitRadius
            || hypot(point.x - end.x, point.y - end.y) <= hitRadius
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === longPressGesture {
            // 已有选区时禁用长按，让 panGesture 立即接管首尾边界手柄拖动，避免长按抢断或重置选区。
            return selectionInitialRange == nil && !isAnimating && !isDragActive
        }
        if gestureRecognizer === panGesture {
            if selectionInitialRange != nil {
                // 已有选区时仅在首尾手柄热区内允许拖动边界；点按其他区域（即便手指轻微晃动）
                // 必须让位给 tap 取消选择，避免 pan 抢走点击并把选区拖到点击处。
                return isNearSelectionHandle(gestureRecognizer.location(in: self))
            }
            // 竖直下拉让位给 SwiftUI 的下拉书签手势，避免同时触发平移翻页与 snapBack。
            let velocity = panGesture.velocity(in: self)
            return abs(velocity.x) > abs(velocity.y) * 0.65
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }
}

@available(iOS 17, *)
extension EPUBPagerUIView: UIEditMenuInteractionDelegate {
    private func presentSelectionController(_ controller: UIViewController) {
        editMenuInteraction.dismissMenu()
        var responder: UIResponder? = self
        while let current = responder {
            if let presenter = current as? UIViewController {
                presenter.present(controller, animated: true)
                return
            }
            responder = current.next
        }
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        menuFor configuration: UIEditMenuConfiguration,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        guard let selectedText, !selectedText.isEmpty else { return nil }
        let copy = UIAction(title: "拷贝", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
            guard let selectedText = self?.selectedText else { return }
            UIPasteboard.general.string = selectedText
        }
        let search = UIAction(title: "搜索网页", image: UIImage(systemName: "magnifyingglass")) { _ in
            var components = URLComponents(string: "https://www.google.com/search")!
            components.queryItems = [URLQueryItem(name: "q", value: selectedText)]
            if let url = components.url { UIApplication.shared.open(url) }
        }
        let lookup = UIAction(title: "查询", image: UIImage(systemName: "book")) { [weak self] _ in
            guard let self else { return }
            self.presentSelectionController(UIReferenceLibraryViewController(term: selectedText))
        }
        let share = UIAction(title: "分享", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
            guard let self else { return }
            let controller = UIActivityViewController(activityItems: [selectedText], applicationActivities: nil)
            controller.popoverPresentationController?.sourceView = self
            controller.popoverPresentationController?.sourceRect = CGRect(origin: configuration.sourcePoint, size: CGSize(width: 1, height: 1))
            self.presentSelectionController(controller)
        }
        let highlight = UIAction(title: "高亮", image: UIImage(systemName: "highlighter")) { [weak self] _ in
            guard let self, let range = self.selectedRange, let selectedText = self.selectedText else { return }
            self.clearSelection(); self.highlightSelectionHandler?(range, selectedText)
        }
        let note = UIAction(title: "添加笔记", image: UIImage(systemName: "note.text")) { [weak self] _ in
            guard let self, let range = self.selectedRange, let selectedText = self.selectedText else { return }
            self.clearSelection(); self.noteSelectionHandler?(range, selectedText)
        }
        let mark = UIAction(title: "标注样式", image: UIImage(systemName: "paintpalette")) { [weak self] _ in
            guard let self, let range = self.selectedRange, let selectedText = self.selectedText else { return }
            self.clearSelection(); self.styleSelectionHandler?(range, selectedText)
        }
        var items: [UIMenuElement] = [highlight, note, mark, copy, lookup]
        if let handler = bookmarkSelectionHandler, let range = selectedRange {
            items.insert(UIAction(title: "段落书签", image: UIImage(systemName: "bookmark")) { [weak self] _ in
                self?.clearSelection()
                handler(range, selectedText)
            }, at: 3)
        }
        if let handler = characterLookupHandler {
            items.append(UIAction(title: "人物词条", image: UIImage(systemName: "person.text.rectangle")) { [weak self] _ in
                self?.clearSelection(); handler(selectedText)
            })
        }
        if let explainHandler = aiContextExplainHandler {
            let context = selectedRange.flatMap { selectedContextProvider?($0) }
            items.append(UIAction(title: "AI 解析", image: UIImage(systemName: "sparkles")) { [weak self] _ in
                self?.clearSelection(); explainHandler(selectedText, context)
            })
        }
        if #available(iOS 17.4, *), let translateHandler = selectionTranslateHandler {
            items.append(UIAction(title: "翻译", image: UIImage(systemName: "translate")) { _ in
                translateHandler(selectedText)
            })
        }
        items.append(contentsOf: [speak, search, share])
        return UIMenu(children: items)
    }

    /// 选中菜单里的「从此句朗读」：以选区起点作为章内源文本偏移起播。
    private var speak: UIAction {
        UIAction(title: "从此句朗读", image: UIImage(systemName: "speaker.wave.2")) { [weak self] _ in
            guard let self, let first = self.selectionInitialRange, let last = self.selectionMovingRange else { return }
            let start = min(first.location, last.location)
            let range = NSRange(location: start, length: max(NSMaxRange(first), NSMaxRange(last)) - start)
            self.clearSelection(); self.speakSelectionHandler?(range)
        }
    }
}

/// SwiftUI 拥有的原生分页宿主。纸面使用全屏坐标，交互视图保留原正文坐标；
/// 只缓存前/当前/后三张纸，不改变模型的分页结果和进度所有权。
@available(iOS 17, *)
final class EPUBPagerContainer: UIViewController {
    private struct ComposedSheetEntry {
        let source: CGImage
        let highlights: [EPUBPagerView.PageHighlight]
        let bookmarked: Bool
        let composed: UIImage
    }

    private struct SurfaceSignature: Equatable {
        let size: CGSize
        let insets: UIEdgeInsets
        let contentSize: CGSize
        let color: UIColor
        let backgroundID: ObjectIdentifier?
        let scale: CGFloat
    }

    let interaction = EPUBPagerUIView()
    private var pager: MetalPageCurlViewController?
    private var pages: [Int: UIImage] = [:]
    private var composedCache: [ComposedSheetEntry] = []
    private var cachedSurfaceSignature: SurfaceSignature?
    private var cachedBackdrop: UIImage?
    private var backgroundComposeTask: Task<Void, Never>?
    private var input = EPUBPagerView.PageImages(previous: nil, current: nil, next: nil)
    private var deferred: (EPUBPagerView.PageImages, Bool, Bool, UIEdgeInsets, UIColor, UIImage?)?
    private var pendingTapTurn: (forward: Bool, touchYRatio: CGFloat)?
    private var paperInsets = UIEdgeInsets.zero
    private var paperColor = UIColor.systemBackground
    private var paperBackground: UIImage?
    private var paperSize = CGSize.zero
    private var turning = false
    private var staleCurrent: CGImage?
    private var awaitingCommit = false
    private var curl = false
    private var isRightToLeft = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.addSubview(interaction)
    }

    func update(images: EPUBPagerView.PageImages, curl: Bool, isRightToLeft: Bool, insets: UIEdgeInsets, color: UIColor, background: UIImage?) {
        if turning { deferred = (images, curl, isRightToLeft, insets, color, background); return }
        // 已经显示目标快照时，等待模型提交，不能重放提交前的当前页；若标注或书签发生变化则必须刷新。
        if awaitingCommit,
           EPUBPagerUIView.sameImage(images.current, staleCurrent),
           self.curl == curl,
           self.isRightToLeft == isRightToLeft,
           images.currentHighlights == input.currentHighlights,
           images.previousHighlights == input.previousHighlights,
           images.nextHighlights == input.nextHighlights,
           images.nextAheadHighlights == input.nextAheadHighlights,
           images.currentBookmarked == input.currentBookmarked,
           images.previousBookmarked == input.previousBookmarked,
           images.nextBookmarked == input.nextBookmarked,
           images.nextAheadBookmarked == input.nextAheadBookmarked { return }
        awaitingCommit = false
        let changed = input != images || self.curl != curl || self.isRightToLeft != isRightToLeft
            || paperInsets != (curl ? insets : .zero)
            || !paperColor.isEqual(color) || paperBackground !== background
        input = images; self.curl = curl; self.isRightToLeft = isRightToLeft; paperInsets = curl ? insets : .zero
        paperColor = color; paperBackground = background
        if curl, pager == nil { installCurl() }
        if !curl { removeCurl() }
        pager?.isRightToLeft = isRightToLeft
        interaction.apply(images: images)
        // 以 pager 是否真正装上为准：Metal 不可用时 installCurl 会放弃安装，
        // 此时必须让交互层继续用普通 strip 翻页，否则位图被隐藏而纸面无人绘制。
        interaction.configureCurl(curl && pager != nil)
        layoutSurfaces()
        if curl, changed { rebuildSheets() }
        if curl, let pending = pendingTapTurn {
            pendingTapTurn = nil
            turn(forward: pending.forward, touchYRatio: pending.touchYRatio)
        }
    }

    private func installCurl() {
        // 用静态判断：此时控制器尚未加载视图，读实例的 metalView 恒为 nil。
        // 管线不可用时放弃安装，让 interaction 继续用普通 strip 翻页；
        // 否则动画空转但回调照常触发，会把页码提交出去而屏幕不翻动。
        guard MetalPageCurlViewController.isMetalAvailable else { return }
        MetalPageCurlViewController.prewarmPipelineInBackground()
        let controller = MetalPageCurlViewController()
        controller.showsRestingImage = true
        controller.isRightToLeft = isRightToLeft
        controller.canTurnProvider = { [weak self] forward in
            guard let self, !self.awaitingCommit, !self.turning else { return false }
            return self.interaction.canTurnProvider?(forward) == true
        }
        controller.onTurnWillBegin = { [weak self] _ in self?.beginTurn() }
        controller.onTurnDidFinish = { [weak self] completed, forward in
            self?.finishTurn(completed: completed, forward: forward)
        }
        addChild(controller)
        controller.view.backgroundColor = .clear
        view.insertSubview(controller.view, belowSubview: interaction)
        controller.didMove(toParent: self)
        pager = controller
        // 迁移 pan 到共同祖先，让正文交互层与纸面共享拖动；等待长按失败避免长按起手微颤被抢断为卷页，已进入选字时由 curlSelectionHandler 禁用。
        view.addGestureRecognizer(controller.panGesture)
        controller.panGesture.require(toFail: interaction.longPressGesture)
        interaction.curlTurnHandler = { [weak self] forward, touchYRatio in
            self?.turn(forward: forward, touchYRatio: touchYRatio)
        }
        interaction.curlSelectionHandler = { [weak controller] selecting in
            controller?.panGesture.isEnabled = !selecting
        }
    }

    private func removeCurl() {
        guard let pager else { return }
        pendingTapTurn = nil
        backgroundComposeTask?.cancel(); backgroundComposeTask = nil
        pager.cancelActiveAnimation()
        if pager.panGesture.view === view { view.removeGestureRecognizer(pager.panGesture) }
        pager.willMove(toParent: nil); pager.view.removeFromSuperview(); pager.removeFromParent()
        self.pager = nil; pages = [:]; composedCache = []; cachedSurfaceSignature = nil; cachedBackdrop = nil; paperSize = .zero
        interaction.curlTurnHandler = nil; interaction.curlSelectionHandler = nil
    }

    private func layoutSurfaces() {
        pager?.view.frame = view.bounds
        interaction.frame = curl
            ? CGRect(origin: CGPoint(x: paperInsets.left, y: paperInsets.top), size: input.size)
            : view.bounds
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !turning else { return }
        layoutSurfaces()
        if curl, paperSize != view.bounds.size { rebuildSheets() }
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        pendingTapTurn = nil
        backgroundComposeTask?.cancel(); backgroundComposeTask = nil
        pager?.cancelActiveAnimation()
        if turning { finishTurn(completed: false, forward: true) }
    }

    private func rebuildSheets() {
        guard let pager, !turning, view.bounds.width > 0, view.bounds.height > 0 else { return }
        paperSize = view.bounds.size
        let scale = view.window?.screen.scale ?? UIScreen.main.scale
        let signature = SurfaceSignature(
            size: view.bounds.size,
            insets: paperInsets,
            contentSize: input.size,
            color: paperColor,
            backgroundID: paperBackground.map(ObjectIdentifier.init),
            scale: scale
        )
        if signature != cachedSurfaceSignature {
            backgroundComposeTask?.cancel(); backgroundComposeTask = nil
            cachedSurfaceSignature = signature
            cachedBackdrop = nil
            composedCache = []
        }

        let backdrop = paperBackdrop(scale: scale)
        let ribbonColor = view.tintColor ?? UIColor(NoveliaStyle.brandGreen)
        let pendingTargetSlot: Int? = pendingTapTurn.map { $0.forward ? 1 : -1 }
        // 复用相邻页与 +2 预热页已合成的纸面及 GPU 纹理；正常/快速翻页时前/当前/后三页均直接命中缓存，
        // 未命中的邻页与 +2 页交由后台线程离屏合成并在完成后推送至 Metal 预上传，不阻塞主线程起播。
        var result: [Int: UIImage] = [:]
        var nextCache: [ComposedSheetEntry] = []
        var missingBackgroundSlots: [(slot: Int, image: CGImage, highlights: [EPUBPagerView.PageHighlight], bookmarked: Bool)] = []
        nextCache.reserveCapacity(4)
        for (slot, image, highlights, bookmarked) in [
            (-1, input.previous, input.previousHighlights, input.previousBookmarked),
            (0, input.current, input.currentHighlights, input.currentBookmarked),
            (1, input.next, input.nextHighlights, input.nextBookmarked),
            (2, input.nextAhead, input.nextAheadHighlights, input.nextAheadBookmarked),
        ] {
            guard let image else { continue }
            if let existing = composedCache.first(where: { CFEqual($0.source, image) && $0.highlights == highlights && $0.bookmarked == bookmarked }) {
                result[slot] = existing.composed
                nextCache.append(existing)
            } else if slot == 0 || slot == pendingTargetSlot {
                // 当前页（或即将立刻起播的冷连点目标页）同步合成，保证零白屏与立即可翻。
                let composed = Self.composeSheet(image, highlights: highlights, bookmarked: bookmarked, ribbonColor: ribbonColor,
                                                 backdrop: backdrop, viewSize: view.bounds.size, insets: paperInsets,
                                                 contentSize: input.size, scale: scale)
                result[slot] = composed
                nextCache.append(ComposedSheetEntry(source: image, highlights: highlights, bookmarked: bookmarked, composed: composed))
            } else {
                missingBackgroundSlots.append((slot, image, highlights, bookmarked))
            }
        }
        composedCache = nextCache
        pages = result
        pager.backPaperColor = paperColor
        pager.isDarkMode = traitCollection.userInterfaceStyle == .dark
        pager.setImages(previous: result[-1], current: result[0], next: result[1], lookahead: result[2])

        backgroundComposeTask?.cancel()
        backgroundComposeTask = nil
        guard !missingBackgroundSlots.isEmpty else { return }
        let viewSize = view.bounds.size
        let insets = paperInsets
        let contentSize = input.size
        // 优先合成紧邻下一页（slot 1），再合成 +2 预热页（slot 2）与上一页（slot -1）。
        let orderedMissing = missingBackgroundSlots.sorted { lhs, rhs in
            let rank: (Int) -> Int = { $0 == 1 ? 0 : ($0 == 2 ? 1 : 2) }
            return rank(lhs.slot) < rank(rhs.slot)
        }
        backgroundComposeTask = Task.detached(priority: .userInitiated) { [weak self] in
            for item in orderedMissing {
                if Task.isCancelled { return }
                let composed = EPUBPagerContainer.composeSheet(
                    item.image, highlights: item.highlights, bookmarked: item.bookmarked, ribbonColor: ribbonColor,
                    backdrop: backdrop, viewSize: viewSize, insets: insets, contentSize: contentSize, scale: scale
                )
                if Task.isCancelled { return }
                await MainActor.run { [weak self] in
                    guard let self, self.cachedSurfaceSignature == signature, let pager = self.pager else { return }
                    let entry = ComposedSheetEntry(source: item.image, highlights: item.highlights, bookmarked: item.bookmarked, composed: composed)
                    if !self.composedCache.contains(where: { CFEqual($0.source, item.image) && $0.highlights == item.highlights && $0.bookmarked == item.bookmarked }) {
                        self.composedCache.append(entry)
                        if self.composedCache.count > 6 { self.composedCache.removeFirst() }
                    }
                    // 仅当该页位图、标注高亮与书签状态均仍对应当前槽位时更新页面表并触发 Metal 异步纹理预热。
                    let slotMatches: Bool
                    switch item.slot {
                    case -1:
                        slotMatches = EPUBPagerUIView.sameImage(self.input.previous, item.image)
                            && self.input.previousHighlights == item.highlights
                            && self.input.previousBookmarked == item.bookmarked
                    case 1:
                        slotMatches = EPUBPagerUIView.sameImage(self.input.next, item.image)
                            && self.input.nextHighlights == item.highlights
                            && self.input.nextBookmarked == item.bookmarked
                    case 2:
                        slotMatches = EPUBPagerUIView.sameImage(self.input.nextAhead, item.image)
                            && self.input.nextAheadHighlights == item.highlights
                            && self.input.nextAheadBookmarked == item.bookmarked
                    default: slotMatches = false
                    }
                    if slotMatches {
                        self.pages[item.slot] = composed
                        if !self.turning {
                            pager.setImages(previous: self.pages[-1], current: self.pages[0],
                                            next: self.pages[1], lookahead: self.pages[2])
                        } else if item.slot == 2 {
                            pager.prewarmLookahead(composed)
                        }
                    }
                }
            }
        }
    }

    private func paperBackdrop(scale: CGFloat) -> UIImage {
        if let cachedBackdrop { return cachedBackdrop }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let backdrop = UIGraphicsImageRenderer(size: view.bounds.size, format: format).image { context in
            paperColor.setFill(); context.fill(view.bounds)
            if let background = paperBackground {
                let bgScale = max(view.bounds.width / background.size.width, view.bounds.height / background.size.height)
                let size = CGSize(width: background.size.width * bgScale, height: background.size.height * bgScale)
                background.draw(in: CGRect(x: (view.bounds.width - size.width) / 2, y: (view.bounds.height - size.height) / 2, width: size.width, height: size.height))
            }
        }
        cachedBackdrop = backdrop
        return backdrop
    }

    private nonisolated static func composeSheet(
        _ image: CGImage,
        highlights: [EPUBPagerView.PageHighlight],
        bookmarked: Bool,
        ribbonColor: UIColor,
        backdrop: UIImage,
        viewSize: CGSize,
        insets: UIEdgeInsets,
        contentSize: CGSize,
        scale: CGFloat
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: viewSize, format: format).image { context in
            backdrop.draw(at: .zero)
            // 延展位图最外侧的背景像素，避免书籍彩色扉页或自定义背景在安全区出现异色带。
            let x = insets.left, y = insets.top
            let w = contentSize.width, h = contentSize.height
            let right = max(0, viewSize.width - x - w), bottom = max(0, viewSize.height - y - h)
            let iw = CGFloat(image.width), ih = CGFloat(image.height)
            func edge(_ source: CGRect, _ target: CGRect) {
                guard target.width > 0, target.height > 0, let crop = image.cropping(to: source) else { return }
                UIImage(cgImage: crop).draw(in: target)
            }
            edge(CGRect(x: 0, y: 0, width: iw, height: 1), CGRect(x: x, y: 0, width: w, height: y))
            edge(CGRect(x: 0, y: ih - 1, width: iw, height: 1), CGRect(x: x, y: y + h, width: w, height: bottom))
            edge(CGRect(x: 0, y: 0, width: 1, height: ih), CGRect(x: 0, y: y, width: x, height: h))
            edge(CGRect(x: iw - 1, y: 0, width: 1, height: ih), CGRect(x: x + w, y: y, width: right, height: h))
            for (sx, dx, dw) in [(CGFloat(0), CGFloat(0), x), (iw - 1, x + w, right)] {
                edge(CGRect(x: sx, y: 0, width: 1, height: 1), CGRect(x: dx, y: 0, width: dw, height: y))
                edge(CGRect(x: sx, y: ih - 1, width: 1, height: 1), CGRect(x: dx, y: y + h, width: dw, height: bottom))
            }
            UIImage(cgImage: image).draw(in: CGRect(x: x, y: y, width: w, height: h))
            // 标注画在纸面快照里，仿真卷页时随页面一起卷动；静止时由 SwiftUI 覆盖层绘制。
            for highlight in highlights {
                let rect = highlight.rect.offsetBy(dx: x, dy: y)
                let path = UIBezierPath(cgPath: highlight.style.annotationPath(in: rect, vertical: highlight.vertical))
                if highlight.style == .highlight {
                    highlight.color.withAlphaComponent(0.35).setFill()
                    path.fill()
                } else {
                    highlight.color.setStroke()
                    path.lineWidth = 1.6
                    path.stroke()
                }
            }
            // 书签丝带直接画进纸面快照，随 3D 卷页一起翻入/翻出，消除落页提交延迟。
            if bookmarked {
                ReaderBookmarkRibbonMetrics.draw(in: context.cgContext, containerWidth: viewSize.width, topY: y, color: ribbonColor)
            }
        }
    }
    private func beginTurn() {
        guard !turning else { return }
        turning = true
        interaction.clearSelection()
        interaction.setCurlAnimating(true)
    }
    private func finishTurn(completed: Bool, forward: Bool) {
        guard turning else { return }
        turning = false
        interaction.setCurlAnimating(false)
        if completed {
            if interaction.canTurnProvider?(forward) == true {
                staleCurrent = input.current; awaitingCommit = true
            }
            interaction.commitHandler?(forward)
        } else {
            // 取消拖动时三页内容并未改变，pager 已恢复 restingImage，无需重绘或重传纹理。
            pendingTapTurn = nil
        }
        if let deferred {
            self.deferred = nil
            update(images: deferred.0, curl: deferred.1, isRightToLeft: deferred.2, insets: deferred.3, color: deferred.4, background: deferred.5)
        }
    }
    private func turn(forward: Bool, touchYRatio: CGFloat = 0.80) {
        if turning || awaitingCommit {
            // 非交互式翻页动画期间连点：保留最多 1 次后续翻页意图，并平滑加速当前收尾动画。
            if let pager, !pager.isInteractiveDragging {
                pendingTapTurn = (forward, touchYRatio)
                pager.accelerateAnimationIfNeeded(remainingCap: 0.11)
            }
            return
        }
        guard let pager else {
            interaction.blockedTurnHandler?(forward)
            return
        }
        let targetSlot = forward ? 1 : -1
        if pages[targetSlot] == nil,
           let rawImage = forward ? input.next : input.previous,
           view.bounds.width > 0, view.bounds.height > 0 {
            // 若后台合成尚未完成但用户已提前点按，原地兜底同步合成目标页，避免误判为无法翻页。
            let highlights = forward ? input.nextHighlights : input.previousHighlights
            let bookmarked = forward ? input.nextBookmarked : input.previousBookmarked
            let ribbonColor = view.tintColor ?? UIColor(NoveliaStyle.brandGreen)
            let scale = view.window?.screen.scale ?? UIScreen.main.scale
            let backdrop = paperBackdrop(scale: scale)
            let composed = Self.composeSheet(rawImage, highlights: highlights, bookmarked: bookmarked, ribbonColor: ribbonColor,
                                             backdrop: backdrop, viewSize: view.bounds.size, insets: paperInsets,
                                             contentSize: input.size, scale: scale)
            pages[targetSlot] = composed
            composedCache.append(ComposedSheetEntry(source: rawImage, highlights: highlights, bookmarked: bookmarked, composed: composed))
            pager.setImages(previous: pages[-1], current: pages[0], next: pages[1], lookahead: pages[2])
        }
        guard pager.turn(forward: forward, touchYRatio: touchYRatio) else {
            interaction.blockedTurnHandler?(forward)
            return
        }
    }
}
