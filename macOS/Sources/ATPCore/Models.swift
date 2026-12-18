import Foundation

// MARK: - 后端 API 数据结构

public struct EpisodeInfo: Codable, Sendable {
    public let id: Int
    public let name: String
    public let label: String
    public let address: String
    public let previous: Int?
    public let next: Int?
}

public struct OnlineTitlePayload: Codable, Sendable {
    public let id: String
    public let name: String
    public let poster: String
    public let overview: String?
    public let category: String?
    public let status: String?
    public let rating: Double?
}

public struct OnlineEpisodePayload: Codable, Equatable, Sendable {
    public let title: String
    public let label: String
    public let episode: String
    public let address: String
    public let source: String
    public let kind: String
    public let progressKey: String
    public let previousAddresses: [String]

    enum CodingKeys: String, CodingKey {
        case title, label, episode, address, source, kind
        case progressKey = "progress_key"
        case previousAddresses = "previous_addresses"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        let episode = try c.decodeIfPresent(String.self, forKey: .episode) ?? ""
        let decodedLabel = try c.decodeIfPresent(String.self, forKey: .label)
        self.title = title
        self.episode = episode
        self.label = decodedLabel ?? (episode.isEmpty ? title : "\(title) · \(episode)")
        self.address = try c.decode(String.self, forKey: .address)
        self.source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        self.kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "online-episode"
        self.progressKey = try c.decodeIfPresent(String.self, forKey: .progressKey) ?? ""
        self.previousAddresses = try c.decodeIfPresent([String].self, forKey: .previousAddresses) ?? []
    }
}

public struct OnlineLinePayload: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let qualityHint: Int
    public let episodes: [OnlineEpisodePayload]

    enum CodingKeys: String, CodingKey {
        case id, name, episodes
        case qualityHint = "quality_hint"
    }
}

public struct OnlineDetailsPayload: Codable, Sendable {
    public let title: OnlineTitlePayload
    public let lines: [OnlineLinePayload]
}

public struct QualityVariantPayload: Codable, Equatable, Sendable {
    public let url: String
    public let width: Int
    public let height: Int
    public let bandwidth: Int
    public let label: String
    public let tier: Int
}

public struct ProbeStreamResponse: Codable, Sendable {
    public let sourceURL: String
    public let playURL: String
    public let mediaURL: String
    public let cleanPlaylistPath: String
    public let variants: [QualityVariantPayload]
    public let width: Int
    public let height: Int
    public let codec: String
    public let qualityTier: Int
    public let qualityLabel: String
    public let ttfbMs: Double
    public let speedKbps: Double
    public let playlistMs: Double
    public let totalMs: Double
    public let playable: Bool
    public let hasSeparateAudio: Bool
    public let error: String
    public let score: [Double]
    public let fastTopQuality: Bool
    public let summary: String
    public let adRemovedBlocks: Int
    public let adRemovedSeconds: Double
    public let adSummary: String

    enum CodingKeys: String, CodingKey {
        case variants, width, height, codec, playable, error, score, summary
        case sourceURL = "source_url"
        case playURL = "play_url"
        case mediaURL = "media_url"
        case cleanPlaylistPath = "clean_playlist_path"
        case qualityTier = "quality_tier"
        case qualityLabel = "quality_label"
        case ttfbMs = "ttfb_ms"
        case speedKbps = "speed_kbps"
        case playlistMs = "playlist_ms"
        case totalMs = "total_ms"
        case hasSeparateAudio = "has_separate_audio"
        case fastTopQuality = "fast_top_quality"
        case adRemovedBlocks = "ad_removed_blocks"
        case adRemovedSeconds = "ad_removed_seconds"
        case adSummary = "ad_summary"
    }
}

public struct MarqueeDetectionPayload: Codable, Equatable, Sendable {
    public let detected: Bool
    public let topPct: Double
    public let bottomPct: Double
    public let hasBottomBar: Bool
    public let sceneTooDark: Bool
    public let reason: String

    enum CodingKeys: String, CodingKey {
        case detected, reason
        case topPct = "top_pct"
        case bottomPct = "bottom_pct"
        case hasBottomBar = "has_bottom_bar"
        case sceneTooDark = "scene_too_dark"
    }
}

public struct MarqueeOverlayPayload: Codable, Equatable, Sendable {
    public let name: String
    public let id: Int
    public let format: String
    public let data: String
    public let resX: Int?
    public let resY: Int?

    public init(name: String, id: Int, format: String, data: String, resX: Int? = nil, resY: Int? = nil) {
        self.name = name
        self.id = id
        self.format = format
        self.data = data
        self.resX = resX
        self.resY = resY
    }

    enum CodingKeys: String, CodingKey {
        case name, id, format, data
        case resX = "res_x"
        case resY = "res_y"
    }
}

public struct MarqueeActionPayload: Codable, Equatable, Sendable {
    public let actionKind: String
    public let topPct: Double
    public let bottomPct: Double
    public let videoCrop: String
    public let overlay: MarqueeOverlayPayload?
    public let clearOverlay: MarqueeOverlayPayload
    public let summary: String

    enum CodingKeys: String, CodingKey {
        case overlay, summary
        case actionKind = "action_kind"
        case topPct = "top_pct"
        case bottomPct = "bottom_pct"
        case videoCrop = "video_crop"
        case clearOverlay = "clear_overlay"
    }
}

public struct MarqueeDetectResponse: Codable, Sendable {
    public let detection: MarqueeDetectionPayload
    public let action: MarqueeActionPayload
}

public struct OSDDimensions: Codable, Equatable, Sendable {
    public let w: Double
    public let h: Double
    public let ml: Double
    public let mr: Double
    public let mt: Double
    public let mb: Double

    public init(w: Double, h: Double, ml: Double, mr: Double, mt: Double, mb: Double) {
        self.w = w
        self.h = h
        self.ml = ml
        self.mr = mr
        self.mt = mt
        self.mb = mb
    }
}

public struct TrackInfo: Equatable, Sendable {
    public let id: Int
    public let type: String
    public let title: String
    public let lang: String
    public let selected: Bool

    public init(id: Int, type: String, title: String, lang: String, selected: Bool) {
        self.id = id
        self.type = type
        self.title = title
        self.lang = lang
        self.selected = selected
    }

    public func displayLabel(fallbackPrefix: String) -> String {
        var parts: [String] = []
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty {
            parts.append(cleanTitle)
        }
        let cleanLang = lang.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanLang.isEmpty && !parts.contains(cleanLang) {
            parts.append(cleanLang.count <= 3 ? cleanLang.uppercased() : cleanLang)
        }
        if parts.isEmpty {
            parts.append("\(fallbackPrefix) \(id)")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 顶部跑马灯屏蔽模式（与 marquee_shield.py 严格同步）

public struct MarqueeModeDescriptor: Equatable, Sendable {
    public let id: String
    public let title: String
    public let kind: String

    public init(id: String, title: String, kind: String) {
        self.id = id
        self.title = title
        self.kind = kind
    }
}

public enum MarqueeModes {
    public static let all: [MarqueeModeDescriptor] = [
        .init(id: "auto", title: "自动识别并遮盖顶部跑马灯（推荐）", kind: "auto_mask"),
        .init(id: "auto_crop", title: "自动识别并裁去黑边（画面放大）", kind: "auto_crop"),
        .init(id: "mask_7", title: "顶部黑条遮罩 · 窄（6.5%，常见宽屏剧）", kind: "mask"),
        .init(id: "mask_10", title: "顶部黑条遮罩 · 中（10%）", kind: "mask"),
        .init(id: "mask_14", title: "顶部黑条遮罩 · 宽（13.5%，超宽电影）", kind: "mask"),
        .init(id: "crop_sym_6", title: "裁去上下黑边 · 2:1 剧集（画面放大）", kind: "crop_sym"),
        .init(id: "crop_sym_13", title: "裁去上下黑边 · 2.39:1 电影（画面放大）", kind: "crop_sym"),
        .init(id: "crop_top_7", title: "仅裁去顶部黑边（7%）", kind: "crop_top"),
        .init(id: "off", title: "关闭顶部跑马灯屏蔽", kind: "off"),
    ]

    public static func normalize(_ mode: String?) -> String {
        let trimmed = (mode ?? "auto").trimmingCharacters(in: .whitespacesAndNewlines)
        return all.contains(where: { $0.id == trimmed }) ? trimmed : "auto"
    }

    public static func title(for id: String) -> String {
        all.first(where: { $0.id == normalize(id) })?.title ?? all[0].title
    }
}

// MARK: - 纯函数工具（与 Python 版逻辑完全等价）

public enum DownloadLinkKind: String, Equatable, Sendable {
    case hls
    case file
    case magnet
    case invalid = ""
}

public func detectLinkKind(_ address: String) -> DownloadLinkKind {
    guard !address.isEmpty else { return .invalid }
    for scalar in address.unicodeScalars {
        if scalar.value < 32 || CharacterSet.whitespacesAndNewlines.contains(scalar) {
            return .invalid
        }
    }
    guard let components = URLComponents(string: address),
          let scheme = components.scheme?.lowercased() else {
        return .invalid
    }
    if scheme == "magnet",
       (components.host ?? "").isEmpty,
       components.path.isEmpty {
        let regex = try? NSRegularExpression(
            pattern: "^urn:btih:(?:[0-9a-f]{40}|[a-z2-7]{32})$",
            options: [.caseInsensitive]
        )
        for item in components.queryItems ?? [] where item.name == "xt" {
            if let value = item.value,
               let regex,
               regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil {
                return .magnet
            }
        }
        return .invalid
    }
    if (scheme == "http" || scheme == "https"), let host = components.host, !host.isEmpty {
        let decodedPath = components.path.removingPercentEncoding ?? components.path
        return decodedPath.lowercased().hasSuffix(".m3u8") ? .hls : .file
    }
    return .invalid
}

public func safeFilename(_ text: String) -> String {
    let invalid = CharacterSet(charactersIn: "\\/:*?\"<>|").union(.controlCharacters)
    let replaced = text.unicodeScalars.map { invalid.contains($0) ? "_" : String($0) }.joined()
    let trimmed = replaced.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
    let capped = String(trimmed.prefix(64))
    return capped.isEmpty ? "视频" : capped
}

public func formatClock(_ seconds: Double) -> String {
    guard seconds.isFinite else { return "00:00" }
    let total = max(0, Int(seconds))
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let secs = total % 60
    if hours > 0 {
        return String(format: "%02d:%02d:%02d", hours, minutes, secs)
    }
    return String(format: "%02d:%02d", minutes, secs)
}

public func normalizeEpisodeLabel(_ text: String) -> String {
    let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    var out = ""
    var prevSpace = false
    for scalar in lower.unicodeScalars {
        if CharacterSet.whitespacesAndNewlines.contains(scalar) {
            if !prevSpace {
                out.append(" ")
                prevSpace = true
            }
        } else {
            out.append(String(scalar))
            prevSpace = false
        }
    }
    return out.trimmingCharacters(in: .whitespaces)
}

public func compareProbeScores(_ lhs: [Double], _ rhs: [Double]) -> ComparisonResult {
    let count = max(lhs.count, rhs.count)
    for idx in 0..<count {
        let a = idx < lhs.count ? lhs[idx] : 0.0
        let b = idx < rhs.count ? rhs[idx] : 0.0
        if a < b { return .orderedAscending }
        if a > b { return .orderedDescending }
    }
    return .orderedSame
}

public func isValidOnlineEpisodeURL(_ address: String) -> Bool {
    guard let components = URLComponents(string: address),
          components.scheme == "https",
          components.host == "www.kkys20.com" else {
        return false
    }
    let pattern = "^/play/\\d+-\\d+-\\d+\\.html$"
    return components.path.range(of: pattern, options: .regularExpression) != nil
}

/// 查找同一影片在其他线路上对应的同一集；电影单集线路支持跨标签匹配（如 1080P / HD中字 / 正片）。
public func matchBackupEpisodes(
    details: OnlineDetailsPayload,
    currentLine: OnlineLinePayload,
    currentIndex: Int
) -> [(line: OnlineLinePayload, index: Int)] {
    guard currentIndex >= 0, currentIndex < currentLine.episodes.count else { return [] }
    let current = currentLine.episodes[currentIndex]
    let normLabel = normalizeEpisodeLabel(current.episode)
    func matches(_ item: OnlineEpisodePayload) -> Bool {
        if !current.progressKey.isEmpty {
            return item.progressKey == current.progressKey
        }
        return !normLabel.isEmpty && item.progressKey.isEmpty && normalizeEpisodeLabel(item.episode) == normLabel
    }
    let singleEpisodeMovie = (currentLine.episodes.count == 1)
    let exactUniqueInCurrent = (currentLine.episodes.filter(matches).count == 1)
    guard singleEpisodeMovie || exactUniqueInCurrent else { return [] }

    var choices: [(OnlineLinePayload, Int)] = []
    for line in details.lines where line.id != currentLine.id {
        if exactUniqueInCurrent {
            let indices = line.episodes.enumerated().compactMap { matches($0.element) ? $0.offset : nil }
            if indices.count == 1 {
                choices.append((line, indices[0]))
                continue
            }
        }
        if singleEpisodeMovie && line.episodes.count == 1 {
            choices.append((line, 0))
        }
    }
    return choices
}
