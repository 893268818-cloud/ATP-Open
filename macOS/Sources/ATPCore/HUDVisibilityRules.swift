import Foundation

/// 播放页悬浮控制栏自动隐藏与防抖判定逻辑（窗口与全屏模式通用）。
public struct HUDAutoHideState: Equatable, Sendable {
    public var inPlayer: Bool
    public var playable: Bool
    public var paused: Bool
    public var sliderDragging: Bool
    public var menuOpen: Bool
    public var pointerOverHUD: Bool

    public init(
        inPlayer: Bool,
        playable: Bool,
        paused: Bool,
        sliderDragging: Bool,
        menuOpen: Bool,
        pointerOverHUD: Bool
    ) {
        self.inPlayer = inPlayer
        self.playable = playable
        self.paused = paused
        self.sliderDragging = sliderDragging
        self.menuOpen = menuOpen
        self.pointerOverHUD = pointerOverHUD
    }

    public var shouldScheduleTimer: Bool {
        inPlayer && playable && !paused && !sliderDragging && !menuOpen
    }

    public var canHideNow: Bool {
        shouldScheduleTimer && !pointerOverHUD
    }
}

public func shouldRevealHUDOnPointerMove(
    previousX: Double?,
    previousY: Double?,
    currentX: Double,
    currentY: Double,
    hudVisible: Bool,
    secondsSinceHidden: Double,
    minManhattanDistance: Double = 4.0,
    postHideCooldown: Double = 0.20
) -> Bool {
    if let px = previousX, let py = previousY {
        let dist = abs(currentX - px) + abs(currentY - py)
        if dist < minManhattanDistance {
            return false
        }
    }
    if !hudVisible && secondsSinceHidden < postHideCooldown {
        return false
    }
    return true
}
