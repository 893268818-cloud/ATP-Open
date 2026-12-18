import Foundation
import Network

/// 刮削与图片加载的网络代理模式（tvOS 17+ 原生 ProxyConfiguration）。
enum ScraperProxyMode: String, Codable, CaseIterable, Hashable, Sendable {
    case none
    case http
    case socks5

    var title: String {
        switch self {
        case .none: "直连"
        case .http: "HTTP 代理"
        case .socks5: "SOCKS5 代理"
        }
    }
}

/// 刮削与海报图片网络配置（支持自定义 TMDB/Bangumi 反代地址与局域网 HTTP/SOCKS5 代理）。
struct ScraperNetworkConfig: Codable, Hashable, Sendable {
    var proxyMode: ScraperProxyMode = .none
    var proxyHost: String = ""
    var proxyPort: Int = 7890
    var tmdbAPIBaseURL: String = ""
    var tmdbImageBaseURL: String = ""
    var bangumiAPIBaseURL: String = ""

    static let defaultTMDBAPIBases = [
        "https://api.tmdb.org/3",
        "https://api.themoviedb.org/3"
    ]
    static let defaultTMDBImageBase = "https://image.tmdb.org/t/p"
    static let defaultBangumiAPIBase = "https://api.bgm.tv"

    var cleanedProxyHost: String {
        proxyHost.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isProxyConfigured: Bool {
        proxyMode != .none && !cleanedProxyHost.isEmpty && (1...65535).contains(proxyPort)
    }

    var hasCustomMirror: Bool {
        !Self.cleanBaseURL(tmdbAPIBaseURL).isEmpty
            || !Self.cleanBaseURL(tmdbImageBaseURL).isEmpty
            || !Self.cleanBaseURL(bangumiAPIBaseURL).isEmpty
    }

    /// 供 TMDB API 请求依次尝试的基础地址；配置了自定义反代时优先走自定义地址。
    var resolvedTMDBAPIBases: [String] {
        let custom = Self.cleanTMDBAPIBase(tmdbAPIBaseURL)
        if !custom.isEmpty { return [custom] }
        return Self.defaultTMDBAPIBases
    }

    /// TMDB 图片基础路径（如 `https://image.tmdb.org/t/p` 或自定义反代地址）。
    var resolvedTMDBImageBase: String {
        let custom = Self.cleanTMDBImageBase(tmdbImageBaseURL)
        return custom.isEmpty ? Self.defaultTMDBImageBase : custom
    }

    /// Bangumi API 基础路径（默认 `https://api.bgm.tv`）。
    var resolvedBangumiAPIBase: String {
        let custom = Self.cleanBaseURL(bangumiAPIBaseURL)
        return custom.isEmpty ? Self.defaultBangumiAPIBase : custom
    }

    var summaryBadge: String {
        if isProxyConfigured && hasCustomMirror {
            return "\(proxyMode.title) \(cleanedProxyHost):\(proxyPort) + 自定义反代"
        }
        if isProxyConfigured {
            return "\(proxyMode.title) \(cleanedProxyHost):\(proxyPort)"
        }
        if hasCustomMirror {
            return "自定义反代"
        }
        return "默认直连"
    }

    /// 若用户配置了自定义 TMDB 图片反代，自动把已入库的 `image.tmdb.org/t/p/...` 改写为反代地址加载。
    func rewrittenArtworkURL(_ url: URL?) -> URL? {
        guard let url else { return nil }
        let customBase = Self.cleanTMDBImageBase(tmdbImageBaseURL)
        guard !customBase.isEmpty else { return url }
        let raw = url.absoluteString
        for prefix in ["https://image.tmdb.org/t/p", "http://image.tmdb.org/t/p", "https://media.themoviedb.org/t/p"] {
            if raw.hasPrefix(prefix) {
                let suffix = String(raw.dropFirst(prefix.count))
                return URL(string: customBase + suffix) ?? url
            }
        }
        return url
    }

    /// 构造遵循当前代理配置的 URLSessionConfiguration（tvOS 17+ 原生 ProxyConfiguration）。
    func makeSessionConfiguration(
        requestTimeout: TimeInterval = 9,
        resourceTimeout: TimeInterval = 20,
        allowProxyFailover: Bool = false
    ) -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = requestTimeout
        cfg.timeoutIntervalForResource = resourceTimeout
        cfg.httpMaximumConnectionsPerHost = 12
        cfg.requestCachePolicy = .useProtocolCachePolicy
        if isProxyConfigured, let port = NWEndpoint.Port(rawValue: UInt16(proxyPort)) {
            let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(cleanedProxyHost), port: port)
            var proxy: ProxyConfiguration
            switch proxyMode {
            case .http:
                proxy = ProxyConfiguration(httpCONNECTProxy: endpoint)
            case .socks5:
                proxy = ProxyConfiguration(socksv5Proxy: endpoint)
            case .none:
                return cfg
            }
            proxy.allowFailover = allowProxyFailover
            cfg.proxyConfigurations = [proxy]
        }
        return cfg
    }

    static func cleanBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty else { return "" }
        if !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "https://\(trimmed)"
        }
        return trimmed
    }

    static func cleanTMDBAPIBase(_ raw: String) -> String {
        let cleaned = cleanBaseURL(raw)
        guard !cleaned.isEmpty else { return "" }
        if cleaned.hasSuffix("/3") { return cleaned }
        return cleaned + "/3"
    }

    static func cleanTMDBImageBase(_ raw: String) -> String {
        let cleaned = cleanBaseURL(raw)
        guard !cleaned.isEmpty else { return "" }
        if cleaned.hasSuffix("/t/p") { return cleaned }
        return cleaned + "/t/p"
    }
}

/// 单个刮削数据源的连通性探测结果。
struct ScraperEndpointStatus: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let ok: Bool
    let latencyMs: Int?
    let detail: String
}

/// 整体刮削网络诊断报告。
struct ScraperConnectivityReport: Hashable, Sendable {
    let checkedAt: Date
    let tmdbAPI: ScraperEndpointStatus
    let tmdbImages: ScraperEndpointStatus
    let bangumi: ScraperEndpointStatus
    let tvmaze: ScraperEndpointStatus

    var allStatuses: [ScraperEndpointStatus] {
        [tmdbAPI, tmdbImages, bangumi, tvmaze]
    }

    var isTMDBAvailable: Bool { tmdbAPI.ok }
    var isBangumiAvailable: Bool { bangumi.ok }
    var isTVMazeAvailable: Bool { tvmaze.ok }

    var summaryHeadline: String {
        if tmdbAPI.ok && tmdbImages.ok {
            return "TMDB 刮削与海报通道正常"
        }
        if tmdbAPI.ok && !tmdbImages.ok {
            return "TMDB 元数据可达，但海报图片域名受限（建议配置图片反代或代理）"
        }
        if tvmaze.ok {
            return "TMDB / Bangumi 当前无法直连（仅 TVMaze 英文剧集兜底可达）"
        }
        return "所有在线刮削源均无法连通，请检查网络或配置局域网代理 / 反代地址"
    }
}

/// 顶层模式：本地（时光机 NAS）与线上完全独立。
enum AppMediaMode: String, Codable, CaseIterable, Sendable {
    case local
    case online

    var title: String {
        switch self {
        case .local: "本地"
        case .online: "线上"
        }
    }
}

/// 本地模式二级导航栏。
enum LocalTab: String, CaseIterable, Identifiable, Sendable {
    case home
    case movies
    case series
    case anime
    case search

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "首页"
        case .movies: "电影"
        case .series: "剧集"
        case .anime: "动漫"
        case .search: "搜索"
        }
    }
}

/// 局域网发现到的 SMB 设备。
struct DiscoveredNASHost: Identifiable, Hashable, Sendable {
    let host: String
    let displayName: String
    let port: Int
    let discoverySource: String

    var id: String { host }
}

/// 已保存的 NAS 共享目录配置（密码不放这里，单独存入 Keychain）。
struct NASShareConfig: Codable, Hashable, Sendable {
    var displayName: String
    var host: String
    var port: Int
    var shareName: String
    var rootPath: String
    var username: String

    init(
        displayName: String = "Lexar",
        host: String,
        port: Int = 445,
        shareName: String,
        rootPath: String,
        username: String
    ) {
        self.displayName = displayName
        self.host = host
        self.port = port
        self.shareName = shareName
        self.rootPath = rootPath
        self.username = username
    }

    /// 显示在详情页左上角的来源名，例如「在 Lexar 上」。
    var shortBadgeName: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return host }
        if trimmed.uppercased().hasPrefix("LEXAR") { return "Lexar" }
        return trimmed
    }
}

/// 外挂字幕条目。
struct LocalSubtitleFile: Codable, Hashable, Sendable {
    /// 相对共享卷根目录的原始路径（保持服务器原始编码，用于 SMB 读取）。
    let rawPath: String
    /// 相对片源根目录的 NFC 标准化路径。
    let normalizedRelativePath: String
    let fileName: String
    let format: String
    let languageLabel: String
    let size: Int64
}

/// 扫描到的单个视频文件及其关联外挂字幕。
struct LocalFileEntry: Codable, Hashable, Sendable {
    /// 共享卷内的原始相对路径（原样保留 NFD/NFC 字节，专供 SMB 读写与删除）。
    let rawSharePath: String
    /// 相对 Video 根目录的 Unicode NFC 标准化路径（专供解析、去重与展示）。
    let normalizedRelativePath: String
    let fileName: String
    let size: Int64
    let modifiedAt: Date
    let sidecarSubtitles: [LocalSubtitleFile]

    /// 稳定的文件唯一键（跨扫描保持一致）。
    var fileKey: String {
        normalizedRelativePath.precomposedStringWithCanonicalMapping
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

/// 作品形态：电影或剧集。
enum LocalMediaKind: String, Codable, Hashable, Sendable {
    case movie
    case series
}

/// 本地片库自动归类栏目。
enum LocalLibrarySection: String, Codable, Hashable, Sendable {
    case movies
    case series
    case anime

    var title: String {
        switch self {
        case .movies: "电影"
        case .series: "剧集"
        case .anime: "动漫"
        }
    }
}

/// 演职员信息（圆形头像展示）。
struct LocalCastMember: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let role: String
    let profileURL: URL?

    /// 从 `tmdb-p-1269` 或 `online-cast-1269` 提取 TMDB 人物 ID。
    var tmdbPersonID: Int? {
        if id.hasPrefix("tmdb-p-") {
            return Int(id.dropFirst("tmdb-p-".count))
        }
        if id.hasPrefix("online-cast-") {
            return Int(id.dropFirst("online-cast-".count))
        }
        return nil
    }

    /// 面向客厅大屏的清晰角色称呼（避免英文角色名与演员原名混淆，自动识别配音与本人出演）。
    var formattedRoleDisplay: String {
        let trimmed = role.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasPrefix("饰 ") || trimmed.hasPrefix("配音 ") || trimmed.hasPrefix("配 ")
            || trimmed.hasPrefix("导演") || trimmed.hasPrefix("编剧") || trimmed == "本人出演" {
            return trimmed
        }
        let lower = trimmed.lowercased()
        if lower == "self" || lower == "himself" || lower == "herself" {
            return "本人出演"
        }
        // 自动识别 "(voice)" / "（配音）" 后缀，转为自然直白的「配音 角色名」
        if let voiceRange = trimmed.range(of: #"\s*[\(（]\s*(?:voice|配音)\s*[\)）]"#, options: [.regularExpression, .caseInsensitive]) {
            var cleaned = trimmed
            cleaned.removeSubrange(voiceRange)
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? "配音" : "配音 \(cleaned)"
        }
        return "饰 \(trimmed)"
    }
}

/// 演员详细人物资料（按需从 TMDB `/person/{id}` 拉取并缓存，含生卒日期、年龄、出生地与简介）。
struct ActorPersonProfile: Codable, Hashable, Sendable {
    let id: Int
    let name: String
    let birthday: String?
    let deathday: String?
    let placeOfBirth: String?
    let biography: String?
    let knownForDepartment: String?

    /// 自动计算并格式化生卒日期与当前年纪 / 享年（例如「1955-01-18 生 · 71 岁」或「1930-08-25 — 2020-10-31 · 享年 90 岁」）。
    func lifeSpanSummary(referenceDate: Date = Date()) -> String? {
        let birthStr = birthday?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let deathStr = deathday?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let birthDate = Self.parseYMD(birthStr)
        let deathDate = Self.parseYMD(deathStr)
        let cal = Calendar(identifier: .gregorian)

        if !birthStr.isEmpty && !deathStr.isEmpty {
            if let b = birthDate, let d = deathDate,
               let age = cal.dateComponents([.year], from: b, to: d).year,
               age >= 0 && age < 140 {
                return "\(birthStr) — \(deathStr) · 享年 \(age) 岁"
            }
            return "\(birthStr) — \(deathStr)"
        }
        if !birthStr.isEmpty {
            if let b = birthDate,
               let age = cal.dateComponents([.year], from: b, to: referenceDate).year,
               age >= 0 && age < 130 {
                return "\(birthStr) 生 · \(age) 岁"
            }
            return "\(birthStr) 生"
        }
        if !deathStr.isEmpty {
            return "逝于 \(deathStr)"
        }
        return nil
    }

    var cleanedBiography: String? {
        guard let raw = biography?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let collapsed = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    /// 保留自然段落换行的完整人物简介，供大屏全文阅读界面使用。
    var formattedBiographyParagraphs: String? {
        guard let raw = biography?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let paragraphs = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !paragraphs.isEmpty else { return nil }
        return paragraphs.joined(separator: "\n\n")
    }

    private static func parseYMD(_ raw: String) -> Date? {
        let parts = raw.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]),
              let m = Int(parts[1]),
              let d = Int(parts[2]) else { return nil }
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        comps.year = y
        comps.month = m
        comps.day = d
        return comps.date
    }
}

/// 媒体技术规格标签。
struct LocalTechSpecs: Codable, Hashable, Sendable {
    var resolution: String?
    var dynamicRange: String?
    var videoCodec: String?
    var audioSummary: String?
    var audioLanguages: String?
    var hasSubtitles: Bool

    init(
        resolution: String? = nil,
        dynamicRange: String? = nil,
        videoCodec: String? = nil,
        audioSummary: String? = nil,
        audioLanguages: String? = nil,
        hasSubtitles: Bool = false
    ) {
        self.resolution = resolution
        self.dynamicRange = dynamicRange
        self.videoCodec = videoCodec
        self.audioSummary = audioSummary
        self.audioLanguages = audioLanguages
        self.hasSubtitles = hasSubtitles
    }

    /// 详情页右侧紧凑规格胶囊。
    var displayBadges: [String] {
        var result: [String] = []
        if let resolution, !resolution.isEmpty { result.append(resolution) }
        if let dynamicRange, !dynamicRange.isEmpty { result.append(dynamicRange) }
        if let audioSummary, !audioSummary.isEmpty { result.append(audioSummary) }
        if hasSubtitles { result.append("字幕") }
        return result
    }

    /// 海报左上角精简画质角标（仅高亮 4K / HDR / DV）。
    var posterBadge: String? {
        if resolution == "4K", let dr = dynamicRange {
            return "4K \(dr)"
        }
        if resolution == "4K" { return "4K" }
        return nil
    }
}

/// 单个可播放单元（电影本体、多分段电影的其中一段、或剧集的某一集）。
struct LocalEpisodeItem: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let file: LocalFileEntry
    let seasonNumber: Int
    let episodeNumber: Int
    /// 多分段电影或特殊版本标注（如「第 1 段 · Air」「第 2 段 · 真心为你」）。
    let partLabel: String?
    let title: String
    let overview: String
    let airDate: String?
    let runtimeMinutes: Int?
    let stillURL: URL?
    /// 缺失在线剧照时本地抽帧缓存文件名（位于 Caches/LocalStills/）。
    var localStillFileName: String?
    let specs: LocalTechSpecs

    /// 详情页顶部聚焦标题，如「第1季 · 第1集 - 万神殿」。
    func heroHeadline(mediaTitle: String, isSeriesLike: Bool) -> String {
        if let partLabel, !partLabel.isEmpty {
            return "\(mediaTitle) · \(partLabel)"
        }
        guard isSeriesLike else { return mediaTitle }
        let seasonText = seasonNumber == 0 ? "特别篇" : "第\(seasonNumber)季"
        let epText = "第\(episodeNumber)集"
        if title.isEmpty || title == mediaTitle || title == epText {
            return "\(seasonText) · \(epText) - \(mediaTitle)"
        }
        return "\(seasonText) · \(epText) - \(title)"
    }

    /// 卡片下方简洁标题，如「1. 万神殿」。
    var cardCaption: String {
        if let partLabel, !partLabel.isEmpty {
            return partLabel
        }
        if title.isEmpty {
            return "第 \(episodeNumber) 集"
        }
        return "\(episodeNumber). \(title)"
    }

    /// 从文件路径与规格自动提炼易读的版本标签（如 `WEBrip · AAC 2.0` / `BDrip · FLAC · 字幕`），方便用户一眼区分同片多个版本。
    func versionDisplayCaption(index: Int) -> String {
        let tags = versionFeatureTags()
        if tags.isEmpty {
            return "版本 \(index) · \(file.fileName)"
        }
        return "版本 \(index) · \(tags.joined(separator: " · "))"
    }

    /// 供顶部副标题展示的完整版本说明（含体积）。
    func versionSubheadline(index: Int) -> String {
        var parts: [String] = ["版本 \(index)"]
        parts.append(contentsOf: versionFeatureTags())
        if file.size > 0 {
            parts.append(file.formattedSize)
        }
        return parts.joined(separator: " · ")
    }

    private func versionFeatureTags() -> [String] {
        var tags: [String] = []
        let hay = file.normalizedRelativePath.lowercased()
        if hay.contains("remux") {
            tags.append("REMUX")
        } else if hay.contains("uhd") && hay.contains("bluray") {
            tags.append("UHD 蓝光")
        } else if hay.contains("bdrip") {
            tags.append("BDrip")
        } else if hay.contains("bluray") || hay.contains("blu-ray") {
            tags.append("BluRay")
        } else if hay.contains("web-dl") || hay.contains("webdl") {
            tags.append("WEB-DL")
        } else if hay.contains("webrip") {
            tags.append("WEBrip")
        } else if hay.contains("hdrip") {
            tags.append("HDRip")
        }
        if let res = specs.resolution, !res.isEmpty, tags.isEmpty {
            tags.append(res)
        }
        if let dr = specs.dynamicRange, !dr.isEmpty {
            tags.append(dr)
        }
        if let audio = specs.audioSummary, !audio.isEmpty {
            tags.append(audio)
        }
        if specs.hasSubtitles || !file.sidecarSubtitles.isEmpty {
            tags.append("字幕")
        }
        return tags
    }
}

/// 轻量路由标识：用于 NavigationStack O(1) 推入本地详情页，避免把含数百集数据的 LocalMediaItem 当作 Hashable 路由值反复拷贝比对。
struct LocalMediaRoute: Hashable, Sendable {
    let id: String
}

/// 单季分组（支持按季独立保存演职员表，如《猎魔人》第 2/3 季与第 4 季主演切换）。
struct LocalSeasonGroup: Codable, Identifiable, Hashable, Sendable {
    let seasonNumber: Int
    let title: String
    let episodes: [LocalEpisodeItem]
    let cast: [LocalCastMember]

    var id: Int { seasonNumber }

    init(seasonNumber: Int, title: String, episodes: [LocalEpisodeItem], cast: [LocalCastMember] = []) {
        self.seasonNumber = seasonNumber
        self.title = title
        self.episodes = episodes
        self.cast = cast
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seasonNumber = try c.decode(Int.self, forKey: .seasonNumber)
        title = try c.decode(String.self, forKey: .title)
        episodes = try c.decode([LocalEpisodeItem].self, forKey: .episodes)
        cast = try c.decodeIfPresent([LocalCastMember].self, forKey: .cast) ?? []
    }
}

/// 归并后的本地片库作品（电影或合并多季的剧集）。
struct LocalMediaItem: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let kind: LocalMediaKind
    let section: LocalLibrarySection
    let title: String
    let originalTitle: String
    let overview: String
    let year: String?
    let releaseDate: String?
    let rating: Double?
    let contentRating: String?
    let runtimeMinutes: Int?
    let genres: [String]
    let posterURL: URL?
    let backdropURL: URL?
    let logoURL: URL?
    let cast: [LocalCastMember]
    let seasons: [LocalSeasonGroup]
    let addedAt: Date
    let tmdbID: Int?
    let bangumiID: Int?
    let tvmazeID: Int?
    let isMatched: Bool

    init(
        id: String,
        kind: LocalMediaKind,
        section: LocalLibrarySection,
        title: String,
        originalTitle: String,
        overview: String,
        year: String?,
        releaseDate: String?,
        rating: Double?,
        contentRating: String?,
        runtimeMinutes: Int?,
        genres: [String],
        posterURL: URL?,
        backdropURL: URL?,
        logoURL: URL? = nil,
        cast: [LocalCastMember],
        seasons: [LocalSeasonGroup],
        addedAt: Date,
        tmdbID: Int?,
        bangumiID: Int?,
        tvmazeID: Int? = nil,
        isMatched: Bool
    ) {
        self.id = id
        self.kind = kind
        self.section = section
        self.title = title
        self.originalTitle = originalTitle
        self.overview = overview
        self.year = year
        self.releaseDate = releaseDate
        self.rating = rating
        self.contentRating = contentRating
        self.runtimeMinutes = runtimeMinutes
        self.genres = genres
        self.posterURL = posterURL
        self.backdropURL = backdropURL
        self.logoURL = logoURL
        self.cast = cast
        self.seasons = seasons
        self.addedAt = addedAt
        self.tmdbID = tmdbID
        self.bangumiID = bangumiID
        self.tvmazeID = tvmazeID
        self.isMatched = isMatched
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(LocalMediaKind.self, forKey: .kind)
        section = try c.decode(LocalLibrarySection.self, forKey: .section)
        title = try c.decode(String.self, forKey: .title)
        originalTitle = try c.decode(String.self, forKey: .originalTitle)
        overview = try c.decode(String.self, forKey: .overview)
        year = try c.decodeIfPresent(String.self, forKey: .year)
        releaseDate = try c.decodeIfPresent(String.self, forKey: .releaseDate)
        rating = try c.decodeIfPresent(Double.self, forKey: .rating)
        contentRating = try c.decodeIfPresent(String.self, forKey: .contentRating)
        runtimeMinutes = try c.decodeIfPresent(Int.self, forKey: .runtimeMinutes)
        genres = try c.decodeIfPresent([String].self, forKey: .genres) ?? []
        posterURL = try c.decodeIfPresent(URL.self, forKey: .posterURL)
        backdropURL = try c.decodeIfPresent(URL.self, forKey: .backdropURL)
        logoURL = try c.decodeIfPresent(URL.self, forKey: .logoURL)
        cast = try c.decodeIfPresent([LocalCastMember].self, forKey: .cast) ?? []
        seasons = try c.decodeIfPresent([LocalSeasonGroup].self, forKey: .seasons) ?? []
        addedAt = try c.decode(Date.self, forKey: .addedAt)
        tmdbID = try c.decodeIfPresent(Int.self, forKey: .tmdbID)
        bangumiID = try c.decodeIfPresent(Int.self, forKey: .bangumiID)
        tvmazeID = try c.decodeIfPresent(Int.self, forKey: .tvmazeID)
        isMatched = try c.decodeIfPresent(Bool.self, forKey: .isMatched) ?? false
    }

    /// 是否待升级至完整中文 TMDB 元数据（本地兜底条目或仅 TVMaze 英文兜底条目）。
    var needsTMDBUpgrade: Bool {
        !isMatched || (tmdbID == nil && bangumiID == nil)
    }

    var allEpisodes: [LocalEpisodeItem] {
        seasons.flatMap(\.episodes)
    }

    var primaryEpisode: LocalEpisodeItem? {
        seasons.first?.episodes.first
    }

    /// 同部电影在 NAS 中存在多个不同压制/音轨版本（而非上下分段蓝光）。
    var isMultiVersionMovie: Bool {
        guard kind == .movie, allEpisodes.count > 1 else { return false }
        let hasExplicitParts = allEpisodes.contains { ($0.partLabel?.isEmpty == false) }
        if hasExplicitParts { return false }
        return Set(allEpisodes.map(\.episodeNumber)).count <= 1
    }

    /// 是否需要展示多集/多分段/多版本选片条。
    var showsEpisodeStrip: Bool {
        kind == .series || allEpisodes.count > 1
    }

    /// 海报左上角简洁徽章：剧集显示季数或集数，多版本电影显示「N 版本」，蓝光分段显示「N 段」，单文件电影显示 4K/HDR。
    var posterCornerBadge: String? {
        if kind == .series {
            let regularSeasons = seasons.filter { $0.seasonNumber > 0 }
            if regularSeasons.count > 1 {
                return "\(regularSeasons.count) 季"
            }
            let total = allEpisodes.count
            if total > 1 {
                return "\(total) 集"
            }
        } else if isMultiVersionMovie {
            return "\(allEpisodes.count) 版本"
        } else if allEpisodes.count > 1 {
            return "\(allEpisodes.count) 段"
        }
        return primaryEpisode?.specs.posterBadge
    }
}

/// 单个文件的观看状态（支持压缩镜像到 tvOS 永久 UserDefaults）。
struct LocalWatchState: Codable, Hashable, Sendable {
    var positionSeconds: Double
    var durationSeconds: Double
    var isWatched: Bool
    var updatedAt: Date

    /// 自动标记已看的阈值：进度达到 90% 或距片尾不足 2 分钟。
    static func shouldMarkWatched(position: Double, duration: Double) -> Bool {
        guard duration > 60 else { return false }
        let ratio = position / duration
        let remaining = duration - position
        return ratio >= 0.90 || remaining <= 120
    }

    var progressFraction: Double {
        if isWatched { return 1.0 }
        guard durationSeconds > 1 else { return 0 }
        return min(max(positionSeconds / durationSeconds, 0), 1)
    }

    var isInProgress: Bool {
        !isWatched && positionSeconds >= 5 && progressFraction < 0.90
    }

    var remainingMinutes: Int? {
        guard durationSeconds > 60, !isWatched else { return nil }
        let rem = max(0, durationSeconds - positionSeconds)
        return max(1, Int(ceil(rem / 60.0)))
    }

    var formattedResumeTime: String {
        Self.formatClock(positionSeconds)
    }

    static func formatClock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }
}

/// 同部作品的音轨与字幕偏好记忆。
struct LocalTrackPreference: Codable, Hashable, Sendable {
    var audioLanguage: String?
    var audioTitleHint: String?
    var subtitleDisabled: Bool = false
    var subtitleLanguage: String?
    var preferExternalSubtitle: Bool = true
}

/// 手动重匹配或忽略覆盖项（永久保存，重扫片库不会覆盖用户手工选择）。
struct LocalManualOverride: Codable, Hashable, Sendable {
    let fileKey: String
    var ignored: Bool = false
    var tmdbKind: LocalMediaKind?
    var tmdbID: Int?
    var bangumiID: Int?
    var customSeason: Int?
    var customEpisode: Int?
}

/// 首页「正在观看」横图卡片模型。
struct LocalContinueWatchingCard: Identifiable, Hashable, Sendable {
    let item: LocalMediaItem
    let episode: LocalEpisodeItem
    let watchState: LocalWatchState?
    let updatedAt: Date

    var id: String { item.id }

    var subtitleText: String {
        if item.showsEpisodeStrip {
            let seasonText = episode.seasonNumber == 0 ? "特别篇" : "第\(episode.seasonNumber)季"
            if let part = episode.partLabel, !part.isEmpty {
                return part
            }
            if episode.title.isEmpty || episode.title == item.title {
                return "\(seasonText) · 第\(episode.episodeNumber)集"
            }
            return "\(seasonText) · 第\(episode.episodeNumber)集 - \(episode.title)"
        }
        if let rem = watchState?.remainingMinutes {
            return "剩余 \(rem) 分钟"
        }
        return item.year ?? ""
    }

    var previewImageURL: URL? {
        episode.stillURL ?? item.backdropURL ?? item.posterURL
    }
}

/// 稳定的 64 位 FNV-1a 哈希，用于把长路径压缩为 16 字符短键以节省 UserDefaults 空间。
enum StableFileHash {
    static func shortKey(for text: String) -> String {
        let nfc = text.precomposedStringWithCanonicalMapping
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in nfc.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }
}

/// 系列聚拢与中文自然序排序器：
/// 1) 同一系列（按规范系列名、标题前缀/别名或系列目录归一化）聚拢排在一起（如《星球大战》正传 1→9 + 外传、《攻壳机动队》押井守/SAC/ARISE 三线、《空之境界》全十部、《EVA/福音战士/天鹰战士》、《星河战队/星舰战将》、《谍影重重》、《教父》、《最终幻想》、《机动警察》等），不把导演合集目录误并为一系；
/// 2) 严格满足全序传递性 `(seriesKey, subSeriesRank, explicitOrder, releaseSortDate, normalizedTitle)`，固定按简体中文拼音（`zh_Hans_CN`）+ 自然数字排序，彻底消除无序穿插与排序环。
enum LocalTitleSorter {
    private static let zhCollator = Locale(identifier: "zh_Hans_CN")

    private static let franchiseFolders: [String: String] = [
        "星球大战": "星球大战",
        "星河战队": "星河战队",
        "谍影重重": "谍影重重",
        "最终幻想": "最终幻想",
        "攻壳机动队": "攻壳机动队",
        "空之境界": "空之境界",
        "机动警察": "机动警察",
        "eva": "新世纪福音战士",
        "来自深渊": "来自深渊",
        "罗小黑": "罗小黑战记"
    ]

    struct SortKey {
        let seriesKey: String
        let subSeriesRank: Int
        let explicitOrder: Int
        let releaseSortDate: String
        let normalizedTitle: String
    }

    static func sortByTitle(_ items: [LocalMediaItem]) -> [LocalMediaItem] {
        let keyed = items.map { ($0, makeKey(for: $0)) }
        return keyed.sorted { lhs, rhs in
            compareKeys(lhs.1, rhs.1)
        }.map(\.0)
    }

    static func makeKey(for item: LocalMediaItem) -> SortKey {
        let title = item.title.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        let seriesKey = extractSeriesKey(item: item, title: title)
        let (subSeriesRank, explicitOrder) = extractRankAndOrder(item: item, title: title, seriesKey: seriesKey)
        let releaseDate: String = {
            if let rd = item.releaseDate, rd.count >= 4 { return rd }
            if let y = item.year, !y.isEmpty { return "\(y)-99-99" }
            return "9999-99-99"
        }()
        let normalizedTitle = normalizeChineseNumerals(title)
        return SortKey(
            seriesKey: normalizeChineseNumerals(seriesKey),
            subSeriesRank: subSeriesRank,
            explicitOrder: explicitOrder,
            releaseSortDate: releaseDate,
            normalizedTitle: normalizedTitle
        )
    }

    private static func compareKeys(_ lhs: SortKey, _ rhs: SortKey) -> Bool {
        if lhs.seriesKey != rhs.seriesKey {
            let cmp = lhs.seriesKey.compare(
                rhs.seriesKey,
                options: [.numeric, .diacriticInsensitive, .caseInsensitive],
                locale: zhCollator
            )
            if cmp != .orderedSame { return cmp == .orderedAscending }
        }
        if lhs.subSeriesRank != rhs.subSeriesRank {
            return lhs.subSeriesRank < rhs.subSeriesRank
        }
        if lhs.explicitOrder != rhs.explicitOrder {
            return lhs.explicitOrder < rhs.explicitOrder
        }
        if lhs.releaseSortDate != rhs.releaseSortDate {
            return lhs.releaseSortDate < rhs.releaseSortDate
        }
        return lhs.normalizedTitle.compare(
            rhs.normalizedTitle,
            options: [.numeric, .diacriticInsensitive, .caseInsensitive],
            locale: zhCollator
        ) == .orderedAscending
    }

    private static func extractSeriesKey(item: LocalMediaItem, title: String) -> String {
        let lowerTitle = title.lowercased()
        let lowerOrig = item.originalTitle.lowercased()

        // 1) 标题/原名级别同系归一化（解决港台/大陆译名及中英文混排导致的系列拆散）
        if title.hasPrefix("星舰战将") || title.hasPrefix("星河战队") || lowerOrig.hasPrefix("starship troopers") {
            return "星河战队"
        }
        if title.hasPrefix("福音战士") || title.hasPrefix("新世纪福音战士") || title.hasPrefix("天鹰战士") {
            return "新世纪福音战士"
        }
        if title.contains("星球大战") || lowerTitle.hasPrefix("star wars") || lowerOrig.hasPrefix("star wars") || lowerOrig.contains("a star wars story") {
            return "星球大战"
        }

        // 2) 系列子目录兜底（跳过导演合集目录如「宫崎骏」「新海诚」，且不把独立命名的衍生剧如 Andor/Obi-Wan 强行归到「星球大战」拼音下）
        if let rel = item.primaryEpisode?.file.normalizedRelativePath {
            let parts = rel.split(separator: "/").map(String.init)
            if parts.count >= 3 {
                let second = parts[1].precomposedStringWithCanonicalMapping.lowercased()
                if let mapped = franchiseFolders[second] {
                    if mapped != "星球大战" || item.kind == .movie || item.section == .anime {
                        return mapped
                    }
                }
                if second.hasPrefix("星球大战") && (item.kind == .movie || item.section == .anime) {
                    return "星球大战"
                }
            }
        }

        // 3) 剥离副标题与尾随章节/前后篇/续集数字，得到稳定系列根名
        var root = title
        if let colon = root.range(of: #"[：:～~—\-]"#, options: .regularExpression) {
            let candidate = String(root[..<colon.lowerBound]).trimmingCharacters(in: .whitespaces)
            if candidate.count >= 2 { root = candidate }
        }
        root = root.replacingOccurrences(
            of: #"\s*(?:第\s*[一二三四五六七八九十百0-9]+\s*[章季部集卷回话]|前篇|中篇|后篇|上篇|下篇|终章|未来福音.*|剧场版.*|新剧场版.*|\d+(?:\.\d+)?)$"#,
            with: "",
            options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        return root.count >= 2 ? root : title
    }

    private static func extractStarWarsEpisodeNumber(item: LocalMediaItem) -> Int? {
        if let tid = item.tmdbID, item.kind == .movie {
            switch tid {
            case 1893: return 1   // Episode I: 幽灵的威胁 (1999)
            case 1894: return 2   // Episode II: 克隆人的进攻 (2002)
            case 1895: return 3   // Episode III: 西斯的复仇 (2005)
            case 11:   return 4   // Episode IV: 新希望 / 星球大战 (1977)
            case 1891: return 5   // Episode V: 帝国反击战 / 星球大战2 (1980)
            case 1892: return 6   // Episode VI: 绝地归来 / 星球大战3 (1983)
            case 140607: return 7 // Episode VII: 原力觉醒 (2015)
            case 181808: return 8 // Episode VIII: 最后的绝地武士 (2017)
            case 181812: return 9 // Episode IX: 天行者崛起 (2019)
            default: break
            }
        }
        let candidates = [item.originalTitle, item.primaryEpisode?.file.fileName ?? "", item.title]
        for hay in candidates {
            if let r = hay.range(of: #"(?i)\bepisode[\s._-]+(IX|VIII|VII|VI|IV|V|III|II|I|\d{1,2})\b"#, options: .regularExpression) {
                let tok = String(hay[r]).replacingOccurrences(of: #"(?i)^episode[\s._-]+"#, with: "", options: .regularExpression)
                if let n = Int(tok) { return n }
                if let n = parseRomanNumeral(tok) { return n }
            }
        }
        let t = item.title
        if t.contains("前传1") || t.contains("幽灵的威胁") || t.contains("魅影危机") { return 1 }
        if t.contains("前传2") || t.contains("克隆人的进攻") { return 2 }
        if t.contains("前传3") || t.contains("西斯的复仇") { return 3 }
        if t == "星球大战" || t.contains("新希望") || t.contains("星球大战4") { return 4 }
        if t.contains("帝国反击战") || t.contains("星球大战5") { return 5 }
        if t.contains("绝地归来") || t.contains("星球大战6") { return 6 }
        if t.contains("原力觉醒") || t.contains("星球大战7") { return 7 }
        if t.contains("最后的绝地武士") || t.contains("星球大战8") { return 8 }
        if t.contains("天行者崛起") || t.contains("星球大战9") { return 9 }
        return nil
    }

    private static func extractRankAndOrder(item: LocalMediaItem, title: String, seriesKey: String) -> (Int, Int) {
        // 1) 星球大战：正传 Episode I→IX (rank 1) → 外传电影如侠盗一号/游侠索罗 (rank 2) → 动画剧集 (rank 3)
        if seriesKey == "星球大战" {
            if let ep = extractStarWarsEpisodeNumber(item: item) {
                return (1, ep * 10)
            }
            if item.kind == .movie {
                return (2, Int.max)
            }
            return (3, Int.max)
        }

        // 2) 攻壳机动队：押井守电影 (rank 1) → 神山健治 SAC (rank 2) → ARISE 崛起+新剧场版 (rank 3)
        if seriesKey == "攻壳机动队" {
            let lowerPath = (item.primaryEpisode?.file.normalizedRelativePath ?? "").lowercased()
            let lowerOrig = item.originalTitle.lowercased()
            if title.contains("崛起") || lowerOrig.contains("arise") || lowerPath.contains("arise") || title.contains("新剧场版") {
                if let r = title.range(of: #"崛起\s*(\d+)"#, options: .regularExpression) {
                    let digits = title[r].filter(\.isNumber)
                    if let n = Int(digits) { return (3, n * 10) }
                }
                if title.contains("新剧场版") { return (3, 900) }
                return (3, Int.max)
            }
            if title.uppercased().contains("SAC") || title.uppercased().contains("SSS") || lowerOrig.contains("stand alone complex") || lowerPath.contains("s.a.c") {
                if title.contains("笑面男") { return (2, 10) }
                if title.contains("十一人") || title.contains("2nd") { return (2, 20) }
                if title.uppercased().contains("SSS") { return (2, 30) }
                return (2, Int.max)
            }
            if title == "攻壳机动队" { return (1, 10) }
            if title.contains("无罪") { return (1, 20) }
            if title.contains("2.0") { return (1, 30) }
            return (1, Int.max)
        }

        // 3) EVA 系列自然观影顺序：TV + 旧剧场版 (rank 1) → 新剧场版 序/破/Q/终 (rank 2)
        if seriesKey == "新世纪福音战士" {
            if item.kind == .series { return (1, 0) }
            if title.contains("死与新生") { return (1, 10) }
            if title.contains("Air") || title.contains("真心为你") { return (1, 15) }
            if title.contains("DEATH") { return (1, 18) }
            if title.contains("复兴") { return (1, 20) }
            if title.contains("序") { return (2, 10) }
            if title.contains("破") { return (2, 20) }
            if title.contains("：Q") || title.hasSuffix("Q") { return (2, 30) }
            if title.contains("终") || title.contains("最后的冲击") { return (2, 40) }
            return (3, Int.max)
        }

        // 4) 最终幻想：按发行时间自然升序（灵魂深处 2001 → FF7 2005 → FF15 2016）
        if seriesKey == "最终幻想" {
            return (1, Int.max)
        }

        // 5) 显式章节：第一章..第十二章 / 终章 / 未来福音
        if let range = title.range(of: #"第\s*([一二三四五六七八九十百0-9]+)\s*[章部卷回]"#, options: .regularExpression) {
            if let num = parseChineseOrArabicNumber(String(title[range])) {
                return (1, num * 10)
            }
        }
        if seriesKey == "空之境界" {
            if title.contains("终章") { return (1, 900) }
            if title.contains("未来福音") {
                return (2, title.lowercased().contains("extra") ? 20 : 10)
            }
        }

        // 6) 前篇 / 中篇 / 后篇
        if title.contains("前篇") || title.contains("上篇") { return (1, 10) }
        if title.contains("中篇") { return (1, 20) }
        if title.contains("后篇") || title.contains("下篇") { return (1, 30) }

        // 7) 通用续集序号：首部本名(10) 与 本名+数字(N*10)，兼容「星舰战将2：联邦英雄」「教父2」「谍影重重5」「罗小黑战记 2」「银河护卫队2」等
        if title == seriesKey {
            return (1, 10)
        }
        let prefixes = seriesKey == "星河战队" ? ["星河战队", "星舰战将"] : [seriesKey]
        for prefix in prefixes where title.hasPrefix(prefix) {
            let rest = String(title.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if let r = rest.range(of: #"^(\d+)(?:$|[：:\s\-])"#, options: .regularExpression) {
                let digits = rest[r].filter(\.isNumber)
                if let n = Int(digits), n >= 1, n <= 99 {
                    return (1, n * 10)
                }
            }
        }

        return (2, Int.max)
    }

    private static func parseRomanNumeral(_ raw: String) -> Int? {
        switch raw.uppercased() {
        case "I": return 1
        case "II": return 2
        case "III": return 3
        case "IV": return 4
        case "V": return 5
        case "VI": return 6
        case "VII": return 7
        case "VIII": return 8
        case "IX": return 9
        case "X": return 10
        case "XI": return 11
        case "XII": return 12
        default: return nil
        }
    }

    private static func normalizeChineseNumerals(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"第\s*([一二三四五六七八九十百]+)\s*([章季部集卷回话])"#) else {
            return text
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var result = text
        for m in matches.reversed() {
            guard m.numberOfRanges >= 3 else { continue }
            let numStr = ns.substring(with: m.range(at: 1))
            let unit = ns.substring(with: m.range(at: 2))
            if let n = parseChineseOrArabicNumber(numStr),
               let swiftRange = Range(m.range, in: result) {
                result.replaceSubrange(swiftRange, with: String(format: "第%03d%@", n, unit))
            }
        }
        return result
    }

    private static func parseChineseOrArabicNumber(_ text: String) -> Int? {
        let digits = text.filter(\.isASCII).filter(\.isNumber)
        if !digits.isEmpty, let n = Int(digits) {
            return n
        }
        let map: [Character: Int] = [
            "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        var total = 0
        var current = 0
        var found = false
        for ch in text {
            if let val = map[ch] {
                current = val
                found = true
            } else if ch == "十" {
                total += (current == 0 ? 1 : current) * 10
                current = 0
                found = true
            } else if ch == "百" {
                total += (current == 0 ? 1 : current) * 100
                current = 0
                found = true
            }
        }
        total += current
        return found && total > 0 ? total : nil
    }
}
