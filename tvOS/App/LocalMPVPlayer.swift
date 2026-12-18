import AVFoundation
import AVKit
import CoreMedia
import Foundation
import Libmpv
import OSLog
import QuartzCore
import SwiftUI
import UIKit

/// 播放器内嵌/外挂轨道条目（音轨或字幕轨）。
struct PlayerMediaTrack: Identifiable, Hashable, Sendable {
    let id: Int
    let kind: String // "audio" | "sub"
    let title: String
    let lang: String
    let codec: String
    let channels: Int
    let isExternal: Bool
    let isSelected: Bool

    var displayLabel: String {
        let langName = lang.isEmpty ? "" : Self.localizedLanguage(lang)
        if kind == "audio" {
            let codecText = Self.friendlyCodec(codec)
            let chText = channels > 0 ? Self.friendlyChannels(channels) : ""
            let spec = [codecText, chText].filter { !$0.isEmpty }.joined(separator: " ")

            var parts: [String] = []
            let cleanedTitle = Self.compactAudioTitle(title)
            if !langName.isEmpty {
                parts.append(langName)
            }
            if !cleanedTitle.isEmpty && cleanedTitle != langName {
                parts.append(cleanedTitle)
            }
            if !spec.isEmpty {
                parts.append(spec)
            }
            if parts.isEmpty {
                parts.append("音轨 \(id)")
            }
            return parts.joined(separator: " · ")
        } else {
            var parts: [String] = []
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedTitle.isEmpty {
                parts.append(trimmedTitle.count > 18 ? String(trimmedTitle.prefix(17)) + "…" : trimmedTitle)
            } else if !langName.isEmpty {
                parts.append(langName)
            } else {
                parts.append("字幕 \(id)")
            }
            if isExternal {
                parts.append("外挂")
            } else if codec.lowercased().contains("pgs") || codec.lowercased().contains("hdmv") {
                parts.append("PGS")
            }
            return parts.joined(separator: " · ")
        }
    }

    /// 过滤蓝光原盘常见的冗长技术参数标题（如 `Dolby TrueHD Audio / 5.1 / 48 kHz / 1244 kbps / 16-bit`），保留有语义的音轨说明。
    private static func compactAudioTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let lower = trimmed.lowercased()
        if lower.contains("compatibility") {
            return "兼容轨"
        }
        if lower.contains("commentary") {
            return "评论音轨"
        }
        // 含斜杠码率/采样率拼接或纯编码名冗余信息时，交由标准 codec + 声道标签呈现
        if trimmed.contains("/") || lower.contains("khz") || lower.contains("kbps") || lower.contains("16-bit") || lower.contains("24-bit")
            || lower.hasPrefix("dolby ") || lower.hasPrefix("dts") || lower.hasPrefix("truehd") || lower.hasPrefix("surround") {
            return ""
        }
        return trimmed.count > 16 ? String(trimmed.prefix(15)) + "…" : trimmed
    }

    private static func localizedLanguage(_ code: String) -> String {
        switch code.lowercased() {
        case "zh", "zho", "chi", "zh-cn", "chs", "sc": "中文"
        case "zh-tw", "cht", "tc": "繁体中文"
        case "ja", "jpn": "日语"
        case "en", "eng": "英语"
        case "ko", "kor": "韩语"
        case "yue", "cantonese": "粤语"
        case "fr", "fra", "fre": "法语"
        case "de", "deu", "ger": "德语"
        case "it", "ita": "意大利语"
        default: code.uppercased()
        }
    }

    private static func friendlyCodec(_ codec: String) -> String {
        let lower = codec.lowercased()
        if lower.contains("truehd") { return "TrueHD" }
        if lower.contains("dts") { return "DTS" }
        if lower.contains("eac3") { return "DD+" }
        if lower.contains("ac3") { return "DD" }
        if lower.contains("flac") { return "FLAC" }
        if lower.contains("opus") { return "OPUS" }
        if lower.contains("aac") { return "AAC" }
        if lower.contains("pcm") { return "LPCM" }
        return codec.uppercased()
    }

    private static func friendlyChannels(_ ch: Int) -> String {
        switch ch {
        case 8: "7.1"
        case 6: "5.1"
        case 2: "2.0"
        case 1: "1.0"
        default: "\(ch)ch"
        }
    }
}

/// 视频章节节点（用于进度条标记与章节名称预览）。
struct PlayerChapter: Identifiable, Hashable, Sendable {
    let id: Int
    let title: String
    let time: Double
}

/// 修复 MoltenVK 偶发把 drawableSize 设为 1×1 引起画面闪烁或黑屏的问题（见 mpv #13651）。
final class MPVMetalLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            if Int(newValue.width) > 1 && Int(newValue.height) > 1 {
                super.drawableSize = newValue
            }
        }
    }
}

/// 驱动单一 MPVKit 播放引擎的控制器（Metal + VideoToolbox + libdovi DV→HDR10 + libass + avfoundation 多声道 LPCM + `atpsmb://` 零拷贝直连流）。
@MainActor
final class LocalMPVPlayerController: ObservableObject {
    @Published private(set) var isReady = false
    @Published private(set) var isPaused = false
    @Published private(set) var isBuffering = true
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var audioTracks: [PlayerMediaTrack] = []
    @Published private(set) var subtitleTracks: [PlayerMediaTrack] = []
    @Published private(set) var selectedAudioID: Int?
    @Published private(set) var selectedSubtitleID: Int?
    @Published private(set) var subtitleDelay: Double = 0
    @Published private(set) var isSubtitleAutoSynced = false
    @Published private(set) var hasSubtitleAutoSyncReference = false
    @Published private(set) var chapters: [PlayerChapter] = []
    @Published private(set) var didReachEOF = false
    @Published private(set) var errorMessage: String?

    var onProgressSample: ((Double, Double) -> Void)?
    var onTrackPreferenceChanged: ((LocalTrackPreference) -> Void)?

    /// 通过轻量锁保护底层 mpv 句柄，杜绝后台事件循环调用 `DispatchQueue.main.sync` 导致死锁。
    private let handleLock = NSLock()
    private nonisolated(unsafe) var _mpv: OpaquePointer?
    private nonisolated(unsafe) var _isShuttingDown = false
    private nonisolated(unsafe) var _trackRefreshScheduled = false
    private nonisolated(unsafe) var _autoSyncEngine: ExternalSubtitleAutoSyncEngine?
    private nonisolated(unsafe) var _autoSyncActivePath: String?
    private nonisolated(unsafe) var _secondaryRefTrackID: Int?
    private nonisolated(unsafe) var _manualSubtitleDelayOverride = false

    private let mpvQueue = DispatchQueue(label: "app.atp.mpv.events", qos: .userInitiated)
    private let logger = Logger(subsystem: "app.atp.player.tv", category: "LocalMPV")
    private var retainedMetalLayer: MPVMetalLayer?
    private var lastSavedTick: Date = .distantPast
    private var pendingExternalSubtitles: [(subtitle: LocalSubtitleFile, localURL: URL)] = []
    private var addedSubtitlePaths: Set<String> = []
    private var initialPreference = LocalTrackPreference()
    private var initialSeekSeconds: Double = 0
    private var appliedInitialSetup = false
    private weak var hostWindow: UIWindow?
    private var videoFPS: Float = 0
    private var videoIsHDR = false
    private var startTimestamp = Date()
    private var loggedFirstPlaybackTick = false

    private nonisolated func currentHandle() -> OpaquePointer? {
        handleLock.lock()
        defer { handleLock.unlock() }
        return _mpv
    }

    func attachAndStart(
        metalLayer: MPVMetalLayer,
        window: UIWindow?,
        streamURL: URL,
        startPosition: Double,
        externalSubtitles: [(subtitle: LocalSubtitleFile, localURL: URL)],
        preference: LocalTrackPreference
    ) {
        guard currentHandle() == nil else { return }

        self.retainedMetalLayer = metalLayer
        self.hostWindow = window
        self.initialSeekSeconds = startPosition
        self.pendingExternalSubtitles = externalSubtitles
        self.addedSubtitlePaths = []
        self.initialPreference = preference
        self.appliedInitialSetup = false
        self.isReady = false
        self.isPaused = false
        self.isBuffering = true
        self.didReachEOF = false
        self.currentTime = startPosition
        self.duration = 0
        self.subtitleDelay = 0
        self.isSubtitleAutoSynced = false
        self.hasSubtitleAutoSyncReference = false
        self.errorMessage = nil
        self.startTimestamp = Date()
        self.loggedFirstPlaybackTick = false

        handleLock.lock()
        _isShuttingDown = false
        _trackRefreshScheduled = false
        _autoSyncEngine = nil
        _autoSyncActivePath = nil
        _secondaryRefTrackID = nil
        _manualSubtitleDelayOverride = false
        handleLock.unlock()

        guard let handle = mpv_create() else {
            errorMessage = "无法初始化本地播放引擎"
            return
        }

        handleLock.lock()
        _mpv = handle
        handleLock.unlock()

        // 在后台专用队列初始化音频会话与 libmpv、注册 atpsmb:// 直连流并下发 loadfile，避免主线程卡顿或与 MoltenVK 互锁
        let rawHandle = UInt(bitPattern: handle)
        let urlString = streamURL.absoluteString
        let rawLayer = Unmanaged.passRetained(metalLayer).toOpaque()

        mpvQueue.async { [weak self] in
            defer {
                Unmanaged<MPVMetalLayer>.fromOpaque(rawLayer).release()
            }
            guard let self, let h = OpaquePointer(bitPattern: rawHandle) else { return }
            guard self.currentHandle() == h else { return }

            ProcessSignalProtection.ignoreSIGPIPE()
            self.configureAudioSession()

            var widVal = Int64(Int(bitPattern: rawLayer))
            _ = mpv_set_option(h, "wid", MPV_FORMAT_INT64, &widVal)

            #if DEBUG
            _ = mpv_request_log_messages(h, "warn")
            #else
            _ = mpv_request_log_messages(h, "warn")
            #endif

            self.setOption(h, "vo", "gpu-next")
            self.setOption(h, "gpu-api", "vulkan")
            self.setOption(h, "gpu-context", "moltenvk")
            self.setOption(h, "hwdec", "videotoolbox")
            self.setOption(h, "ao", "avfoundation")
            self.setOption(h, "audio-channels", "7.1,5.1,stereo")
            self.setOption(h, "video-rotate", "no")
            // 杜比视界 via libdovi + libplacebo 准确映射至 HDR10 输出（修正为 libplacebo 支持的 bt.2446a）
            self.setOption(h, "target-colorspace-hint", "yes")
            self.setOption(h, "tone-mapping", "bt.2446a")
            self.setOption(h, "sub-codepage", "auto")
            Self.applySubtitleFontOptions(to: h)
            self.setOption(h, "sub-auto", "no")
            self.setOption(h, "subs-match-os-language", "yes")
            self.setOption(h, "subs-fallback", "no")
            // 副字幕轨保持 100% 隐藏，仅在后台静默解码 MKV 内嵌原盘文字轨，用于自动校正外挂双语字幕时间轴偏差
            self.setOption(h, "secondary-sub-visibility", "no")
            // 默认仅自动匹配中文字幕，禁止 libmpv 擅自选入内嵌英文 PGS 字幕
            self.setOption(h, "slang", "zh-hans,zh-cn,zh,chi,zho,chs,sc,cmn,zh-hant,zh-tw,cht,tc")
            // 大体积蓝光原盘 MKV 走索引预读字幕，避免起播/拖动时暴力扫包
            self.setOption(h, "demuxer-mkv-subtitle-preroll", "index")
            self.setOption(h, "cache", "yes")
            self.setOption(h, "cache-secs", "20")
            self.setOption(h, "demuxer-readahead-secs", "15")
            self.setOption(h, "demuxer-max-bytes", "64MiB")
            self.setOption(h, "demuxer-max-back-bytes", "24MiB")
            self.setOption(h, "network-timeout", "20")
            self.setOption(h, "keep-open", "no")
            if startPosition >= 5 {
                self.setOption(h, "start", String(format: "%.2f", startPosition))
            }

            let initStatus = mpv_initialize(h)
            if initStatus < 0 {
                self.handleLock.lock()
                if self._mpv == h { self._mpv = nil }
                self.handleLock.unlock()
                mpv_terminate_destroy(h)
                Task { @MainActor [weak self] in
                    self?.errorMessage = "本地播放器启动失败（错误码 \(initStatus)）"
                }
                return
            }

            // 若初始化期间调用方已触发 shutdown()，立刻中止后续回调注册与 loadfile，交由排队的 mpv_terminate_destroy 清理
            guard self.currentHandle() == h else { return }

            let cbStatus = SMBMPVStreamRegistry.install(on: h)
            if cbStatus < 0 {
                self.logger.warning("mpv_stream_cb_add_ro status=\(cbStatus)")
            }

            mpv_observe_property(h, 1, "time-pos", MPV_FORMAT_DOUBLE)
            mpv_observe_property(h, 2, "duration", MPV_FORMAT_DOUBLE)
            mpv_observe_property(h, 3, "pause", MPV_FORMAT_FLAG)
            mpv_observe_property(h, 4, "paused-for-cache", MPV_FORMAT_FLAG)
            mpv_observe_property(h, 5, "eof-reached", MPV_FORMAT_FLAG)
            mpv_observe_property(h, 6, "track-list/count", MPV_FORMAT_INT64)
            mpv_observe_property(h, 7, "aid", MPV_FORMAT_INT64)
            mpv_observe_property(h, 8, "sid", MPV_FORMAT_INT64)
            mpv_observe_property(h, 9, "video-params/sig-peak", MPV_FORMAT_DOUBLE)
            mpv_observe_property(h, 10, "container-fps", MPV_FORMAT_DOUBLE)
            mpv_observe_property(h, 11, "secondary-sub-text", MPV_FORMAT_STRING)

            let ctx = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
            mpv_set_wakeup_callback(h, { rawCtx in
                guard let rawCtx else { return }
                let controller = Unmanaged<LocalMPVPlayerController>.fromOpaque(rawCtx).takeUnretainedValue()
                controller.drainEvents()
            }, ctx)

            self.runCommandAsync(on: h, cmd: "loadfile", args: [urlString, "replace"])
        }
    }

    /// 后台预读完成的外挂字幕热挂载：不阻塞视频秒开，下载完成后立即注入当前播放会话。
    func attachExternalSubtitles(_ items: [(subtitle: LocalSubtitleFile, localURL: URL)]) {
        guard !items.isEmpty else { return }
        if isReady {
            injectExternalSubtitlesNow(items)
        } else {
            let existingPaths = Set(pendingExternalSubtitles.map { $0.localURL.path })
            for item in items where !existingPaths.contains(item.localURL.path) {
                pendingExternalSubtitles.append(item)
            }
        }
    }

    func togglePause() {
        setFlag("pause", !isPaused)
    }

    func setPaused(_ paused: Bool) {
        setFlag("pause", paused)
    }

    func seek(to seconds: Double) {
        let clamped = min(max(0, seconds), max(duration, seconds))
        mpvQueue.async { [weak self] in
            self?._autoSyncEngine?.onUserSeek()
        }
        enqueueCommand("seek", args: [String(format: "%.2f", clamped), "absolute"])
        currentTime = clamped
    }

    func seekRelative(_ delta: Double) {
        mpvQueue.async { [weak self] in
            self?._autoSyncEngine?.onUserSeek()
        }
        enqueueCommand("seek", args: [String(format: "%.2f", delta), "relative"])
    }

    func selectAudioTrack(_ trackID: Int) {
        selectedAudioID = trackID
        mpvQueue.async { [weak self] in
            guard let self, let h = self.currentHandle() else { return }
            var val = Int64(trackID)
            mpv_set_property(h, "aid", MPV_FORMAT_INT64, &val)
            self.scheduleRefreshTracks()
        }
        emitTrackPreference()
    }

    func selectSubtitleTrack(_ trackID: Int?) {
        selectedSubtitleID = trackID
        isSubtitleAutoSynced = false
        mpvQueue.async { [weak self] in
            guard let self, let h = self.currentHandle() else { return }
            self._manualSubtitleDelayOverride = false
            self._autoSyncEngine?.reset()
            var zero: Double = 0
            mpv_set_property(h, "sub-delay", MPV_FORMAT_DOUBLE, &zero)
            if let trackID {
                var val = Int64(trackID)
                mpv_set_property(h, "sid", MPV_FORMAT_INT64, &val)
            } else {
                mpv_set_property_string(h, "sid", "no")
                mpv_set_property_string(h, "secondary-sid", "no")
                self._secondaryRefTrackID = nil
            }
            self.scheduleRefreshTracks()
        }
        subtitleDelay = 0
        emitTrackPreference()
    }

    func adjustSubtitleDelay(by delta: Double) {
        let next = (subtitleDelay + delta).rounded(toPlaces: 1)
        subtitleDelay = next
        isSubtitleAutoSynced = false
        mpvQueue.async { [weak self] in
            guard let self, let h = self.currentHandle() else { return }
            self._manualSubtitleDelayOverride = true
            if self._secondaryRefTrackID != nil {
                mpv_set_property_string(h, "secondary-sid", "no")
                self._secondaryRefTrackID = nil
            }
            var val = next
            mpv_set_property(h, "sub-delay", MPV_FORMAT_DOUBLE, &val)
        }
    }

    func resetSubtitleDelayAndEnableAutoSync() {
        subtitleDelay = 0
        isSubtitleAutoSynced = false
        mpvQueue.async { [weak self] in
            guard let self, let h = self.currentHandle() else { return }
            self._manualSubtitleDelayOverride = false
            self._autoSyncEngine?.reset()
            var zero: Double = 0
            mpv_set_property(h, "sub-delay", MPV_FORMAT_DOUBLE, &zero)
            self.scheduleRefreshTracks()
        }
    }

    func handleBackground() {
        setPaused(true)
        mpvQueue.async { [weak self] in
            guard let self, let h = self.currentHandle() else { return }
            mpv_set_property_string(h, "vid", "no")
        }
    }

    func handleForeground() {
        mpvQueue.async { [weak self] in
            guard let self, let h = self.currentHandle() else { return }
            mpv_set_property_string(h, "vid", "auto")
        }
    }

    func shutdown() {
        handleLock.lock()
        if _isShuttingDown {
            handleLock.unlock()
            return
        }
        _isShuttingDown = true
        let handle = _mpv
        _mpv = nil
        handleLock.unlock()

        if duration > 10 && currentTime > 1 {
            onProgressSample?(currentTime, duration)
        }
        resetDisplayCriteria()

        if let handle {
            mpv_set_wakeup_callback(handle, nil, nil)
            let rawHandle = UInt(bitPattern: handle)
            let layerRef = retainedMetalLayer
            retainedMetalLayer = nil
            mpvQueue.async {
                if let ptr = OpaquePointer(bitPattern: rawHandle) {
                    mpv_set_wakeup_callback(ptr, nil, nil)
                    mpv_terminate_destroy(ptr)
                }
                _ = layerRef
            }
        } else {
            retainedMetalLayer = nil
        }
    }

    // MARK: - Event Loop & Background Track Inspection (Zero Main-Thread Sync)

    nonisolated private func drainEvents() {
        mpvQueue.async { [weak self] in
            guard let self else { return }
            while true {
                guard let handle = self.currentHandle() else { break }
                guard let event = mpv_wait_event(handle, 0) else { break }
                let eventID = event.pointee.event_id
                if eventID == MPV_EVENT_NONE { break }

                switch eventID {
                case MPV_EVENT_LOG_MESSAGE:
                    if let msg = event.pointee.data?.assumingMemoryBound(to: mpv_event_log_message.self).pointee {
                        let prefix = String(cString: msg.prefix)
                        let level = String(cString: msg.level)
                        let text = String(cString: msg.text).trimmingCharacters(in: .newlines)
                        if !text.isEmpty {
                            self.logger.notice("mpv[\(prefix, privacy: .public)/\(level, privacy: .public)]: \(text, privacy: .public)")
                        }
                    }
                case MPV_EVENT_FILE_LOADED:
                    self.scheduleRefreshTracks()
                    self.refreshChaptersOnMPVQueue(handle)
                    Task { @MainActor [weak self] in
                        self?.onFileLoaded()
                    }
                case MPV_EVENT_END_FILE:
                    let endInfo = event.pointee.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                    let reason = endInfo?.reason
                    let errCode = endInfo?.error ?? 0
                    if reason == MPV_END_FILE_REASON_ERROR {
                        self.logger.error("mpv end-file error code=\(errCode) (\(String(cString: mpv_error_string(errCode)), privacy: .public))")
                    }
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if reason == MPV_END_FILE_REASON_EOF {
                            self.didReachEOF = true
                            if self.duration > 10 {
                                self.onProgressSample?(self.duration, self.duration)
                            }
                        } else if reason == MPV_END_FILE_REASON_ERROR {
                            self.isBuffering = false
                            self.errorMessage = "文件播放中断或编码暂无法解码，请检查时光机局域网连接"
                        }
                    }
                case MPV_EVENT_PROPERTY_CHANGE:
                    guard let prop = event.pointee.data?.assumingMemoryBound(to: mpv_event_property.self).pointee else { continue }
                    let name = String(cString: prop.name)
                    switch prop.format {
                    case MPV_FORMAT_DOUBLE:
                        if let val = prop.data?.assumingMemoryBound(to: Double.self).pointee {
                            Task { @MainActor [weak self] in self?.handleDoubleProperty(name, value: val) }
                        }
                    case MPV_FORMAT_FLAG:
                        if let val = prop.data?.assumingMemoryBound(to: Int32.self).pointee {
                            Task { @MainActor [weak self] in self?.handleFlagProperty(name, value: val != 0) }
                        }
                    case MPV_FORMAT_INT64:
                        if let val = prop.data?.assumingMemoryBound(to: Int64.self).pointee {
                            if name == "track-list/count" || name == "aid" || name == "sid" {
                                self.scheduleRefreshTracks()
                            }
                            Task { @MainActor [weak self] in self?.handleIntProperty(name, value: Int(val)) }
                        }
                    case MPV_FORMAT_STRING:
                        if name == "secondary-sub-text",
                           let cStr = prop.data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee {
                            let refText = String(cString: cStr)
                            self.handleSecondaryReferenceCueOnMPVQueue(handle: handle, text: refText)
                        }
                    default:
                        break
                    }
                default:
                    break
                }
            }
        }
    }

    private func onFileLoaded() {
        let elapsedMs = Int(Date().timeIntervalSince(startTimestamp) * 1000)
        logger.notice("LocalMPV FILE_LOADED in \(elapsedMs)ms")
        isReady = true
        isBuffering = false
        let pending = pendingExternalSubtitles
        pendingExternalSubtitles = []
        if !pending.isEmpty {
            injectExternalSubtitlesNow(pending)
        }
        applyInitialTrackPreferencesIfNeeded()
    }

    private func injectExternalSubtitlesNow(_ items: [(subtitle: LocalSubtitleFile, localURL: URL)]) {
        // 中英双语 / 简中 / 繁中优先排前，确保默认选入最优中文字幕
        let ordered = items.sorted { lhs, rhs in
            Self.externalSubtitlePriority(lhs.subtitle) > Self.externalSubtitlePriority(rhs.subtitle)
        }
        var commands: [(String, [String])] = []
        let hadPriorExternal = !addedSubtitlePaths.isEmpty
        for (idx, item) in ordered.enumerated() {
            let path = item.localURL.path
            guard !addedSubtitlePaths.contains(path) else { continue }
            addedSubtitlePaths.insert(path)
            let isPreferredChinese = Self.externalSubtitlePriority(item.subtitle) > 0
            let shouldSelect = (!hadPriorExternal && idx == 0 && !initialPreference.subtitleDisabled && isPreferredChinese)
            let mode = shouldSelect ? "select" : "auto"
            let label = item.subtitle.languageLabel
            if isPreferredChinese {
                commands.append(("sub-add", [path, mode, label, "zh"]))
            } else {
                commands.append(("sub-add", [path, mode, label]))
            }
        }
        guard !commands.isEmpty else { return }
        mpvQueue.async { [weak self] in
            guard let self, let h = self.currentHandle() else { return }
            for (cmd, args) in commands {
                self.runCommandAsync(on: h, cmd: cmd, args: args)
            }
            self.scheduleRefreshTracks()
        }
    }

    private func applyInitialTrackPreferencesIfNeeded() {
        guard !appliedInitialSetup, !audioTracks.isEmpty || !subtitleTracks.isEmpty else { return }
        appliedInitialSetup = true
        if let prefLang = initialPreference.audioLanguage, !prefLang.isEmpty,
           let matchedAudio = audioTracks.first(where: { $0.lang.lowercased() == prefLang.lowercased() }),
           matchedAudio.id != selectedAudioID {
            selectAudioTrack(matchedAudio.id)
        }
        if initialPreference.subtitleDisabled {
            if selectedSubtitleID != nil {
                selectSubtitleTrack(nil)
            }
            return
        }
        // 若用户显式保存过某语种字幕偏好且命中轨道，优先尊重；否则一律默认选中最优中文字幕
        if let prefSubLang = initialPreference.subtitleLanguage, !prefSubLang.isEmpty,
           let matchedSub = subtitleTracks.first(where: { $0.lang.lowercased() == prefSubLang.lowercased() || $0.title.localizedCaseInsensitiveContains(prefSubLang) }) {
            if matchedSub.id != selectedSubtitleID {
                selectSubtitleTrack(matchedSub.id)
            }
            return
        }
        if let bestChineseID = Self.preferredChineseSubtitleTrackID(from: subtitleTracks) {
            if bestChineseID != selectedSubtitleID {
                selectSubtitleTrack(bestChineseID)
            }
        } else if let currentID = selectedSubtitleID,
                  let currentTrack = subtitleTracks.first(where: { $0.id == currentID }),
                  Self.isExplicitlyNonChinese(currentTrack) {
            // 没有任何中文字幕时，不强行弹出英文/外文字幕（用户可在字幕菜单手动开启）
            selectSubtitleTrack(nil)
        }
    }

    /// 为 libmpv / libass 准备内嵌的开源中文字体（Noto Sans SC Medium，标准 OpenType CFF，覆盖简繁中英日 30,890 字形）。
    /// tvOS 26+ 将系统 PingFang 迁移为私有 `hvgl` 矢量表的 `PingFangUI.ttc`，FreeType/libass 无法打开，
    /// 会导致 CoreText 每遇到一个汉字重试打开 59 MB 文件 12 次（既变方块又严重卡顿）。
    /// 启用 `sub-font-provider=none` + 内嵌 `subfont.ttf` / `sub-fonts-dir` 可彻底绕过损坏系统字体，同时完整保留 MKV 内嵌特效字体。
    nonisolated static func prepareSubtitleFontConfigDirectory() -> (configDir: String, fontsDir: String)? {
        let bundledFontURL = Bundle.main.url(forResource: "NotoSansSC-Medium", withExtension: "otf")
            ?? Bundle(for: LocalMPVPlayerController.self).url(forResource: "NotoSansSC-Medium", withExtension: "otf")
        guard let fontURL = bundledFontURL, FileManager.default.fileExists(atPath: fontURL.path) else {
            return nil
        }
        let fm = FileManager.default
        let cachesRoot = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let configDir = cachesRoot.appendingPathComponent("MPVSubtitleConfig", isDirectory: true)
        let fontsDir = configDir.appendingPathComponent("fonts", isDirectory: true)
        do {
            try fm.createDirectory(at: fontsDir, withIntermediateDirectories: true)
            let targets: [URL] = [
                configDir.appendingPathComponent("subfont.ttf"),
                fontsDir.appendingPathComponent("NotoSansSC-Medium.otf")
            ]
            for linkURL in targets {
                let existingDest = try? fm.destinationOfSymbolicLink(atPath: linkURL.path)
                if existingDest == fontURL.path {
                    continue
                }
                if fm.fileExists(atPath: linkURL.path) || existingDest != nil {
                    try? fm.removeItem(at: linkURL)
                }
                do {
                    try fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: fontURL.path)
                } catch {
                    try? fm.copyItem(at: fontURL, to: linkURL)
                }
            }
            return (configDir.path, fontsDir.path)
        } catch {
            return nil
        }
    }

    nonisolated static func applySubtitleFontOptions(to handle: OpaquePointer) {
        _ = mpv_set_option_string(handle, "embeddedfonts", "yes")
        if let paths = prepareSubtitleFontConfigDirectory() {
            _ = mpv_set_option_string(handle, "config", "yes")
            _ = mpv_set_option_string(handle, "config-dir", paths.configDir)
            _ = mpv_set_option_string(handle, "sub-fonts-dir", paths.fontsDir)
            _ = mpv_set_option_string(handle, "sub-font-provider", "none")
            _ = mpv_set_option_string(handle, "sub-font", "Noto Sans SC Medium")
            _ = mpv_set_option_string(handle, "osd-fonts-dir", paths.fontsDir)
            _ = mpv_set_option_string(handle, "osd-font-provider", "none")
            _ = mpv_set_option_string(handle, "osd-font", "Noto Sans SC Medium")
        } else {
            _ = mpv_set_option_string(handle, "sub-font", "Hiragino Sans")
        }
    }

    /// 跨外挂与内嵌轨道统一计算中文默认字幕优先级：外挂中英/简中 > 外挂繁中 > 无标签外挂 > 内嵌简中/双语 > 内嵌繁中；绝不自动选中英文字幕。
    nonisolated static func preferredChineseSubtitleTrackID(from tracks: [PlayerMediaTrack]) -> Int? {
        var bestID: Int?
        var bestScore = 0
        for track in tracks where track.kind == "sub" {
            let score = subtitleChineseScore(for: track)
            if score > bestScore {
                bestScore = score
                bestID = track.id
            }
        }
        return bestID
    }

    nonisolated private static func externalSubtitlePriority(_ sub: LocalSubtitleFile) -> Int {
        let combined = "\(sub.languageLabel) \(sub.fileName)".lowercased()
        if combined.contains("中英") || combined.contains("双语") || combined.contains("双字") || combined.contains("chs-eng") || combined.contains("chs.eng") {
            return 100
        }
        if combined.contains("简体") || combined.contains("简中") || combined.contains(".chs") || combined.contains(".sc") || combined.contains("zh-cn") || combined.contains("hans") {
            return 96
        }
        if combined.contains("中文") || combined.contains("繁体") || combined.contains("繁中") || combined.contains(".cht") || combined.contains(".tc") || combined.contains("zh-tw") || combined.contains("hant") {
            return 92
        }
        if combined.contains("英文") || combined.contains(".eng") || combined.contains(".en.") || combined.contains("日语") || combined.contains(".jpn") {
            return 0
        }
        // 未标语种的外挂字幕（如 Yellowstone...ass）默认按外挂优先候选
        return 85
    }

    nonisolated private static func subtitleChineseScore(for track: PlayerMediaTrack) -> Int {
        let lang = track.lang.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let title = track.title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = "\(lang) \(title)"

        let zhLangCodes: Set<String> = ["zh", "chi", "zho", "zh-cn", "zh-tw", "zh-hk", "zh-hans", "zh-hant", "chs", "cht", "sc", "tc", "cmn"]
        let hasZhLang = zhLangCodes.contains(lang) || lang.hasPrefix("zh-") || lang.hasPrefix("zh_")
        let hasZhTitle = combined.contains("中") || combined.contains("简") || combined.contains("繁")
            || combined.contains("双语") || combined.contains("双字") || combined.contains("国语")
            || combined.contains("chinese") || combined.contains("mandarin")
            || combined.contains("hans") || combined.contains("hant")
            || combined.contains("chs") || combined.contains("cht")

        let isSimplifiedOrBilingual = combined.contains("简") || combined.contains("中英") || combined.contains("双语")
            || combined.contains("双字") || combined.contains("chs") || combined.contains("hans") || lang == "zh-cn" || lang == "sc"

        if hasZhLang || hasZhTitle {
            if track.isExternal {
                return isSimplifiedOrBilingual ? 100 : 95
            }
            return isSimplifiedOrBilingual ? 80 : 75
        }

        if track.isExternal && !isExplicitlyNonChinese(track) {
            return 85
        }
        return 0
    }

    nonisolated private static func isExplicitlyNonChinese(_ track: PlayerMediaTrack) -> Bool {
        let lang = track.lang.lowercased()
        let title = track.title.lowercased()
        let nonZhLangs: Set<String> = ["en", "eng", "ja", "jpn", "ko", "kor", "fr", "fra", "fre", "de", "deu", "ger", "es", "spa", "it", "ita", "pt", "por", "ru", "rus"]
        if nonZhLangs.contains(lang) { return true }
        if title.contains("english") || title.contains("英文") || title.contains("日语") || title.contains("japanese") || title.contains("korean") {
            return true
        }
        return false
    }

    private func handleDoubleProperty(_ name: String, value: Double) {
        switch name {
        case "time-pos":
            currentTime = value
            if !loggedFirstPlaybackTick && value > 0.05 {
                loggedFirstPlaybackTick = true
                let elapsedMs = Int(Date().timeIntervalSince(startTimestamp) * 1000)
                logger.notice("LocalMPV first playback tick (\(String(format: "%.2f", value))s) in \(elapsedMs)ms")
            }
            if isBuffering && isReady && value > 0.05 {
                isBuffering = false
            }
            if Date().timeIntervalSince(lastSavedTick) >= 5 && duration > 10 {
                lastSavedTick = Date()
                onProgressSample?(value, duration)
            }
        case "duration":
            duration = value
        case "video-params/sig-peak":
            videoIsHDR = value > 1.05
            updateDisplayCriteria()
        case "container-fps":
            videoFPS = Float(value)
            updateDisplayCriteria()
        default:
            break
        }
    }

    private func handleFlagProperty(_ name: String, value: Bool) {
        switch name {
        case "pause":
            isPaused = value
            if value && duration > 10 && currentTime > 1 {
                onProgressSample?(currentTime, duration)
            }
        case "paused-for-cache":
            isBuffering = value
        case "eof-reached":
            if value {
                didReachEOF = true
                if duration > 10 { onProgressSample?(duration, duration) }
            }
        default:
            break
        }
    }

    private func handleIntProperty(_ name: String, value: Int) {
        switch name {
        case "aid":
            selectedAudioID = value > 0 ? value : nil
        case "sid":
            selectedSubtitleID = value > 0 ? value : nil
        default:
            break
        }
    }

    /// 合并高频轨道变更通知，全部在 mpvQueue 读取后一次性发布到主线程，杜绝主线程同步 IPC 堆积。
    nonisolated private func scheduleRefreshTracks() {
        handleLock.lock()
        if _trackRefreshScheduled {
            handleLock.unlock()
            return
        }
        _trackRefreshScheduled = true
        handleLock.unlock()

        mpvQueue.asyncAfter(deadline: .now() + .milliseconds(40)) { [weak self] in
            guard let self else { return }
            self.handleLock.lock()
            self._trackRefreshScheduled = false
            let handle = self._mpv
            self.handleLock.unlock()
            guard let handle else { return }

            var count: Int64 = 0
            guard mpv_get_property(handle, "track-list/count", MPV_FORMAT_INT64, &count) >= 0, count > 0 else { return }

            var audios: [PlayerMediaTrack] = []
            var subs: [PlayerMediaTrack] = []
            var externalPathBySubID: [Int: String] = [:]
            var selAudio: Int?
            var selSub: Int?
            for idx in 0..<Int(count) {
                let prefix = "track-list/\(idx)"
                guard let type = self.getString(handle, "\(prefix)/type"), (type == "audio" || type == "sub") else { continue }
                let id = self.getInt(handle, "\(prefix)/id") ?? (idx + 1)
                let title = self.getString(handle, "\(prefix)/title") ?? ""
                let lang = self.getString(handle, "\(prefix)/lang") ?? ""
                let codec = self.getString(handle, "\(prefix)/codec") ?? ""
                let channels = self.getInt(handle, "\(prefix)/demux-channel-count") ?? 0
                let isExternal = self.getFlag(handle, "\(prefix)/external")
                let isSelected = self.getFlag(handle, "\(prefix)/selected")
                if type == "sub", isExternal, let extPath = self.getString(handle, "\(prefix)/external-filename"), !extPath.isEmpty {
                    externalPathBySubID[id] = extPath
                }
                let track = PlayerMediaTrack(
                    id: id,
                    kind: type,
                    title: title,
                    lang: lang,
                    codec: codec,
                    channels: channels,
                    isExternal: isExternal,
                    isSelected: isSelected
                )
                if type == "audio" {
                    audios.append(track)
                    if isSelected { selAudio = id }
                } else {
                    subs.append(track)
                    if isSelected { selSub = id }
                }
            }

            let hasAutoRef = self.configureSecondarySubtitleAutoSyncOnMPVQueue(
                handle: handle,
                subs: subs,
                selectedSubID: selSub,
                externalPathBySubID: externalPathBySubID
            )

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.audioTracks = audios
                self.subtitleTracks = subs
                self.hasSubtitleAutoSyncReference = hasAutoRef
                if let selAudio { self.selectedAudioID = selAudio }
                self.selectedSubtitleID = selSub
                if self.isReady {
                    self.applyInitialTrackPreferencesIfNeeded()
                }
            }
        }
    }

    /// 若当前主字幕为带英文双语对白的外挂文本字幕，且 MKV 原盘内置了精准同步的英文文本轨（SRT/ASS），
    /// 则在后台静默开启隐藏副轨（`secondary-sub-visibility=no`），实时对齐外挂字幕时间轴并自动追踪跨段落漂移。
    nonisolated private func configureSecondarySubtitleAutoSyncOnMPVQueue(
        handle: OpaquePointer,
        subs: [PlayerMediaTrack],
        selectedSubID: Int?,
        externalPathBySubID: [Int: String]
    ) -> Bool {
        func detachSecondary() {
            if _secondaryRefTrackID != nil {
                mpv_set_property_string(handle, "secondary-sid", "no")
                _secondaryRefTrackID = nil
            }
        }

        guard let selectedSubID,
              let primaryTrack = subs.first(where: { $0.id == selectedSubID }),
              primaryTrack.isExternal,
              let extPath = externalPathBySubID[selectedSubID],
              !extPath.isEmpty else {
            detachSecondary()
            _autoSyncEngine = nil
            _autoSyncActivePath = nil
            return false
        }

        // 查找 MKV 内嵌文本参考轨（优先非 SDH 的英文 subrip/ass/srt/webvtt，跳过 PGS/VobSub 位图轨）
        let textCodecs: Set<String> = ["subrip", "srt", "ass", "ssa", "webvtt", "mov_text", "text"]
        let refCandidates = subs.filter { track in
            !track.isExternal && track.id != selectedSubID && textCodecs.contains(track.codec.lowercased())
        }
        guard let refTrack = refCandidates.max(by: { lhs, rhs in
            Self.referenceTrackPriority(lhs) < Self.referenceTrackPriority(rhs)
        }) else {
            detachSecondary()
            _autoSyncEngine = nil
            _autoSyncActivePath = nil
            return false
        }

        if _autoSyncActivePath != extPath {
            if let engine = ExternalSubtitleAutoSyncEngine(fileURL: URL(fileURLWithPath: extPath)),
               engine.hasEnglishReferenceCues {
                _autoSyncEngine = engine
                _autoSyncActivePath = extPath
                logger.notice("AutoSync indexed \(engine.cueCount) cues for \(URL(fileURLWithPath: extPath).lastPathComponent, privacy: .public)")
            } else {
                _autoSyncEngine = nil
                _autoSyncActivePath = extPath
            }
        }

        guard _autoSyncEngine != nil else {
            detachSecondary()
            return false
        }

        if !_manualSubtitleDelayOverride {
            if _secondaryRefTrackID != refTrack.id {
                var refVal = Int64(refTrack.id)
                mpv_set_property(handle, "secondary-sid", MPV_FORMAT_INT64, &refVal)
                _secondaryRefTrackID = refTrack.id
                logger.notice("AutoSync attached hidden secondary-sid=\(refTrack.id) (\(refTrack.codec, privacy: .public)/\(refTrack.lang, privacy: .public))")
            }
        } else {
            detachSecondary()
        }
        return true
    }

    nonisolated private static func referenceTrackPriority(_ track: PlayerMediaTrack) -> Int {
        let lang = track.lang.lowercased()
        let title = track.title.lowercased()
        var score = 10
        if lang == "eng" || lang == "en" { score += 50 }
        if title.contains("sdh") || title.contains("forced") || title.contains("sign") || title.contains("commentary") {
            score -= 20
        }
        if track.codec.lowercased() == "subrip" || track.codec.lowercased() == "srt" {
            score += 10
        }
        return score
    }

    nonisolated private func handleSecondaryReferenceCueOnMPVQueue(handle: OpaquePointer, text: String) {
        guard !_manualSubtitleDelayOverride, let engine = _autoSyncEngine else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var refStart: Double = -1
        guard mpv_get_property(handle, "secondary-sub-start", MPV_FORMAT_DOUBLE, &refStart) >= 0,
              refStart.isFinite, refStart >= 0 else {
            return
        }
        if let updatedDelay = engine.ingestReferenceCue(text: trimmed, startTime: refStart) {
            var delayVal = updatedDelay
            mpv_set_property(handle, "sub-delay", MPV_FORMAT_DOUBLE, &delayVal)
            logger.notice("AutoSync locked sub-delay=\(String(format: "%+.1f", updatedDelay))s at t=\(String(format: "%.2f", refStart))s")
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.subtitleDelay = updatedDelay
                self.isSubtitleAutoSynced = true
            }
        }
    }

    nonisolated private func refreshChaptersOnMPVQueue(_ handle: OpaquePointer) {
        var count: Int64 = 0
        guard mpv_get_property(handle, "chapter-list/count", MPV_FORMAT_INT64, &count) >= 0, count > 0 else {
            Task { @MainActor [weak self] in self?.chapters = [] }
            return
        }
        var list: [PlayerChapter] = []
        for idx in 0..<Int(count) {
            let title = getString(handle, "chapter-list/\(idx)/title") ?? "章节 \(idx + 1)"
            var time: Double = 0
            mpv_get_property(handle, "chapter-list/\(idx)/time", MPV_FORMAT_DOUBLE, &time)
            list.append(PlayerChapter(id: idx, title: title, time: time))
        }
        let snapshot = list
        Task { @MainActor [weak self] in
            self?.chapters = snapshot
        }
    }

    private func emitTrackPreference() {
        let selectedAudio = audioTracks.first { $0.id == selectedAudioID }
        let selectedSub = subtitleTracks.first { $0.id == selectedSubtitleID }
        let pref = LocalTrackPreference(
            audioLanguage: selectedAudio?.lang,
            audioTitleHint: selectedAudio?.title,
            subtitleDisabled: selectedSubtitleID == nil,
            subtitleLanguage: selectedSub?.lang.isEmpty == false ? selectedSub?.lang : selectedSub?.title,
            preferExternalSubtitle: selectedSub?.isExternal ?? true
        )
        onTrackPreferenceChanged?(pref)
    }

    // MARK: - tvOS Display Criteria & Audio Session

    nonisolated private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
    }

    private func updateDisplayCriteria() {
        #if os(tvOS) && !targetEnvironment(simulator)
        guard let displayManager = hostWindow?.avDisplayManager, videoFPS > 10 else { return }
        let extensions: [CFString: Any] = videoIsHDR
            ? [
                kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_2020,
                kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ,
                kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020
            ]
            : [
                kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_709_2,
                kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_ITU_R_709_2,
                kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2
            ]
        var formatDesc: CMFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMVideoCodecType_HEVC,
            width: 3840,
            height: 2160,
            extensions: extensions as CFDictionary,
            formatDescriptionOut: &formatDesc
        )
        if status == noErr, let formatDesc {
            displayManager.preferredDisplayCriteria = AVDisplayCriteria(refreshRate: videoFPS, formatDescription: formatDesc)
        }
        #endif
    }

    private func resetDisplayCriteria() {
        #if os(tvOS) && !targetEnvironment(simulator)
        hostWindow?.avDisplayManager.preferredDisplayCriteria = nil
        #endif
    }

    // MARK: - Low-level libmpv helpers (Thread-Safe on mpvQueue)

    nonisolated private func setOption(_ handle: OpaquePointer, _ name: String, _ value: String) {
        let status = mpv_set_option_string(handle, name, value)
        if status < 0 {
            logger.warning("mpv option \(name, privacy: .public)=\(value, privacy: .public) status=\(status)")
        }
    }

    private func setFlag(_ name: String, _ value: Bool) {
        mpvQueue.async { [weak self] in
            guard let self, let h = self.currentHandle() else { return }
            var flag: Int32 = value ? 1 : 0
            mpv_set_property(h, name, MPV_FORMAT_FLAG, &flag)
        }
    }

    nonisolated private func getString(_ handle: OpaquePointer, _ name: String) -> String? {
        guard let cstr = mpv_get_property_string(handle, name) else { return nil }
        defer { mpv_free(cstr) }
        return String(cString: cstr)
    }

    nonisolated private func getInt(_ handle: OpaquePointer, _ name: String) -> Int? {
        var val: Int64 = 0
        guard mpv_get_property(handle, name, MPV_FORMAT_INT64, &val) >= 0 else { return nil }
        return Int(val)
    }

    nonisolated private func getFlag(_ handle: OpaquePointer, _ name: String) -> Bool {
        var val: Int32 = 0
        guard mpv_get_property(handle, name, MPV_FORMAT_FLAG, &val) >= 0 else { return false }
        return val != 0
    }

    private func enqueueCommand(_ cmd: String, args: [String] = []) {
        mpvQueue.async { [weak self] in
            guard let self, let h = self.currentHandle() else { return }
            self.runCommandAsync(on: h, cmd: cmd, args: args)
        }
    }

    nonisolated private func runCommandAsync(on handle: OpaquePointer, cmd: String, args: [String] = []) {
        var cStrings: [UnsafePointer<CChar>?] = ([cmd] + args).map { UnsafePointer<CChar>(strdup($0)) }
        cStrings.append(nil)
        defer {
            for p in cStrings where p != nil { free(UnsafeMutablePointer(mutating: p!)) }
        }
        _ = mpv_command_async(handle, 0, &cStrings)
    }
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let factor = pow(10.0, Double(places))
        return (self * factor).rounded() / factor
    }
}

/// 将 MPVMetalLayer 宿主视图桥接到 SwiftUI，并在窗口层挂载非侵入式 Siri Remote 轻触监听器。
struct LocalMPVVideoSurface: UIViewControllerRepresentable {
    let controller: LocalMPVPlayerController
    let streamURL: URL
    let startPosition: Double
    let externalSubtitles: [(subtitle: LocalSubtitleFile, localURL: URL)]
    let preference: LocalTrackPreference
    var onRemoteTouch: (() -> Void)? = nil

    func makeUIViewController(context: Context) -> LocalMPVHostViewController {
        let vc = LocalMPVHostViewController()
        vc.controller = controller
        vc.streamURL = streamURL
        vc.startPosition = startPosition
        vc.externalSubtitles = externalSubtitles
        vc.preference = preference
        vc.onRemoteTouch = onRemoteTouch
        return vc
    }

    func updateUIViewController(_ uiViewController: LocalMPVHostViewController, context: Context) {
        uiViewController.onRemoteTouch = onRemoteTouch
    }
}

/// 监听 Siri Remote 触控板轻触（`UITouch.TouchType.indirect`），绝不截断点击与滑动，仅通知播放页唤出或续期控制栏。
private final class TVRemoteTouchWakeRecognizer: UIGestureRecognizer {
    var onTouchActivity: (() -> Void)?
    private var lastNotifyTime: CFTimeInterval = 0

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        notifyThrottled()
        state = .failed
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        notifyThrottled()
        state = .failed
    }

    private func notifyThrottled() {
        let now = CACurrentMediaTime()
        guard now - lastNotifyTime >= 0.15 else { return }
        lastNotifyTime = now
        onTouchActivity?()
    }
}

final class LocalMPVHostViewController: UIViewController, UIGestureRecognizerDelegate {
    var controller: LocalMPVPlayerController?
    var streamURL: URL?
    var startPosition: Double = 0
    var externalSubtitles: [(subtitle: LocalSubtitleFile, localURL: URL)] = []
    var preference = LocalTrackPreference()
    var onRemoteTouch: (() -> Void)? {
        didSet { touchWakeRecognizer.onTouchActivity = onRemoteTouch }
    }

    private let metalLayer = MPVMetalLayer()
    private let touchWakeRecognizer = TVRemoteTouchWakeRecognizer()
    private weak var attachedTouchWindow: UIWindow?
    private var started = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let initialBounds = view.bounds.isEmpty ? UIScreen.main.bounds : view.bounds
        metalLayer.frame = initialBounds
        metalLayer.contentsScale = UIScreen.main.nativeScale
        metalLayer.framebufferOnly = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        view.layer.addSublayer(metalLayer)

        touchWakeRecognizer.delegate = self
        touchWakeRecognizer.onTouchActivity = onRemoteTouch

        NotificationCenter.default.addObserver(self, selector: #selector(didEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(willEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        installRemoteTouchRecognizerIfNeeded()
        startIfNeeded()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        detachRemoteTouchRecognizer()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if !view.bounds.isEmpty {
            metalLayer.frame = view.bounds
        }
        if view.window != nil {
            installRemoteTouchRecognizerIfNeeded()
            startIfNeeded()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    private func installRemoteTouchRecognizerIfNeeded() {
        guard let window = view.window else { return }
        if attachedTouchWindow === window { return }
        detachRemoteTouchRecognizer()
        window.addGestureRecognizer(touchWakeRecognizer)
        attachedTouchWindow = window
    }

    private func detachRemoteTouchRecognizer() {
        if let w = attachedTouchWindow {
            w.removeGestureRecognizer(touchWakeRecognizer)
            attachedTouchWindow = nil
        }
    }

    private func startIfNeeded() {
        guard !started, let controller, let streamURL else { return }
        started = true
        if !view.bounds.isEmpty {
            metalLayer.frame = view.bounds
        }
        controller.attachAndStart(
            metalLayer: metalLayer,
            window: view.window,
            streamURL: streamURL,
            startPosition: startPosition,
            externalSubtitles: externalSubtitles,
            preference: preference
        )
    }

    @objc private func didEnterBackground() {
        Task { @MainActor in controller?.handleBackground() }
    }

    @objc private func willEnterForeground() {
        Task { @MainActor in controller?.handleForeground() }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        let recognizer = touchWakeRecognizer
        let window = attachedTouchWindow
        if let window {
            DispatchQueue.main.async {
                window.removeGestureRecognizer(recognizer)
            }
        }
    }
}

// MARK: - Live External Subtitle Auto-Sync Engine (Matches Bilingual External ASS/SRT Against MKV Reference Subtitles)

/// 外挂双语字幕自动时间轴同步引擎：
/// - 毫秒级解析外挂 `.ass`/`.ssa`/`.srt`/`.vtt` 中的英文对白时间戳；
/// - 播放中监听原盘内嵌隐藏英文字幕轨（`secondary-sub-text` + `secondary-sub-start`），
///   在 ±45 秒窗口内做词元重叠与短语唯一性匹配，自动锁定 `sub-delay`；
/// - 支持起播首句即刻校准（如蓝光去片头差 -5.0s）及长片中后段广告剪辑漂移自动重新锁准（如 -5.0s → -12.0s）。
final class ExternalSubtitleAutoSyncEngine: @unchecked Sendable {
    struct Cue: Sendable {
        let start: Double
        let end: Double
        let tokens: [String]
        let tokenSet: Set<String>
        let joined: String
    }

    private static let fillerTokens: Set<String> = [
        "shh", "shhh", "yeah", "yea", "yes", "no", "oh", "uh", "um", "hm", "hmm",
        "hey", "ok", "okay", "huh", "ah", "ha", "well", "wait", "what", "right"
    ]

    private let cues: [Cue]
    private var appliedDelay: Double?
    private var hasHighConfidenceLock = false
    private var justSeeked = false
    private var lastProcessedKey: String = ""
    private var recentCandidates: [(refTime: Double, delta: Double)] = []

    var cueCount: Int { cues.count }

    var hasEnglishReferenceCues: Bool {
        cues.lazy.filter { $0.tokenSet.count >= 2 }.prefix(3).count >= 3
    }

    convenience init?(fileURL: URL) {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return nil }
        let ext = fileURL.pathExtension.lowercased()
        let text: String
        if let utf8 = String(data: data, encoding: .utf8) {
            text = utf8
        } else if let utf16 = String(data: data, encoding: .utf16) {
            text = utf16
        } else {
            return nil
        }
        self.init(subtitleText: text, format: ext)
    }

    init(subtitleText: String, format: String) {
        let lowerFmt = format.lowercased()
        if lowerFmt == "ass" || lowerFmt == "ssa" || subtitleText.contains("[Events]") {
            self.cues = Self.parseASSCues(subtitleText)
        } else {
            self.cues = Self.parseSRTCues(subtitleText)
        }
    }

    func reset() {
        appliedDelay = nil
        hasHighConfidenceLock = false
        justSeeked = false
        lastProcessedKey = ""
        recentCandidates.removeAll()
    }

    func onUserSeek() {
        justSeeked = true
        recentCandidates.removeAll()
    }

    /// 喂入一条来自原盘内嵌参考轨的实时对白；若检测到需要更新 `sub-delay`，返回新的精确偏移秒数（负值表示把偏慢的外挂字幕提前）。
    func ingestReferenceCue(text: String, startTime refStart: Double) -> Double? {
        guard refStart.isFinite, refStart >= 0, !cues.isEmpty else { return nil }
        let dedupKey = "\(Int((refStart * 20).rounded()))|\(text)"
        guard dedupKey != lastProcessedKey else { return nil }
        lastProcessedKey = dedupKey

        let refTokens = Self.extractEnglishTokens(from: text)
        let refSet = Set(refTokens)
        let refCharCount = refTokens.reduce(0) { $0 + $1.count }
        let refJoined = refTokens.joined(separator: " ")

        guard refTokens.count >= 2, refCharCount >= 6 else { return nil }
        if refSet.allSatisfy({ Self.fillerTokens.contains($0) }) { return nil }

        // 在 ±45 秒窗口内（优先叠加当前已锁定偏移中心）搜索最佳与次佳候选
        let searchCenter = appliedDelay.map { refStart - $0 } ?? refStart
        var bestScore: Double = 0
        var bestDelta: Double = 0
        var bestStart: Double = -1000
        var secondBestScore: Double = 0

        func considerCandidate(start: Double, candTokens: [String], candSet: Set<String>, candJoined: String) {
            guard !candTokens.isEmpty else { return }
            let overlap = refSet.intersection(candSet).count
            guard overlap >= 1 else { return }

            let precision = Double(overlap) / Double(candSet.count)
            let recall = Double(overlap) / Double(refSet.count)
            var score = (2.0 * precision * recall) / max(0.0001, precision + recall)

            if refJoined.count >= 8 && candJoined.contains(refJoined) {
                score = max(score, 0.90)
            } else if candJoined.count >= 10 && refJoined.contains(candJoined) {
                score = max(score, 0.88)
            }

            let delta = refStart - start
            guard abs(delta) <= 60.0 else { return }

            if score > bestScore {
                if abs(start - bestStart) > 1.5 {
                    secondBestScore = max(secondBestScore, bestScore)
                }
                bestScore = score
                bestDelta = delta
                bestStart = start
            } else if abs(start - bestStart) > 1.5 && score > secondBestScore {
                secondBestScore = score
            }
        }

        for idx in 0..<cues.count {
            let cue = cues[idx]
            let distToRaw = abs(cue.start - refStart)
            let distToCenter = abs(cue.start - searchCenter)
            guard distToRaw <= 45.0 || distToCenter <= 30.0 else { continue }
            considerCandidate(start: cue.start, candTokens: cue.tokens, candSet: cue.tokenSet, candJoined: cue.joined)

            if idx + 1 < cues.count {
                let next = cues[idx + 1]
                if next.start - cue.end <= 1.5 {
                    let mergedTokens = cue.tokens + next.tokens
                    let mergedSet = cue.tokenSet.union(next.tokenSet)
                    let mergedJoined = cue.joined.isEmpty ? next.joined : (next.joined.isEmpty ? cue.joined : "\(cue.joined) \(next.joined)")
                    considerCandidate(start: cue.start, candTokens: mergedTokens, candSet: mergedSet, candJoined: mergedJoined)
                }
            }
        }

        let margin = bestScore - secondBestScore
        let roundedDelta = (bestDelta * 10.0).rounded() / 10.0

        // 1) 超高置信度多词精确命中：首次锁定、刚跳转、从粗略初锁升级、或跨广告位明显漂移时直接锁准
        let isStrongMultiWord = bestScore >= 0.84 && refSet.count >= 3 && refCharCount >= 10 && margin >= 0.15
        let isVeryStrongExact = bestScore >= 0.90 && refSet.count >= 4 && refCharCount >= 14 && margin >= 0.20

        if isStrongMultiWord {
            if appliedDelay == nil || !hasHighConfidenceLock || justSeeked {
                return commitDelay(roundedDelta, highConfidence: true)
            }
            if let current = appliedDelay, abs(roundedDelta - current) >= 0.35 {
                if isVeryStrongExact {
                    return commitDelay(roundedDelta, highConfidence: true)
                }
                return recordConsensusCandidate(refTime: refStart, delta: roundedDelta, highConfidence: true)
            }
            return nil
        }

        // 2) 首句短语唯一命中（如 Yellowstone E01 开场 "Easy. Easy."）：尚未锁定时先临时对齐，后续长句到达后立即精修
        if appliedDelay == nil && bestScore >= 0.78 && refTokens.count >= 2 && refCharCount >= 8 && secondBestScore <= 0.35 {
            return commitDelay(roundedDelta, highConfidence: false)
        }

        // 3) 中等置信度命中：连续 2 句偏差在 ±0.65s 内达成一致后锁定
        if bestScore >= 0.68 && refSet.count >= 2 && refCharCount >= 8 && margin >= 0.12 {
            return recordConsensusCandidate(refTime: refStart, delta: roundedDelta, highConfidence: refSet.count >= 3)
        }

        return nil
    }

    private func recordConsensusCandidate(refTime: Double, delta: Double, highConfidence: Bool) -> Double? {
        recentCandidates = recentCandidates.filter { abs(refTime - $0.refTime) <= 90.0 }
        recentCandidates.append((refTime, delta))
        if recentCandidates.count > 6 {
            recentCandidates.removeFirst(recentCandidates.count - 6)
        }
        let cluster = recentCandidates.filter { abs($0.delta - delta) <= 0.65 }
        guard cluster.count >= 2 else { return nil }
        let avg = cluster.map(\.delta).reduce(0, +) / Double(cluster.count)
        let rounded = (avg * 10.0).rounded() / 10.0
        if let current = appliedDelay, abs(rounded - current) < 0.35 {
            return nil
        }
        recentCandidates.removeAll()
        return commitDelay(rounded, highConfidence: highConfidence)
    }

    private func commitDelay(_ delay: Double, highConfidence: Bool) -> Double? {
        let clamped = min(max(delay, -60.0), 60.0)
        justSeeked = false
        if highConfidence { hasHighConfidenceLock = true }
        if let current = appliedDelay, abs(clamped - current) < 0.25 {
            return nil
        }
        appliedDelay = clamped
        return clamped
    }

    // MARK: - Subtitle Cue Parsers & Normalizer

    static func extractEnglishTokens(from raw: String) -> [String] {
        // 清理 ASS 特效标签、HTML 标签、SDH 音效方括号与说话人前缀（如 "Man: " / "John: "）
        var cleaned = raw
            .replacingOccurrences(of: "\\N", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\h", with: " ")
        cleaned = stripEnclosed(cleaned, open: "{", close: "}")
        cleaned = stripEnclosed(cleaned, open: "<", close: ">")
        cleaned = stripEnclosed(cleaned, open: "[", close: "]")
        cleaned = stripEnclosed(cleaned, open: "(", close: ")")

        let lines = cleaned.components(separatedBy: .newlines).map { line -> String in
            var s = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.hasPrefix("-") || s.hasPrefix("–") || s.hasPrefix("—") {
                s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            if let colonIdx = s.firstIndex(of: ":") {
                let prefix = s[..<colonIdx]
                if prefix.count >= 2 && prefix.count <= 18 && prefix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isWhitespace || $0.isNumber) }) {
                    s = String(s[s.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
                }
            }
            return s
        }
        let merged = lines.joined(separator: " ")

        // 提取小写 ASCII 词元（合并所有格/缩略撇号：It's -> its，won't -> wont）
        var tokens: [String] = []
        var current = ""
        for scalar in merged.unicodeScalars {
            let v = scalar.value
            if (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || (v >= 48 && v <= 57) {
                current.append(Character(UnicodeScalar(v >= 65 && v <= 90 ? v + 32 : v)!))
            } else if v == 39 || v == 0x2019 { // ' or ’
                continue
            } else if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func stripEnclosed(_ input: String, open: Character, close: Character) -> String {
        guard input.contains(open) else { return input }
        var out = ""
        out.reserveCapacity(input.count)
        var depth = 0
        for ch in input {
            if ch == open {
                depth += 1
            } else if ch == close && depth > 0 {
                depth -= 1
            } else if depth == 0 {
                out.append(ch)
            }
        }
        return out
    }

    private static func parseASSCues(_ text: String) -> [Cue] {
        var result: [Cue] = []
        result.reserveCapacity(800)
        for line in text.components(separatedBy: .newlines) {
            guard line.hasPrefix("Dialogue:") else { continue }
            let body = line.dropFirst("Dialogue:".count)
            var parts: [Substring] = []
            parts.reserveCapacity(10)
            var cursor = body.startIndex
            for _ in 0..<9 {
                guard let comma = body[cursor...].firstIndex(of: ",") else { break }
                parts.append(body[cursor..<comma])
                cursor = body.index(after: comma)
            }
            guard parts.count == 9 else { continue }
            let dialogueText = String(body[cursor...])
            guard let start = parseTimestamp(String(parts[1])),
                  let end = parseTimestamp(String(parts[2])) else { continue }
            let tokens = extractEnglishTokens(from: dialogueText)
            guard !tokens.isEmpty else { continue }
            result.append(Cue(
                start: start,
                end: max(start, end),
                tokens: tokens,
                tokenSet: Set(tokens),
                joined: tokens.joined(separator: " ")
            ))
        }
        return result.sorted { $0.start < $1.start }
    }

    private static func parseSRTCues(_ text: String) -> [Cue] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var result: [Cue] = []
        result.reserveCapacity(blocks.count)
        for block in blocks {
            let lines = block.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard let arrowIdx = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timeParts = lines[arrowIdx].components(separatedBy: "-->")
            guard timeParts.count >= 2,
                  let start = parseTimestamp(timeParts[0]),
                  let end = parseTimestamp(timeParts[1].components(separatedBy: .whitespaces).first ?? "") else { continue }
            let bodyLines = lines[(arrowIdx + 1)...].joined(separator: "\n")
            let tokens = extractEnglishTokens(from: bodyLines)
            guard !tokens.isEmpty else { continue }
            result.append(Cue(
                start: start,
                end: max(start, end),
                tokens: tokens,
                tokenSet: Set(tokens),
                joined: tokens.joined(separator: " ")
            ))
        }
        return result.sorted { $0.start < $1.start }
    }

    private static func parseTimestamp(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        let parts = trimmed.split(separator: ":")
        guard parts.count == 3 || parts.count == 2 else { return nil }
        if parts.count == 3 {
            guard let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }
            return h * 3600.0 + m * 60.0 + s
        } else {
            guard let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }
            return m * 60.0 + s
        }
    }
}
