import SwiftUI
import UIKit

// MARK: - Lightweight Flat Cell ViewModels (Zero Deep Copying / Zero Nested Episode Hashing)

struct TVPosterCellModel: Hashable, Sendable {
    let id: String
    let title: String
    let year: String?
    let rating: Double?
    let isMatched: Bool
    let cornerBadge: String?
    let posterURL: URL?
    let isUnwatched: Bool
    let progressFraction: Double?

    init(item: LocalMediaItem, isUnwatched: Bool, progressFraction: Double?) {
        self.id = item.id
        self.title = item.title
        self.year = item.year
        self.rating = item.rating
        self.isMatched = item.isMatched
        self.cornerBadge = item.posterCornerBadge
        self.posterURL = item.posterURL
        self.isUnwatched = isUnwatched
        self.progressFraction = progressFraction
    }
}

struct TVContinueCellModel: Hashable, Sendable {
    let id: String
    let itemID: String
    let episodeID: String
    let title: String
    let subtitle: String
    let remainingMinutes: Int?
    let progressFraction: Double?
    let previewURL: URL?
    let localStillFileName: String?

    init(card: LocalContinueWatchingCard) {
        self.id = card.id
        self.itemID = card.item.id
        self.episodeID = card.episode.id
        self.title = card.item.title
        self.subtitle = card.subtitleText
        self.remainingMinutes = card.watchState?.remainingMinutes
        self.progressFraction = card.watchState?.progressFraction
        self.previewURL = card.previewImageURL
        self.localStillFileName = card.episode.localStillFileName
    }
}

struct TVEpisodeCellModel: Hashable, Sendable {
    let id: String
    let episodeNumber: Int
    let caption: String
    let runtimeMinutes: Int?
    let isWatched: Bool
    let progressFraction: Double?
    let stillURL: URL?
    let localStillFileName: String?
    let fileKey: String

    var sizeLabel: String? = nil

    var isUnwatched: Bool {
        !isWatched && (progressFraction ?? 0) <= 0.01
    }

    init(
        episode: LocalEpisodeItem,
        watchState: LocalWatchState?,
        captionOverride: String? = nil,
        sizeLabel: String? = nil
    ) {
        self.id = episode.id
        self.episodeNumber = episode.episodeNumber
        self.caption = captionOverride ?? episode.cardCaption
        self.runtimeMinutes = episode.runtimeMinutes
        self.isWatched = watchState?.isWatched == true
        self.progressFraction = watchState?.isInProgress == true ? watchState?.progressFraction : nil
        self.stillURL = episode.stillURL
        self.localStillFileName = episode.localStillFileName
        self.fileKey = episode.file.fileKey
        self.sizeLabel = sizeLabel
    }
}

struct TVCastCellModel: Hashable, Sendable {
    let id: String
    let name: String
    let role: String
    let profileURL: URL?

    init(member: LocalCastMember) {
        self.id = member.id
        self.name = member.name
        self.role = member.formattedRoleDisplay
        self.profileURL = member.profileURL
    }
}

enum TVHomeShelfModel: Hashable, Sendable {
    case continueWatching(title: String, cards: [TVContinueCellModel])
    case posters(id: String, title: String, count: Int, items: [TVPosterCellModel])

    var id: String {
        switch self {
        case .continueWatching: return "shelf:continue"
        case .posters(let id, _, _, _): return "shelf:\(id)"
        }
    }

    var rowHeight: CGFloat {
        switch self {
        case .continueWatching: return TVNativeMetrics.continueShelfHeight
        case .posters: return TVNativeMetrics.posterShelfHeight
        }
    }
}

// MARK: - Exact Apple TV Safe-Area Layout Metrics (1920x1080 w/ 80pt tvOS Safe Area -> 1640pt Usable Width)

enum TVNativeMetrics {
    static let pageInset: CGFloat = 60
    /// 全屏横向铺满容器（1920pt）时单侧内容对齐留白 = tvOS 80pt 安全区 + 60pt 页边距 = 140pt。
    static let fullBleedHorizontalInset: CGFloat = 140
    /// 聚焦放大留白（用于网格与兜底场景）。
    static let focusPadX: CGFloat = 19
    static let focusPadY: CGFloat = 18
    /// 详情页单集与演职员横向条上下聚焦留白。
    static let stripFocusPadX: CGFloat = 24
    static let stripFocusPadY: CGFloat = 26

    static func horizontalSideInset(forContainerWidth width: CGFloat) -> CGFloat {
        width >= 1860 ? fullBleedHorizontalInset : pageInset
    }

    // 在 Apple TV 安全区内（1760 - 120 = 1640pt）：
    // 7 × 214 + 6 × 23.5 ≈ 1640pt（恰好 7 张完整竖版海报，零半张裁切；搭配客厅大屏易读 23pt 标题 + 19pt 年份评分）
    static let posterSize = CGSize(width: 214, height: 386)
    static let posterArtHeight: CGFloat = 321
    static let posterGapX: CGFloat = 23
    /// 行距 28pt 严格大于底部聚焦留白 24pt，既保证底行聚焦放大 1.06× 后片名与评分完全不截断，又保证第 3 行 0 像素探头。
    static let posterGapY: CGFloat = 28
    static let gridTopPad: CGFloat = 18
    static let gridBottomPad: CGFloat = 24
    static let twoRowGridViewportHeight: CGFloat = gridTopPad + posterSize.height * 2 + posterGapY + gridBottomPad
    static let postersPerRow: Int = 7

    // 4 × 392 + 3 × 24 = 1640pt（恰好 4 张完整 16:9 正在观看宽卡）
    static let continueSize = CGSize(width: 392, height: 292)
    static let continueArtHeight: CGFloat = 220
    static let continueGapX: CGFloat = 24
    static let continuePerRow: Int = 4

    // 4 × 389 + 3 × 28 = 1640pt（详情页恰好 4 张完整 16:9 单集剧照）
    static let episodeSize = CGSize(width: 389, height: 288)
    static let episodeArtHeight: CGFloat = 219
    static let episodeGapX: CGFloat = 28
    static let episodesPerRow: Int = 4

    // 8 × 180 + 7 × 28 = 1636pt（详情页恰好 8 个完整纯正圆演职员头像，绝不切半第 9 个）
    static let castSize = CGSize(width: 180, height: 208)
    static let castAvatarDiameter: CGFloat = 136
    static let castGapX: CGFloat = 28
    static let castPerRow: Int = 8

    static let shelfHeaderHeight: CGFloat = 42
    /// 446 × 2 = 892pt：首页纵向同屏严丝合缝展示完整 2 行货架，上下边缘零截半与孤立标题探头。
    static let posterShelfHeight: CGFloat = shelfHeaderHeight + posterSize.height + focusPadY * 2
    static let continueShelfHeight: CGFloat = shelfHeaderHeight + continueSize.height + focusPadY * 2

    static let accentColor = UIColor(red: 0.961, green: 0.722, blue: 0.341, alpha: 1)
    static let unwatchedAmber = UIColor(red: 0.96, green: 0.60, blue: 0.14, alpha: 1)
    static let bgColor = UIColor(red: 0.032, green: 0.034, blue: 0.039, alpha: 1)

    /// 按当前真实视口宽度精确计算整卡列间距，保证左右边缘 0 像素误差、绝不露半张卡片。
    static func exactSpacing(usableWidth: CGFloat, itemWidth: CGFloat, count: Int, fallback: CGFloat) -> CGFloat {
        guard count > 1, usableWidth > itemWidth * CGFloat(count) else { return fallback }
        return floor((usableWidth - itemWidth * CGFloat(count)) / CGFloat(count - 1))
    }
}

// MARK: - Snapping Layouts (Eliminate Half-Sliced Cards on Left/Right/Top/Bottom)

/// 横向货架整卡吸附布局：无论快速滑屏还是焦点移动，起止边缘始终对齐完整卡片，配合 clipsToBounds 杜绝半张卡片外溢。
final class TVSnappingHorizontalLayout: UICollectionViewFlowLayout {
    var visibleCount: Int = 7
    var focusedItemIndex: Int?

    override init() {
        super.init()
        scrollDirection = .horizontal
        // 严禁横向单行货架在 NavigationStack 初次 1080p 过渡布局时纵向折行成多行（曾导致演职员 8 人折成 2×4 被裁成只剩 2 人）
        minimumInteritemSpacing = 10_000
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        scrollDirection = .horizontal
        minimumInteritemSpacing = 10_000
    }

    override func prepare() {
        scrollDirection = .horizontal
        minimumInteritemSpacing = 10_000
        super.prepare()
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        guard let cv = collectionView else { return super.shouldInvalidateLayout(forBoundsChange: newBounds) }
        return newBounds.size != cv.bounds.size
    }

    private var pitch: CGFloat {
        itemSize.width + minimumLineSpacing
    }

    override func targetContentOffset(forProposedContentOffset proposedContentOffset: CGPoint) -> CGPoint {
        snappedOffset(for: proposedContentOffset)
    }

    override func targetContentOffset(
        forProposedContentOffset proposedContentOffset: CGPoint,
        withScrollingVelocity velocity: CGPoint
    ) -> CGPoint {
        snappedOffset(for: proposedContentOffset)
    }

    private func snappedOffset(for proposed: CGPoint) -> CGPoint {
        guard let cv = collectionView else { return proposed }
        let total = cv.numberOfItems(inSection: 0)
        let maxLeading = max(0, total - visibleCount)
        guard maxLeading > 0, pitch > 0 else {
            return CGPoint(x: -cv.contentInset.left, y: proposed.y)
        }

        let currentLeading = max(0, min(maxLeading, Int(round((cv.contentOffset.x + cv.contentInset.left) / pitch))))
        var targetLeading: Int
        if let focused = focusedItemIndex {
            // 若新落焦卡片已在当前整卡视口 [currentLeading ..< currentLeading + visibleCount] 内，则保持静止零晃动
            if focused >= currentLeading && focused < currentLeading + visibleCount {
                targetLeading = currentLeading
            } else if focused < currentLeading {
                targetLeading = focused
            } else {
                targetLeading = focused - visibleCount + 1
            }
        } else {
            let raw = proposed.x + cv.contentInset.left
            targetLeading = Int(round(raw / pitch))
        }
        targetLeading = max(0, min(maxLeading, targetLeading))
        return CGPoint(x: CGFloat(targetLeading) * pitch - cv.contentInset.left, y: proposed.y)
    }
}

/// 纵向 7 列海报网格整行吸附布局：同屏严丝合缝呈现 2 行完整海报，绝不出现顶部导航栏下方挂半张海报的问题。
final class TVSnappingVerticalGridLayout: UICollectionViewFlowLayout {
    var columns: Int = TVNativeMetrics.postersPerRow
    var visibleRows: Int = 2
    var focusedItemIndex: Int?

    private var rowPitch: CGFloat {
        itemSize.height + minimumLineSpacing
    }

    override func targetContentOffset(forProposedContentOffset proposedContentOffset: CGPoint) -> CGPoint {
        snappedOffset(for: proposedContentOffset)
    }

    override func targetContentOffset(
        forProposedContentOffset proposedContentOffset: CGPoint,
        withScrollingVelocity velocity: CGPoint
    ) -> CGPoint {
        snappedOffset(for: proposedContentOffset)
    }

    private func snappedOffset(for proposed: CGPoint) -> CGPoint {
        guard let cv = collectionView else { return proposed }
        let totalItems = cv.numberOfItems(inSection: 0)
        let totalRows = (totalItems + columns - 1) / max(1, columns)
        let maxTopRow = max(0, totalRows - visibleRows)
        guard maxTopRow > 0, rowPitch > 0 else {
            return CGPoint(x: proposed.x, y: -cv.contentInset.top)
        }

        let currentTopRow = max(0, min(maxTopRow, Int(round((cv.contentOffset.y + cv.contentInset.top) / rowPitch))))
        var targetTopRow: Int
        if let focusedItem = focusedItemIndex {
            let focusedRow = focusedItem / max(1, columns)
            if focusedRow >= currentTopRow && focusedRow < currentTopRow + visibleRows {
                targetTopRow = currentTopRow
            } else if focusedRow < currentTopRow {
                targetTopRow = focusedRow
            } else {
                targetTopRow = focusedRow - visibleRows + 1
            }
        } else {
            let raw = proposed.y + cv.contentInset.top
            targetTopRow = Int(round(raw / rowPitch))
        }
        targetTopRow = max(0, min(maxTopRow, targetTopRow))
        var targetY = CGFloat(targetTopRow) * rowPitch - cv.contentInset.top
        // 安全兜底：确保当前落焦行即使 1.06× 聚焦放大，底部文字与评分也绝不超出视口被裁切
        if let focusedItem = focusedItemIndex {
            let focusedRow = focusedItem / max(1, columns)
            let focusedScaledBottom = CGFloat(focusedRow) * rowPitch + itemSize.height + TVNativeMetrics.gridBottomPad
            if focusedScaledBottom - targetY > cv.bounds.height {
                targetY = focusedScaledBottom - cv.bounds.height
            }
        }
        return CGPoint(x: proposed.x, y: targetY)
    }
}

/// 首页多货架纵向整行吸附布局：焦点上下切换货架时始终把整排货架标题对齐至视口顶部，上下边缘绝不出现截半海报。
final class TVSnappingShelfListLayout: UICollectionViewFlowLayout {
    var rowHeights: [CGFloat] = []
    var focusedRowIndex: Int?

    override func targetContentOffset(forProposedContentOffset proposedContentOffset: CGPoint) -> CGPoint {
        snappedOffset(for: proposedContentOffset)
    }

    override func targetContentOffset(
        forProposedContentOffset proposedContentOffset: CGPoint,
        withScrollingVelocity velocity: CGPoint
    ) -> CGPoint {
        snappedOffset(for: proposedContentOffset)
    }

    private func rowMinYs() -> [CGFloat] {
        var ys: [CGFloat] = []
        var cursor: CGFloat = sectionInset.top
        for h in rowHeights {
            ys.append(cursor)
            cursor += h + minimumLineSpacing
        }
        return ys
    }

    private func snappedOffset(for proposed: CGPoint) -> CGPoint {
        guard let cv = collectionView, !rowHeights.isEmpty else { return proposed }
        let viewportH = cv.bounds.height
        let contentH = collectionViewContentSize.height
        let maxY = max(0, contentH - viewportH)
        guard maxY > 1 else { return CGPoint(x: 0, y: 0) }

        let mins = rowMinYs()
        let curY = cv.contentOffset.y

        if let focused = focusedRowIndex, focused >= 0, focused < rowHeights.count {
            let rowTop = mins[focused]
            let rowBottom = rowTop + rowHeights[focused]
            // 若目标货架已 100% 完整落于当前视口内，则稳住不动，避免无谓跳动
            if rowTop >= curY - 4 && rowBottom <= curY + viewportH + 4 {
                return CGPoint(x: 0, y: curY)
            }
            if rowTop < curY {
                return CGPoint(x: 0, y: max(0, min(maxY, rowTop)))
            } else {
                // 向下滚动时，找能完整容纳 target 货架且顶部贴齐整排货架起点的最小 topShelf
                var chosenY = min(maxY, rowTop)
                for idx in 0...focused {
                    let candidateTop = mins[idx]
                    if rowBottom - candidateTop <= viewportH + 4 {
                        chosenY = max(0, min(maxY, candidateTop))
                        break
                    }
                }
                return CGPoint(x: 0, y: chosenY)
            }
        }

        // 兜底：吸附至最接近的货架起点
        var bestY = mins[0]
        var bestDist = abs(proposed.y - bestY)
        for y in mins {
            let clamped = max(0, min(maxY, y))
            let dist = abs(proposed.y - clamped)
            if dist < bestDist {
                bestDist = dist
                bestY = clamped
            }
        }
        return CGPoint(x: 0, y: bestY)
    }
}

// MARK: - Top-Aligned Portrait Image View (Zero Forehead Cropping for Circular Cast Avatars)

private final class TopAlignedPortraitImageView: UIView {
    private let imageView = UIImageView()

    var image: UIImage? {
        get { imageView.image }
        set {
            imageView.image = newValue
            setNeedsLayout()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        addSubview(imageView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let img = imageView.image, img.size.width > 0, img.size.height > 0 else {
            imageView.frame = bounds
            return
        }
        let w = bounds.width
        let h = bounds.height
        let scale = max(w / img.size.width, h / img.size.height)
        let drawW = img.size.width * scale
        let drawH = img.size.height * scale
        imageView.frame = CGRect(x: (w - drawW) * 0.5, y: 0, width: drawW, height: drawH)
    }
}

// MARK: - Dimensional Infuse-Style Unwatched Amber Corner Ribbon

private final class UnwatchedRibbonView: UIView {
    private let shadowLayer = CAShapeLayer()
    private let gradientLayer = CAGradientLayer()
    private let triangleMask = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = false

        // 纯净柔和的 GPU 羽化阴影（仅投射于三角形边缘，彻底消除浅色海报上生硬黑灰描边与白色斜杠锯齿）
        shadowLayer.fillColor = UIColor(red: 0.96, green: 0.59, blue: 0.11, alpha: 1.0).cgColor
        shadowLayer.shadowColor = UIColor.black.cgColor
        shadowLayer.shadowOpacity = 0.26
        shadowLayer.shadowRadius = 4.0
        shadowLayer.shadowOffset = CGSize(width: -1.2, height: 1.4)
        layer.addSublayer(shadowLayer)

        // 干净丝滑的暖琥珀金斜向渐变折角
        gradientLayer.colors = [
            UIColor(red: 1.00, green: 0.76, blue: 0.24, alpha: 1.0).cgColor,
            UIColor(red: 0.96, green: 0.57, blue: 0.10, alpha: 1.0).cgColor,
            UIColor(red: 0.88, green: 0.46, blue: 0.05, alpha: 1.0).cgColor
        ]
        gradientLayer.locations = [0.0, 0.55, 1.0]
        gradientLayer.startPoint = CGPoint(x: 1.0, y: 0.0)
        gradientLayer.endPoint = CGPoint(x: 0.12, y: 0.88)
        gradientLayer.mask = triangleMask
        layer.addSublayer(gradientLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let h = bounds.height
        gradientLayer.frame = bounds
        shadowLayer.frame = bounds

        let tri = UIBezierPath()
        tri.move(to: CGPoint(x: 0, y: 0))
        tri.addLine(to: CGPoint(x: w, y: 0))
        tri.addLine(to: CGPoint(x: w, y: h))
        tri.close()
        triangleMask.path = tri.cgPath
        shadowLayer.path = tri.cgPath
        shadowLayer.shadowPath = tri.cgPath
    }
}

// MARK: - Native 60fps GPU Marquee Label (Apple TV / Infuse Style Focus Auto-Scroll)

/// Apple TV 客厅大屏焦点自动滚动标题（纯 CoreAnimation GPU 驱动，未聚焦 0 开销，聚焦超长自动停顿 0.6s 后平滑循环滚屏 + 左右边缘羽化）。
final class TVMarqueeLabel: UIView {
    private let scrollContainer = UIView()
    private let primaryLabel = UILabel()
    private let secondaryLabel = UILabel()
    private let fadeMask = CAGradientLayer()

    private static let marqueeAnimKey = "atp.tv.marquee.scroll"
    private static let maskAnimKey = "atp.tv.marquee.mask"
    private let gap: CGFloat = 48
    private let pauseDuration: CFTimeInterval = 0.60
    private let scrollSpeed: CGFloat = 46

    private var lastAppliedBoundsSize: CGSize = .zero
    private var isCurrentlyScrolling = false

    var text: String? {
        get { primaryLabel.text }
        set {
            guard primaryLabel.text != newValue else { return }
            primaryLabel.text = newValue
            secondaryLabel.text = newValue
            refreshMarquee(forceRestart: true)
        }
    }

    var font: UIFont! {
        get { primaryLabel.font }
        set {
            guard primaryLabel.font != newValue else { return }
            primaryLabel.font = newValue
            secondaryLabel.font = newValue
            refreshMarquee(forceRestart: true)
        }
    }

    var textColor: UIColor! {
        get { primaryLabel.textColor }
        set {
            primaryLabel.textColor = newValue
            secondaryLabel.textColor = newValue
        }
    }

    var textAlignment: NSTextAlignment {
        get { primaryLabel.textAlignment }
        set {
            primaryLabel.textAlignment = newValue
            secondaryLabel.textAlignment = newValue
        }
    }

    /// 聚焦开关：仅聚焦且文字宽度超出可见宽度时启动 GPU 跑马灯。
    var isMarqueeActive: Bool = false {
        didSet {
            guard oldValue != isMarqueeActive else { return }
            refreshMarquee(forceRestart: true)
        }
    }

    /// 供单元测试检查是否已启动跑马灯动画。
    var isMarqueeAnimating: Bool {
        scrollContainer.layer.animation(forKey: Self.marqueeAnimKey) != nil
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isUserInteractionEnabled = false
        backgroundColor = .clear

        primaryLabel.numberOfLines = 1
        primaryLabel.lineBreakMode = .byTruncatingTail
        secondaryLabel.numberOfLines = 1
        secondaryLabel.lineBreakMode = .byClipping
        secondaryLabel.isHidden = true

        scrollContainer.backgroundColor = .clear
        scrollContainer.addSubview(primaryLabel)
        scrollContainer.addSubview(secondaryLabel)
        addSubview(scrollContainer)

        fadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        fadeMask.endPoint = CGPoint(x: 1, y: 0.5)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastAppliedBoundsSize else { return }
        lastAppliedBoundsSize = bounds.size
        refreshMarquee(forceRestart: true)
    }

    func resetForReuse() {
        isMarqueeActive = false
        stopScrolling()
    }

    private func refreshMarquee(forceRestart: Bool) {
        let w = bounds.width
        let h = bounds.height
        guard w > 1, h > 1 else { return }

        guard isMarqueeActive, !UIAccessibility.isReduceMotionEnabled,
              let currentText = primaryLabel.text, !currentText.isEmpty else {
            stopScrolling()
            return
        }

        let measured = ceil(primaryLabel.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: h)).width)
        guard measured > w + 1.5 else {
            stopScrolling()
            return
        }

        if isCurrentlyScrolling && !forceRestart { return }
        startScrolling(textWidth: measured, viewWidth: w, viewHeight: h)
    }

    private func stopScrolling() {
        isCurrentlyScrolling = false
        scrollContainer.layer.removeAnimation(forKey: Self.marqueeAnimKey)
        fadeMask.removeAnimation(forKey: Self.maskAnimKey)
        scrollContainer.layer.transform = CATransform3DIdentity
        layer.mask = nil

        scrollContainer.frame = bounds
        primaryLabel.lineBreakMode = .byTruncatingTail
        primaryLabel.frame = bounds
        secondaryLabel.isHidden = true
    }

    private func startScrolling(textWidth: CGFloat, viewWidth: CGFloat, viewHeight: CGFloat) {
        isCurrentlyScrolling = true
        scrollContainer.layer.removeAnimation(forKey: Self.marqueeAnimKey)
        fadeMask.removeAnimation(forKey: Self.maskAnimKey)
        scrollContainer.layer.transform = CATransform3DIdentity

        let distance = textWidth + gap
        scrollContainer.frame = CGRect(x: 0, y: 0, width: distance + textWidth, height: viewHeight)
        primaryLabel.lineBreakMode = .byClipping
        primaryLabel.frame = CGRect(x: 0, y: 0, width: textWidth, height: viewHeight)
        secondaryLabel.frame = CGRect(x: distance, y: 0, width: textWidth, height: viewHeight)
        secondaryLabel.isHidden = false

        let scrollDuration = CFTimeInterval(distance / scrollSpeed)
        let totalDuration = pauseDuration + scrollDuration
        let pauseFrac = pauseDuration / totalDuration
        let fadeInEnd = min(0.95, pauseFrac + min(0.05, 0.25 / totalDuration))

        let scrollAnim = CAKeyframeAnimation(keyPath: "transform.translation.x")
        scrollAnim.values = [0, 0, -distance]
        scrollAnim.keyTimes = [0, NSNumber(value: pauseFrac), 1]
        scrollAnim.timingFunctions = [
            CAMediaTimingFunction(name: .linear),
            CAMediaTimingFunction(name: .linear)
        ]
        scrollAnim.duration = totalDuration
        scrollAnim.repeatCount = .infinity
        scrollAnim.isRemovedOnCompletion = false
        scrollContainer.layer.add(scrollAnim, forKey: Self.marqueeAnimKey)

        // 停顿阶段左侧保持 100% 锐利可读，开始滚动后两侧柔和羽化溶解（1:1 原生 Apple TV 观感）
        let opaque = UIColor.black.cgColor
        let clear = UIColor.clear.cgColor
        let restColors = [opaque, opaque, opaque, clear]
        let scrollColors = [clear, opaque, opaque, clear]
        let leftStop = min(0.08, 14.0 / max(1, viewWidth))
        let rightStop = max(0.84, 1.0 - 18.0 / max(1, viewWidth))

        fadeMask.frame = bounds
        fadeMask.locations = [0, NSNumber(value: leftStop), NSNumber(value: rightStop), 1]
        fadeMask.colors = restColors
        layer.mask = fadeMask

        let maskAnim = CAKeyframeAnimation(keyPath: "colors")
        maskAnim.values = [restColors, restColors, scrollColors, scrollColors, restColors]
        maskAnim.keyTimes = [0, NSNumber(value: pauseFrac), NSNumber(value: fadeInEnd), 0.97, 1]
        maskAnim.duration = totalDuration
        maskAnim.repeatCount = .infinity
        maskAnim.isRemovedOnCompletion = false
        fadeMask.add(maskAnim, forKey: Self.maskAnimKey)
    }
}

/// 供 SwiftUI 卡片复用的焦点自动滚动单行标题（直接桥接同一原生 GPU `TVMarqueeLabel`）。
struct TVMarqueeText: UIViewRepresentable {
    let text: String
    let fontSize: CGFloat
    let weight: UIFont.Weight
    let color: UIColor
    let isActive: Bool
    var alignment: NSTextAlignment = .left

    func makeUIView(context: Context) -> TVMarqueeLabel {
        let label = TVMarqueeLabel()
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func updateUIView(_ uiView: TVMarqueeLabel, context: Context) {
        uiView.text = text
        uiView.font = .systemFont(ofSize: fontSize, weight: weight)
        uiView.textColor = color
        uiView.textAlignment = alignment
        uiView.isMarqueeActive = isActive
    }
}

// MARK: - Native Poster Cell (Hardware ShadowPath, Continuous Squircle, Sync Cache Hit)

private final class TVPosterCollectionCell: UICollectionViewCell {
    static let reuseID = "TVPosterCollectionCell"

    private let shadowView = UIView()
    private let posterContainer = UIView()
    private let imageView = UIImageView()
    private let fallbackContainer = UIView()
    private let fallbackIcon = UIImageView()
    private let fallbackTitleLabel = UILabel()
    private let fallbackYearLabel = UILabel()
    private let badgeContainer = UIView()
    private let badgeLabel = UILabel()
    private let unwatchedRibbon = UnwatchedRibbonView()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private let titleLabel = TVMarqueeLabel()
    private let metaLabel = UILabel()

    private var imageTask: Task<Void, Never>?
    private var currentURLKey: String = ""
    private var currentProgress: Double = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupHierarchy()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageTask?.cancel()
        imageTask = nil
        currentURLKey = ""
        imageView.image = nil
        fallbackContainer.isHidden = false
        titleLabel.resetForReuse()
        applyFocusVisual(false)
    }

    private func setupHierarchy() {
        clipsToBounds = false
        contentView.clipsToBounds = false
        let artFrame = CGRect(x: 0, y: 0, width: TVNativeMetrics.posterSize.width, height: TVNativeMetrics.posterArtHeight)
        let shadowRect = artFrame.insetBy(dx: 7, dy: 5)

        shadowView.frame = artFrame
        shadowView.backgroundColor = .clear
        shadowView.layer.shadowColor = UIColor.black.cgColor
        shadowView.layer.shadowRadius = 8.5
        shadowView.layer.shadowOffset = CGSize(width: 0, height: 10)
        shadowView.layer.shadowPath = UIBezierPath(roundedRect: shadowRect, cornerRadius: 13).cgPath
        shadowView.layer.shadowOpacity = 0
        contentView.addSubview(shadowView)

        posterContainer.frame = artFrame
        posterContainer.backgroundColor = UIColor(red: 0.085, green: 0.088, blue: 0.10, alpha: 1)
        posterContainer.clipsToBounds = true
        posterContainer.layer.cornerRadius = 16
        posterContainer.layer.cornerCurve = .continuous
        posterContainer.layer.borderWidth = 0.8
        posterContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.10).cgColor
        contentView.addSubview(posterContainer)

        fallbackContainer.frame = artFrame
        fallbackContainer.backgroundColor = UIColor(red: 0.095, green: 0.098, blue: 0.112, alpha: 1)
        posterContainer.addSubview(fallbackContainer)

        fallbackIcon.image = UIImage(systemName: "film", withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .light))
        fallbackIcon.tintColor = UIColor.white.withAlphaComponent(0.28)
        fallbackIcon.contentMode = .scaleAspectFit
        fallbackIcon.frame = CGRect(x: (artFrame.width - 40) / 2, y: 112, width: 40, height: 36)
        fallbackContainer.addSubview(fallbackIcon)

        fallbackTitleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        fallbackTitleLabel.textColor = UIColor.white.withAlphaComponent(0.82)
        fallbackTitleLabel.textAlignment = .center
        fallbackTitleLabel.numberOfLines = 3
        fallbackTitleLabel.frame = CGRect(x: 16, y: 158, width: artFrame.width - 32, height: 82)
        fallbackContainer.addSubview(fallbackTitleLabel)

        fallbackYearLabel.font = .monospacedDigitSystemFont(ofSize: 16, weight: .medium)
        fallbackYearLabel.textColor = UIColor.white.withAlphaComponent(0.45)
        fallbackYearLabel.textAlignment = .center
        fallbackYearLabel.frame = CGRect(x: 16, y: 244, width: artFrame.width - 32, height: 22)
        fallbackContainer.addSubview(fallbackYearLabel)

        imageView.frame = artFrame
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        posterContainer.addSubview(imageView)

        badgeContainer.backgroundColor = UIColor.black.withAlphaComponent(0.72)
        badgeContainer.layer.cornerRadius = 7
        badgeContainer.layer.cornerCurve = .continuous
        badgeContainer.layer.borderWidth = 0.6
        badgeContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        posterContainer.addSubview(badgeContainer)

        badgeLabel.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        badgeLabel.textColor = UIColor.white.withAlphaComponent(0.95)
        badgeContainer.addSubview(badgeLabel)

        unwatchedRibbon.frame = CGRect(x: artFrame.width - 42, y: 0, width: 42, height: 42)
        posterContainer.addSubview(unwatchedRibbon)

        let trackW = artFrame.width - 20
        progressTrack.frame = CGRect(x: 10, y: artFrame.height - 12, width: trackW, height: 4)
        progressTrack.backgroundColor = UIColor.white.withAlphaComponent(0.24)
        progressTrack.layer.cornerRadius = 2
        progressTrack.clipsToBounds = true
        posterContainer.addSubview(progressTrack)

        progressFill.frame = CGRect(x: 0, y: 0, width: 0, height: 4)
        progressFill.backgroundColor = TVNativeMetrics.accentColor
        progressFill.layer.cornerRadius = 2
        progressTrack.addSubview(progressFill)

        titleLabel.frame = CGRect(x: 0, y: artFrame.maxY + 8, width: artFrame.width, height: 30)
        titleLabel.font = .systemFont(ofSize: 23, weight: .semibold)
        titleLabel.textColor = UIColor(white: 0.92, alpha: 1)
        contentView.addSubview(titleLabel)

        metaLabel.frame = CGRect(x: 0, y: artFrame.maxY + 40, width: artFrame.width, height: 25)
        metaLabel.font = .monospacedDigitSystemFont(ofSize: 19, weight: .regular)
        metaLabel.textColor = UIColor(white: 0.70, alpha: 1)
        metaLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(metaLabel)
    }

    func configure(with model: TVPosterCellModel) {
        titleLabel.text = model.title
        fallbackTitleLabel.text = model.title
        fallbackYearLabel.text = model.year ?? ""

        // 构建年份 + 暖金星级富文本
        let metaAttr = NSMutableAttributedString()
        let baseFont = UIFont.monospacedDigitSystemFont(ofSize: 19, weight: .regular)
        let secColor = UIColor(white: 0.70, alpha: 1)
        if let year = model.year, !year.isEmpty {
            metaAttr.append(NSAttributedString(string: year, attributes: [.font: baseFont, .foregroundColor: secColor]))
        }
        if let rating = model.rating {
            if metaAttr.length > 0 {
                metaAttr.append(NSAttributedString(string: "  ", attributes: [.font: baseFont]))
            }
            metaAttr.append(NSAttributedString(string: "★ ", attributes: [
                .font: UIFont.systemFont(ofSize: 16, weight: .bold),
                .foregroundColor: TVNativeMetrics.accentColor
            ]))
            metaAttr.append(NSAttributedString(string: String(format: "%.1f", rating), attributes: [
                .font: baseFont,
                .foregroundColor: UIColor(white: 0.86, alpha: 1)
            ]))
        } else if !model.isMatched {
            if metaAttr.length > 0 {
                metaAttr.append(NSAttributedString(string: "  ", attributes: [.font: baseFont]))
            }
            metaAttr.append(NSAttributedString(string: "本地片源", attributes: [
                .font: baseFont,
                .foregroundColor: UIColor(white: 0.48, alpha: 1)
            ]))
        }
        metaLabel.attributedText = metaAttr

        if let badge = model.cornerBadge, !badge.isEmpty {
            badgeLabel.text = badge
            badgeLabel.sizeToFit()
            let bw = ceil(badgeLabel.bounds.width) + 18
            let bh = ceil(badgeLabel.bounds.height) + 8
            badgeContainer.frame = CGRect(x: 10, y: 10, width: bw, height: bh)
            badgeLabel.frame = CGRect(x: 9, y: 4, width: bw - 18, height: bh - 8)
            badgeContainer.isHidden = false
        } else {
            badgeContainer.isHidden = true
        }

        unwatchedRibbon.isHidden = !model.isUnwatched

        if let p = model.progressFraction, p > 0.01 {
            currentProgress = min(max(p, 0.03), 1.0)
            progressTrack.isHidden = false
            progressFill.frame = CGRect(x: 0, y: 0, width: progressTrack.bounds.width * currentProgress, height: 4)
        } else {
            currentProgress = 0
            progressTrack.isHidden = true
        }

        let urlKey = model.posterURL?.absoluteString ?? ""
        if currentURLKey == urlKey, imageView.image != nil {
            return
        }
        imageTask?.cancel()
        imageTask = nil
        currentURLKey = urlKey

        guard let url = model.posterURL else {
            imageView.image = nil
            fallbackContainer.isHidden = false
            return
        }

        // 内存缓存 O(1) 同步直出：0 异步 Task、0 闪烁
        if let cached = TVArtworkCache.shared.cachedImage(for: url, maxPixelSize: 440) {
            imageView.image = cached
            fallbackContainer.isHidden = true
            return
        }

        imageView.image = nil
        fallbackContainer.isHidden = false
        imageTask = Task { @MainActor [weak self] in
            let loaded = await TVArtworkCache.shared.loadImage(for: url, maxPixelSize: 440)
            guard let self, !Task.isCancelled, self.currentURLKey == urlKey, let loaded else { return }
            self.imageView.image = loaded
            self.fallbackContainer.isHidden = true
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        let focused = isFocused
        titleLabel.isMarqueeActive = focused
        coordinator.addCoordinatedAnimations({
            self.applyFocusVisual(focused)
        })
    }

    private func applyFocusVisual(_ focused: Bool) {
        transform = focused ? CGAffineTransform(scaleX: 1.055, y: 1.055) : .identity
        layer.zPosition = focused ? 10 : 0
        shadowView.layer.shadowOpacity = focused ? 0.62 : 0
        posterContainer.layer.borderWidth = focused ? 2.5 : 0.8
        posterContainer.layer.borderColor = UIColor.white.withAlphaComponent(focused ? 0.95 : 0.10).cgColor
        titleLabel.textColor = focused ? .white : UIColor(white: 0.90, alpha: 1)
    }
}

// MARK: - Native Continue Watching Wide Cell (16:9)

private final class TVContinueCollectionCell: UICollectionViewCell {
    static let reuseID = "TVContinueCollectionCell"

    private let shadowView = UIView()
    private let artContainer = UIView()
    private let imageView = UIImageView()
    private let scrimLayer = CAGradientLayer()
    private let remainPill = UIView()
    private let remainLabel = UILabel()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private let titleLabel = TVMarqueeLabel()
    private let subtitleLabel = TVMarqueeLabel()

    private var imageTask: Task<Void, Never>?
    private var currentKey: String = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupHierarchy()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageTask?.cancel()
        imageTask = nil
        currentKey = ""
        imageView.image = nil
        titleLabel.resetForReuse()
        subtitleLabel.resetForReuse()
        applyFocusVisual(false)
    }

    private func setupHierarchy() {
        clipsToBounds = false
        contentView.clipsToBounds = false
        let artFrame = CGRect(x: 0, y: 0, width: TVNativeMetrics.continueSize.width, height: TVNativeMetrics.continueArtHeight)
        let shadowRect = artFrame.insetBy(dx: 8, dy: 5)

        shadowView.frame = artFrame
        shadowView.backgroundColor = .clear
        shadowView.layer.shadowColor = UIColor.black.cgColor
        shadowView.layer.shadowRadius = 8.5
        shadowView.layer.shadowOffset = CGSize(width: 0, height: 10)
        shadowView.layer.shadowPath = UIBezierPath(roundedRect: shadowRect, cornerRadius: 13).cgPath
        shadowView.layer.shadowOpacity = 0
        contentView.addSubview(shadowView)

        artContainer.frame = artFrame
        artContainer.backgroundColor = UIColor(red: 0.09, green: 0.093, blue: 0.106, alpha: 1)
        artContainer.clipsToBounds = true
        artContainer.layer.cornerRadius = 16
        artContainer.layer.cornerCurve = .continuous
        artContainer.layer.borderWidth = 0.8
        artContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.10).cgColor
        contentView.addSubview(artContainer)

        imageView.frame = artFrame
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        artContainer.addSubview(imageView)

        scrimLayer.frame = artFrame
        scrimLayer.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.76).cgColor]
        scrimLayer.locations = [0.48, 1.0]
        artContainer.layer.addSublayer(scrimLayer)

        remainPill.backgroundColor = UIColor.black.withAlphaComponent(0.72)
        remainPill.layer.cornerRadius = 12
        remainPill.layer.cornerCurve = .continuous
        remainPill.layer.borderWidth = 0.6
        remainPill.layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
        artContainer.addSubview(remainPill)

        remainLabel.font = .monospacedDigitSystemFont(ofSize: 18, weight: .semibold)
        remainLabel.textColor = UIColor.white.withAlphaComponent(0.95)
        remainPill.addSubview(remainLabel)

        progressTrack.frame = CGRect(x: 12, y: artFrame.height - 12, width: artFrame.width - 24, height: 4)
        progressTrack.backgroundColor = UIColor.white.withAlphaComponent(0.24)
        progressTrack.layer.cornerRadius = 2
        progressTrack.clipsToBounds = true
        artContainer.addSubview(progressTrack)

        progressFill.frame = CGRect(x: 0, y: 0, width: 0, height: 4)
        progressFill.backgroundColor = TVNativeMetrics.accentColor
        progressFill.layer.cornerRadius = 2
        progressTrack.addSubview(progressFill)

        titleLabel.frame = CGRect(x: 0, y: artFrame.maxY + 10, width: artFrame.width, height: 29)
        titleLabel.font = .systemFont(ofSize: 24, weight: .semibold)
        titleLabel.textColor = UIColor(white: 0.92, alpha: 1)
        contentView.addSubview(titleLabel)

        subtitleLabel.frame = CGRect(x: 0, y: artFrame.maxY + 42, width: artFrame.width, height: 25)
        subtitleLabel.font = .systemFont(ofSize: 20, weight: .regular)
        subtitleLabel.textColor = UIColor(white: 0.70, alpha: 1)
        contentView.addSubview(subtitleLabel)
    }

    func configure(with model: TVContinueCellModel) {
        titleLabel.text = model.title
        subtitleLabel.text = model.subtitle

        if let rem = model.remainingMinutes {
            remainLabel.text = "剩余 \(rem) 分钟"
            remainLabel.sizeToFit()
            let pw = ceil(remainLabel.bounds.width) + 22
            let ph = ceil(remainLabel.bounds.height) + 10
            remainPill.frame = CGRect(x: 14, y: TVNativeMetrics.continueArtHeight - 18 - ph, width: pw, height: ph)
            remainLabel.frame = CGRect(x: 11, y: 5, width: pw - 22, height: ph - 10)
            remainPill.isHidden = false
        } else {
            remainPill.isHidden = true
        }

        if let p = model.progressFraction, p > 0.01 {
            let clamped = min(max(p, 0.03), 1.0)
            progressTrack.isHidden = false
            progressFill.frame = CGRect(x: 0, y: 0, width: progressTrack.bounds.width * clamped, height: 4)
        } else {
            progressTrack.isHidden = true
        }

        let key = "\(model.localStillFileName ?? "")|\(model.previewURL?.absoluteString ?? "")"
        if currentKey == key, imageView.image != nil { return }
        imageTask?.cancel()
        imageTask = nil
        currentKey = key

        if let local = model.localStillFileName, !local.isEmpty,
           let cached = TVArtworkCache.shared.cachedLocalStill(fileName: local, maxPixelSize: 560) {
            imageView.image = cached
            return
        }
        if let url = model.previewURL,
           let cached = TVArtworkCache.shared.cachedImage(for: url, maxPixelSize: 560) {
            imageView.image = cached
            return
        }

        imageView.image = nil
        imageTask = Task { @MainActor [weak self] in
            var loaded: UIImage?
            if let local = model.localStillFileName, !local.isEmpty {
                loaded = await TVArtworkCache.shared.loadLocalStill(fileName: local, maxPixelSize: 560)
            }
            if loaded == nil, let url = model.previewURL {
                loaded = await TVArtworkCache.shared.loadImage(for: url, maxPixelSize: 560)
            }
            guard let self, !Task.isCancelled, self.currentKey == key, let loaded else { return }
            self.imageView.image = loaded
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        let focused = isFocused
        titleLabel.isMarqueeActive = focused
        subtitleLabel.isMarqueeActive = focused
        coordinator.addCoordinatedAnimations({
            self.applyFocusVisual(focused)
        })
    }

    private func applyFocusVisual(_ focused: Bool) {
        transform = focused ? CGAffineTransform(scaleX: 1.045, y: 1.045) : .identity
        layer.zPosition = focused ? 10 : 0
        shadowView.layer.shadowOpacity = focused ? 0.62 : 0
        artContainer.layer.borderWidth = focused ? 2.5 : 0.8
        artContainer.layer.borderColor = UIColor.white.withAlphaComponent(focused ? 0.95 : 0.10).cgColor
        titleLabel.textColor = focused ? .white : UIColor(white: 0.90, alpha: 1)
    }
}

// MARK: - Native Episode 16:9 Still Cell (Detail Screen)

private final class TVEpisodeCollectionCell: UICollectionViewCell {
    static let reuseID = "TVEpisodeCollectionCell"

    private let shadowView = UIView()
    private let artContainer = UIView()
    private let imageView = UIImageView()
    private let fallbackContainer = UIView()
    private let fallbackLabel = UILabel()
    private let unwatchedRibbon = UnwatchedRibbonView()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private let captionLabel = TVMarqueeLabel()
    private let metaLabel = UILabel()

    private var imageTask: Task<Void, Never>?
    private var currentKey: String = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupHierarchy()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageTask?.cancel()
        imageTask = nil
        currentKey = ""
        imageView.image = nil
        fallbackContainer.isHidden = false
        captionLabel.resetForReuse()
        applyFocusVisual(false)
    }

    private func setupHierarchy() {
        clipsToBounds = false
        contentView.clipsToBounds = false
        let artFrame = CGRect(x: 0, y: 0, width: TVNativeMetrics.episodeSize.width, height: TVNativeMetrics.episodeArtHeight)
        // 内收阴影路径 + 紧致高斯半径：聚焦浮起感清晰且在亮色剧照背景下绝不触碰裁切边界形成黑框
        let shadowRect = artFrame.insetBy(dx: 7, dy: 5)

        shadowView.frame = artFrame
        shadowView.backgroundColor = .clear
        shadowView.layer.shadowColor = UIColor.black.cgColor
        shadowView.layer.shadowRadius = 9.0
        shadowView.layer.shadowOffset = CGSize(width: 0, height: 10)
        shadowView.layer.shadowPath = UIBezierPath(roundedRect: shadowRect, cornerRadius: 12).cgPath
        shadowView.layer.shadowOpacity = 0
        contentView.addSubview(shadowView)

        artContainer.frame = artFrame
        artContainer.backgroundColor = UIColor(red: 0.088, green: 0.092, blue: 0.105, alpha: 1)
        artContainer.clipsToBounds = true
        artContainer.layer.cornerRadius = 14
        artContainer.layer.cornerCurve = .continuous
        artContainer.layer.borderWidth = 0.8
        artContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.11).cgColor
        contentView.addSubview(artContainer)

        fallbackContainer.frame = artFrame
        fallbackContainer.backgroundColor = UIColor(red: 0.088, green: 0.092, blue: 0.105, alpha: 1)
        artContainer.addSubview(fallbackContainer)

        fallbackLabel.font = .systemFont(ofSize: 20, weight: .medium)
        fallbackLabel.textColor = UIColor.white.withAlphaComponent(0.50)
        fallbackLabel.textAlignment = .center
        fallbackLabel.frame = CGRect(x: 16, y: (artFrame.height - 28) / 2, width: artFrame.width - 32, height: 28)
        fallbackContainer.addSubview(fallbackLabel)

        imageView.frame = artFrame
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        artContainer.addSubview(imageView)

        unwatchedRibbon.frame = CGRect(x: artFrame.width - 40, y: 0, width: 40, height: 40)
        artContainer.addSubview(unwatchedRibbon)

        progressTrack.frame = CGRect(x: 10, y: artFrame.height - 12, width: artFrame.width - 20, height: 4)
        progressTrack.backgroundColor = UIColor.white.withAlphaComponent(0.24)
        progressTrack.layer.cornerRadius = 2
        progressTrack.clipsToBounds = true
        artContainer.addSubview(progressTrack)

        progressFill.frame = CGRect(x: 0, y: 0, width: 0, height: 4)
        progressFill.backgroundColor = TVNativeMetrics.accentColor
        progressFill.layer.cornerRadius = 2
        progressTrack.addSubview(progressFill)

        captionLabel.frame = CGRect(x: 0, y: artFrame.maxY + 10, width: artFrame.width, height: 28)
        captionLabel.font = .systemFont(ofSize: 23, weight: .semibold)
        captionLabel.textColor = UIColor(white: 0.92, alpha: 1)
        contentView.addSubview(captionLabel)

        metaLabel.frame = CGRect(x: 0, y: artFrame.maxY + 40, width: artFrame.width, height: 24)
        metaLabel.font = .monospacedDigitSystemFont(ofSize: 19, weight: .regular)
        metaLabel.textColor = UIColor(white: 0.70, alpha: 1)
        metaLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(metaLabel)
    }

    func configure(with model: TVEpisodeCellModel, requestLocalStill: @escaping @Sendable (String) async -> String?) {
        captionLabel.text = model.caption
        fallbackLabel.text = "第 \(model.episodeNumber) 集"
        unwatchedRibbon.isHidden = !model.isUnwatched

        let metaAttr = NSMutableAttributedString()
        let baseFont = UIFont.monospacedDigitSystemFont(ofSize: 19, weight: .regular)
        let secColor = UIColor(white: 0.70, alpha: 1)
        let sepAttr: [NSAttributedString.Key: Any] = [.font: baseFont, .foregroundColor: UIColor.white.withAlphaComponent(0.45)]
        if let sizeLabel = model.sizeLabel, !sizeLabel.isEmpty {
            metaAttr.append(NSAttributedString(string: sizeLabel, attributes: [.font: baseFont, .foregroundColor: UIColor(white: 0.82, alpha: 1)]))
            metaAttr.append(NSAttributedString(string: " · ", attributes: sepAttr))
        }
        if let mins = model.runtimeMinutes, mins > 0 {
            metaAttr.append(NSAttributedString(string: "\(mins) 分钟", attributes: [.font: baseFont, .foregroundColor: secColor]))
            metaAttr.append(NSAttributedString(string: " · ", attributes: sepAttr))
        }
        if model.isWatched {
            metaAttr.append(NSAttributedString(string: "已看", attributes: [.font: baseFont, .foregroundColor: TVNativeMetrics.accentColor]))
        } else if let p = model.progressFraction, p > 0.01 {
            metaAttr.append(NSAttributedString(string: "已看 \(Int((p * 100).rounded()))%", attributes: [.font: baseFont, .foregroundColor: TVNativeMetrics.accentColor]))
        } else {
            metaAttr.append(NSAttributedString(string: "未看", attributes: [.font: baseFont, .foregroundColor: secColor]))
        }
        metaLabel.attributedText = metaAttr

        if let p = model.progressFraction, p > 0.01 {
            progressTrack.isHidden = false
            progressFill.frame = CGRect(x: 0, y: 0, width: progressTrack.bounds.width * min(max(p, 0.03), 1.0), height: 4)
        } else {
            progressTrack.isHidden = true
        }

        let key = "\(model.id)|\(model.localStillFileName ?? "")|\(model.stillURL?.absoluteString ?? "")"
        if currentKey == key, imageView.image != nil { return }
        imageTask?.cancel()
        imageTask = nil
        currentKey = key

        if let local = model.localStillFileName, !local.isEmpty,
           let cached = TVArtworkCache.shared.cachedLocalStill(fileName: local, maxPixelSize: 560) {
            imageView.image = cached
            fallbackContainer.isHidden = true
            return
        }
        if let url = model.stillURL,
           let cached = TVArtworkCache.shared.cachedImage(for: url, maxPixelSize: 560) {
            imageView.image = cached
            fallbackContainer.isHidden = true
            return
        }

        imageView.image = nil
        fallbackContainer.isHidden = false
        imageTask = Task { @MainActor [weak self] in
            var loaded: UIImage?
            if let local = model.localStillFileName, !local.isEmpty {
                loaded = await TVArtworkCache.shared.loadLocalStill(fileName: local, maxPixelSize: 560)
            }
            if loaded == nil, let url = model.stillURL {
                loaded = await TVArtworkCache.shared.loadImage(for: url, maxPixelSize: 560)
            }
            if loaded == nil, model.stillURL == nil {
                let fileKey = model.fileKey
                let existing = await Task.detached(priority: .utility) {
                    LocalStillExtractor.existingStillFileName(for: fileKey)
                }.value
                let localName: String?
                if let existing {
                    localName = existing
                } else {
                    localName = await requestLocalStill(model.id)
                }
                if let localName {
                    loaded = await TVArtworkCache.shared.loadLocalStill(fileName: localName, maxPixelSize: 560)
                }
            }
            guard let self, !Task.isCancelled, self.currentKey == key, let loaded else { return }
            self.imageView.image = loaded
            self.fallbackContainer.isHidden = true
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        let focused = isFocused
        captionLabel.isMarqueeActive = focused
        coordinator.addCoordinatedAnimations({
            self.applyFocusVisual(focused)
        })
    }

    private func applyFocusVisual(_ focused: Bool) {
        transform = focused ? CGAffineTransform(scaleX: 1.045, y: 1.045) : .identity
        layer.zPosition = focused ? 10 : 0
        shadowView.layer.shadowOpacity = focused ? 0.62 : 0
        artContainer.layer.borderWidth = focused ? 2.5 : 0.8
        artContainer.layer.borderColor = UIColor.white.withAlphaComponent(focused ? 0.95 : 0.11).cgColor
        captionLabel.textColor = focused ? .white : UIColor(white: 0.92, alpha: 1)
    }
}

// MARK: - Native Circular Cast Cell (True Circle, Top-Aligned Portrait, Focusable)

private final class TVCastCollectionCell: UICollectionViewCell {
    static let reuseID = "TVCastCollectionCell"

    private let shadowView = UIView()
    private let circleContainer = UIView()
    private let portraitView = TopAlignedPortraitImageView()
    private let fallbackIcon = UIImageView()
    private let nameLabel = TVMarqueeLabel()
    private let roleLabel = TVMarqueeLabel()

    private var imageTask: Task<Void, Never>?
    private var currentKey: String = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupHierarchy()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageTask?.cancel()
        imageTask = nil
        currentKey = ""
        portraitView.image = nil
        fallbackIcon.isHidden = false
        nameLabel.resetForReuse()
        roleLabel.resetForReuse()
        applyFocusVisual(false)
    }

    private func setupHierarchy() {
        clipsToBounds = false
        contentView.clipsToBounds = false
        let d = TVNativeMetrics.castAvatarDiameter
        let cellW = TVNativeMetrics.castSize.width
        let circleFrame = CGRect(x: (cellW - d) * 0.5, y: 0, width: d, height: d)
        let shadowRect = CGRect(origin: .zero, size: circleFrame.size).insetBy(dx: 6, dy: 6)

        shadowView.frame = circleFrame
        shadowView.backgroundColor = .clear
        shadowView.layer.shadowColor = UIColor.black.cgColor
        shadowView.layer.shadowRadius = 9.0
        shadowView.layer.shadowOffset = CGSize(width: 0, height: 9)
        shadowView.layer.shadowPath = UIBezierPath(ovalIn: shadowRect).cgPath
        shadowView.layer.shadowOpacity = 0
        contentView.addSubview(shadowView)

        circleContainer.frame = circleFrame
        circleContainer.backgroundColor = UIColor.white.withAlphaComponent(0.09)
        circleContainer.clipsToBounds = true
        circleContainer.layer.cornerRadius = d * 0.5
        circleContainer.layer.borderWidth = 0.8
        circleContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.14).cgColor
        contentView.addSubview(circleContainer)

        fallbackIcon.image = UIImage(systemName: "person.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 40, weight: .light))
        fallbackIcon.tintColor = UIColor.white.withAlphaComponent(0.32)
        fallbackIcon.contentMode = .scaleAspectFit
        fallbackIcon.frame = CGRect(x: (d - 52) * 0.5, y: (d - 52) * 0.5, width: 52, height: 52)
        circleContainer.addSubview(fallbackIcon)

        portraitView.frame = CGRect(origin: .zero, size: circleFrame.size)
        circleContainer.addSubview(portraitView)

        nameLabel.frame = CGRect(x: 4, y: circleFrame.maxY + 11, width: cellW - 8, height: 28)
        nameLabel.font = .systemFont(ofSize: 22, weight: .semibold)
        nameLabel.textColor = UIColor(white: 0.92, alpha: 1)
        nameLabel.textAlignment = .center
        contentView.addSubview(nameLabel)

        roleLabel.frame = CGRect(x: 4, y: circleFrame.maxY + 41, width: cellW - 8, height: 23)
        roleLabel.font = .systemFont(ofSize: 18, weight: .regular)
        roleLabel.textColor = UIColor(white: 0.70, alpha: 1)
        roleLabel.textAlignment = .center
        contentView.addSubview(roleLabel)
    }

    func configure(with model: TVCastCellModel) {
        nameLabel.text = model.name
        roleLabel.text = model.role
        roleLabel.isHidden = model.role.isEmpty

        let key = model.profileURL?.absoluteString ?? ""
        if currentKey == key, portraitView.image != nil { return }
        imageTask?.cancel()
        imageTask = nil
        currentKey = key

        guard let url = model.profileURL else {
            portraitView.image = nil
            fallbackIcon.isHidden = false
            return
        }
        if let cached = TVArtworkCache.shared.cachedImage(for: url, maxPixelSize: 280) {
            portraitView.image = cached
            fallbackIcon.isHidden = true
            return
        }
        portraitView.image = nil
        fallbackIcon.isHidden = false
        imageTask = Task { @MainActor [weak self] in
            let loaded = await TVArtworkCache.shared.loadImage(for: url, maxPixelSize: 280)
            guard let self, !Task.isCancelled, self.currentKey == key, let loaded else { return }
            self.portraitView.image = loaded
            self.fallbackIcon.isHidden = true
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        let focused = isFocused
        nameLabel.font = .systemFont(ofSize: 22, weight: focused ? .bold : .semibold)
        nameLabel.isMarqueeActive = focused
        roleLabel.isMarqueeActive = focused
        coordinator.addCoordinatedAnimations({
            self.applyFocusVisual(focused)
        })
    }

    private func applyFocusVisual(_ focused: Bool) {
        transform = focused ? CGAffineTransform(scaleX: 1.07, y: 1.07) : .identity
        layer.zPosition = focused ? 10 : 0
        shadowView.layer.shadowOpacity = focused ? 0.58 : 0
        circleContainer.layer.borderWidth = focused ? 3.0 : 0.8
        circleContainer.layer.borderColor = focused ? UIColor.white.cgColor : UIColor.white.withAlphaComponent(0.14).cgColor
        nameLabel.textColor = focused ? .white : UIColor(white: 0.92, alpha: 1)
    }
}

// MARK: - Modern Cinema Edge-Dissolve Mask (Pure Smoothstep Fade, Zero Arrows)

/// 统一驱动全站横向货架的现代边缘丝滑渐隐露边（纯 GPU 7 段 Smoothstep 透明遮罩，无多余箭头图标）：
/// - 视口内完整展示的 N 张卡片与聚焦阴影 100% 处于完全不透明安全区内，零变暗、零切影；
/// - 仅在左侧或右侧确有更多隐藏内容时，在边缘 126pt 过渡带内以起止零斜率的平滑曲线让邻卡自然融进背景。
private final class TVHorizontalShelfFadeController {
    let maskContainer = UIView()

    private let fadeMask = CAGradientLayer()
    private var lastCanLeft: Bool?
    private var lastCanRight: Bool?
    private var lastMaskSize: CGSize = .zero
    private var lastSideInset: CGFloat = 0

    /// 供自动化测试检查当前左右边缘渐隐状态。
    private(set) var isFadingLeft = false
    private(set) var isFadingRight = false

    init() {
        maskContainer.backgroundColor = .clear
        maskContainer.clipsToBounds = true
        maskContainer.accessibilityIdentifier = "shelf.fade.container"

        fadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        fadeMask.endPoint = CGPoint(x: 1, y: 0.5)
    }

    func install(collectionView: UICollectionView, in hostView: UIView) {
        maskContainer.addSubview(collectionView)
        hostView.addSubview(maskContainer)
    }

    func syncFrames(collectionView: UICollectionView, stripFrame: CGRect) -> Bool {
        guard stripFrame.width > 0, stripFrame.height > 0 else { return false }
        var sizeChanged = false
        if maskContainer.frame != stripFrame {
            if maskContainer.frame.size != stripFrame.size {
                sizeChanged = true
            }
            maskContainer.frame = stripFrame
        }
        let localBounds = CGRect(origin: .zero, size: stripFrame.size)
        if collectionView.frame != localBounds {
            if collectionView.frame.size != localBounds.size {
                sizeChanged = true
            }
            collectionView.frame = localBounds
        }
        return sizeChanged
    }

    func update(
        collectionView: UICollectionView,
        stripFrame: CGRect,
        sideInset: CGFloat,
        verticalPad: CGFloat,
        artworkHeight: CGFloat,
        animated: Bool
    ) {
        _ = verticalPad
        _ = artworkHeight
        _ = animated
        let w = stripFrame.width
        let h = stripFrame.height
        guard w > 200, h > 40 else { return }

        if maskContainer.frame != stripFrame {
            maskContainer.frame = stripFrame
        }
        let localBounds = CGRect(origin: .zero, size: stripFrame.size)
        if collectionView.frame != localBounds {
            collectionView.frame = localBounds
        }

        let contentW = collectionView.collectionViewLayout.collectionViewContentSize.width
        let minOffsetX = -sideInset
        let maxOffsetX = max(minOffsetX, contentW + sideInset - w)
        let curX = collectionView.contentOffset.x

        let canLeft = curX > minOffsetX + 6
        let canRight = (maxOffsetX > minOffsetX + 6) && (curX < maxOffsetX - 6)
        isFadingLeft = canLeft
        isFadingRight = canRight
        maskContainer.accessibilityValue = "\(canLeft ? 1 : 0),\(canRight ? 1 : 0)"

        let stateChanged = (lastCanLeft != canLeft) || (lastCanRight != canRight)
        let sizeChanged = (lastMaskSize != stripFrame.size) || (abs(lastSideInset - sideInset) > 0.5)

        if stateChanged || sizeChanged {
            lastCanLeft = canLeft
            lastCanRight = canRight
            lastMaskSize = stripFrame.size
            lastSideInset = sideInset

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fadeMask.frame = localBounds

            if !canLeft && !canRight {
                maskContainer.layer.mask = nil
            } else {
                // 7 阶超柔缓动曲线：邻卡一露边即柔和退入背景，130pt 扩散过渡零折痕
                let curve: [(t: CGFloat, alpha: CGFloat)] = [
                    (0.00, 1.00),
                    (0.14, 0.78),
                    (0.30, 0.54),
                    (0.48, 0.32),
                    (0.66, 0.15),
                    (0.84, 0.04),
                    (1.00, 0.00)
                ]
                let innerGuard: CGFloat = sideInset >= 120 ? 10 : 12
                let outerEdge: CGFloat = sideInset >= 120 ? 2 : 2
                let opaque = UIColor.black.cgColor
                let clear = UIColor.clear.cgColor

                var colors: [CGColor] = []
                var locs: [NSNumber] = []

                if canLeft {
                    let leftInner = max(outerEdge + 16, sideInset - innerGuard)
                    let span = leftInner - outerEdge
                    colors.append(clear)
                    locs.append(0)
                    for step in curve.reversed() {
                        let x = leftInner - step.t * span
                        colors.append(UIColor.black.withAlphaComponent(step.alpha).cgColor)
                        locs.append(NSNumber(value: Double(x / w)))
                    }
                } else {
                    colors.append(opaque)
                    locs.append(0)
                }

                if canRight {
                    let rightInner = min(w - outerEdge - 16, w - sideInset + innerGuard)
                    let span = (w - outerEdge) - rightInner
                    for step in curve {
                        let x = rightInner + step.t * span
                        colors.append(UIColor.black.withAlphaComponent(step.alpha).cgColor)
                        locs.append(NSNumber(value: Double(x / w)))
                    }
                    colors.append(clear)
                    locs.append(1)
                } else {
                    colors.append(opaque)
                    locs.append(1)
                }

                fadeMask.colors = colors
                fadeMask.locations = locs
                maskContainer.layer.mask = fadeMask
            }
            CATransaction.commit()
        }
    }
}

// MARK: - Home Shelf Row Cell (Outer Row Containing Edge-Faded Horizontal UICollectionView)

private final class TVHomeShelfRowCell: UICollectionViewCell, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    static let reuseID = "TVHomeShelfRowCell"

    private let titleLabel = UILabel()
    private let countLabel = UILabel()
    private let horizontalLayout = TVSnappingHorizontalLayout()
    private let horizontalCollectionView: UICollectionView
    private let edgeAffordance = TVHorizontalShelfFadeController()

    private var shelf: TVHomeShelfModel?
    private var currentSideInset: CGFloat = TVNativeMetrics.pageInset
    private var onSelectItem: ((String) -> Void)?
    private var onRematchItem: ((String) -> Void)?
    private var onQuickPlayContinue: ((TVContinueCellModel) -> Void)?
    private var onToggleWatchedContinue: ((TVContinueCellModel) -> Void)?

    override var canBecomeFocused: Bool { false }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        [horizontalCollectionView]
    }

    override init(frame: CGRect) {
        horizontalLayout.scrollDirection = .horizontal
        horizontalCollectionView = UICollectionView(frame: .zero, collectionViewLayout: horizontalLayout)
        super.init(frame: frame)

        backgroundColor = .clear
        contentView.backgroundColor = .clear
        contentView.clipsToBounds = false

        titleLabel.font = .systemFont(ofSize: 32, weight: .bold)
        titleLabel.textColor = UIColor(white: 0.97, alpha: 1)
        contentView.addSubview(titleLabel)

        countLabel.font = .monospacedDigitSystemFont(ofSize: 23, weight: .medium)
        countLabel.textColor = UIColor(white: 0.52, alpha: 1)
        contentView.addSubview(countLabel)

        horizontalCollectionView.backgroundColor = .clear
        horizontalCollectionView.clipsToBounds = false
        horizontalCollectionView.showsHorizontalScrollIndicator = false
        horizontalCollectionView.contentInsetAdjustmentBehavior = .never
        // 关闭跨行记忆，确保上下移动焦点严格落到正上方/正下方对齐的卡片
        horizontalCollectionView.remembersLastFocusedIndexPath = false
        horizontalCollectionView.contentInset = UIEdgeInsets(
            top: TVNativeMetrics.focusPadY,
            left: TVNativeMetrics.pageInset,
            bottom: TVNativeMetrics.focusPadY,
            right: TVNativeMetrics.pageInset
        )
        horizontalCollectionView.dataSource = self
        horizontalCollectionView.delegate = self
        horizontalCollectionView.prefetchDataSource = self
        horizontalCollectionView.register(TVPosterCollectionCell.self, forCellWithReuseIdentifier: TVPosterCollectionCell.reuseID)
        horizontalCollectionView.register(TVContinueCollectionCell.self, forCellWithReuseIdentifier: TVContinueCollectionCell.reuseID)
        edgeAffordance.install(collectionView: horizontalCollectionView, in: contentView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var currentArtworkHeight: CGFloat {
        switch shelf {
        case .continueWatching: return TVNativeMetrics.continueArtHeight
        case .posters, nil: return TVNativeMetrics.posterArtHeight
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let sideInset = TVNativeMetrics.horizontalSideInset(forContainerWidth: bounds.width)
        let insetChanged = abs(currentSideInset - sideInset) > 0.5
        if insetChanged {
            let wasAtLeading = abs(horizontalCollectionView.contentOffset.x + currentSideInset) < 8
            currentSideInset = sideInset
            horizontalCollectionView.contentInset = UIEdgeInsets(
                top: TVNativeMetrics.focusPadY,
                left: sideInset,
                bottom: TVNativeMetrics.focusPadY,
                right: sideInset
            )
            if wasAtLeading {
                horizontalCollectionView.setContentOffset(CGPoint(x: -sideInset, y: -TVNativeMetrics.focusPadY), animated: false)
            }
        }

        titleLabel.sizeToFit()
        titleLabel.frame = CGRect(
            x: sideInset,
            y: 4,
            width: titleLabel.bounds.width,
            height: 38
        )
        countLabel.sizeToFit()
        countLabel.frame = CGRect(
            x: titleLabel.frame.maxX + 14,
            y: 12,
            width: countLabel.bounds.width,
            height: 28
        )

        let stripY = TVNativeMetrics.shelfHeaderHeight
        let stripFrame = CGRect(
            x: 0,
            y: stripY,
            width: bounds.width,
            height: max(100, bounds.height - stripY)
        )
        let usableW = max(0, bounds.width - sideInset * 2)
        let exactGap = TVNativeMetrics.exactSpacing(
            usableWidth: usableW,
            itemWidth: horizontalLayout.itemSize.width,
            count: horizontalLayout.visibleCount,
            fallback: horizontalLayout.minimumLineSpacing
        )
        if abs(horizontalLayout.minimumLineSpacing - exactGap) > 0.5 {
            horizontalLayout.minimumLineSpacing = exactGap
            horizontalLayout.invalidateLayout()
        }
        edgeAffordance.update(
            collectionView: horizontalCollectionView,
            stripFrame: stripFrame,
            sideInset: sideInset,
            verticalPad: TVNativeMetrics.focusPadY,
            artworkHeight: currentArtworkHeight,
            animated: false
        )
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let stripY = TVNativeMetrics.shelfHeaderHeight
        let stripFrame = CGRect(x: 0, y: stripY, width: bounds.width, height: max(100, bounds.height - stripY))
        edgeAffordance.update(
            collectionView: horizontalCollectionView,
            stripFrame: stripFrame,
            sideInset: currentSideInset,
            verticalPad: TVNativeMetrics.focusPadY,
            artworkHeight: currentArtworkHeight,
            animated: true
        )
    }

    func configure(
        shelf: TVHomeShelfModel,
        onSelectItem: @escaping (String) -> Void,
        onRematchItem: @escaping (String) -> Void,
        onQuickPlayContinue: @escaping (TVContinueCellModel) -> Void,
        onToggleWatchedContinue: @escaping (TVContinueCellModel) -> Void
    ) {
        self.onSelectItem = onSelectItem
        self.onRematchItem = onRematchItem
        self.onQuickPlayContinue = onQuickPlayContinue
        self.onToggleWatchedContinue = onToggleWatchedContinue

        let sameShelf = (self.shelf == shelf)
        let sameID = (self.shelf?.id == shelf.id)
        self.shelf = shelf

        switch shelf {
        case .continueWatching(let title, _):
            titleLabel.text = title
            countLabel.text = ""
            countLabel.isHidden = true
            horizontalLayout.itemSize = TVNativeMetrics.continueSize
            horizontalLayout.minimumLineSpacing = TVNativeMetrics.continueGapX
            horizontalLayout.visibleCount = TVNativeMetrics.continuePerRow
        case .posters(_, let title, let count, _):
            titleLabel.text = title
            countLabel.text = "\(count)"
            countLabel.isHidden = false
            horizontalLayout.itemSize = TVNativeMetrics.posterSize
            horizontalLayout.minimumLineSpacing = TVNativeMetrics.posterGapX
            horizontalLayout.visibleCount = TVNativeMetrics.postersPerRow
        }
        setNeedsLayout()

        if !sameShelf {
            if !sameID {
                horizontalLayout.focusedItemIndex = nil
                horizontalCollectionView.setContentOffset(CGPoint(x: -currentSideInset, y: -TVNativeMetrics.focusPadY), animated: false)
            }
            horizontalCollectionView.reloadData()
            horizontalCollectionView.layoutIfNeeded()
            let stripY = TVNativeMetrics.shelfHeaderHeight
            let stripFrame = CGRect(x: 0, y: stripY, width: bounds.width, height: max(100, bounds.height - stripY))
            edgeAffordance.update(
                collectionView: horizontalCollectionView,
                stripFrame: stripFrame,
                sideInset: currentSideInset,
                verticalPad: TVNativeMetrics.focusPadY,
                artworkHeight: currentArtworkHeight,
                animated: false
            )
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        switch shelf {
        case .continueWatching(_, let cards): return cards.count
        case .posters(_, _, _, let items): return items.count
        case nil: return 0
        }
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        switch shelf {
        case .continueWatching(_, let cards):
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: TVContinueCollectionCell.reuseID, for: indexPath) as! TVContinueCollectionCell
            cell.configure(with: cards[indexPath.item])
            return cell
        case .posters(_, _, _, let items):
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: TVPosterCollectionCell.reuseID, for: indexPath) as! TVPosterCollectionCell
            cell.configure(with: items[indexPath.item])
            return cell
        case nil:
            return UICollectionViewCell()
        }
    }

    func collectionView(_ collectionView: UICollectionView, shouldUpdateFocusIn context: UICollectionViewFocusUpdateContext) -> Bool {
        if let next = context.nextFocusedIndexPath {
            horizontalLayout.focusedItemIndex = next.item
        }
        return true
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        switch shelf {
        case .continueWatching(_, let cards):
            onSelectItem?(cards[indexPath.item].itemID)
        case .posters(_, _, _, let items):
            onSelectItem?(items[indexPath.item].id)
        case nil:
            break
        }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        switch shelf {
        case .continueWatching(_, let cards):
            let urls = indexPaths.compactMap { idx -> URL? in
                guard idx.item < cards.count else { return nil }
                return cards[idx.item].previewURL
            }
            TVArtworkCache.shared.prefetch(urls: urls, maxPixelSize: 560, maxCount: 16)
        case .posters(_, _, _, let items):
            let urls = indexPaths.compactMap { idx -> URL? in
                guard idx.item < items.count else { return nil }
                return items[idx.item].posterURL
            }
            TVArtworkCache.shared.prefetch(urls: urls, maxPixelSize: 440, maxCount: 20)
        case nil:
            break
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first else { return nil }
        switch shelf {
        case .continueWatching(_, let cards):
            guard indexPath.item < cards.count else { return nil }
            let card = cards[indexPath.item]
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                let play = UIAction(title: "直接续播", image: UIImage(systemName: "play.fill")) { _ in
                    self?.onQuickPlayContinue?(card)
                }
                let watched = UIAction(title: "标记为已看", image: UIImage(systemName: "eye")) { _ in
                    self?.onToggleWatchedContinue?(card)
                }
                return UIMenu(title: "", children: [play, watched])
            }
        case .posters(_, _, _, let items):
            guard indexPath.item < items.count else { return nil }
            let itemID = items[indexPath.item].id
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                let rematch = UIAction(title: "重新匹配元数据", image: UIImage(systemName: "wand.and.stars")) { _ in
                    self?.onRematchItem?(itemID)
                }
                return UIMenu(title: "", children: [rematch])
            }
        case nil:
            return nil
        }
    }
}

// MARK: - SwiftUI Bridge 1: Native 60fps Home Multi-Shelf Collection View

struct TVNativeHomeCollectionView: UIViewControllerRepresentable {
    let shelves: [TVHomeShelfModel]
    let onSelectItem: (String) -> Void
    let onRematchItem: (String) -> Void
    let onQuickPlayContinue: (TVContinueCellModel) -> Void
    let onToggleWatchedContinue: (TVContinueCellModel) -> Void

    func makeUIViewController(context: Context) -> TVNativeHomeCollectionViewController {
        TVNativeHomeCollectionViewController()
    }

    func updateUIViewController(_ controller: TVNativeHomeCollectionViewController, context: Context) {
        controller.update(
            shelves: shelves,
            onSelectItem: onSelectItem,
            onRematchItem: onRematchItem,
            onQuickPlayContinue: onQuickPlayContinue,
            onToggleWatchedContinue: onToggleWatchedContinue
        )
    }
}

final class TVNativeHomeCollectionViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    private let layout = TVSnappingShelfListLayout()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)

    private var shelves: [TVHomeShelfModel] = []
    private var onSelectItem: ((String) -> Void)?
    private var onRematchItem: ((String) -> Void)?
    private var onQuickPlayContinue: ((TVContinueCellModel) -> Void)?
    private var onToggleWatchedContinue: ((TVContinueCellModel) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.clipsToBounds = true

        layout.scrollDirection = .vertical
        layout.minimumLineSpacing = 4
        layout.sectionInset = UIEdgeInsets(top: 4, left: 0, bottom: 32, right: 0)

        collectionView.backgroundColor = .clear
        collectionView.clipsToBounds = true
        collectionView.showsVerticalScrollIndicator = false
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(TVHomeShelfRowCell.self, forCellWithReuseIdentifier: TVHomeShelfRowCell.reuseID)
        collectionView.frame = view.bounds
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(collectionView)
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        [collectionView]
    }

    func update(
        shelves: [TVHomeShelfModel],
        onSelectItem: @escaping (String) -> Void,
        onRematchItem: @escaping (String) -> Void,
        onQuickPlayContinue: @escaping (TVContinueCellModel) -> Void,
        onToggleWatchedContinue: @escaping (TVContinueCellModel) -> Void
    ) {
        self.onSelectItem = onSelectItem
        self.onRematchItem = onRematchItem
        self.onQuickPlayContinue = onQuickPlayContinue
        self.onToggleWatchedContinue = onToggleWatchedContinue

        guard self.shelves != shelves else { return }
        self.shelves = shelves
        layout.rowHeights = shelves.map(\.rowHeight)
        if isViewLoaded {
            collectionView.reloadData()
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        shelves.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: TVHomeShelfRowCell.reuseID, for: indexPath) as! TVHomeShelfRowCell
        cell.configure(
            shelf: shelves[indexPath.item],
            onSelectItem: { [weak self] id in self?.onSelectItem?(id) },
            onRematchItem: { [weak self] id in self?.onRematchItem?(id) },
            onQuickPlayContinue: { [weak self] card in self?.onQuickPlayContinue?(card) },
            onToggleWatchedContinue: { [weak self] card in self?.onToggleWatchedContinue?(card) }
        )
        return cell
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        CGSize(width: collectionView.bounds.width, height: shelves[indexPath.item].rowHeight)
    }

    func collectionView(_ collectionView: UICollectionView, canFocusItemAt indexPath: IndexPath) -> Bool {
        false
    }

    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        if let nextView = context.nextFocusedView {
            for cell in collectionView.visibleCells {
                if nextView.isDescendant(of: cell), let ip = collectionView.indexPath(for: cell) {
                    layout.focusedRowIndex = ip.item
                    break
                }
            }
        }
        return super.shouldUpdateFocus(in: context)
    }
}

// MARK: - SwiftUI Bridge 2: Native 60fps 7-Column Poster Grid (Category & Search)

struct TVNativePosterGridView: UIViewControllerRepresentable {
    let items: [TVPosterCellModel]
    let resetScrollToken: String
    let onSelectItem: (String) -> Void
    let onRematchItem: ((String) -> Void)?

    func makeUIViewController(context: Context) -> TVNativePosterGridViewController {
        TVNativePosterGridViewController()
    }

    func updateUIViewController(_ controller: TVNativePosterGridViewController, context: Context) {
        controller.update(
            items: items,
            resetScrollToken: resetScrollToken,
            onSelectItem: onSelectItem,
            onRematchItem: onRematchItem
        )
    }
}

final class TVNativePosterGridViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    private let layout = TVSnappingVerticalGridLayout()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)

    private var items: [TVPosterCellModel] = []
    private var lastResetToken: String = ""
    private var onSelectItem: ((String) -> Void)?
    private var onRematchItem: ((String) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.clipsToBounds = true

        layout.scrollDirection = .vertical
        layout.itemSize = TVNativeMetrics.posterSize
        layout.minimumInteritemSpacing = TVNativeMetrics.posterGapX
        layout.minimumLineSpacing = TVNativeMetrics.posterGapY
        layout.columns = TVNativeMetrics.postersPerRow
        layout.visibleRows = 2
        layout.sectionInset = UIEdgeInsets(
            top: 0,
            left: TVNativeMetrics.pageInset,
            bottom: 0,
            right: TVNativeMetrics.pageInset
        )

        collectionView.backgroundColor = .clear
        collectionView.clipsToBounds = true
        collectionView.showsVerticalScrollIndicator = false
        collectionView.contentInsetAdjustmentBehavior = .never
        // 关闭跨区记忆，确保从顶部导航或筛选项往下滑直接落到正下方对齐的海报
        collectionView.remembersLastFocusedIndexPath = false
        collectionView.contentInset = UIEdgeInsets(
            top: TVNativeMetrics.gridTopPad,
            left: 0,
            bottom: TVNativeMetrics.gridBottomPad,
            right: 0
        )
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.register(TVPosterCollectionCell.self, forCellWithReuseIdentifier: TVPosterCollectionCell.reuseID)
        view.addSubview(collectionView)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 精确锁死双行视口高度（842pt）：底行聚焦放大 1.06× 完整显示片名与评分，且第 3 行严格落在裁切线外 0 像素探头
        let targetHeight = min(view.bounds.height, TVNativeMetrics.twoRowGridViewportHeight)
        let targetFrame = CGRect(x: 0, y: 0, width: view.bounds.width, height: targetHeight)
        if collectionView.frame != targetFrame {
            collectionView.frame = targetFrame
        }
        let usableW = max(0, collectionView.bounds.width - TVNativeMetrics.pageInset * 2)
        let exactGap = TVNativeMetrics.exactSpacing(
            usableWidth: usableW,
            itemWidth: layout.itemSize.width,
            count: layout.columns,
            fallback: TVNativeMetrics.posterGapX
        )
        if abs(layout.minimumInteritemSpacing - exactGap) > 0.5 {
            layout.minimumInteritemSpacing = exactGap
            layout.invalidateLayout()
        }
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        [collectionView]
    }

    func update(
        items: [TVPosterCellModel],
        resetScrollToken: String,
        onSelectItem: @escaping (String) -> Void,
        onRematchItem: ((String) -> Void)?
    ) {
        self.onSelectItem = onSelectItem
        self.onRematchItem = onRematchItem

        let tokenChanged = (resetScrollToken != lastResetToken)
        guard self.items != items || tokenChanged else { return }
        self.items = items
        self.lastResetToken = resetScrollToken

        if isViewLoaded {
            if tokenChanged {
                layout.focusedItemIndex = nil
                collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.contentInset.top), animated: false)
            }
            collectionView.reloadData()
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: TVPosterCollectionCell.reuseID, for: indexPath) as! TVPosterCollectionCell
        cell.configure(with: items[indexPath.item])
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, shouldUpdateFocusIn context: UICollectionViewFocusUpdateContext) -> Bool {
        if let next = context.nextFocusedIndexPath {
            layout.focusedItemIndex = next.item
        }
        return true
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        onSelectItem?(items[indexPath.item].id)
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        let urls = indexPaths.compactMap { idx -> URL? in
            guard idx.item < items.count else { return nil }
            return items[idx.item].posterURL
        }
        TVArtworkCache.shared.prefetch(urls: urls, maxPixelSize: 440, maxCount: 28)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first, onRematchItem != nil, indexPath.item < items.count else { return nil }
        let itemID = items[indexPath.item].id
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let rematch = UIAction(title: "重新匹配元数据", image: UIImage(systemName: "wand.and.stars")) { _ in
                self?.onRematchItem?(itemID)
            }
            return UIMenu(title: "", children: [rematch])
        }
    }
}

// MARK: - SwiftUI Bridge 3: Native 60fps 16:9 Episode Strip (Detail Screen)

struct TVNativeEpisodeStripView: UIViewControllerRepresentable {
    let episodes: [TVEpisodeCellModel]
    let seasonToken: Int
    let onFocusEpisode: (String) -> Void
    let onSelectEpisode: (String) -> Void
    let onToggleWatched: (String) -> Void
    let onDeleteEpisode: (String) -> Void
    let requestLocalStill: @Sendable (String) async -> String?

    func makeUIViewController(context: Context) -> TVNativeEpisodeStripViewController {
        TVNativeEpisodeStripViewController()
    }

    func updateUIViewController(_ controller: TVNativeEpisodeStripViewController, context: Context) {
        controller.update(
            episodes: episodes,
            seasonToken: seasonToken,
            onFocusEpisode: onFocusEpisode,
            onSelectEpisode: onSelectEpisode,
            onToggleWatched: onToggleWatched,
            onDeleteEpisode: onDeleteEpisode,
            requestLocalStill: requestLocalStill
        )
    }
}

final class TVNativeEpisodeStripViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    private let layout = TVSnappingHorizontalLayout()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private let edgeAffordance = TVHorizontalShelfFadeController()

    private var episodes: [TVEpisodeCellModel] = []
    private var lastSeasonToken: Int = Int.min
    private var currentSideInset: CGFloat = TVNativeMetrics.pageInset
    private var hasAppliedInitialOffset = false
    private var onFocusEpisode: ((String) -> Void)?
    private var onSelectEpisode: ((String) -> Void)?
    private var onToggleWatched: ((String) -> Void)?
    private var onDeleteEpisode: ((String) -> Void)?
    private var requestLocalStill: (@Sendable (String) async -> String?) = { _ in nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.clipsToBounds = false

        layout.scrollDirection = .horizontal
        layout.itemSize = TVNativeMetrics.episodeSize
        layout.minimumLineSpacing = TVNativeMetrics.episodeGapX
        layout.visibleCount = TVNativeMetrics.episodesPerRow

        collectionView.backgroundColor = .clear
        collectionView.clipsToBounds = false
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.contentInset = UIEdgeInsets(
            top: TVNativeMetrics.stripFocusPadY,
            left: TVNativeMetrics.pageInset,
            bottom: TVNativeMetrics.stripFocusPadY,
            right: TVNativeMetrics.pageInset
        )
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.register(TVEpisodeCollectionCell.self, forCellWithReuseIdentifier: TVEpisodeCollectionCell.reuseID)
        edgeAffordance.install(collectionView: collectionView, in: view)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let frameSizeChanged = edgeAffordance.syncFrames(collectionView: collectionView, stripFrame: view.bounds)
        let sideInset = TVNativeMetrics.horizontalSideInset(forContainerWidth: view.bounds.width)
        var needsLayout = frameSizeChanged
        if abs(currentSideInset - sideInset) > 0.5 || !hasAppliedInitialOffset {
            let wasAtLeading = !hasAppliedInitialOffset || abs(collectionView.contentOffset.x + currentSideInset) < 8
            currentSideInset = sideInset
            collectionView.contentInset = UIEdgeInsets(
                top: TVNativeMetrics.stripFocusPadY,
                left: sideInset,
                bottom: TVNativeMetrics.stripFocusPadY,
                right: sideInset
            )
            if wasAtLeading && view.bounds.width > 200 {
                hasAppliedInitialOffset = true
                collectionView.setContentOffset(CGPoint(x: -sideInset, y: -TVNativeMetrics.stripFocusPadY), animated: false)
            }
            needsLayout = true
        }
        let usableW = max(0, view.bounds.width - sideInset * 2)
        let exactGap = TVNativeMetrics.exactSpacing(
            usableWidth: usableW,
            itemWidth: layout.itemSize.width,
            count: layout.visibleCount,
            fallback: TVNativeMetrics.episodeGapX
        )
        if abs(layout.minimumLineSpacing - exactGap) > 0.5 {
            layout.minimumLineSpacing = exactGap
            needsLayout = true
        }
        if needsLayout {
            layout.invalidateLayout()
            collectionView.layoutIfNeeded()
        }
        edgeAffordance.update(
            collectionView: collectionView,
            stripFrame: view.bounds,
            sideInset: sideInset,
            verticalPad: TVNativeMetrics.stripFocusPadY,
            artworkHeight: TVNativeMetrics.episodeArtHeight,
            animated: false
        )
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        edgeAffordance.update(
            collectionView: collectionView,
            stripFrame: view.bounds,
            sideInset: currentSideInset,
            verticalPad: TVNativeMetrics.stripFocusPadY,
            artworkHeight: TVNativeMetrics.episodeArtHeight,
            animated: true
        )
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        [collectionView]
    }

    func update(
        episodes: [TVEpisodeCellModel],
        seasonToken: Int,
        onFocusEpisode: @escaping (String) -> Void,
        onSelectEpisode: @escaping (String) -> Void,
        onToggleWatched: @escaping (String) -> Void,
        onDeleteEpisode: @escaping (String) -> Void,
        requestLocalStill: @escaping @Sendable (String) async -> String?
    ) {
        self.onFocusEpisode = onFocusEpisode
        self.onSelectEpisode = onSelectEpisode
        self.onToggleWatched = onToggleWatched
        self.onDeleteEpisode = onDeleteEpisode
        self.requestLocalStill = requestLocalStill

        let seasonChanged = (seasonToken != lastSeasonToken)
        guard self.episodes != episodes || seasonChanged else { return }
        self.episodes = episodes
        self.lastSeasonToken = seasonToken

        if isViewLoaded {
            if seasonChanged {
                layout.focusedItemIndex = nil
                collectionView.setContentOffset(CGPoint(x: -currentSideInset, y: -TVNativeMetrics.stripFocusPadY), animated: false)
            }
            collectionView.reloadData()
            collectionView.layoutIfNeeded()
            edgeAffordance.update(
                collectionView: collectionView,
                stripFrame: view.bounds,
                sideInset: currentSideInset,
                verticalPad: TVNativeMetrics.stripFocusPadY,
                artworkHeight: TVNativeMetrics.episodeArtHeight,
                animated: false
            )
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        episodes.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: TVEpisodeCollectionCell.reuseID, for: indexPath) as! TVEpisodeCollectionCell
        cell.configure(with: episodes[indexPath.item], requestLocalStill: requestLocalStill)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, shouldUpdateFocusIn context: UICollectionViewFocusUpdateContext) -> Bool {
        if let next = context.nextFocusedIndexPath {
            layout.focusedItemIndex = next.item
        }
        return true
    }

    func collectionView(_ collectionView: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        if let next = context.nextFocusedIndexPath, next.item < episodes.count {
            onFocusEpisode?(episodes[next.item].id)
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        onSelectEpisode?(episodes[indexPath.item].id)
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        let urls = indexPaths.compactMap { idx -> URL? in
            guard idx.item < episodes.count else { return nil }
            return episodes[idx.item].stillURL
        }
        TVArtworkCache.shared.prefetch(urls: urls, maxPixelSize: 560, maxCount: 16)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first, indexPath.item < episodes.count else { return nil }
        let ep = episodes[indexPath.item]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let watchAction = UIAction(title: ep.isWatched ? "标为未看" : "标为已看", image: UIImage(systemName: "eye")) { _ in
                self?.onToggleWatched?(ep.id)
            }
            let deleteAction = UIAction(title: "删除该集文件", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                self?.onDeleteEpisode?(ep.id)
            }
            return UIMenu(title: "", children: [watchAction, deleteAction])
        }
    }
}

// MARK: - SwiftUI Bridge 4: Native 60fps Circular Cast Strip (Detail Screen)

struct TVNativeCastStripView: UIViewControllerRepresentable {
    let cast: [TVCastCellModel]
    let onSelectCast: (String) -> Void

    func makeUIViewController(context: Context) -> TVNativeCastStripViewController {
        TVNativeCastStripViewController()
    }

    func updateUIViewController(_ controller: TVNativeCastStripViewController, context: Context) {
        controller.update(cast: cast, onSelectCast: onSelectCast)
    }
}

final class TVNativeCastStripViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    private let layout = TVSnappingHorizontalLayout()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private let edgeAffordance = TVHorizontalShelfFadeController()

    private var cast: [TVCastCellModel] = []
    private var currentSideInset: CGFloat = TVNativeMetrics.pageInset
    private var hasAppliedInitialOffset = false
    private var onSelectCast: ((String) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.clipsToBounds = false

        layout.scrollDirection = .horizontal
        layout.itemSize = TVNativeMetrics.castSize
        layout.minimumLineSpacing = TVNativeMetrics.castGapX
        layout.visibleCount = TVNativeMetrics.castPerRow

        collectionView.backgroundColor = .clear
        collectionView.clipsToBounds = false
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.contentInset = UIEdgeInsets(
            top: TVNativeMetrics.stripFocusPadY,
            left: TVNativeMetrics.pageInset,
            bottom: TVNativeMetrics.stripFocusPadY,
            right: TVNativeMetrics.pageInset
        )
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.register(TVCastCollectionCell.self, forCellWithReuseIdentifier: TVCastCollectionCell.reuseID)
        edgeAffordance.install(collectionView: collectionView, in: view)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let frameSizeChanged = edgeAffordance.syncFrames(collectionView: collectionView, stripFrame: view.bounds)
        let sideInset = TVNativeMetrics.horizontalSideInset(forContainerWidth: view.bounds.width)
        var needsLayout = frameSizeChanged
        if abs(currentSideInset - sideInset) > 0.5 || !hasAppliedInitialOffset {
            let wasAtLeading = !hasAppliedInitialOffset || abs(collectionView.contentOffset.x + currentSideInset) < 8
            currentSideInset = sideInset
            collectionView.contentInset = UIEdgeInsets(
                top: TVNativeMetrics.stripFocusPadY,
                left: sideInset,
                bottom: TVNativeMetrics.stripFocusPadY,
                right: sideInset
            )
            if wasAtLeading && view.bounds.width > 200 {
                hasAppliedInitialOffset = true
                collectionView.setContentOffset(CGPoint(x: -sideInset, y: -TVNativeMetrics.stripFocusPadY), animated: false)
            }
            needsLayout = true
        }
        let usableW = max(0, view.bounds.width - sideInset * 2)
        let exactGap = TVNativeMetrics.exactSpacing(
            usableWidth: usableW,
            itemWidth: layout.itemSize.width,
            count: layout.visibleCount,
            fallback: TVNativeMetrics.castGapX
        )
        if abs(layout.minimumLineSpacing - exactGap) > 0.5 {
            layout.minimumLineSpacing = exactGap
            needsLayout = true
        }
        if needsLayout {
            layout.invalidateLayout()
            collectionView.layoutIfNeeded()
        }
        edgeAffordance.update(
            collectionView: collectionView,
            stripFrame: view.bounds,
            sideInset: sideInset,
            verticalPad: TVNativeMetrics.stripFocusPadY,
            artworkHeight: TVNativeMetrics.castAvatarDiameter,
            animated: false
        )
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        edgeAffordance.update(
            collectionView: collectionView,
            stripFrame: view.bounds,
            sideInset: currentSideInset,
            verticalPad: TVNativeMetrics.stripFocusPadY,
            artworkHeight: TVNativeMetrics.castAvatarDiameter,
            animated: true
        )
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        [collectionView]
    }

    func update(cast: [TVCastCellModel], onSelectCast: @escaping (String) -> Void) {
        self.onSelectCast = onSelectCast
        guard self.cast != cast else { return }
        self.cast = cast
        if isViewLoaded {
            collectionView.reloadData()
            collectionView.layoutIfNeeded()
            edgeAffordance.update(
                collectionView: collectionView,
                stripFrame: view.bounds,
                sideInset: currentSideInset,
                verticalPad: TVNativeMetrics.stripFocusPadY,
                artworkHeight: TVNativeMetrics.castAvatarDiameter,
                animated: false
            )
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        cast.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: TVCastCollectionCell.reuseID, for: indexPath) as! TVCastCollectionCell
        cell.configure(with: cast[indexPath.item])
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, shouldUpdateFocusIn context: UICollectionViewFocusUpdateContext) -> Bool {
        if let next = context.nextFocusedIndexPath {
            layout.focusedItemIndex = next.item
        }
        return true
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        onSelectCast?(cast[indexPath.item].id)
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        let urls = indexPaths.compactMap { idx -> URL? in
            guard idx.item < cast.count else { return nil }
            return cast[idx.item].profileURL
        }
        TVArtworkCache.shared.prefetch(urls: urls, maxPixelSize: 280, maxCount: 20)
    }
}
