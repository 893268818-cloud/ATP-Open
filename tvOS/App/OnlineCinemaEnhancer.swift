import Foundation

/// 在线单集补充剧照与简介。
struct OnlineEpisodeArtwork: Hashable, Sendable {
    let episodeNumber: Int
    let title: String
    let overview: String
    let stillURL: URL?
    let runtimeMinutes: Int?
    let airDate: String?
}

/// 通过内置免费 TMDB + Bangumi 为在线详情页补齐的影院级元数据。
struct OnlineEnrichedMetadata: Hashable, Sendable {
    let backdropURL: URL?
    let logoURL: URL?
    let rating: Double?
    let runtimeMinutes: Int?
    let releaseDate: String?
    let contentRating: String?
    let genres: [String]
    let overview: String?
    let cast: [LocalCastMember]
    let episodeArtwork: [Int: OnlineEpisodeArtwork]

    var hasAnyEpisodeStill: Bool {
        episodeArtwork.values.contains { $0.stillURL != nil }
    }
}

/// 在线播放秒级进度与已看状态存储（独立压缩存于 UserDefaults，预算严格控制，与本地片库共享总空间）。
@MainActor
final class OnlineWatchStore: ObservableObject {
    static let shared = OnlineWatchStore()

    private let defaults: UserDefaults
    private let key: String
    private static let maxEntries = 400

    @Published private(set) var states: [String: CompactWatchEntry] = [:]

    init(defaults: UserDefaults = .standard, key: String = "atp.tv.online.watchStates.v1") {
        self.defaults = defaults
        self.key = key
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: CompactWatchEntry].self, from: data) {
            self.states = decoded
        }
    }

    static func progressKey(titleID: Int, episodeMatchingName: String) -> String {
        StableFileHash.shortKey(for: "online:\(titleID):\(episodeMatchingName)")
    }

    func state(titleID: Int, episode: Episode) -> LocalWatchState? {
        states[Self.progressKey(titleID: titleID, episodeMatchingName: episode.matchingName)]?.expanded
    }

    func recordProgress(titleID: Int, episode: Episode, position: Double, duration: Double) {
        let k = Self.progressKey(titleID: titleID, episodeMatchingName: episode.matchingName)
        let existing = states[k]?.expanded
        let reachedEnd = LocalWatchState.shouldMarkWatched(position: position, duration: duration)
        let isWatched = reachedEnd || (existing?.isWatched == true && position < 5)
        let updated = LocalWatchState(
            positionSeconds: reachedEnd ? 0 : position,
            durationSeconds: max(duration, existing?.durationSeconds ?? 0),
            isWatched: isWatched,
            updatedAt: Date()
        )
        states[k] = CompactWatchEntry(from: updated)
        persist()
    }

    func toggleWatched(titleID: Int, episode: Episode) {
        let k = Self.progressKey(titleID: titleID, episodeMatchingName: episode.matchingName)
        let current = states[k]?.expanded
        let updated = LocalWatchState(
            positionSeconds: 0,
            durationSeconds: current?.durationSeconds ?? 0,
            isWatched: !(current?.isWatched ?? false),
            updatedAt: Date()
        )
        states[k] = CompactWatchEntry(from: updated)
        persist()
    }

    func clearAll() {
        states = [:]
        defaults.removeObject(forKey: key)
    }

    private func persist() {
        if states.count > Self.maxEntries {
            let trimmed = states.sorted { $0.value.t > $1.value.t }.prefix(Self.maxEntries)
            states = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }
        if let data = try? JSONEncoder().encode(states) {
            defaults.set(data, forKey: key)
        }
    }
}

/// 在线详情页静默元数据增强器：利用内置免费 TMDB Key（辅以 Bangumi）为可可影视/英文补充源补齐
/// 高清 Fanart 背景图、16:9 单集剧照、单集标题简介与演职员圆形头像。
actor OnlineMetadataEnricher {
    static let shared = OnlineMetadataEnricher()

    private var networkConfig = ScraperNetworkConfig()
    private var session: URLSession
    private var cache: [Int: OnlineEnrichedMetadata] = [:]

    init() {
        self.session = URLSession(configuration: ScraperNetworkConfig().makeSessionConfiguration(
            requestTimeout: 8,
            resourceTimeout: 16,
            allowProxyFailover: true
        ))
    }

    func updateNetworkConfig(_ config: ScraperNetworkConfig) {
        guard networkConfig != config else { return }
        networkConfig = config
        cache.removeAll()
        session = URLSession(configuration: config.makeSessionConfiguration(
            requestTimeout: 8,
            resourceTimeout: 16,
            allowProxyFailover: true
        ))
    }

    func enrich(title: CatalogTitle, detail: CatalogDetail?, tmdbKeyOverride: String? = nil) async -> OnlineEnrichedMetadata? {
        if let cached = cache[title.id] {
            return cached
        }
        let apiKey = MetadataScraper.resolvedTMDBKey(override: tmdbKeyOverride)
        guard !apiKey.isEmpty else { return nil }

        let parsed = Self.parseOnlineTitle(title.name, tags: detail?.tags ?? [])
        let episodeCount = detail?.lines.first?.episodes.count ?? 1
        let isLikelySeries = parsed.season != nil || episodeCount > 1

        let result: OnlineEnrichedMetadata?
        if isLikelySeries {
            if let tv = await fetchTVEnrichment(query: parsed.cleanTitle, season: parsed.season ?? 1, year: parsed.year, apiKey: apiKey) {
                result = tv
            } else {
                result = await fetchMovieEnrichment(query: parsed.cleanTitle, year: parsed.year, apiKey: apiKey)
            }
        } else {
            if let movie = await fetchMovieEnrichment(query: parsed.cleanTitle, year: parsed.year, apiKey: apiKey) {
                result = movie
            } else {
                result = await fetchTVEnrichment(query: parsed.cleanTitle, season: 1, year: parsed.year, apiKey: apiKey)
            }
        }

        if let result {
            cache[title.id] = result
        }
        return result
    }

    /// 剥离在线标题里的「第一季」「英文版」「国语版」「BD」等尾缀，提取干净片名与季号。
    static func parseOnlineTitle(_ raw: String, tags: [String]) -> (cleanTitle: String, season: Int?, year: Int?) {
        var name = raw.precomposedStringWithCanonicalMapping
        var season: Int?

        let cnSeasonMap: [(String, Int)] = [
            ("第十二季", 12), ("第十一季", 11), ("第十季", 10), ("第九季", 9), ("第八季", 8),
            ("第七季", 7), ("第六季", 6), ("第五季", 5), ("第四季", 4), ("第三季", 3), ("第二季", 2), ("第一季", 1)
        ]
        for (token, num) in cnSeasonMap {
            if let r = name.range(of: token) {
                season = num
                name.removeSubrange(r)
                break
            }
        }
        if season == nil, let regex = try? NSRegularExpression(pattern: #"(?i)(?:第\s*(\d{1,2})\s*季|season\s*(\d{1,2})|\bS(\d{1,2})\b)"#) {
            let ns = NSRange(name.startIndex..<name.endIndex, in: name)
            if let m = regex.firstMatch(in: name, range: ns) {
                for g in 1...3 {
                    let rg = m.range(at: g)
                    if rg.location != NSNotFound, let sr = Range(rg, in: name), let val = Int(name[sr]) {
                        season = val
                        break
                    }
                }
                if let full = Range(m.range, in: name) {
                    name.removeSubrange(full)
                }
            }
        }

        // 剥离语言/版本标记
        let noise = #"(?i)[\(（\[]?\s*(?:英文版|英语版|英語版|国语版|粤语版|日语版|原声版|中字|双语|完整版|未删减版|高清版|修复版|剧场版|english)\s*[\)）\]]?"#
        name = name.replacingOccurrences(of: noise, with: " ", options: .regularExpression)
        name = name.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-:：()（）")))

        let year = tags.compactMap { MediaNameParser.extractYear(from: $0) }.first
            ?? MediaNameParser.extractYear(from: raw)
        return (name.isEmpty ? raw : name, season, year)
    }

    /// 从在线单集名提取集号（如「第01集」「第2集」「EP03」「04」→ 1/2/3/4；日期期号如「第20261125期」返回 nil）。
    static func extractEpisodeNumber(from episodeName: String) -> Int? {
        let cleaned = episodeName.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        // 日期型综艺期号不做 TMDB 集号硬匹配
        if cleaned.range(of: #"\d{6,8}"#, options: .regularExpression) != nil {
            return nil
        }
        let patterns = [
            #"第\s*(\d{1,4})\s*[集话話]"#,
            #"(?i)(?:^|\b)ep?\s*(\d{1,4})\b"#,
            #"^(\d{1,4})$"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let ns = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
                if let m = regex.firstMatch(in: cleaned, range: ns),
                   m.numberOfRanges >= 2,
                   let r = Range(m.range(at: 1), in: cleaned),
                   let num = Int(cleaned[r]), num > 0 && num <= 2000 {
                    return num
                }
            }
        }
        return nil
    }

    // MARK: - TMDB Helpers

    private func tmdbFetch<T: Decodable>(_ type: T.Type, path: String, params: [String: String], apiKey: String) async -> T? {
        for base in networkConfig.resolvedTMDBAPIBases {
            var comps = URLComponents(string: "\(base)\(path)")
            var items = params.map { URLQueryItem(name: $0.key, value: $0.value) }
            items.append(URLQueryItem(name: "api_key", value: apiKey))
            if params["language"] == nil {
                items.append(URLQueryItem(name: "language", value: "zh-CN"))
            }
            comps?.queryItems = items
            guard let url = comps?.url else { continue }
            guard let (data, resp) = try? await session.data(from: url),
                  let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let decoded = try? JSONDecoder().decode(T.self, from: data) else { continue }
            return decoded
        }
        return nil
    }

    private func fetchTVEnrichment(query: String, season: Int, year: Int?, apiKey: String) async -> OnlineEnrichedMetadata? {
        let cfg = self.networkConfig
        // 第 2 季及之后的页面年份是当季年份而非第 1 季首播年份，传 first_air_date_year 会误漏主剧
        let premiereYear = (season <= 1) ? year : nil
        var params = ["query": query, "include_adult": "false"]
        if let premiereYear { params["first_air_date_year"] = String(premiereYear) }
        var search = await tmdbFetch(OnlineTMDBSearchList.self, path: "/search/tv", params: params, apiKey: apiKey)
        if search?.results.isEmpty ?? true, premiereYear != nil {
            search = await tmdbFetch(OnlineTMDBSearchList.self, path: "/search/tv", params: ["query": query, "include_adult": "false"], apiKey: apiKey)
        }
        guard let best = search?.results.first else { return nil }

        async let detailTask = tmdbFetch(
            OnlineTMDBTVDetail.self,
            path: "/tv/\(best.id)",
            params: ["append_to_response": "credits,content_ratings,images", "include_image_language": "zh,en,null"],
            apiKey: apiKey
        )
        async let seasonTask = tmdbFetch(OnlineTMDBSeasonDetail.self, path: "/tv/\(best.id)/season/\(season)", params: [:], apiKey: apiKey)
        let (detail, seasonDetail) = await (detailTask, seasonTask)
        guard let detail else { return nil }

        var artworkMap: [Int: OnlineEpisodeArtwork] = [:]
        for ep in seasonDetail?.episodes ?? [] {
            artworkMap[ep.episodeNumber] = OnlineEpisodeArtwork(
                episodeNumber: ep.episodeNumber,
                title: ep.name,
                overview: ep.overview,
                stillURL: MetadataScraper.tmdbImageURL(path: ep.stillPath, size: "w780", networkConfig: cfg),
                runtimeMinutes: ep.runtime,
                airDate: ep.airDate
            )
        }
        let cast = (detail.credits?.cast ?? []).prefix(16).map { m in
            LocalCastMember(
                id: "online-cast-\(m.id)",
                name: m.name,
                role: m.character ?? "",
                profileURL: MetadataScraper.tmdbImageURL(path: m.profilePath, size: "w342", networkConfig: cfg)
            )
        }
        let bestBackdrop = detail.images?.bestCleanBackdropPath ?? detail.backdropPath
        return OnlineEnrichedMetadata(
            backdropURL: MetadataScraper.tmdbImageURL(path: bestBackdrop, size: "w1280", networkConfig: cfg),
            logoURL: MetadataScraper.tmdbImageURL(path: detail.images?.bestClearLogoPath, size: "w500", networkConfig: cfg),
            rating: detail.voteAverage > 0 ? detail.voteAverage : nil,
            runtimeMinutes: detail.episodeRunTime.first,
            releaseDate: detail.firstAirDate,
            contentRating: detail.ratingBadge,
            genres: detail.genres.map(\.name),
            overview: detail.overview.isEmpty ? nil : detail.overview,
            cast: cast,
            episodeArtwork: artworkMap
        )
    }

    private func fetchMovieEnrichment(query: String, year: Int?, apiKey: String) async -> OnlineEnrichedMetadata? {
        let cfg = self.networkConfig
        var params = ["query": query, "include_adult": "false"]
        if let year { params["year"] = String(year) }
        var search = await tmdbFetch(OnlineTMDBSearchList.self, path: "/search/movie", params: params, apiKey: apiKey)
        if search?.results.isEmpty ?? true, year != nil {
            search = await tmdbFetch(OnlineTMDBSearchList.self, path: "/search/movie", params: ["query": query, "include_adult": "false"], apiKey: apiKey)
        }
        guard let best = search?.results.first else { return nil }
        guard let detail = await tmdbFetch(
            OnlineTMDBMovieDetail.self,
            path: "/movie/\(best.id)",
            params: ["append_to_response": "credits,images", "include_image_language": "zh,en,null"],
            apiKey: apiKey
        ) else {
            return nil
        }
        let cast = (detail.credits?.cast ?? []).prefix(16).map { m in
            LocalCastMember(
                id: "online-cast-\(m.id)",
                name: m.name,
                role: m.character ?? "",
                profileURL: MetadataScraper.tmdbImageURL(path: m.profilePath, size: "w342", networkConfig: cfg)
            )
        }
        let bestBackdrop = detail.images?.bestCleanBackdropPath ?? detail.backdropPath
        return OnlineEnrichedMetadata(
            backdropURL: MetadataScraper.tmdbImageURL(path: bestBackdrop, size: "w1280", networkConfig: cfg),
            logoURL: MetadataScraper.tmdbImageURL(path: detail.images?.bestClearLogoPath, size: "w500", networkConfig: cfg),
            rating: detail.voteAverage > 0 ? detail.voteAverage : nil,
            runtimeMinutes: detail.runtime,
            releaseDate: detail.releaseDate,
            contentRating: nil,
            genres: detail.genres.map(\.name),
            overview: detail.overview.isEmpty ? nil : detail.overview,
            cast: cast,
            episodeArtwork: [:]
        )
    }
}

private struct OnlineTMDBSearchList: Decodable {
    let results: [Item]
    struct Item: Decodable { let id: Int }
}

private struct OnlineTMDBCastItem: Decodable {
    let id: Int
    let name: String
    let character: String?
    let profilePath: String?
    private enum CodingKeys: String, CodingKey {
        case id, name, character
        case profilePath = "profile_path"
    }
}
private struct OnlineTMDBCredits: Decodable { let cast: [OnlineTMDBCastItem] }
private struct OnlineTMDBGenre: Decodable { let name: String }

private struct OnlineTMDBImages: Decodable {
    let backdrops: [Asset]?
    let logos: [Asset]?
    struct Asset: Decodable {
        let filePath: String
        let iso6391: String?
        let voteAverage: Double?
        private enum CodingKeys: String, CodingKey {
            case filePath = "file_path"
            case iso6391 = "iso_639_1"
            case voteAverage = "vote_average"
        }
    }
    var bestCleanBackdropPath: String? {
        guard let backdrops, !backdrops.isEmpty else { return nil }
        let clean = backdrops.filter { $0.iso6391 == nil }
        return (clean.isEmpty ? backdrops : clean).max(by: { ($0.voteAverage ?? 0) < ($1.voteAverage ?? 0) })?.filePath
    }
    var bestClearLogoPath: String? {
        guard let logos, !logos.isEmpty else { return nil }
        let pngs = logos.filter { !$0.filePath.lowercased().hasSuffix(".svg") }
        let pool = pngs.isEmpty ? logos : pngs
        func rank(_ lang: String?) -> Int {
            switch lang?.lowercased() {
            case "zh": return 3
            case "en": return 2
            case nil: return 1
            default: return 0
            }
        }
        return pool.max { lhs, rhs in
            let lr = rank(lhs.iso6391), rr = rank(rhs.iso6391)
            return lr != rr ? lr < rr : (lhs.voteAverage ?? 0) < (rhs.voteAverage ?? 0)
        }?.filePath
    }
}

private struct OnlineTMDBTVDetail: Decodable {
    let overview: String
    let firstAirDate: String?
    let episodeRunTime: [Int]
    let backdropPath: String?
    let voteAverage: Double
    let genres: [OnlineTMDBGenre]
    let credits: OnlineTMDBCredits?
    let contentRatings: CRWrap?
    let images: OnlineTMDBImages?
    struct CRWrap: Decodable { let results: [CRItem] }
    struct CRItem: Decodable {
        let iso: String
        let rating: String
        private enum CodingKeys: String, CodingKey { case iso = "iso_3166_1"; case rating }
    }
    var ratingBadge: String? {
        contentRatings?.results.first { $0.iso == "US" && !$0.rating.isEmpty }?.rating
            ?? contentRatings?.results.first { !$0.rating.isEmpty }?.rating
    }
    private enum CodingKeys: String, CodingKey {
        case overview, genres, credits, images
        case firstAirDate = "first_air_date"
        case episodeRunTime = "episode_run_time"
        case backdropPath = "backdrop_path"
        case voteAverage = "vote_average"
        case contentRatings = "content_ratings"
    }
}

private struct OnlineTMDBMovieDetail: Decodable {
    let overview: String
    let releaseDate: String?
    let runtime: Int?
    let backdropPath: String?
    let voteAverage: Double
    let genres: [OnlineTMDBGenre]
    let credits: OnlineTMDBCredits?
    let images: OnlineTMDBImages?
    private enum CodingKeys: String, CodingKey {
        case overview, runtime, genres, credits, images
        case releaseDate = "release_date"
        case backdropPath = "backdrop_path"
        case voteAverage = "vote_average"
    }
}

private struct OnlineTMDBSeasonDetail: Decodable {
    let episodes: [Ep]
    struct Ep: Decodable {
        let episodeNumber: Int
        let name: String
        let overview: String
        let stillPath: String?
        let runtime: Int?
        let airDate: String?
        private enum CodingKeys: String, CodingKey {
            case name, overview, runtime
            case episodeNumber = "episode_number"
            case stillPath = "still_path"
            case airDate = "air_date"
        }
    }
}
