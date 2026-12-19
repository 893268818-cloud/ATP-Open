import AppKit
import QuartzCore

// MARK: - 颜色与连续曲率圆角令牌（macOS Liquid Glass）

enum ATPTheme {
    static let bg = NSColor(srgbRed: 8.0 / 255.0, green: 9.0 / 255.0, blue: 11.0 / 255.0, alpha: 1.0)
    static let bgSurface = NSColor(srgbRed: 19.0 / 255.0, green: 20.0 / 255.0, blue: 23.0 / 255.0, alpha: 1.0)
    static let text = NSColor(srgbRed: 245.0 / 255.0, green: 245.0 / 255.0, blue: 247.0 / 255.0, alpha: 1.0)
    static let textMuted = NSColor(srgbRed: 166.0 / 255.0, green: 170.0 / 255.0, blue: 181.0 / 255.0, alpha: 1.0)
    static let textDim = NSColor(srgbRed: 120.0 / 255.0, green: 126.0 / 255.0, blue: 140.0 / 255.0, alpha: 1.0)
    static let accent = NSColor(srgbRed: 245.0 / 255.0, green: 184.0 / 255.0, blue: 87.0 / 255.0, alpha: 1.0)
    static let accentHover = NSColor(srgbRed: 249.0 / 255.0, green: 200.0 / 255.0, blue: 120.0 / 255.0, alpha: 1.0)
    static let accentInk = NSColor(srgbRed: 12.0 / 255.0, green: 13.0 / 255.0, blue: 16.0 / 255.0, alpha: 1.0)
    static let ok = NSColor(srgbRed: 111.0 / 255.0, green: 207.0 / 255.0, blue: 138.0 / 255.0, alpha: 1.0)
    static let danger = NSColor(srgbRed: 240.0 / 255.0, green: 122.0 / 255.0, blue: 106.0 / 255.0, alpha: 1.0)
}

/// 138° 镜面高光倒角液态玻璃悬浮面板（强制连续曲率圆角 .continuous）。
final class LiquidGlassPanelView: NSView {
    private let effectView = NSVisualEffectView()
    private let tintLayer = CALayer()
    private let rimLayer = CAGradientLayer()
    private let rimMask = CAShapeLayer()
    private let cornerRadiusValue: CGFloat

    init(cornerRadius: CGFloat = 18.0) {
        self.cornerRadiusValue = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.42
        layer?.shadowRadius = 18
        layer?.shadowOffset = CGSize(width: 0, height: -6)

        effectView.material = .hudWindow
        effectView.blendingMode = .withinWindow
        effectView.state = .active
        effectView.appearance = NSAppearance(named: .darkAqua)
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = cornerRadius
        effectView.layer?.cornerCurve = .continuous
        effectView.layer?.masksToBounds = true
        effectView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effectView)
        NSLayoutConstraint.activate([
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        tintLayer.backgroundColor = NSColor(srgbRed: 14.0 / 255.0, green: 16.0 / 255.0, blue: 22.0 / 255.0, alpha: 0.48).cgColor
        tintLayer.cornerRadius = cornerRadius
        tintLayer.cornerCurve = .continuous
        effectView.layer?.addSublayer(tintLayer)

        rimLayer.colors = [
            NSColor.white.withAlphaComponent(0.38).cgColor,
            NSColor.white.withAlphaComponent(0.12).cgColor,
            NSColor.white.withAlphaComponent(0.03).cgColor,
            NSColor.white.withAlphaComponent(0.08).cgColor,
            NSColor.white.withAlphaComponent(0.22).cgColor,
        ]
        rimLayer.locations = [0.0, 0.22, 0.50, 0.78, 1.0]
        rimLayer.startPoint = CGPoint(x: 0.0, y: 1.0)
        rimLayer.endPoint = CGPoint(x: 1.0, y: 0.0)
        rimMask.fillColor = nil
        rimMask.strokeColor = NSColor.white.cgColor
        rimMask.lineWidth = 1.0
        rimLayer.mask = rimMask
        effectView.layer?.addSublayer(rimLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tintLayer.frame = bounds
        rimLayer.frame = bounds
        let insetRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let r = min(cornerRadiusValue, min(insetRect.width, insetRect.height) / 2.0)
        rimMask.path = CGPath(roundedRect: insetRect, cornerWidth: r, cornerHeight: r, transform: nil)
        CATransaction.commit()
    }
}

/// 液态玻璃原生按钮：矩形按钮使用连续曲率圆角，正圆按钮严格保持真圆弧。
final class LiquidGlassButton: NSButton {
    enum Variant {
        case glass
        case ghost
        case primary
    }

    var variant: Variant {
        didSet { updateAppearance() }
    }
    var isCircular: Bool
    var radius: CGFloat
    var isActiveHighlight: Bool = false {
        didSet { updateAppearance() }
    }
    var horizontalPadding: CGFloat = 12.0 {
        didSet { invalidateIntrinsicContentSize() }
    }
    var fixedHeight: CGFloat = 30.0 {
        didSet { invalidateIntrinsicContentSize() }
    }
    var onClick: (() -> Void)?

    private var hovered = false
    private var tracking: NSTrackingArea?
    private let bgLayer = CAGradientLayer()
    private let rimLayer = CAGradientLayer()
    private let rimMask = CAShapeLayer()

    init(
        title: String,
        variant: Variant = .glass,
        radius: CGFloat = 12.0,
        circular: Bool = false,
        fontSize: CGFloat = 12.5,
        weight: NSFont.Weight = .medium
    ) {
        self.variant = variant
        self.radius = radius
        self.isCircular = circular
        super.init(frame: .zero)
        self.title = title
        self.font = NSFont.systemFont(ofSize: fontSize, weight: weight)
        self.isBordered = false
        self.bezelStyle = .regularSquare
        self.focusRingType = .none
        self.lineBreakMode = .byTruncatingTail
        self.wantsLayer = true
        self.target = self
        self.action = #selector(handlePress)

        layer?.masksToBounds = true
        layer?.addSublayer(bgLayer)
        rimMask.fillColor = nil
        rimMask.strokeColor = NSColor.white.cgColor
        rimMask.lineWidth = 1.0
        rimLayer.mask = rimMask
        rimLayer.startPoint = CGPoint(x: 0.0, y: 1.0)
        rimLayer.endPoint = CGPoint(x: 1.0, y: 0.0)
        layer?.addSublayer(rimLayer)

        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isEnabled: Bool {
        didSet { updateAppearance() }
    }

    override var title: String {
        didSet {
            updateTitleStyle()
            invalidateIntrinsicContentSize()
        }
    }

    override var intrinsicContentSize: NSSize {
        if isCircular {
            return NSSize(width: fixedHeight, height: fixedHeight)
        }
        let attrSize = attributedTitle.size()
        return NSSize(width: ceil(attrSize.width) + horizontalPadding * 2, height: fixedHeight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateAppearance()
    }

    override func layout() {
        super.layout()
        let effectiveRadius = isCircular ? (min(bounds.width, bounds.height) / 2.0) : min(radius, min(bounds.width, bounds.height) / 2.0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = effectiveRadius
        layer?.cornerCurve = isCircular ? .circular : .continuous
        bgLayer.frame = bounds
        bgLayer.cornerRadius = effectiveRadius
        bgLayer.cornerCurve = isCircular ? .circular : .continuous
        rimLayer.frame = bounds
        let insetRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let r = max(0, effectiveRadius - 0.5)
        rimMask.path = CGPath(roundedRect: insetRect, cornerWidth: r, cornerHeight: r, transform: nil)
        CATransaction.commit()
    }

    @objc private func handlePress() {
        onClick?()
    }

    private func updateTitleStyle() {
        let color: NSColor
        if !isEnabled {
            color = ATPTheme.textDim.withAlphaComponent(0.65)
        } else if variant == .primary {
            color = ATPTheme.accentInk
        } else if isActiveHighlight {
            color = ATPTheme.accentHover
        } else {
            color = ATPTheme.text
        }
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingTail
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: font ?? NSFont.systemFont(ofSize: 12.5, weight: .medium),
                .foregroundColor: color,
                .paragraphStyle: para,
            ]
        )
    }

    private func updateAppearance() {
        updateTitleStyle()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !isEnabled {
            bgLayer.colors = [
                NSColor.white.withAlphaComponent(0.045).cgColor,
                NSColor.white.withAlphaComponent(0.025).cgColor,
            ]
            rimLayer.colors = [
                NSColor.white.withAlphaComponent(0.10).cgColor,
                NSColor.white.withAlphaComponent(0.04).cgColor,
            ]
        } else if variant == .primary {
            let top = hovered ? NSColor.white : NSColor(srgbRed: 252.0 / 255.0, green: 252.0 / 255.0, blue: 254.0 / 255.0, alpha: 0.96)
            let bot = hovered ? NSColor(srgbRed: 244.0 / 255.0, green: 246.0 / 255.0, blue: 250.0 / 255.0, alpha: 0.96)
                              : NSColor(srgbRed: 232.0 / 255.0, green: 236.0 / 255.0, blue: 242.0 / 255.0, alpha: 0.90)
            bgLayer.colors = [top.cgColor, bot.cgColor]
            rimLayer.colors = [
                NSColor.white.withAlphaComponent(0.85).cgColor,
                NSColor.white.withAlphaComponent(0.25).cgColor,
            ]
        } else if isActiveHighlight {
            let boost: CGFloat = hovered ? 0.08 : 0.0
            bgLayer.colors = [
                ATPTheme.accent.withAlphaComponent(0.24 + boost).cgColor,
                ATPTheme.accent.withAlphaComponent(0.13 + boost).cgColor,
            ]
            rimLayer.colors = [
                NSColor(srgbRed: 1.0, green: 232.0 / 255.0, blue: 180.0 / 255.0, alpha: 0.62).cgColor,
                ATPTheme.accent.withAlphaComponent(0.24).cgColor,
                ATPTheme.accent.withAlphaComponent(0.08).cgColor,
                ATPTheme.accent.withAlphaComponent(0.36).cgColor,
            ]
        } else if variant == .ghost {
            let topA: CGFloat = hovered ? 0.16 : 0.08
            let botA: CGFloat = hovered ? 0.10 : 0.045
            bgLayer.colors = [
                NSColor.white.withAlphaComponent(topA).cgColor,
                NSColor.white.withAlphaComponent(botA).cgColor,
            ]
            rimLayer.colors = [
                NSColor.white.withAlphaComponent(hovered ? 0.42 : 0.24).cgColor,
                NSColor.white.withAlphaComponent(0.06).cgColor,
                NSColor.white.withAlphaComponent(hovered ? 0.24 : 0.14).cgColor,
            ]
        } else {
            let topA: CGFloat = hovered ? 0.21 : 0.13
            let botA: CGFloat = hovered ? 0.13 : 0.075
            bgLayer.colors = [
                NSColor.white.withAlphaComponent(topA).cgColor,
                NSColor.white.withAlphaComponent(botA).cgColor,
            ]
            rimLayer.colors = [
                NSColor.white.withAlphaComponent(hovered ? 0.56 : 0.38).cgColor,
                NSColor.white.withAlphaComponent(0.10).cgColor,
                NSColor.white.withAlphaComponent(0.05).cgColor,
                NSColor.white.withAlphaComponent(hovered ? 0.34 : 0.22).cgColor,
            ]
        }
        CATransaction.commit()
    }
}

/// 琥珀进度条 / 音量滑块（轨道与圆点严格保持真圆弧）。
final class AmberSlider: NSView {
    var minValue: Double = 0
    var maxValue: Double = 10_000
    var value: Double = 0 {
        didSet {
            let clamped = max(minValue, min(maxValue, value))
            if clamped != value { value = clamped }
            needsDisplay = true
        }
    }
    var isEnabled: Bool = true {
        didSet { needsDisplay = true }
    }
    private(set) var isDragging: Bool = false

    let knobDiameter: CGFloat
    let knobColor: NSColor
    let continuousUpdates: Bool

    var onDragBegan: (() -> Void)?
    var onValueChanged: ((Double) -> Void)?
    var onCommit: ((Double) -> Void)?

    private var hovered = false
    private var tracking: NSTrackingArea?

    init(knobDiameter: CGFloat = 13.0, knobColor: NSColor = ATPTheme.accentHover, continuousUpdates: Bool = false) {
        self.knobDiameter = knobDiameter
        self.knobColor = knobColor
        self.continuousUpdates = continuousUpdates
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: max(20, knobDiameter + 8))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    private func valueFor(point: NSPoint) -> Double {
        let pad = knobDiameter / 2.0 + 1.0
        let span = max(1.0, bounds.width - pad * 2.0)
        let frac = max(0.0, min(1.0, (point.x - pad) / span))
        return minValue + frac * (maxValue - minValue)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isDragging = true
        onDragBegan?()
        let pt = convert(event.locationInWindow, from: nil)
        value = valueFor(point: pt)
        onValueChanged?(value)
        if continuousUpdates {
            onCommit?(value)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, isDragging else { return }
        let pt = convert(event.locationInWindow, from: nil)
        value = valueFor(point: pt)
        onValueChanged?(value)
        if continuousUpdates {
            onCommit?(value)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if isEnabled {
            value = valueFor(point: pt)
            onValueChanged?(value)
        }
        isDragging = false
        onCommit?(value)
    }

    override func draw(_ dirtyRect: NSRect) {
        let pad = knobDiameter / 2.0 + 1.0
        let trackH: CGFloat = 4.0
        let trackW = max(1.0, bounds.width - pad * 2.0)
        let midY = bounds.midY
        let trackRect = NSRect(x: pad, y: midY - trackH / 2.0, width: trackW, height: trackH)
        let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: trackH / 2.0, yRadius: trackH / 2.0)
        NSColor.white.withAlphaComponent(0.16).setFill()
        trackPath.fill()

        let range = max(0.0001, maxValue - minValue)
        let frac = CGFloat(max(0.0, min(1.0, (value - minValue) / range)))
        let fillW = trackW * frac
        if fillW > 0.5 {
            let fillRect = NSRect(x: pad, y: midY - trackH / 2.0, width: fillW, height: trackH)
            let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: trackH / 2.0, yRadius: trackH / 2.0)
            (isEnabled ? ATPTheme.accent : ATPTheme.textDim).setFill()
            fillPath.fill()
        }

        let kSize = (hovered || isDragging) && isEnabled ? knobDiameter + 1.5 : knobDiameter
        let knobCenterX = pad + fillW
        let knobRect = NSRect(x: knobCenterX - kSize / 2.0, y: midY - kSize / 2.0, width: kSize, height: kSize)
        let knobPath = NSBezierPath(ovalIn: knobRect)
        let fillCol: NSColor
        if !isEnabled {
            fillCol = NSColor(srgbRed: 90.0 / 255.0, green: 95.0 / 255.0, blue: 109.0 / 255.0, alpha: 1.0)
        } else if hovered || isDragging {
            fillCol = knobColor.blended(withFraction: 0.2, of: .white) ?? knobColor
        } else {
            fillCol = knobColor
        }
        fillCol.setFill()
        knobPath.fill()
        NSColor(srgbRed: 18.0 / 255.0, green: 13.0 / 255.0, blue: 4.0 / 255.0, alpha: 0.85).setStroke()
        knobPath.lineWidth = 1.0
        knobPath.stroke()
    }
}

/// 顶部空白标题区（支持窗口模式按住拖动、双击缩放）。
final class DraggableTitleLabel: NSTextField {
    var onDragWindow: ((NSEvent) -> Void)?
    var onZoomWindow: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onZoomWindow?()
        } else if event.clickCount == 1 {
            onDragWindow?(event)
        }
    }
}

// MARK: - 悬浮顶栏与底栏

final class PlayerTopHUDView: NSView {
    let trafficSpacer = NSView()
    private var spacerWidthConstraint: NSLayoutConstraint!
    let panel = LiquidGlassPanelView(cornerRadius: 17.0)

    let backButton = LiquidGlassButton(title: "← 返回片库", variant: .ghost, radius: 12.0, fontSize: 12.5, weight: .medium)
    let titleLabel = DraggableTitleLabel(labelWithString: "")
    let lineButton = LiquidGlassButton(title: "线路 ▾", variant: .glass, radius: 12.0)
    let autoLineButton = LiquidGlassButton(title: "自动选线 · 开", variant: .glass, radius: 12.0)
    let skipAdsButton = LiquidGlassButton(title: "去广告 · 开 ▾", variant: .glass, radius: 12.0)
    let separator = NSView()
    let prevButton = LiquidGlassButton(title: "上一集", variant: .glass, radius: 12.0)
    let nextButton = LiquidGlassButton(title: "下一集", variant: .glass, radius: 12.0)
    let downloadButton = LiquidGlassButton(title: "下载", variant: .glass, radius: 12.0)
    let fullscreenButton = LiquidGlassButton(title: "全屏", variant: .glass, radius: 12.0)

    var onDragWindow: ((NSEvent) -> Void)? {
        didSet { titleLabel.onDragWindow = onDragWindow }
    }
    var onZoomWindow: (() -> Void)? {
        didSet { titleLabel.onZoomWindow = onZoomWindow }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        trafficSpacer.translatesAutoresizingMaskIntoConstraints = false
        panel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(trafficSpacer)
        addSubview(panel)

        spacerWidthConstraint = trafficSpacer.widthAnchor.constraint(equalToConstant: 70)
        NSLayoutConstraint.activate([
            trafficSpacer.leadingAnchor.constraint(equalTo: leadingAnchor),
            trafficSpacer.topAnchor.constraint(equalTo: topAnchor),
            trafficSpacer.bottomAnchor.constraint(equalTo: bottomAnchor),
            spacerWidthConstraint,

            panel.leadingAnchor.constraint(equalTo: trafficSpacer.trailingAnchor),
            panel.trailingAnchor.constraint(equalTo: trailingAnchor),
            panel.topAnchor.constraint(equalTo: topAnchor),
            panel.bottomAnchor.constraint(equalTo: bottomAnchor),
            panel.heightAnchor.constraint(equalToConstant: 46),
        ])

        titleLabel.font = NSFont.systemFont(ofSize: 15.0, weight: .bold)
        titleLabel.textColor = ATPTheme.text
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        titleLabel.setContentHuggingPriority(.init(1), for: .horizontal)

        for btn in [backButton, lineButton, autoLineButton, skipAdsButton, prevButton, nextButton, downloadButton, fullscreenButton] {
            btn.setContentHuggingPriority(.required, for: .horizontal)
            btn.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        lineButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        separator.wantsLayer = true
        separator.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
        separator.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            separator.widthAnchor.constraint(equalToConstant: 1),
            separator.heightAnchor.constraint(equalToConstant: 18),
        ])

        backButton.toolTip = "返回片库 (Esc)"
        prevButton.toolTip = "上一集 (⌃←)"
        nextButton.toolTip = "下一集 (⌃→)"
        fullscreenButton.toolTip = "全屏 (⌃⌘F / F11)"
        fullscreenButton.widthAnchor.constraint(equalToConstant: 88).isActive = true
        lineButton.widthAnchor.constraint(lessThanOrEqualToConstant: 210).isActive = true

        let row = NSStackView(views: [
            backButton, titleLabel, lineButton, autoLineButton, skipAdsButton,
            separator, prevButton, nextButton, downloadButton, fullscreenButton,
        ])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 7
        row.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: panel.centerYAnchor),
        ])

        lineButton.isHidden = true
        autoLineButton.isHidden = true
        downloadButton.isEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setFullscreen(_ fullscreen: Bool) {
        spacerWidthConstraint.constant = fullscreen ? 0 : 70
        fullscreenButton.title = fullscreen ? "退出全屏" : "全屏"
        fullscreenButton.toolTip = fullscreen ? "退出全屏 (⌃⌘F / F11)" : "全屏 (⌃⌘F / F11)"
    }
}

final class PlayerBottomHUDView: NSView {
    let panel = LiquidGlassPanelView(cornerRadius: 18.0)

    let seekSlider = AmberSlider(knobDiameter: 13.0, knobColor: ATPTheme.accentHover, continuousUpdates: false)
    let clockLabel = NSTextField(labelWithString: "00:00 / --:--")

    let pauseButton = LiquidGlassButton(title: "暂停", variant: .primary, radius: 12.0, fontSize: 13.0, weight: .bold)
    let statusLabel = NSTextField(labelWithString: "等待播放")
    let muteButton = LiquidGlassButton(title: "音量 50%", variant: .glass, radius: 11.0, fontSize: 12.0)
    let volumeSlider = AmberSlider(knobDiameter: 11.0, knobColor: ATPTheme.text, continuousUpdates: true)
    let speedButton = LiquidGlassButton(title: "1x ▾", variant: .glass, radius: 11.0, fontSize: 12.0)
    let qualityButton = LiquidGlassButton(title: "画质 ▾", variant: .glass, radius: 11.0, fontSize: 12.0)
    let audioButton = LiquidGlassButton(title: "音轨 ▾", variant: .glass, radius: 11.0, fontSize: 12.0)
    let subButton = LiquidGlassButton(title: "字幕 ▾", variant: .glass, radius: 11.0, fontSize: 12.0)
    let shortcutButton = LiquidGlassButton(title: "?", variant: .glass, radius: 14.0, circular: true, fontSize: 12.0, weight: .bold)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        panel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(panel)
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: trailingAnchor),
            panel.topAnchor.constraint(equalTo: topAnchor),
            panel.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        clockLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        clockLabel.textColor = ATPTheme.textMuted
        clockLabel.alignment = .right
        clockLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 114).isActive = true

        seekSlider.minValue = 0
        seekSlider.maxValue = 10_000
        seekSlider.isEnabled = false
        seekSlider.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let progressRow = NSStackView(views: [seekSlider, clockLabel])
        progressRow.orientation = .horizontal
        progressRow.alignment = .centerY
        progressRow.spacing = 12

        pauseButton.widthAnchor.constraint(equalToConstant: 74).isActive = true
        pauseButton.isEnabled = false

        statusLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .regular)
        statusLabel.textColor = ATPTheme.textMuted
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        statusLabel.setContentHuggingPriority(.init(1), for: .horizontal)

        for ctrl in [pauseButton, muteButton, volumeSlider, speedButton, qualityButton, audioButton, subButton, shortcutButton] {
            ctrl.setContentHuggingPriority(.required, for: .horizontal)
            ctrl.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        muteButton.fixedHeight = 28
        muteButton.horizontalPadding = 10
        muteButton.toolTip = "静音 / 取消静音 (M)"

        volumeSlider.minValue = 0
        volumeSlider.maxValue = 100
        volumeSlider.value = 50
        volumeSlider.widthAnchor.constraint(equalToConstant: 82).isActive = true

        for chip in [speedButton, qualityButton, audioButton, subButton] {
            chip.fixedHeight = 28
            chip.horizontalPadding = 10
        }
        qualityButton.isHidden = true
        audioButton.isEnabled = false
        subButton.isEnabled = false

        shortcutButton.fixedHeight = 28
        shortcutButton.toolTip = """
        播放快捷键
        空格：暂停 / 继续
        ← / →：快退 / 快进 10 秒
        ↑ / ↓：音量 +5% / -5%
        M：静音开关
        ⌃← / ⌃→：上一集 / 下一集
        双击画面 / ⌃⌘F / F11：全屏开关
        Esc：退出全屏或返回片库
        """

        let footerRow = NSStackView(views: [
            pauseButton, statusLabel, muteButton, volumeSlider,
            speedButton, qualityButton, audioButton, subButton, shortcutButton,
        ])
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.distribution = .fill
        footerRow.spacing = 8

        let stack = NSStackView(views: [progressRow, footerRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: panel.topAnchor, constant: 9),
            stack.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -10),
            progressRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footerRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
