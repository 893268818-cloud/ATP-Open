import SwiftUI

/// 本地 SMB 全格式播放全屏页（对标 Apple TV+ / Infuse 遥控器操控体验）：
/// - 控制栏隐藏时：按 `← / →` 即刻唤醒进度条并调节进度，按 `↓ / ↑` 呼出控制栏并聚焦进度条，按确认键或播放/暂停键切换暂停；
/// - 进度条独占一行且原生可聚焦：选中后粗轨展开 + 悬浮时间/章节气泡，按 `← / →` 连续快退/快进，按确认键立即定位，按 `↓` 落焦至底部按钮栏；
/// - 音轨与字幕采用紧凑可展开玻璃面板，避免蓝光冗长轨道名撑爆底栏；
/// - 播放中 5 秒无任何遥控器操作自动隐藏控制栏，暂停时保持显示。
struct LocalPlaybackScreen: View {
    let item: LocalMediaItem
    @State var currentEpisode: LocalEpisodeItem
    @ObservedObject var coordinator: LocalLibraryCoordinator
    var initialHUDVisibleForPreview: Bool = false
    var previewCanvasColor: Color = .black

    @Environment(\.dismiss) private var dismiss
    @StateObject private var player = LocalMPVPlayerController()

    @State private var streamURL: URL?
    @State private var streamToken: String?
    @State private var stagedSubtitles: [(subtitle: LocalSubtitleFile, localURL: URL)] = []
    @State private var prepError: String?
    @State private var sessionGeneration = UUID()

    @State private var hudVisible = false
    @State private var activeDrawer: ControlDrawer?
    @State private var scrubPreviewTime: Double?
    @State private var consecutiveScrubCount = 0
    @State private var lastScrubTimestamp: Date = .distantPast
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var commitSeekTask: Task<Void, Never>?
    @State private var subtitleStageTask: Task<Void, Never>?

    @FocusState private var focus: PlaybackFocus?

    private enum ControlDrawer: Equatable {
        case audio
        case subtitle
    }

    private enum PlaybackFocus: Hashable {
        case canvas
        case scrubber
        case playPause
        case seekBack
        case seekForward
        case audioMenu
        case subtitleMenu
        case nextEpisode
        case audioTrack(Int)
        case subtitleOff
        case subtitleTrack(Int)
        case subDelayMinus2
        case subDelayMinus
        case subDelayReset
        case subDelayPlus
        case subDelayPlus2
        case promptNext
    }

    private var hasFatalError: Bool {
        (prepError ?? player.errorMessage) != nil
    }

    private var isHUDShown: Bool {
        !hasFatalError && (hudVisible || scrubPreviewTime != nil || player.isPaused)
    }

    private var nextEpisode: LocalEpisodeItem? {
        coordinator.nextEpisode(after: currentEpisode, in: item)
    }

    private var shouldPromptNextEpisode: Bool {
        guard nextEpisode != nil, player.duration > 120 else { return false }
        let remaining = player.duration - player.currentTime
        return player.didReachEOF || (remaining > 0 && remaining <= 90)
    }

    var body: some View {
        ZStack {
            previewCanvasColor.ignoresSafeArea()

            if let error = prepError ?? player.errorMessage {
                errorPanel(error)
            } else if let streamURL {
                LocalMPVVideoSurface(
                    controller: player,
                    streamURL: streamURL,
                    startPosition: initialStartPosition,
                    externalSubtitles: stagedSubtitles,
                    preference: coordinator.trackPreference(for: item.id),
                    onRemoteTouch: {
                        handleRemoteTouchActivity()
                    }
                )
                .id(sessionGeneration)
                .ignoresSafeArea()
            }

            // 控制栏隐藏时的独立全屏遥控器捕获层（与控制栏互斥兄弟节点，绝不抢夺控制栏按钮与进度条焦点）
            if !isHUDShown && !hasFatalError {
                hiddenRemoteCatcher
            }

            if (streamURL == nil || player.isBuffering) && !hasFatalError {
                bufferingBadge
            }

            if isHUDShown {
                playbackHUD
                    .defaultFocus($focus, .scrubber)
                    .transition(.opacity)
            }

            if shouldPromptNextEpisode, !isHUDShown, let next = nextEpisode {
                nextEpisodePrompt(next)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .defaultFocus($focus, .canvas)
        .onPlayPauseCommand {
            guard !hasFatalError else { return }
            let willPause = !player.isPaused
            player.togglePause()
            if willPause {
                revealHUD(initialFocus: .playPause, autoHide: false)
            } else {
                revealHUD(initialFocus: .scrubber, autoHide: true)
            }
        }
        .onExitCommand {
            handleExitCommand()
        }
        .onChange(of: focus) { _, newFocus in
            if isHUDShown && newFocus != nil && newFocus != .canvas {
                scheduleAutoHideIfPlaying()
            }
        }
        .onChange(of: player.isPaused) { _, paused in
            if paused {
                hideControlsTask?.cancel()
                if !hudVisible && !hasFatalError {
                    withAnimation(.easeOut(duration: 0.2)) { hudVisible = true }
                    focus = .playPause
                }
            } else if hudVisible {
                scheduleAutoHideIfPlaying()
            }
        }
        .onChange(of: player.isReady) { _, ready in
            if ready && !isHUDShown && focus == nil {
                focus = .canvas
            }
        }
        .task(id: currentEpisode.id) {
            await preparePlayback()
        }
        .onDisappear {
            cleanupSession()
        }
    }

    // MARK: - Hidden-HUD Remote Catcher

    /// 隐藏态专用焦点锚点：按左右键立刻唤醒进度条并调节进度，按上下键呼出完整控制栏，按确认键暂停/继续。
    private var hiddenRemoteCatcher: some View {
        Button {
            let willPause = !player.isPaused
            player.togglePause()
            revealHUD(initialFocus: .playPause, autoHide: !willPause)
        } label: {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(TVBareButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: .canvas)
        .onMoveCommand { direction in
            switch direction {
            case .left:
                revealHUD(initialFocus: .scrubber, autoHide: true)
                stepScrub(by: -15)
            case .right:
                revealHUD(initialFocus: .scrubber, autoHide: true)
                stepScrub(by: 15)
            case .down:
                revealHUD(initialFocus: .scrubber, autoHide: true)
            case .up:
                revealHUD(initialFocus: .scrubber, autoHide: true)
            @unknown default:
                break
            }
        }
    }

    private var initialStartPosition: Double {
        guard let st = coordinator.watchState(for: currentEpisode), st.isInProgress else { return 0 }
        return st.positionSeconds
    }

    private var bufferingBadge: some View {
        HStack(spacing: 14) {
            ProgressView().tint(TVTheme.accent)
            Text(streamURL == nil ? "正在连接时光机…" : "正在缓冲…")
                .font(.callout.weight(.medium))
                .foregroundStyle(TVTheme.primaryText)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 18)
        .background(TVTheme.panel.opacity(0.92), in: Capsule(style: .continuous))
        .overlay { Capsule(style: .continuous).strokeBorder(TVTheme.outline, lineWidth: 1) }
        .allowsHitTesting(false)
    }

    // MARK: - Interactive Playback HUD

    private var playbackHUD: some View {
        let displayTime = scrubPreviewTime ?? player.currentTime
        let total = max(player.duration, 1)
        let ratio = min(max(displayTime / total, 0), 1)
        let activeChapter = player.chapters.last { $0.time <= displayTime }?.title
        let scrubberFocused = (focus == .scrubber)

        return ZStack {
            // 真正全屏（1920×1080 贴边无留白）的顶部与底部影院渐变遮罩，绝不在电视左右安全区留下亮条
            VStack(spacing: 0) {
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.84), location: 0.0),
                        .init(color: Color.black.opacity(0.56), location: 0.38),
                        .init(color: Color.black.opacity(0.20), location: 0.74),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 290)

                Spacer(minLength: 0)

                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: Color.black.opacity(0.22), location: 0.28),
                        .init(color: Color.black.opacity(0.62), location: 0.62),
                        .init(color: Color.black.opacity(0.92), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: activeDrawer != nil ? 520 : 380)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                // 顶部片名、规格与快捷操作提示
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(currentEpisode.heroHeadline(mediaTitle: item.title, isSeriesLike: item.showsEpisodeStrip))
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(TVTheme.primaryText)
                            .shadow(color: Color.black.opacity(0.45), radius: 6, y: 2)
                            .lineLimit(1)
                        HStack(spacing: 10) {
                            ForEach(currentEpisode.specs.displayBadges, id: \.self) { badge in
                                Text(badge)
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(0.92))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 5)
                                    .background(Color.black.opacity(0.48), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                                    }
                            }
                            if let activeChapter, !activeChapter.isEmpty {
                                Text("· \(activeChapter)")
                                    .font(.system(size: 19, weight: .medium))
                                    .foregroundStyle(TVTheme.accent)
                                    .lineLimit(1)
                            }
                        }
                    }
                    Spacer(minLength: 24)
                    Text(scrubberFocused ? "← → 调节进度 · ↓ 切换按钮 · 返回隐藏" : "↑ 返回进度条 · 返回键隐藏")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(TVTheme.secondaryText)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color.black.opacity(0.58), in: Capsule(style: .continuous))
                        .overlay {
                            Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
                        }
                }
                .padding(.horizontal, 80)
                .padding(.top, 48)
                .padding(.bottom, 32)

                Spacer()

                // 底部控制面板：可展开轨道抽屉 + 原生可聚焦进度条 + 精简操作按钮行
                VStack(alignment: .leading, spacing: 18) {
                    if let drawer = activeDrawer {
                        trackDrawerView(drawer)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    // 原生可聚焦交互进度条（独占整行，← → 100% 精准调进度，确认键即刻跳转/暂停）
                    scrubberRow(
                        displayTime: displayTime,
                        total: total,
                        ratio: ratio,
                        activeChapter: activeChapter,
                        isFocused: scrubberFocused
                    )

                    // 精简紧凑的操作按钮栏（全员可聚焦高亮，同屏完整展示无溢出截断）
                    actionButtonRow
                }
                .padding(.horizontal, 80)
                .padding(.top, 28)
                .padding(.bottom, 48)
            }
        }
    }

    private func scrubberRow(
        displayTime: Double,
        total: Double,
        ratio: Double,
        activeChapter: String?,
        isFocused: Bool
    ) -> some View {
        Button {
            if let target = scrubPreviewTime {
                commitSeekNow(to: target)
            } else {
                let willPause = !player.isPaused
                player.togglePause()
                if willPause {
                    hideControlsTask?.cancel()
                } else {
                    scheduleAutoHideIfPlaying()
                }
            }
        } label: {
            VStack(spacing: 8) {
                // 顶部悬浮定位气泡层（选中或预览时跟随进度游标移动，与轨道零重叠）
                GeometryReader { geo in
                    let barWidth = max(1, geo.size.width)
                    let thumbX = min(max(barWidth * ratio, 0), barWidth)
                    if isFocused || scrubPreviewTime != nil {
                        let bubbleLabel: String = {
                            let clock = LocalWatchState.formatClock(displayTime)
                            if let activeChapter, !activeChapter.isEmpty {
                                return "\(clock) · \(activeChapter)"
                            }
                            return clock
                        }()
                        Text(bubbleLabel)
                            .font(.system(size: 20, weight: .bold).monospacedDigit())
                            .foregroundStyle(Color.black)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6)
                            .background(Color.white, in: Capsule(style: .continuous))
                            .shadow(color: Color.black.opacity(0.55), radius: 10, y: 4)
                            .fixedSize()
                            .position(
                                x: min(max(thumbX, 90), barWidth - 90),
                                y: 18
                            )
                    }
                }
                .frame(height: 36)

                // 进度轨道与纯正圆游标层
                GeometryReader { geo in
                    let barWidth = max(1, geo.size.width)
                    let thumbX = min(max(barWidth * ratio, 0), barWidth)
                    let trackHeight: CGFloat = isFocused ? 12 : 8

                    ZStack(alignment: .leading) {
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(isFocused ? 0.34 : 0.24))
                            .frame(height: trackHeight)
                            .overlay {
                                if isFocused {
                                    Capsule(style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.60), lineWidth: 1)
                                }
                            }

                        Capsule(style: .continuous)
                            .fill(TVTheme.accent)
                            .frame(width: max(trackHeight, thumbX), height: trackHeight)

                        ForEach(player.chapters) { chapter in
                            let cx = barWidth * min(max(chapter.time / total, 0), 1)
                            Rectangle()
                                .fill(Color.black.opacity(0.65))
                                .frame(width: 2.5, height: trackHeight)
                                .offset(x: cx)
                        }

                        // 纯正圆进度游标
                        Circle()
                            .fill(Color.white)
                            .overlay {
                                Circle().strokeBorder(TVTheme.accent, lineWidth: isFocused ? 3.5 : 2)
                            }
                            .frame(width: isFocused ? 26 : 16, height: isFocused ? 26 : 16)
                            .shadow(color: Color.black.opacity(0.65), radius: 8, y: 2)
                            .position(x: min(max(thumbX, 13), barWidth - 13), y: 15)
                    }
                    .frame(height: 30)
                }
                .frame(height: 30)

                HStack {
                    Text(LocalWatchState.formatClock(displayTime))
                        .font(.system(size: 22, weight: .semibold).monospacedDigit())
                        .foregroundStyle((isFocused || scrubPreviewTime != nil) ? TVTheme.accent : TVTheme.primaryText)
                    if scrubPreviewTime != nil {
                        Text("← → 调整后按确认立即跳转")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(TVTheme.accent)
                            .padding(.leading, 10)
                    } else if isFocused {
                        Text("按 ← → 快退 / 快进")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.76))
                            .padding(.leading, 10)
                    }
                    Spacer()
                    Text("-\(LocalWatchState.formatClock(max(0, player.duration - displayTime)))")
                        .font(.system(size: 22, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.84))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TVBareButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: .scrubber)
        .onMoveCommand { direction in
            switch direction {
            case .left:
                stepScrub(by: -15)
            case .right:
                stepScrub(by: 15)
            case .down:
                focus = .playPause
                scheduleAutoHideIfPlaying()
            case .up:
                if activeDrawer != nil {
                    focusFirstItemInDrawer()
                } else {
                    hideHUD()
                }
            @unknown default:
                break
            }
        }
        .animation(.easeOut(duration: 0.14), value: isFocused)
    }

    private var actionButtonRow: some View {
        let selectedAudio = player.audioTracks.first { $0.id == player.selectedAudioID }
        let selectedSub = player.subtitleTracks.first { $0.id == player.selectedSubtitleID }
        let audioTitle = selectedAudio.map { "音轨 · \($0.displayLabel)" } ?? "音轨"
        let subTitle: String = {
            if let selectedSub {
                return "字幕 · \(selectedSub.displayLabel)"
            }
            return player.subtitleTracks.isEmpty ? "字幕 · 无" : "字幕 · 已关"
        }()

        return HStack(spacing: 16) {
            Button {
                let willPause = !player.isPaused
                player.togglePause()
                if willPause {
                    hideControlsTask?.cancel()
                } else {
                    scheduleAutoHideIfPlaying()
                }
            } label: {
                Label(player.isPaused ? "继续播放" : "暂停", systemImage: player.isPaused ? "play.fill" : "pause.fill")
            }
            .buttonStyle(TVPillStyle(primary: true, compact: true))
            .focused($focus, equals: .playPause)

            Button {
                stepScrub(by: -15)
            } label: {
                Label("-15 秒", systemImage: "gobackward.15")
            }
            .buttonStyle(TVPillStyle(compact: true))
            .focused($focus, equals: .seekBack)

            Button {
                stepScrub(by: 15)
            } label: {
                Label("+15 秒", systemImage: "goforward.15")
            }
            .buttonStyle(TVPillStyle(compact: true))
            .focused($focus, equals: .seekForward)

            if !player.audioTracks.isEmpty {
                Button {
                    toggleDrawer(.audio)
                } label: {
                    Label(audioTitle, systemImage: "waveform")
                        .lineLimit(1)
                }
                .buttonStyle(TVPillStyle(selected: activeDrawer == .audio, compact: true))
                .focused($focus, equals: .audioMenu)
            }

            Button {
                toggleDrawer(.subtitle)
            } label: {
                Label(subTitle, systemImage: player.selectedSubtitleID == nil ? "captions.bubble" : "captions.bubble.fill")
                    .lineLimit(1)
            }
            .buttonStyle(TVPillStyle(selected: activeDrawer == .subtitle, compact: true))
            .focused($focus, equals: .subtitleMenu)

            if let next = nextEpisode {
                Button {
                    switchToEpisode(next)
                } label: {
                    Label("下一集", systemImage: "forward.end.fill")
                }
                .buttonStyle(TVPillStyle(compact: true))
                .focused($focus, equals: .nextEpisode)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .focusEffectDisabled()
        .focusSection()
    }

    @ViewBuilder
    private func trackDrawerView(_ drawer: ControlDrawer) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text(drawer == .audio ? "选择音轨" : "选择字幕")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(TVTheme.primaryText)
                if drawer == .subtitle, player.selectedSubtitleID != nil {
                    if player.isSubtitleAutoSynced {
                        Text(String(format: "已自动对齐 %+.1fs", player.subtitleDelay))
                            .font(.system(size: 18, weight: .semibold).monospacedDigit())
                            .foregroundStyle(TVTheme.accent)
                    } else if abs(player.subtitleDelay) > 0.01 {
                        Text(String(format: "手动偏移 %+.1fs", player.subtitleDelay))
                            .font(.system(size: 18, weight: .semibold).monospacedDigit())
                            .foregroundStyle(TVTheme.accent)
                    } else if player.hasSubtitleAutoSyncReference {
                        Text("自动对齐已就绪")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(TVTheme.secondaryText)
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    if drawer == .audio {
                        ForEach(player.audioTracks) { track in
                            Button {
                                player.selectAudioTrack(track.id)
                                scheduleAutoHideIfPlaying()
                            } label: {
                                Label(track.displayLabel, systemImage: track.id == player.selectedAudioID ? "checkmark.circle.fill" : "waveform")
                            }
                            .buttonStyle(TVPillStyle(selected: track.id == player.selectedAudioID, compact: true))
                            .focused($focus, equals: .audioTrack(track.id))
                        }
                    } else {
                        Button {
                            player.selectSubtitleTrack(nil)
                            scheduleAutoHideIfPlaying()
                        } label: {
                            Label("关闭字幕", systemImage: player.selectedSubtitleID == nil ? "checkmark.circle.fill" : "captions.bubble")
                        }
                        .buttonStyle(TVPillStyle(selected: player.selectedSubtitleID == nil, compact: true))
                        .focused($focus, equals: .subtitleOff)

                        ForEach(player.subtitleTracks) { track in
                            Button {
                                player.selectSubtitleTrack(track.id)
                                scheduleAutoHideIfPlaying()
                            } label: {
                                Label(track.displayLabel, systemImage: track.id == player.selectedSubtitleID ? "checkmark.circle.fill" : "captions.bubble.fill")
                            }
                            .buttonStyle(TVPillStyle(selected: track.id == player.selectedSubtitleID, compact: true))
                            .focused($focus, equals: .subtitleTrack(track.id))
                        }

                        if player.selectedSubtitleID != nil {
                            Button("-2s") {
                                player.adjustSubtitleDelay(by: -2.0)
                                scheduleAutoHideIfPlaying()
                            }
                            .buttonStyle(TVPillStyle(compact: true))
                            .focused($focus, equals: .subDelayMinus2)

                            Button("-0.5s") {
                                player.adjustSubtitleDelay(by: -0.5)
                                scheduleAutoHideIfPlaying()
                            }
                            .buttonStyle(TVPillStyle(compact: true))
                            .focused($focus, equals: .subDelayMinus)

                            if abs(player.subtitleDelay) > 0.01 || player.hasSubtitleAutoSyncReference {
                                Button(player.hasSubtitleAutoSyncReference && !player.isSubtitleAutoSynced ? "自动对齐" : "重置偏移") {
                                    player.resetSubtitleDelayAndEnableAutoSync()
                                    scheduleAutoHideIfPlaying()
                                }
                                .buttonStyle(TVPillStyle(selected: player.isSubtitleAutoSynced, compact: true))
                                .focused($focus, equals: .subDelayReset)
                            }

                            Button("+0.5s") {
                                player.adjustSubtitleDelay(by: 0.5)
                                scheduleAutoHideIfPlaying()
                            }
                            .buttonStyle(TVPillStyle(compact: true))
                            .focused($focus, equals: .subDelayPlus)

                            Button("+2s") {
                                player.adjustSubtitleDelay(by: 2.0)
                                scheduleAutoHideIfPlaying()
                            }
                            .buttonStyle(TVPillStyle(compact: true))
                            .focused($focus, equals: .subDelayPlus2)
                        }
                    }
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 4)
            }
            .focusEffectDisabled()
            .focusSection()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .background(Color(white: 0.08, opacity: 0.88), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        }
    }

    private func nextEpisodePrompt(_ next: LocalEpisodeItem) -> some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                Button {
                    switchToEpisode(next)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "forward.end.fill")
                        VStack(alignment: .leading, spacing: 2) {
                            Text("播放下一集")
                                .font(.callout.weight(.bold))
                            Text(next.cardCaption)
                                .font(.caption)
                                .lineLimit(1)
                        }
                    }
                }
                .buttonStyle(TVPillStyle(primary: true))
                .focusEffectDisabled()
                .focused($focus, equals: .promptNext)
                .padding(.trailing, 80)
                .padding(.bottom, 64)
            }
        }
    }

    private func errorPanel(_ message: String) -> some View {
        VStack(spacing: 22) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(TVTheme.accent)
            Text(item.title)
                .font(.title2.weight(.bold))
                .foregroundStyle(TVTheme.primaryText)
            Text(message)
                .font(.callout)
                .foregroundStyle(TVTheme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 680)
            HStack(spacing: 16) {
                Button("重试") {
                    Task { await preparePlayback() }
                }
                .buttonStyle(TVPillStyle(primary: true))
                .focusEffectDisabled()
                Button("返回") { dismiss() }
                    .buttonStyle(TVPillStyle())
                    .focusEffectDisabled()
            }
        }
        .padding(48)
        .background(TVTheme.panel, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(TVTheme.outline, lineWidth: 1)
        }
    }

    // MARK: - Playback Lifecycle & Remote Handling

    private func preparePlayback() async {
        cleanupSession()
        prepError = nil
        hudVisible = initialHUDVisibleForPreview
        activeDrawer = nil
        scrubPreviewTime = nil

        if initialHUDVisibleForPreview {
            focus = .scrubber
            return
        }

        guard let config = coordinator.nasConfig, let password = coordinator.loadPassword() else {
            prepError = SMBClientError.missingPassword.localizedDescription
            return
        }
        let episodeSnapshot = currentEpisode
        let itemID = item.id

        player.onProgressSample = { [weak coordinator] pos, dur in
            coordinator?.recordProgress(episode: episodeSnapshot, position: pos, duration: dur)
        }
        player.onTrackPreferenceChanged = { [weak coordinator] pref in
            coordinator?.saveTrackPreference(pref, for: itemID)
        }

        let (token, url) = SMBMPVStreamRegistry.shared.register(
            config: config,
            password: password,
            entry: episodeSnapshot.file
        )
        let alreadyCachedSubs = SMBStreamingProxy.shared.cachedExternalSubtitles(
            for: episodeSnapshot.file.sidecarSubtitles
        )
        streamToken = token
        stagedSubtitles = alreadyCachedSubs
        streamURL = url
        sessionGeneration = UUID()
        focus = .canvas

        // 外挂字幕在后台并发拉取并热注入，绝不阻塞视频秒开
        let sidecarSubs = episodeSnapshot.file.sidecarSubtitles
        if !sidecarSubs.isEmpty && alreadyCachedSubs.count < sidecarSubs.count {
            let activeToken = token
            subtitleStageTask = Task {
                let staged = await SMBStreamingProxy.shared.stageExternalSubtitles(
                    config: config,
                    password: password,
                    subtitles: sidecarSubs
                )
                guard !Task.isCancelled, streamToken == activeToken, !staged.isEmpty else { return }
                stagedSubtitles = staged
                player.attachExternalSubtitles(staged)
            }
        }
    }

    private func switchToEpisode(_ next: LocalEpisodeItem) {
        withAnimation(.easeOut(duration: 0.2)) {
            hudVisible = false
            activeDrawer = nil
            scrubPreviewTime = nil
        }
        currentEpisode = next
    }

    private func cleanupSession() {
        hideControlsTask?.cancel()
        commitSeekTask?.cancel()
        subtitleStageTask?.cancel()
        subtitleStageTask = nil
        player.shutdown()
        if let token = streamToken {
            SMBMPVStreamRegistry.shared.unregister(token: token)
            streamToken = nil
        }
        streamURL = nil
    }

    private func handleRemoteTouchActivity() {
        guard !hasFatalError else { return }
        if !isHUDShown {
            revealHUD(initialFocus: .scrubber, autoHide: true)
        } else {
            scheduleAutoHideIfPlaying()
        }
    }

    private func revealHUD(initialFocus: PlaybackFocus, autoHide: Bool) {
        withAnimation(.easeOut(duration: 0.2)) {
            hudVisible = true
        }
        DispatchQueue.main.async {
            self.focus = initialFocus
        }
        if autoHide {
            scheduleAutoHideIfPlaying()
        } else {
            hideControlsTask?.cancel()
        }
    }

    private func hideHUD() {
        hideControlsTask?.cancel()
        withAnimation(.easeOut(duration: 0.22)) {
            hudVisible = false
            activeDrawer = nil
            scrubPreviewTime = nil
        }
        DispatchQueue.main.async {
            self.focus = .canvas
        }
    }

    private func handleExitCommand() {
        if let drawer = activeDrawer {
            withAnimation(.easeOut(duration: 0.18)) {
                activeDrawer = nil
            }
            focus = (drawer == .audio) ? .audioMenu : .subtitleMenu
            scheduleAutoHideIfPlaying()
        } else if isHUDShown {
            if player.isPaused {
                dismiss()
            } else {
                hideHUD()
            }
        } else {
            dismiss()
        }
    }

    private func toggleDrawer(_ drawer: ControlDrawer) {
        withAnimation(.easeOut(duration: 0.18)) {
            if activeDrawer == drawer {
                activeDrawer = nil
            } else {
                activeDrawer = drawer
            }
        }
        if activeDrawer != nil {
            DispatchQueue.main.async {
                self.focusFirstItemInDrawer()
            }
        }
        scheduleAutoHideIfPlaying()
    }

    private func focusFirstItemInDrawer() {
        guard let drawer = activeDrawer else { return }
        switch drawer {
        case .audio:
            if let sel = player.selectedAudioID, player.audioTracks.contains(where: { $0.id == sel }) {
                focus = .audioTrack(sel)
            } else if let first = player.audioTracks.first {
                focus = .audioTrack(first.id)
            }
        case .subtitle:
            if let sel = player.selectedSubtitleID, player.subtitleTracks.contains(where: { $0.id == sel }) {
                focus = .subtitleTrack(sel)
            } else {
                focus = .subtitleOff
            }
        }
    }

    private func stepScrub(by baseDelta: Double) {
        let now = Date()
        if now.timeIntervalSince(lastScrubTimestamp) < 0.75 {
            consecutiveScrubCount += 1
        } else {
            consecutiveScrubCount = 1
        }
        lastScrubTimestamp = now

        // 连续快速按方向键自动提速（单次 ±15s，连续 4 次以上 ±30s，8 次以上 ±60s）
        let multiplier: Double = consecutiveScrubCount >= 8 ? 4 : (consecutiveScrubCount >= 4 ? 2 : 1)
        let delta = baseDelta * multiplier

        let base = scrubPreviewTime ?? player.currentTime
        let upper = max(player.duration, 0)
        let target = upper > 0 ? min(max(0, base + delta), upper) : max(0, base + delta)

        if !hudVisible {
            withAnimation(.easeOut(duration: 0.18)) { hudVisible = true }
        }
        scrubPreviewTime = target
        hideControlsTask?.cancel()

        commitSeekTask?.cancel()
        commitSeekTask = Task {
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            commitSeekNow(to: target)
        }
    }

    private func commitSeekNow(to target: Double) {
        commitSeekTask?.cancel()
        player.seek(to: target)
        withAnimation(.easeOut(duration: 0.2)) {
            scrubPreviewTime = nil
        }
        consecutiveScrubCount = 0
        scheduleAutoHideIfPlaying()
    }

    private func scheduleAutoHideIfPlaying() {
        hideControlsTask?.cancel()
        guard !player.isPaused, scrubPreviewTime == nil else { return }
        hideControlsTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, !player.isPaused, scrubPreviewTime == nil else { return }
            hideHUD()
        }
    }
}

/// 零默认白底高亮的裸按钮样式（专供全屏隐形遥控器捕获层与自绘进度条使用，彻底杜绝 tvOS 默认白底卡片遮挡画面）。
private struct TVBareButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}
