import AVKit
import OSLog
import SwiftUI

struct PlaybackScreen: View {
    let title: String
    let request: PlaybackRequest
    var startPosition: Double = 0
    let onStart: () -> Void
    var onProgress: ((Double, Double) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @StateObject private var playback = TVPlayback()

    @State private var retryCount = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let error = playback.error {
                VStack(spacing: 24) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 46, weight: .light))
                        .foregroundStyle(TVTheme.accent)
                    Text(title)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(TVTheme.primaryText)
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(TVTheme.secondaryText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 680)
                    HStack(spacing: 16) {
                        Button("重试") { retryCount += 1 }
                            .buttonStyle(TVPillStyle(primary: true))
                            .focusEffectDisabled()
                        Button("返回选集") { dismiss() }
                            .buttonStyle(TVPillStyle())
                            .focusEffectDisabled()
                    }
                    .padding(.top, 6)
                }
                .padding(52)
                .background(TVTheme.panel, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .strokeBorder(TVTheme.outline, lineWidth: 1)
                }
            } else {
                if playback.hasItem && playback.progress == nil {
                    AVKitPlayer(player: playback.player)
                        .ignoresSafeArea()
                        .transition(.opacity)
                }
                if let message = playback.progress {
                    HStack(spacing: 18) {
                        ProgressView()
                            .tint(TVTheme.accent)
                        Text(message)
                            .font(.system(size: 26, weight: .medium))
                            .foregroundStyle(TVTheme.primaryText)
                    }
                    .padding(.horizontal, 34)
                    .padding(.vertical, 22)
                    .background(TVTheme.panel.opacity(0.95), in: Capsule(style: .continuous))
                    .overlay {
                        Capsule(style: .continuous).strokeBorder(TVTheme.outline, lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.6), radius: 24, y: 10)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: playback.progress == nil)
        .onExitCommand { dismiss() }
        .task(id: retryCount) {
            await playback.open(request, title: title, startPosition: startPosition, onStart: onStart, onProgress: onProgress)
        }
        .onDisappear { playback.stop(onProgress: onProgress) }
    }
}

private struct AVKitPlayer: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }
}

private struct ReadyLine: Sendable {
    let candidate: PlaybackCandidate
    let asset: AVURLAsset
}

private enum ProbeResult: Sendable {
    case ready(ReadyLine)
    case failed(URL)
    case deadline
}

private enum LineSelection: Sendable {
    case ready(ReadyLine, excluding: Set<URL>)
    case unavailable(timedOut: [PlaybackCandidate])
}

/// 每次只使用一个播放器。自动选线并行检查媒体可播放性，随后观察实际起播和缓冲。
@MainActor
private final class TVPlayback: ObservableObject {
    @Published private(set) var player = AVPlayer()
    @Published private(set) var error: String?
    @Published private(set) var hasItem = false
    @Published private(set) var progress: String?
    private nonisolated static let logger = Logger(subsystem: "app.atp.player.tv", category: "Playback")
    private var stopped = false
    private var recordedStart = false

    func open(
        _ request: PlaybackRequest,
        title: String,
        startPosition: Double = 0,
        onStart: () -> Void,
        onProgress: ((Double, Double) -> Void)? = nil
    ) async {
        stopped = false
        recordedStart = false
        error = nil
        var remaining = request.candidates
        var timedOut: [PlaybackCandidate] = []
        var resume: (time: CMTime, duration: Double)?
        var appliedInitialSeek = startPosition < 5
        var triedMedia: Set<URL> = []
        progress = request.automatic && remaining.count > 1 ? "正在检测播放线路" : "正在打开 \(request.episode.name)"
        while (!remaining.isEmpty || !timedOut.isEmpty) && !stopped && !Task.isCancelled {
            let selected: ReadyLine
            if request.automatic && request.candidates.count > 1 && !remaining.isEmpty {
                let batch = Array(remaining.prefix(3))
                switch await Self.fastest(batch) {
                case .ready(let ready, let excluded):
                    selected = ready
                    remaining.removeAll { excluded.contains($0.episode.id) }
                case .unavailable(let late):
                    remaining.removeFirst(batch.count)
                    timedOut.append(contentsOf: late)
                    continue
                }
            } else {
                let candidate = remaining.isEmpty ? timedOut.removeFirst() : remaining.removeFirst()
                do {
                    selected = try await Self.resolve(candidate)
                } catch {
                    if request.automatic && request.candidates.count > 1 { continue }
                    if !stopped && !Task.isCancelled {
                        self.error = (error as? CatalogError)?.localizedDescription ?? CatalogError.unavailable.localizedDescription
                    }
                    return
                }
            }

            remaining.removeAll { $0.episode.id == selected.candidate.episode.id }
            guard !stopped && !Task.isCancelled else { return }
            guard triedMedia.insert(selected.asset.url).inserted else { continue }
            let line = selected.candidate.line
            progress = resume == nil ? "正在打开 \(request.episode.name) · \(line)" : "正在切换到 \(line)"
            let stream = AVPlayerItem(asset: selected.asset)
            stream.externalMetadata = [
                metadata(.commonIdentifierTitle, "\(title) · \(request.episode.name)"),
                metadata(.commonIdentifierDescription, "播放线路：\(line)")
            ]
            if player.status == .failed { player = AVPlayer() }
            player.replaceCurrentItem(with: stream)
            hasItem = true
            if let resume, !(await restore(resume, in: stream)) {
                Self.logger.info("线路无法恢复原进度：\(line, privacy: .public)")
                continue
            } else if !appliedInitialSeek {
                let target = CMTime(seconds: startPosition, preferredTimescale: 600)
                if await restore((target, .nan), in: stream) {
                    appliedInitialSeek = true
                }
            }
            guard !stopped && !Task.isCancelled else { return }
            let playbackTime = player.currentTime().seconds
            Self.logger.info("开始尝试线路：\(line, privacy: .public)，进度 \(playbackTime, privacy: .public) 秒")
            player.play()

            let startMark = resume?.time ?? (appliedInitialSeek && startPosition >= 5 ? CMTime(seconds: startPosition, preferredTimescale: 600) : .zero)
            guard await needsFallback(stream, line: line, from: startMark, onStart: onStart, onProgress: onProgress) else { return }
            Self.logger.info("线路起播失败或持续缓冲：\(line, privacy: .public)")
            let current = player.currentTime()
            if current.seconds.isFinite && current.seconds > (resume?.time.seconds ?? 0) {
                resume = (current, stream.duration.seconds)
            }
            player.pause()
            progress = "正在切换播放线路"
        }
        guard !stopped && !Task.isCancelled else { return }
        error = request.automatic ? "没有可继续播放的线路，可返回选集手动换线。" : "当前线路无法播放，可返回选集使用自动选线。"
        stop()
    }

    private nonisolated static func resolve(_ candidate: PlaybackCandidate) async throws -> ReadyLine {
        let address = try await KekeCatalog.shared.media(candidate.episode)
        return ReadyLine(candidate: candidate, asset: AVURLAsset(url: address))
    }

    private nonisolated static func fastest(_ candidates: [PlaybackCandidate]) async -> LineSelection {
        await withTaskGroup(of: ProbeResult.self) { group in
            for candidate in candidates {
                group.addTask {
                    let started = ContinuousClock.now
                    do {
                        let ready = try await resolve(candidate)
                        let playable = try await withTaskCancellationHandler {
                            try Task.checkCancellation()
                            return try await ready.asset.load(.isPlayable)
                        } onCancel: {
                            ready.asset.cancelLoading()
                        }
                        guard playable else { return .failed(candidate.episode.id) }
                        let elapsed = started.duration(to: ContinuousClock.now).components
                        let milliseconds = elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
                        logger.info("线路检测就绪：\(candidate.line, privacy: .public)，\(milliseconds, privacy: .public) 毫秒")
                        return .ready(ready)
                    } catch {
                        return .failed(candidate.episode.id)
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(6))
                return .deadline
            }
            defer { group.cancelAll() }
            var rejected: Set<URL> = []
            for await result in group {
                switch result {
                case .ready(let ready): return .ready(ready, excluding: rejected)
                case .failed(let id):
                    rejected.insert(id)
                    if rejected.count == candidates.count { return .unavailable(timedOut: []) }
                case .deadline:
                    return .unavailable(timedOut: candidates.filter { !rejected.contains($0.episode.id) })
                }
            }
            return .unavailable(timedOut: [])
        }
    }

    private func needsFallback(
        _ stream: AVPlayerItem,
        line: String,
        from start: CMTime,
        onStart: () -> Void,
        onProgress: ((Double, Double) -> Void)?
    ) async -> Bool {
        let clock = ContinuousClock()
        let openedAt = clock.now
        var waitingSince: ContinuousClock.Instant?
        var lastSavedAt = clock.now
        var started = false
        while !stopped && !Task.isCancelled && player.currentItem === stream {
            if stream.status == .failed || player.error != nil { return true }
            let current = player.currentTime().seconds
            let duration = stream.duration.seconds
            if started && duration.isFinite && duration > 0 && current >= duration - 0.2 {
                onProgress?(duration, duration)
                return false
            }
            if !started && current > start.seconds + 0.15 {
                started = true
                progress = nil
                if !recordedStart {
                    recordedStart = true
                    onStart()
                }
                Self.logger.info("线路已经出画：\(line, privacy: .public)，进度 \(current, privacy: .public) 秒")
            }
            if started && current.isFinite && duration.isFinite && duration > 10,
               lastSavedAt.duration(to: clock.now) >= .seconds(5) {
                lastSavedAt = clock.now
                onProgress?(current, duration)
            }
            if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                if waitingSince == nil { waitingSince = clock.now }
                if let waitingSince, waitingSince.duration(to: clock.now) >= .seconds(started ? 10 : 12) { return true }
            } else {
                waitingSince = nil
            }
            if !started && openedAt.duration(to: clock.now) >= .seconds(12) { return true }
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return false }
        }
        return false
    }

    private func restore(_ resume: (time: CMTime, duration: Double), in stream: AVPlayerItem) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(8)
        while clock.now < deadline && !stopped && !Task.isCancelled {
            if stream.status == .failed { return false }
            if stream.status == .readyToPlay {
                let duration = stream.duration.seconds
                if resume.duration.isFinite && duration.isFinite && abs(duration - resume.duration) > 15 { return false }
                if stream.seekableTimeRanges.contains(where: { $0.timeRangeValue.containsTime(resume.time) }) {
                    return await player.seek(to: resume.time, toleranceBefore: .zero, toleranceAfter: .zero)
                }
            }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return false }
        }
        return false
    }

    private func metadata(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value as NSString
        return item
    }

    func stop(onProgress: ((Double, Double) -> Void)? = nil) {
        if let item = player.currentItem {
            let current = player.currentTime().seconds
            let duration = item.duration.seconds
            if current.isFinite && duration.isFinite && duration > 10 && current > 1 {
                onProgress?(current, duration)
            }
        }
        stopped = true
        player.pause()
        player.replaceCurrentItem(with: nil)
        hasItem = false
    }
}
