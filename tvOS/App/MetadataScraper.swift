import Foundation
import OSLog

/// 手动重匹配搜索候选项（供长按重匹配 / 未匹配校对界面使用）。
struct MetadataSearchCandidate: Identifiable, Hashable, Sendable {
    let id: String
    let kind: LocalMediaKind
    let tmdbID: Int?
    let bangumiID: Int?
    let title: String
    let originalTitle: String
    let year: String?
    let overview: String
    let posterURL: URL?
    let rating: Double?
}

/// 免费多源智能刮削引擎：
/// - 主源：TMDB v3 API（支持自定义反代域名与局域网代理，拉取中文元数据、透明 ClearLogo、无字 Fanart 背景、16:9 单集剧照与演职员）
/// - 动漫专项增强：Bangumi v0 公开免费接口（免密钥，支持反代与单集标题，攻克日文副标题与 EVA 蓝光分段剧场版）
/// - 欧美剧集直连兜底：TVMaze 公开免费接口（免密钥，补齐 16:9 横版背景图、每集独立 16:9 剧照与真实分集标题/时长）
/// - 离线优雅兜底：全部在线源均受限时，自动按目录与规范片名分组入库，保证本地片库不丢片，网络恢复后一键无损升级中文元数据。
actor MetadataScraper {
    static let shared = MetadataScraper()

    private let logger = Logger(subsystem: "app.atp.player.tv", category: "Scraper")
    private var networkConfig = ScraperNetworkConfig()
    private var session: URLSession
    private var interactiveSession: URLSession
    private var preferredTMDBBase: String = ScraperNetworkConfig.defaultTMDBAPIBases[0]
    private let userAgent = "ATP-TV/1.5 (https://github.com/893268818-cloud/ATP-Open)"

    // 内存缓存，避免同部作品重复请求
    private var movieCache: [Int: TMDBMovieDetails] = [:]
    private var tvCache: [Int: TMDBTVDetails] = [:]
    private var seasonCache: [String: TMDBSeasonDetails] = [:]
    private var personCache: [Int: ActorPersonProfile] = [:]
    private var bangumiCache: [Int: BangumiSubjectDetails] = [:]
    private var bangumiEpisodesCache: [Int: [BangumiEpisode]] = [:]
    private var tvmazeEpisodesCache: [Int: [TVMazeEpisode]] = [:]
    private var lastTVMazeRequestAt: Date = .distantPast

    init() {
        let cfg = ScraperNetworkConfig()
        self.session = URLSession(configuration: cfg.makeSessionConfiguration(
            requestTimeout: 8,
            resourceTimeout: 18,
            allowProxyFailover: false
        ))
        self.interactiveSession = URLSession(configuration: cfg.makeSessionConfiguration(
            requestTimeout: 4.5,
            resourceTimeout: 6.5,
            allowProxyFailover: false
        ))
    }

    func updateNetworkConfig(_ config: ScraperNetworkConfig) {
        guard networkConfig != config else { return }
        networkConfig = config
        preferredTMDBBase = config.resolvedTMDBAPIBases.first ?? ScraperNetworkConfig.defaultTMDBAPIBases[0]
        session = URLSession(configuration: config.makeSessionConfiguration(
            requestTimeout: 8,
            resourceTimeout: 18,
            allowProxyFailover: false
        ))
        interactiveSession = URLSession(configuration: config.makeSessionConfiguration(
            requestTimeout: 4.5,
            resourceTimeout: 6.5,
            allowProxyFailover: false
        ))
    }

    /// 读取编译期注入或设置覆盖的个人免费 TMDB Key。
    static func resolvedTMDBKey(override: String? = nil) -> String {
        if let override = override?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            return override
        }
        if let plistKey = Bundle.main.object(forInfoDictionaryKey: "TMDBAPIKey") as? String {
            let trimmed = plistKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !trimmed.hasPrefix("$(") {
                return trimmed
            }
        }
        return ""
    }

    static func tmdbImageURL(
        path: String?,
        size: String,
        networkConfig: ScraperNetworkConfig = ScraperNetworkConfig()
    ) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        let base = networkConfig.resolvedTMDBImageBase
        return URL(string: "\(base)/\(size)\(path)")
    }

    /// 使用 URLComponents 构造 TVMaze 单搜地址，避免 tvOS 17+ `URL(string:)` 对 `[]` 和 `%20` 触发二次编码（`%2520`）。
    static func tvmazeSingleSearchURL(query: String) -> URL? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var comps = URLComponents(string: "https://api.tvmaze.com/singlesearch/shows")
        comps?.queryItems = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "embed[]", value: "cast")
        ]
        return comps?.url
    }

    // MARK: - Connectivity Diagnostics

    /// 并行探测 TMDB API、TMDB 图片 CDN、Bangumi API 与 TVMaze API 的实时连通性与延迟。
    func diagnoseConnectivity(
        tmdbKeyOverride: String? = nil,
        networkConfig overrideConfig: ScraperNetworkConfig? = nil
    ) async -> ScraperConnectivityReport {
        if let overrideConfig {
            updateNetworkConfig(overrideConfig)
        }
        let cfg = self.networkConfig
        let apiKey = Self.resolvedTMDBKey(override: tmdbKeyOverride)
        let probeSession = URLSession(configuration: cfg.makeSessionConfiguration(
            requestTimeout: 5,
            resourceTimeout: 7,
            allowProxyFailover: false
        ))

        async let tmdbAPI = probeTMDBAPI(apiKey: apiKey, config: cfg, session: probeSession)
        async let tmdbImg = probeTMDBImages(config: cfg, session: probeSession)
        async let bgm = probeBangumi(config: cfg, session: probeSession)
        async let tvm = probeTVMaze(session: probeSession)

        let (rAPI, rImg, rBgm, rTvm) = await (tmdbAPI, tmdbImg, bgm, tvm)
        if let workingBase = rAPI.workingBase {
            preferredTMDBBase = workingBase
        }
        return ScraperConnectivityReport(
            checkedAt: Date(),
            tmdbAPI: rAPI.status,
            tmdbImages: rImg,
            bangumi: rBgm,
            tvmaze: rTvm
        )
    }

    private func probeTMDBAPI(
        apiKey: String,
        config: ScraperNetworkConfig,
        session: URLSession
    ) async -> (status: ScraperEndpointStatus, workingBase: String?) {
        guard !apiKey.isEmpty else {
            return (
                ScraperEndpointStatus(id: "tmdb-api", name: "TMDB 元数据", ok: false, latencyMs: nil, detail: "未配置 TMDB Key"),
                nil
            )
        }
        var lastErr = "连接超时或域名受限"
        for base in config.resolvedTMDBAPIBases {
            guard var comps = URLComponents(string: "\(base)/configuration") else { continue }
            comps.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
            guard let url = comps.url else { continue }
            let start = Date()
            var req = URLRequest(url: url)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            do {
                let (_, resp) = try await session.data(for: req)
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                if let http = resp as? HTTPURLResponse {
                    if (200...299).contains(http.statusCode) {
                        let sourceTag = config.hasCustomMirror ? "反代" : (url.host == "api.tmdb.org" ? "备用" : "官方")
                        return (
                            ScraperEndpointStatus(id: "tmdb-api", name: "TMDB 元数据", ok: true, latencyMs: ms, detail: "正常（\(sourceTag) · \(ms)ms）"),
                            base
                        )
                    } else if http.statusCode == 401 {
                        lastErr = "TMDB Key 无效（HTTP 401）"
                    } else {
                        lastErr = "HTTP \(http.statusCode)"
                    }
                }
            } catch {
                lastErr = Self.friendlyNetworkError(error)
            }
        }
        return (
            ScraperEndpointStatus(id: "tmdb-api", name: "TMDB 元数据", ok: false, latencyMs: nil, detail: lastErr),
            nil
        )
    }

    private func probeTMDBImages(config: ScraperNetworkConfig, session: URLSession) async -> ScraperEndpointStatus {
        let base = config.resolvedTMDBImageBase
        // 使用固定存在的微小 TMDB 占位测试路径（《沙丘》海报 w92），HEAD 即可验证连通
        guard let url = URL(string: "\(base)/w92/d5NXSklXo0qyIYkgV94XAgMIckC.jpg") else {
            return ScraperEndpointStatus(id: "tmdb-img", name: "TMDB 海报图床", ok: false, latencyMs: nil, detail: "图片地址格式无效")
        }
        let start = Date()
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (_, resp) = try await session.data(for: req)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            if let http = resp as? HTTPURLResponse, (200...399).contains(http.statusCode) {
                return ScraperEndpointStatus(id: "tmdb-img", name: "TMDB 海报图床", ok: true, latencyMs: ms, detail: "正常（\(ms)ms）")
            }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return ScraperEndpointStatus(id: "tmdb-img", name: "TMDB 海报图床", ok: false, latencyMs: nil, detail: "HTTP \(code)")
        } catch {
            return ScraperEndpointStatus(id: "tmdb-img", name: "TMDB 海报图床", ok: false, latencyMs: nil, detail: Self.friendlyNetworkError(error))
        }
    }

    private func probeBangumi(config: ScraperNetworkConfig, session: URLSession) async -> ScraperEndpointStatus {
        let base = config.resolvedBangumiAPIBase
        guard let url = URL(string: "\(base)/v0/subjects/265") else {
            return ScraperEndpointStatus(id: "bangumi", name: "Bangumi 动漫源", ok: false, latencyMs: nil, detail: "地址格式无效")
        }
        let start = Date()
        var req = URLRequest(url: url)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (_, resp) = try await session.data(for: req)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                return ScraperEndpointStatus(id: "bangumi", name: "Bangumi 动漫源", ok: true, latencyMs: ms, detail: "正常（\(ms)ms）")
            }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return ScraperEndpointStatus(id: "bangumi", name: "Bangumi 动漫源", ok: false, latencyMs: nil, detail: "HTTP \(code)")
        } catch {
            return ScraperEndpointStatus(id: "bangumi", name: "Bangumi 动漫源", ok: false, latencyMs: nil, detail: Self.friendlyNetworkError(error))
        }
    }

    private func probeTVMaze(session: URLSession) async -> ScraperEndpointStatus {
        guard let url = URL(string: "https://api.tvmaze.com/shows/13634") else {
            return ScraperEndpointStatus(id: "tvmaze", name: "TVMaze 剧集兜底", ok: false, latencyMs: nil, detail: "地址无效")
        }
        let start = Date()
        var req = URLRequest(url: url)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (_, resp) = try await session.data(for: req)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                return ScraperEndpointStatus(id: "tvmaze", name: "TVMaze 剧集兜底", ok: true, latencyMs: ms, detail: "正常（\(ms)ms）")
            }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return ScraperEndpointStatus(id: "tvmaze", name: "TVMaze 剧集兜底", ok: false, latencyMs: nil, detail: "HTTP \(code)")
        } catch {
            return ScraperEndpointStatus(id: "tvmaze", name: "TVMaze 剧集兜底", ok: false, latencyMs: nil, detail: Self.friendlyNetworkError(error))
        }
    }

    private static func friendlyNetworkError(_ error: Error) -> String {
        let ns = error as NSError
        switch ns.code {
        case NSURLErrorTimedOut: return "连接超时（国内直连可能受阻）"
        case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost: return "无法连接服务器或 DNS 受限"
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted: return "TLS 握手被重置（域名受阻）"
        case NSURLErrorNetworkConnectionLost: return "连接被中断"
        default: return error.localizedDescription
        }
    }

    // MARK: - Full / Incremental Library Scraping

    /// 将扫描到的全部视频文件并发刮削并按全局作品 ID 合并（支持跨目录合并多季、断点续刮、分批增量落盘与离线兜底）。
    func scrapeLibrary(
        files: [LocalFileEntry],
        existingItems: [LocalMediaItem] = [],
        existingFingerprints: [String: ScannedFileFingerprint] = [:],
        forceFullRescrape: Bool = true,
        overrides: [String: LocalManualOverride],
        tmdbKeyOverride: String?,
        networkConfig overrideConfig: ScraperNetworkConfig? = nil,
        includeLocalFallback: Bool = false,
        onConnectivity: (@Sendable (ScraperConnectivityReport) -> Void)? = nil,
        onProgress: @Sendable @escaping (Int, Int, String) -> Void,
        onBatchSnapshot: (@Sendable ([LocalMediaItem], [LocalFileEntry]) -> Void)? = nil
    ) async -> (items: [LocalMediaItem], unmatched: [LocalFileEntry]) {
        if let overrideConfig {
            updateNetworkConfig(overrideConfig)
        }
        let activeConfig = self.networkConfig
        let tmdbKey = Self.resolvedTMDBKey(override: tmdbKeyOverride)

        // 快速预检各数据源连通性，避免 TMDB/Bangumi 不可达时白白卡死 10 分钟等待超时
        let report = await diagnoseConnectivity(tmdbKeyOverride: tmdbKeyOverride, networkConfig: activeConfig)
        onConnectivity?(report)
        let tmdbReachable = !tmdbKey.isEmpty && report.isTMDBAvailable
        let bangumiReachable = report.isBangumiAvailable
        let tvmazeReachable = report.isTVMazeAvailable

        // 构建可复用的已刮削文件映射
        var reusableEpisodesByFileKey: [String: (media: LocalMediaItem, episode: LocalEpisodeItem)] = [:]
        if !forceFullRescrape && !existingItems.isEmpty {
            for item in existingItems {
                for ep in item.allEpisodes {
                    reusableEpisodesByFileKey[ep.file.fileKey] = (item, ep)
                }
            }
        }

        var reusedBuckets: [String: AggregatedBucket] = [:]
        var filesNeedingScrape: [(entry: LocalFileEntry, cue: ParsedMediaCue, manual: LocalManualOverride?)] = []

        for entry in files {
            let hashed = StableFileHash.shortKey(for: entry.fileKey)
            let manual = overrides[hashed]
            if manual?.ignored == true { continue }

            if !forceFullRescrape,
               manual == nil,
               let fp = existingFingerprints[entry.fileKey],
               fp.size == entry.size,
               abs(fp.modifiedTimestamp - entry.modifiedAt.timeIntervalSince1970) < 2,
               let cached = reusableEpisodesByFileKey[entry.fileKey] {
                let m = cached.media
                // 若此前仅走了本地兜底或 TVMaze，或剧集误落成多段电影（如 38 集鬼灭之刃），自动增量重新匹配升级
                let isMisclassifiedSeries = m.kind == .movie && m.allEpisodes.count > 2
                let shouldUpgrade = tmdbReachable && (m.needsTMDBUpgrade || isMisclassifiedSeries)
                // 若此前只有旧版 TVMaze 无单集剧照，现在 TVMaze 可用则自动刷新单集剧照
                let needsTVMazeEpisodeRefresh = tvmazeReachable && m.id.hasPrefix("tvmaze:") && m.tvmazeID == nil
                if m.isMatched && !shouldUpgrade && !needsTVMazeEpisodeRefresh {
                    if var existing = reusedBuckets[m.id] {
                        existing.episodes.append(cached.episode)
                        reusedBuckets[m.id] = existing
                    } else {
                        var existingSeasonCasts: [Int: [LocalCastMember]] = [:]
                        for s in m.seasons where !s.cast.isEmpty {
                            existingSeasonCasts[s.seasonNumber] = s.cast
                        }
                        reusedBuckets[m.id] = AggregatedBucket(
                            kind: m.kind,
                            section: m.section,
                            title: m.title,
                            originalTitle: m.originalTitle,
                            overview: m.overview,
                            year: m.year,
                            releaseDate: m.releaseDate,
                            rating: m.rating,
                            contentRating: m.contentRating,
                            runtimeMinutes: m.runtimeMinutes,
                            genres: m.genres,
                            posterURL: m.posterURL,
                            backdropURL: m.backdropURL,
                            logoURL: m.logoURL,
                            cast: m.cast,
                            seasonCasts: existingSeasonCasts,
                            tmdbID: m.tmdbID,
                            bangumiID: m.bangumiID,
                            tvmazeID: m.tvmazeID,
                            isMatched: m.isMatched,
                            episodes: [cached.episode]
                        )
                    }
                    continue
                }
            }
            filesNeedingScrape.append((entry, MediaNameParser.parse(entry: entry), manual))
        }

        // 1) 按 preGroupKey 或手工覆盖先做预分组，避免同部剧多集重复检索
        var grouped: [String: [(entry: LocalFileEntry, cue: ParsedMediaCue, manual: LocalManualOverride?)]] = [:]
        for item in filesNeedingScrape {
            let key: String
            if let tid = item.manual?.tmdbID, let tkind = item.manual?.tmdbKind {
                key = "manual:tmdb:\(tkind.rawValue):\(tid)"
            } else if let bid = item.manual?.bangumiID {
                key = "manual:bgm:\(bid)"
            } else {
                key = item.cue.preGroupKey
            }
            grouped[key, default: []].append(item)
        }

        let groupKeys = grouped.keys.sorted()
        let totalGroups = groupKeys.count
        var doneGroups = 0
        var buckets = reusedBuckets
        var unmatched: [LocalFileEntry] = []

        if totalGroups == 0 {
            let built = Self.buildSortedMediaItems(from: buckets)
            return (built, unmatched)
        }

        // 直连国内备用 TMDB 节点收紧至 6 路并发减少丢包；开代理/反代时开 10 路并发；纯 TVMaze 4 路防限流
        let maxConcurrency: Int
        if tmdbReachable {
            maxConcurrency = (activeConfig.isProxyConfigured || activeConfig.hasCustomMirror) ? 10 : 6
        } else {
            maxConcurrency = 4
        }
        var keyIterator = groupKeys.makeIterator()

        struct GroupScrapeOutput: Sendable {
            let groupKey: String
            let titleHint: String
            let resolved: ResolvedEntity?
            let episodes: [LocalEpisodeItem]
            let seasonCasts: [Int: [LocalCastMember]]
            let failedFiles: [LocalFileEntry]
            let fallbackBucket: AggregatedBucket?
        }

        await withTaskGroup(of: GroupScrapeOutput.self) { group in
            func scheduleNext() {
                guard let gKey = keyIterator.next(),
                      let members = grouped[gKey],
                      let representative = members.first else { return }
                let hint = representative.cue.displayFallbackTitle
                group.addTask { [tmdbKey, tmdbReachable, bangumiReachable, tvmazeReachable, includeLocalFallback] in
                    guard !Task.isCancelled else {
                        return GroupScrapeOutput(groupKey: gKey, titleHint: hint, resolved: nil, episodes: [], seasonCasts: [:], failedFiles: [], fallbackBucket: nil)
                    }
                    guard let resolved = await self.resolveGroup(
                        members: members,
                        tmdbKey: tmdbKey,
                        tmdbReachable: tmdbReachable,
                        bangumiReachable: bangumiReachable,
                        tvmazeReachable: tvmazeReachable
                    ) else {
                        let fallback: AggregatedBucket? = includeLocalFallback
                            ? Self.makeLocalFallbackBucket(groupKey: gKey, members: members)
                            : nil
                        return GroupScrapeOutput(
                            groupKey: gKey,
                            titleHint: hint,
                            resolved: nil,
                            episodes: [],
                            seasonCasts: [:],
                            failedFiles: members.map(\.entry),
                            fallbackBucket: fallback
                        )
                    }

                    // 并发预拉单集元数据与分季演职员表（TMDB 多季 / TVMaze 全集 / Bangumi 单集）
                    var fetchedSeasonCasts: [Int: [LocalCastMember]] = [:]
                    if resolved.kind == .series {
                        if let tvID = resolved.tmdbID, tmdbReachable {
                            let uniqueSeasons = Set(members.map { $0.manual?.customSeason ?? $0.cue.season ?? 1 })
                            await self.prefetchSeasons(tvID: tvID, seasons: uniqueSeasons, apiKey: tmdbKey)
                            for s in uniqueSeasons {
                                let sc = await self.cachedSeasonCast(tvID: tvID, seasonNumber: s)
                                if !sc.isEmpty {
                                    fetchedSeasonCasts[s] = sc
                                }
                            }
                        } else if let tvmID = resolved.tvmazeID, tvmazeReachable {
                            await self.prefetchTVMazeEpisodes(showID: tvmID)
                        } else if let bgmID = resolved.bangumiID, bangumiReachable {
                            await self.prefetchBangumiEpisodes(subjectID: bgmID)
                        }
                    }

                    var builtEpisodes: [LocalEpisodeItem] = []
                    builtEpisodes.reserveCapacity(members.count)
                    for member in members {
                        let seasonNum = member.manual?.customSeason ?? member.cue.season ?? 1
                        let episodeNum = member.manual?.customEpisode ?? member.cue.episode ?? 1
                        let epMeta = await self.fetchEpisodeMeta(
                            resolved: resolved,
                            season: seasonNum,
                            episode: episodeNum,
                            cue: member.cue,
                            tmdbKey: tmdbKey,
                            tmdbReachable: tmdbReachable
                        )
                        let existingLocalStill = LocalStillExtractor.existingStillFileName(for: member.entry.fileKey)
                        builtEpisodes.append(LocalEpisodeItem(
                            id: member.entry.fileKey,
                            file: member.entry,
                            seasonNumber: seasonNum,
                            episodeNumber: episodeNum,
                            partLabel: member.cue.specialPart?.partLabel,
                            title: epMeta.title,
                            overview: epMeta.overview,
                            airDate: epMeta.airDate,
                            runtimeMinutes: epMeta.runtimeMinutes ?? resolved.runtimeMinutes,
                            stillURL: epMeta.stillURL,
                            localStillFileName: existingLocalStill,
                            specs: member.cue.specs
                        ))
                    }
                    return GroupScrapeOutput(
                        groupKey: gKey,
                        titleHint: hint,
                        resolved: resolved,
                        episodes: builtEpisodes,
                        seasonCasts: fetchedSeasonCasts,
                        failedFiles: [],
                        fallbackBucket: nil
                    )
                }
            }

            for _ in 0..<min(maxConcurrency, totalGroups) {
                scheduleNext()
            }

            while let output = await group.next() {
                doneGroups += 1
                if let resolved = output.resolved {
                    if var existing = buckets[resolved.canonicalID] {
                        existing.episodes.append(contentsOf: output.episodes)
                        if existing.posterURL == nil { existing.posterURL = resolved.posterURL }
                        if existing.backdropURL == nil { existing.backdropURL = resolved.backdropURL }
                        if existing.logoURL == nil { existing.logoURL = resolved.logoURL }
                        if existing.cast.isEmpty { existing.cast = resolved.cast }
                        for (sNum, sCast) in output.seasonCasts where !sCast.isEmpty {
                            existing.seasonCasts[sNum] = sCast
                        }
                        buckets[resolved.canonicalID] = existing
                    } else {
                        buckets[resolved.canonicalID] = AggregatedBucket(
                            kind: resolved.kind,
                            section: resolved.section,
                            title: resolved.title,
                            originalTitle: resolved.originalTitle,
                            overview: resolved.overview,
                            year: resolved.year,
                            releaseDate: resolved.releaseDate,
                            rating: resolved.rating,
                            contentRating: resolved.contentRating,
                            runtimeMinutes: resolved.runtimeMinutes,
                            genres: resolved.genres,
                            posterURL: resolved.posterURL,
                            backdropURL: resolved.backdropURL,
                            logoURL: resolved.logoURL,
                            cast: resolved.cast,
                            seasonCasts: output.seasonCasts,
                            tmdbID: resolved.tmdbID,
                            bangumiID: resolved.bangumiID,
                            tvmazeID: resolved.tvmazeID,
                            isMatched: true,
                            episodes: output.episodes
                        )
                    }
                } else {
                    unmatched.append(contentsOf: output.failedFiles)
                    if let fallback = output.fallbackBucket {
                        let localID = "local:\(output.groupKey)"
                        if var existing = buckets[localID] {
                            existing.episodes.append(contentsOf: fallback.episodes)
                            buckets[localID] = existing
                        } else {
                            buckets[localID] = fallback
                        }
                    }
                }

                onProgress(doneGroups, totalGroups, output.titleHint)
                if let onBatchSnapshot, doneGroups % 5 == 0 || doneGroups == totalGroups {
                    onBatchSnapshot(Self.buildSortedMediaItems(from: buckets), unmatched)
                }
                if !Task.isCancelled {
                    scheduleNext()
                }
            }
        }

        let items = Self.buildSortedMediaItems(from: buckets)
        return (items, unmatched)
    }

    private struct AggregatedBucket: Sendable {
        var kind: LocalMediaKind
        var section: LocalLibrarySection
        var title: String
        var originalTitle: String
        var overview: String
        var year: String?
        var releaseDate: String?
        var rating: Double?
        var contentRating: String?
        var runtimeMinutes: Int?
        var genres: [String]
        var posterURL: URL?
        var backdropURL: URL?
        var logoURL: URL?
        var cast: [LocalCastMember]
        var seasonCasts: [Int: [LocalCastMember]] = [:]
        var tmdbID: Int?
        var bangumiID: Int?
        var tvmazeID: Int?
        var isMatched: Bool
        var episodes: [LocalEpisodeItem]
    }

    private static func makeLocalFallbackBucket(
        groupKey: String,
        members: [(entry: LocalFileEntry, cue: ParsedMediaCue, manual: LocalManualOverride?)]
    ) -> AggregatedBucket? {
        guard let rep = members.first else { return nil }
        let cue = rep.cue
        let episodes: [LocalEpisodeItem] = members.map { member in
            let sNum = member.manual?.customSeason ?? member.cue.season ?? 1
            let eNum = member.manual?.customEpisode ?? member.cue.episode ?? 1
            let epTitle: String
            if let part = member.cue.specialPart?.partLabel {
                epTitle = part
            } else if let sub = member.cue.subtitleTitle, !sub.isEmpty {
                epTitle = sub
            } else if cue.kindHint == .series {
                epTitle = "第 \(eNum) 集"
            } else {
                epTitle = cue.displayFallbackTitle
            }
            return LocalEpisodeItem(
                id: member.entry.fileKey,
                file: member.entry,
                seasonNumber: sNum,
                episodeNumber: eNum,
                partLabel: member.cue.specialPart?.partLabel,
                title: epTitle,
                overview: "",
                airDate: cue.year.map(String.init),
                runtimeMinutes: nil,
                stillURL: nil,
                localStillFileName: LocalStillExtractor.existingStillFileName(for: member.entry.fileKey),
                specs: member.cue.specs
            )
        }
        return AggregatedBucket(
            kind: cue.kindHint,
            section: cue.sectionHint,
            title: cue.displayFallbackTitle,
            originalTitle: rep.entry.fileName,
            overview: "",
            year: cue.year.map(String.init),
            releaseDate: cue.year.map(String.init),
            rating: nil,
            contentRating: nil,
            runtimeMinutes: nil,
            genres: [],
            posterURL: nil,
            backdropURL: nil,
            logoURL: nil,
            cast: [],
            tmdbID: nil,
            bangumiID: nil,
            tvmazeID: nil,
            isMatched: false,
            episodes: episodes
        )
    }

    private static func buildSortedMediaItems(from buckets: [String: AggregatedBucket]) -> [LocalMediaItem] {
        buckets.map { id, bucket in
            let bySeason = Dictionary(grouping: bucket.episodes, by: \.seasonNumber)
            let sortedSeasonNums = bySeason.keys.sorted { lhs, rhs in
                if lhs == 0 { return false }
                if rhs == 0 { return true }
                return lhs < rhs
            }
            let seasons: [LocalSeasonGroup] = sortedSeasonNums.map { sNum in
                var seenKeys: Set<String> = []
                let uniqueEps = (bySeason[sNum] ?? []).filter { seenKeys.insert($0.id).inserted }
                let eps = uniqueEps.sorted { lhs, rhs in
                    if lhs.episodeNumber != rhs.episodeNumber { return lhs.episodeNumber < rhs.episodeNumber }
                    return lhs.file.normalizedRelativePath.localizedStandardCompare(rhs.file.normalizedRelativePath) == .orderedAscending
                }
                let sTitle: String
                if bucket.kind == .movie && eps.count > 1 {
                    sTitle = "蓝光分段"
                } else if sNum == 0 {
                    sTitle = "特别篇"
                } else {
                    sTitle = "第 \(sNum) 季"
                }
                return LocalSeasonGroup(
                    seasonNumber: sNum,
                    title: sTitle,
                    episodes: eps,
                    cast: bucket.seasonCasts[sNum] ?? []
                )
            }
            let latestAdded = bucket.episodes.map(\.file.modifiedAt).max() ?? Date()
            return LocalMediaItem(
                id: id,
                kind: bucket.kind,
                section: bucket.section,
                title: bucket.title,
                originalTitle: bucket.originalTitle,
                overview: bucket.overview,
                year: bucket.year,
                releaseDate: bucket.releaseDate,
                rating: bucket.rating,
                contentRating: bucket.contentRating,
                runtimeMinutes: bucket.runtimeMinutes,
                genres: bucket.genres,
                posterURL: bucket.posterURL,
                backdropURL: bucket.backdropURL,
                logoURL: bucket.logoURL,
                cast: bucket.cast,
                seasons: seasons,
                addedAt: latestAdded,
                tmdbID: bucket.tmdbID,
                bangumiID: bucket.bangumiID,
                tvmazeID: bucket.tvmazeID,
                isMatched: bucket.isMatched
            )
        }
        .sorted { lhs, rhs in
            // 已匹配有封面的作品排在纯本地兜底条目之前，同类按入库时间倒序
            if lhs.isMatched != rhs.isMatched { return lhs.isMatched && !rhs.isMatched }
            return lhs.addedAt > rhs.addedAt
        }
    }

    /// 供「手动重匹配元数据」界面使用的实时多源搜索（TMDB + Bangumi + TVMaze）。
    func searchCandidates(
        query: String,
        tmdbKeyOverride: String? = nil,
        networkConfig overrideConfig: ScraperNetworkConfig? = nil
    ) async -> [MetadataSearchCandidate] {
        if let overrideConfig {
            updateNetworkConfig(overrideConfig)
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let tmdbKey = Self.resolvedTMDBKey(override: tmdbKeyOverride)
        let cfg = self.networkConfig
        var results: [MetadataSearchCandidate] = []

        if !tmdbKey.isEmpty {
            async let movies = tmdbSearchMovies(query: trimmed, year: nil, apiKey: tmdbKey)
            async let shows = tmdbSearchTV(query: trimmed, year: nil, apiKey: tmdbKey)
            let (mList, tList) = await (movies, shows)
            for m in mList.prefix(6) {
                results.append(MetadataSearchCandidate(
                    id: "tmdb:movie:\(m.id)",
                    kind: .movie,
                    tmdbID: m.id,
                    bangumiID: nil,
                    title: m.title,
                    originalTitle: m.originalTitle,
                    year: m.releaseDate.map { String($0.prefix(4)) },
                    overview: m.overview,
                    posterURL: Self.tmdbImageURL(path: m.posterPath, size: "w342", networkConfig: cfg),
                    rating: m.voteAverage > 0 ? m.voteAverage : nil
                ))
            }
            for t in tList.prefix(6) {
                results.append(MetadataSearchCandidate(
                    id: "tmdb:tv:\(t.id)",
                    kind: .series,
                    tmdbID: t.id,
                    bangumiID: nil,
                    title: t.name,
                    originalTitle: t.originalName,
                    year: t.firstAirDate.map { String($0.prefix(4)) },
                    overview: t.overview,
                    posterURL: Self.tmdbImageURL(path: t.posterPath, size: "w342", networkConfig: cfg),
                    rating: t.voteAverage > 0 ? t.voteAverage : nil
                ))
            }
        }

        let bgmList = await bangumiSearch(keyword: trimmed, limit: 5)
        for b in bgmList {
            results.append(MetadataSearchCandidate(
                id: "bgm:\(b.id)",
                kind: b.isMovieLike ? .movie : .series,
                tmdbID: nil,
                bangumiID: b.id,
                title: b.displayTitle,
                originalTitle: b.name,
                year: b.date.map { String($0.prefix(4)) },
                overview: b.summary,
                posterURL: b.posterURL,
                rating: b.score
            ))
        }
        return results
    }

    // MARK: - Group Resolution Pipeline

    private struct ResolvedEntity: Sendable {
        let canonicalID: String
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
        let tmdbID: Int?
        let bangumiID: Int?
        let tvmazeID: Int?
    }

    private func resolveGroup(
        members: [(entry: LocalFileEntry, cue: ParsedMediaCue, manual: LocalManualOverride?)],
        tmdbKey: String,
        tmdbReachable: Bool,
        bangumiReachable: Bool,
        tvmazeReachable: Bool
    ) async -> ResolvedEntity? {
        guard let rep = members.first else { return nil }
        let cue = rep.cue

        // 0) 优先尊重用户手工重匹配
        if let manual = rep.manual {
            if let tid = manual.tmdbID, let tkind = manual.tmdbKind, tmdbReachable {
                return await fetchTMDBEntity(kind: tkind, id: tid, sectionHint: cue.sectionHint, bangumiID: manual.bangumiID, apiKey: tmdbKey)
            }
            if let bid = manual.bangumiID, bangumiReachable {
                return await fetchBangumiEntity(id: bid, kindHint: cue.kindHint, tmdbKey: tmdbKey, tmdbReachable: tmdbReachable)
            }
        }

        // 1) 专项蓝光拆分剧场版（如 EVA Revival 1998 Air + 真心为你）
        if let special = cue.specialPart {
            if tmdbReachable, let hintID = special.tmdbMovieIDHint,
               let tmdbEntity = await fetchTMDBEntity(kind: .movie, id: hintID, sectionHint: .anime, bangumiID: nil, apiKey: tmdbKey) {
                return tmdbEntity
            }
            if bangumiReachable {
                let bgmHits = await bangumiSearch(keyword: special.bangumiQuery, limit: 2)
                if let bgmID = bgmHits.first?.id,
                   let bgmEntity = await fetchBangumiEntity(id: bgmID, kindHint: .movie, tmdbKey: tmdbKey, tmdbReachable: tmdbReachable) {
                    return bgmEntity
                }
            }
        }

        // 2) 主源 TMDB 多候选检索（中/英/日 + 上级目录名 + 别名）
        if tmdbReachable {
            if let matched = await searchBestTMDBMatch(cue: cue, memberCount: members.count, apiKey: tmdbKey) {
                return matched
            }
        }

        // 3) TMDB 未命中或受限时触发动漫 / 番剧 Bangumi 检索
        if bangumiReachable {
            var bgmQueries = Array(cue.queryCandidates.prefix(2))
            if let sub = cue.subtitleTitle, !sub.isEmpty {
                bgmQueries.insert(sub, at: 0)
            }
            for q in bgmQueries.prefix(2) {
                let hits = await bangumiSearch(keyword: q, limit: 3)
                if let best = hits.first {
                    if let entity = await fetchBangumiEntity(id: best.id, kindHint: cue.kindHint, tmdbKey: tmdbKey, tmdbReachable: tmdbReachable) {
                        return entity
                    }
                }
            }
        }

        // 4) 欧美/多语剧集免密钥直连兜底：TVMaze（遍历全部拉丁/英文候选，自动修复连字符，不再卡死在中文首项）
        if tvmazeReachable && cue.kindHint == .series {
            let latinCandidates = Self.extractTVMazeCandidates(from: cue.queryCandidates)
            for candidate in latinCandidates.prefix(3) {
                if let tvm = await fetchTVMazeEntity(query: candidate, sectionHint: cue.sectionHint) {
                    return tvm
                }
            }
        }

        return nil
    }

    static func extractTVMazeCandidates(from queries: [String]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for raw in queries {
            let cleaned = raw
                .replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            // TVMaze 仅支持拉丁字母片名，过滤纯中文/日文避免无意义 404 请求
            let hasLatin = cleaned.range(of: #"[A-Za-z]{2,}"#, options: .regularExpression) != nil
            let hasCJK = cleaned.range(of: #"[\p{Han}\p{Hiragana}\p{Katakana}]"#, options: .regularExpression) != nil
            guard hasLatin && !hasCJK else { continue }
            let key = cleaned.lowercased()
            if seen.insert(key).inserted {
                result.append(cleaned)
            }
        }
        return result
    }

    private func searchBestTMDBMatch(cue: ParsedMediaCue, memberCount: Int = 1, apiKey: String) async -> ResolvedEntity? {
        let primaryKind = cue.kindHint
        let fallbackKind: LocalMediaKind = primaryKind == .series ? .movie : .series
        // 多集连续剧集组（如 S02..S05 共 38 集）严禁降级误配成单部电影/总集篇
        let kindsToSearch: [LocalMediaKind] = (primaryKind == .series && memberCount >= 2)
            ? [primaryKind]
            : [primaryKind, fallbackKind]
        var overallBest: (kind: LocalMediaKind, id: Int, score: Int, yearDiff: Int)?

        for (kindIdx, kind) in kindsToSearch.enumerated() {
            let maxQueries = kindIdx == 0 ? 4 : 2
            var bestCandidate: (id: Int, score: Int, yearDiff: Int)?
            for (idx, query) in cue.queryCandidates.prefix(maxQueries).enumerated() {
                if kind == .movie {
                    let hits = await tmdbSearchMovies(query: query, year: cue.year, apiKey: apiKey)
                    let usedYearFilter = !hits.isEmpty && cue.year != nil
                    let secondHits = hits.isEmpty && cue.year != nil ? await tmdbSearchMovies(query: query, year: nil, apiKey: apiKey) : hits
                    let total = secondHits.count
                    for (rank, hit) in secondHits.prefix(5).enumerated() {
                        let cYear = hit.releaseDate.flatMap { Int($0.prefix(4)) }
                        let s = scoreMatch(
                            query: query,
                            queryRank: idx,
                            resultRank: rank,
                            totalResults: total,
                            usedYearFilter: usedYearFilter,
                            candidateTitle: hit.title,
                            candidateOriginal: hit.originalTitle,
                            candidateYear: cYear,
                            targetYear: cue.year,
                            popularity: hit.popularity,
                            hasPoster: hit.posterPath != nil
                        )
                        let yearInTitle = cue.year.map { y in
                            let ys = String(y)
                            return hit.title.contains(ys) || hit.originalTitle.contains(ys)
                        } ?? false
                        let yDiff = (cue.year != nil && cYear != nil && !yearInTitle) ? abs(cue.year! - cYear!) : 0
                        if bestCandidate == nil || s > bestCandidate!.score {
                            bestCandidate = (hit.id, s, yDiff)
                        }
                    }
                } else {
                    let tvPremiereYear = ((cue.season ?? 1) <= 1) ? cue.year : nil
                    let hits = await tmdbSearchTV(query: query, year: tvPremiereYear, apiKey: apiKey)
                    let usedYearFilter = !hits.isEmpty && tvPremiereYear != nil
                    let secondHits = hits.isEmpty && tvPremiereYear != nil ? await tmdbSearchTV(query: query, year: nil, apiKey: apiKey) : hits
                    let total = secondHits.count
                    for (rank, hit) in secondHits.prefix(5).enumerated() {
                        let cYear = hit.firstAirDate.flatMap { Int($0.prefix(4)) }
                        let s = scoreMatch(
                            query: query,
                            queryRank: idx,
                            resultRank: rank,
                            totalResults: total,
                            usedYearFilter: usedYearFilter,
                            candidateTitle: hit.name,
                            candidateOriginal: hit.originalName,
                            candidateYear: cYear,
                            targetYear: tvPremiereYear,
                            popularity: hit.popularity,
                            hasPoster: hit.posterPath != nil
                        )
                        let yearInTitle = tvPremiereYear.map { y in
                            let ys = String(y)
                            return hit.name.contains(ys) || hit.originalName.contains(ys)
                        } ?? false
                        let yDiff = (tvPremiereYear != nil && cYear != nil && !yearInTitle) ? abs(tvPremiereYear! - cYear!) : 0
                        if bestCandidate == nil || s > bestCandidate!.score {
                            bestCandidate = (hit.id, s, yDiff)
                        }
                    }
                }
                if let best = bestCandidate, best.score >= 76 && best.yearDiff <= 2 {
                    break
                }
            }
            if let best = bestCandidate {
                let adjustedScore = kindIdx == 0 ? best.score : (best.score - 6)
                if overallBest == nil || adjustedScore > overallBest!.score {
                    overallBest = (kind, best.id, adjustedScore, best.yearDiff)
                }
                // 主类型高置信命中且年份无大偏差时，直接返回，不再查另一类型
                if kindIdx == 0 && best.score >= 52 && best.yearDiff <= 3 {
                    return await fetchTMDBEntity(kind: kind, id: best.id, sectionHint: cue.sectionHint, bangumiID: nil, apiKey: apiKey)
                }
            }
        }
        if let best = overallBest, best.score >= 46 {
            return await fetchTMDBEntity(kind: best.kind, id: best.id, sectionHint: cue.sectionHint, bangumiID: nil, apiKey: apiKey)
        }
        return nil
    }

    private func scoreMatch(
        query: String,
        queryRank: Int,
        resultRank: Int,
        totalResults: Int,
        usedYearFilter: Bool,
        candidateTitle: String,
        candidateOriginal: String,
        candidateYear: Int?,
        targetYear: Int?,
        popularity: Double,
        hasPoster: Bool
    ) -> Int {
        let qNorm = normalizeCompare(query)
        let tNorm = normalizeCompare(candidateTitle)
        let oNorm = normalizeCompare(candidateOriginal)
        var textScore = 0

        if !qNorm.isEmpty && (qNorm == tNorm || qNorm == oNorm) {
            textScore = 80
        } else if !qNorm.isEmpty && (
            tNorm.contains(qNorm) || oNorm.contains(qNorm)
            || (tNorm.count >= 2 && qNorm.contains(tNorm))
            || (oNorm.count >= 4 && qNorm.contains(oNorm))
        ) {
            textScore = 56
        } else {
            let qTokens = Set(query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
            let cTokens = Set((candidateTitle + " " + candidateOriginal).lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
            if !qTokens.isEmpty {
                let overlap = qTokens.intersection(cTokens).count
                textScore = Int(Double(overlap) / Double(qTokens.count) * 48.0)
            }
        }

        // 若年份本身属于片名一部分（如「请回答1988」「2001太空漫游」「1917」），不把它当成发行年份偏差惩罚
        let yearInTitle: Bool = {
            guard let ty = targetYear else { return false }
            let ys = String(ty)
            return candidateTitle.contains(ys) || candidateOriginal.contains(ys)
        }()
        let yearDiff: Int? = (targetYear != nil && candidateYear != nil && !yearInTitle) ? abs(targetYear! - candidateYear!) : nil

        // 信任 TMDB 服务端的多语言/简繁/英文别名索引（zh-CN 返回 JSON 不含英文或民译别名，但 TMDB 搜索 rank #0 已精准匹配）
        // 采用保底取大 max(textScore, serverIndexScore)，避免部分词命中反而掉分
        var serverIndexScore = 0
        if resultRank == 0 {
            if let diff = yearDiff, diff <= 1 {
                serverIndexScore = usedYearFilter ? 58 : 54
            } else if totalResults == 1 && (yearDiff == nil || yearDiff! <= 2) {
                serverIndexScore = queryRank == 0 ? 68 : 58
            } else if totalResults <= 3 && (yearDiff == nil || yearDiff! <= 4) {
                serverIndexScore = 48
            } else if (yearDiff == nil || yearDiff! <= 1) && popularity >= 6.0 {
                serverIndexScore = 36
            }
        }

        var score = max(textScore, serverIndexScore)
        if resultRank == 0 && textScore >= serverIndexScore && textScore > 0 {
            score += 6
        }

        if let diff = yearDiff {
            if diff == 0 { score += 24 }
            else if diff == 1 { score += 14 }
            else if diff >= 5 { score -= 38 }
            else if diff >= 3 { score -= 18 }
        }
        if hasPoster { score += 6 }
        score += min(10, Int(log10(max(1.0, popularity)) * 3.5))
        score -= queryRank * 3
        return score
    }

    private func normalizeCompare(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .lowercased()
            .replacingOccurrences(of: #"[\p{P}\p{S}\s]+"#, with: "", options: .regularExpression)
    }

    // MARK: - TMDB v3 API

    private func tmdbURL(base: String? = nil, path: String, params: [String: String], apiKey: String) -> URL? {
        let resolvedBase = base ?? preferredTMDBBase
        var comps = URLComponents(string: "\(resolvedBase)\(path)")
        var items = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        items.append(URLQueryItem(name: "api_key", value: apiKey))
        if params["language"] == nil {
            items.append(URLQueryItem(name: "language", value: "zh-CN"))
        }
        comps?.queryItems = items
        return comps?.url
    }

    private func fetchTMDBData(path: String, params: [String: String], apiKey: String) async -> Data? {
        var bases = [preferredTMDBBase]
        for fallback in networkConfig.resolvedTMDBAPIBases where !bases.contains(fallback) {
            bases.append(fallback)
        }
        for base in bases {
            guard let url = tmdbURL(base: base, path: path, params: params, apiKey: apiKey) else { continue }
            if let data = await fetchData(url: url, maxRetries: 3) {
                preferredTMDBBase = base
                return data
            }
        }
        return nil
    }

    /// 交互式快速竞速拉取 TMDB：同时向全部候选域名发请求，谁先返回 200 立刻采用并取消其余慢/黑洞连接（彻底杜绝直连卡死 30～54 秒）。
    private func fetchTMDBDataInteractive(path: String, params: [String: String], apiKey: String) async -> Data? {
        var bases = [preferredTMDBBase]
        for fallback in networkConfig.resolvedTMDBAPIBases where !bases.contains(fallback) {
            bases.append(fallback)
        }
        let candidates: [(base: String, url: URL)] = bases.compactMap { base in
            guard let url = tmdbURL(base: base, path: path, params: params, apiKey: apiKey) else { return nil }
            return (base, url)
        }
        guard !candidates.isEmpty else { return nil }
        let fastSession = self.interactiveSession
        let ua = self.userAgent

        let winner: (base: String, data: Data)? = await withTaskGroup(of: (String, Data)?.self) { group in
            for item in candidates {
                group.addTask {
                    var req = URLRequest(url: item.url)
                    req.setValue(ua, forHTTPHeaderField: "User-Agent")
                    req.timeoutInterval = 4.5
                    guard let (data, resp) = try? await fastSession.data(for: req),
                          let http = resp as? HTTPURLResponse,
                          (200...299).contains(http.statusCode),
                          !data.isEmpty else {
                        return nil
                    }
                    return (item.base, data)
                }
            }
            for await result in group {
                if let hit = result {
                    group.cancelAll()
                    return hit
                }
            }
            return nil
        }
        if let winner {
            preferredTMDBBase = winner.base
            return winner.data
        }
        return nil
    }

    private func tmdbSearchMovies(query: String, year: Int?, apiKey: String) async -> [TMDBMovieSummary] {
        var params = ["query": query, "include_adult": "false"]
        if let year { params["year"] = String(year) }
        guard let data = await fetchTMDBData(path: "/search/movie", params: params, apiKey: apiKey),
              let decoded = try? JSONDecoder().decode(TMDBSearchResponse<TMDBMovieSummary>.self, from: data) else {
            return []
        }
        return decoded.results
    }

    private func tmdbSearchTV(query: String, year: Int?, apiKey: String) async -> [TMDBTVSummary] {
        var params = ["query": query, "include_adult": "false"]
        if let year { params["first_air_date_year"] = String(year) }
        guard let data = await fetchTMDBData(path: "/search/tv", params: params, apiKey: apiKey),
              let decoded = try? JSONDecoder().decode(TMDBSearchResponse<TMDBTVSummary>.self, from: data) else {
            return []
        }
        return decoded.results
    }

    private func fetchTMDBEntity(
        kind: LocalMediaKind,
        id: Int,
        sectionHint: LocalLibrarySection,
        bangumiID: Int?,
        apiKey: String
    ) async -> ResolvedEntity? {
        let cfg = self.networkConfig
        if kind == .movie {
            let details: TMDBMovieDetails
            if let cached = movieCache[id] {
                details = cached
            } else {
                guard let data = await fetchTMDBData(
                    path: "/movie/\(id)",
                    params: [
                        "append_to_response": "credits,release_dates,images",
                        "include_image_language": "zh,en,null"
                    ],
                    apiKey: apiKey
                ), let decoded = try? JSONDecoder().decode(TMDBMovieDetails.self, from: data) else {
                    return nil
                }
                movieCache[id] = decoded
                details = decoded
            }
            let isAnimation = details.genres.contains { $0.id == 16 }
            let section: LocalLibrarySection = (isAnimation || sectionHint == .anime) ? .anime : .movies
            let cast = (details.credits?.cast ?? []).prefix(16).map { member in
                LocalCastMember(
                    id: "tmdb-p-\(member.id)",
                    name: member.name,
                    role: member.character ?? "",
                    profileURL: Self.tmdbImageURL(path: member.profilePath, size: "w342", networkConfig: cfg)
                )
            }
            let bestBackdrop = details.images?.bestCleanBackdropPath ?? details.backdropPath
            let bestLogo = details.images?.bestClearLogoPath
            return ResolvedEntity(
                canonicalID: "tmdb:movie:\(details.id)",
                kind: .movie,
                section: section,
                title: details.title,
                originalTitle: details.originalTitle,
                overview: details.overview,
                year: details.releaseDate.map { String($0.prefix(4)) },
                releaseDate: details.releaseDate,
                rating: details.voteAverage > 0 ? details.voteAverage : nil,
                contentRating: details.usCertification,
                runtimeMinutes: details.runtime,
                genres: details.genres.map(\.name),
                posterURL: Self.tmdbImageURL(path: details.posterPath, size: "w500", networkConfig: cfg),
                backdropURL: Self.tmdbImageURL(path: bestBackdrop, size: "w1280", networkConfig: cfg),
                logoURL: Self.tmdbImageURL(path: bestLogo, size: "w500", networkConfig: cfg),
                cast: cast,
                tmdbID: details.id,
                bangumiID: bangumiID,
                tvmazeID: nil
            )
        } else {
            let details: TMDBTVDetails
            if let cached = tvCache[id] {
                details = cached
            } else {
                guard let data = await fetchTMDBData(
                    path: "/tv/\(id)",
                    params: [
                        "append_to_response": "credits,aggregate_credits,content_ratings,images",
                        "include_image_language": "zh,en,null"
                    ],
                    apiKey: apiKey
                ), let decoded = try? JSONDecoder().decode(TMDBTVDetails.self, from: data) else {
                    return nil
                }
                tvCache[id] = decoded
                details = decoded
            }
            let isAnimation = details.genres.contains { $0.id == 16 }
            let section: LocalLibrarySection = (isAnimation || sectionHint == .anime) ? .anime : .series
            let cast = Self.mergedCast(
                primary: details.credits?.cast ?? [],
                aggregate: details.aggregateCredits?.cast ?? [],
                networkConfig: cfg
            )
            let bestBackdrop = details.images?.bestCleanBackdropPath ?? details.backdropPath
            let bestLogo = details.images?.bestClearLogoPath
            return ResolvedEntity(
                canonicalID: "tmdb:tv:\(details.id)",
                kind: .series,
                section: section,
                title: details.name,
                originalTitle: details.originalName,
                overview: details.overview,
                year: details.firstAirDate.map { String($0.prefix(4)) },
                releaseDate: details.firstAirDate,
                rating: details.voteAverage > 0 ? details.voteAverage : nil,
                contentRating: details.usContentRating,
                runtimeMinutes: details.episodeRunTime.first,
                genres: details.genres.map(\.name),
                posterURL: Self.tmdbImageURL(path: details.posterPath, size: "w500", networkConfig: cfg),
                backdropURL: Self.tmdbImageURL(path: bestBackdrop, size: "w1280", networkConfig: cfg),
                logoURL: Self.tmdbImageURL(path: bestLogo, size: "w500", networkConfig: cfg),
                cast: cast,
                tmdbID: details.id,
                bangumiID: bangumiID,
                tvmazeID: nil
            )
        }
    }

    /// 供详情页在切换季时按需补拉该季独立演职员表（如《猎魔人》第 2/3 季亨利·卡维尔 vs 第 4 季利亚姆·海姆斯沃斯）。
    func fetchSeasonCast(
        tvID: Int,
        seasonNumber: Int,
        tmdbKeyOverride: String? = nil,
        networkConfig overrideConfig: ScraperNetworkConfig? = nil
    ) async -> [LocalCastMember] {
        if let overrideConfig {
            updateNetworkConfig(overrideConfig)
        }
        let apiKey = Self.resolvedTMDBKey(override: tmdbKeyOverride)
        guard !apiKey.isEmpty else { return [] }
        let cached = cachedSeasonCast(tvID: tvID, seasonNumber: seasonNumber)
        if !cached.isEmpty { return cached }
        await prefetchSeasons(tvID: tvID, seasons: [seasonNumber], apiKey: apiKey)
        return cachedSeasonCast(tvID: tvID, seasonNumber: seasonNumber)
    }

    /// 按需拉取单个演员的生卒日期、出生地与简介（内存 + 磁盘缓存，多节点并行竞速秒出，TMDB 不可达时自动回落 TVMaze）。
    func fetchPersonProfile(
        for member: LocalCastMember,
        tmdbKeyOverride: String? = nil,
        networkConfig overrideConfig: ScraperNetworkConfig? = nil
    ) async -> ActorPersonProfile? {
        if let overrideConfig {
            updateNetworkConfig(overrideConfig)
        }

        // 1) 命中内存或磁盘缓存：0ms 秒出
        if let directID = member.tmdbPersonID {
            if let mem = personCache[directID] {
                return mem
            }
            if let disk = Self.loadCachedPersonProfile(personID: directID) {
                personCache[directID] = disk
                return disk
            }
        }

        // 2) 多 TMDB 域名并行竞速（最长 ~5s，绝不在国内被黑洞的域名上串行死等）
        let apiKey = Self.resolvedTMDBKey(override: tmdbKeyOverride)
        if !apiKey.isEmpty {
            let resolvedID: Int?
            if let directID = member.tmdbPersonID {
                resolvedID = directID
            } else {
                resolvedID = await searchTMDBPersonIDInteractive(name: member.name, apiKey: apiKey)
            }
            if let personID = resolvedID {
                if let mem = personCache[personID] {
                    return mem
                }
                if let disk = Self.loadCachedPersonProfile(personID: personID) {
                    personCache[personID] = disk
                    return disk
                }
                if let data = await fetchTMDBDataInteractive(
                    path: "/person/\(personID)",
                    params: ["append_to_response": "translations"],
                    apiKey: apiKey
                ),
                   let decoded = try? JSONDecoder().decode(TMDBPersonDetailsResponse.self, from: data) {
                    let profile = ActorPersonProfile(
                        id: decoded.id,
                        name: decoded.name.isEmpty ? member.name : decoded.name,
                        birthday: decoded.birthday,
                        deathday: decoded.deathday,
                        placeOfBirth: decoded.placeOfBirth,
                        biography: decoded.bestBiography,
                        knownForDepartment: decoded.knownForDepartment
                    )
                    personCache[personID] = profile
                    Self.saveCachedPersonProfile(profile)
                    return profile
                }
            }
        }

        // 3) 兜底：若 TMDB 全部超时/不可达，尝试国内直连稳定的 TVMaze 拉取生卒日期与国籍
        if let fallback = await fetchTVMazePersonFallback(name: member.name) {
            return fallback
        }
        return nil
    }

    private func searchTMDBPersonIDInteractive(name: String, apiKey: String) async -> Int? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = await fetchTMDBDataInteractive(
                path: "/search/person",
                params: ["query": trimmed],
                apiKey: apiKey
              ),
              let resp = try? JSONDecoder().decode(TMDBPersonSearchResponse.self, from: data) else {
            return nil
        }
        return resp.results.first?.id
    }

    private func fetchTVMazePersonFallback(name: String) async -> ActorPersonProfile? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.contains(where: { $0.isASCII && $0.isLetter }) else { return nil }
        var comps = URLComponents(string: "https://api.tvmaze.com/search/people")
        comps?.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        guard let url = comps?.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 4.0
        guard let (data, resp) = try? await interactiveSession.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let items = try? JSONDecoder().decode([TVMazePersonSearchHit].self, from: data),
              let hit = items.first?.person else {
            return nil
        }
        guard hit.birthday != nil || hit.deathday != nil else { return nil }
        return ActorPersonProfile(
            id: -abs(hit.id),
            name: trimmed,
            birthday: hit.birthday,
            deathday: hit.deathday,
            placeOfBirth: hit.country?.name,
            biography: nil,
            knownForDepartment: "Acting"
        )
    }

    private static func personCacheFileURL(personID: Int) -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = caches.appendingPathComponent("PersonProfiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("tmdb-\(personID).json")
    }

    private static func loadCachedPersonProfile(personID: Int) -> ActorPersonProfile? {
        guard let url = personCacheFileURL(personID: personID),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode(ActorPersonProfile.self, from: data)
    }

    private static func saveCachedPersonProfile(_ profile: ActorPersonProfile) {
        guard profile.id > 0,
              let url = personCacheFileURL(personID: profile.id),
              let data = try? JSONEncoder().encode(profile) else {
            return
        }
        try? data.write(to: url, options: .atomic)
    }

    private func cachedSeasonCast(tvID: Int, seasonNumber: Int) -> [LocalCastMember] {
        guard let details = seasonCache["\(tvID)-s\(seasonNumber)"] else {
            return []
        }
        return Self.mergedCast(
            primary: details.credits?.cast ?? [],
            aggregate: details.aggregateCredits?.cast ?? [],
            networkConfig: networkConfig
        )
    }

    private static func mergedCast(
        primary: [TMDBCast],
        aggregate: [TMDBAggregateCastMember],
        networkConfig cfg: ScraperNetworkConfig,
        limit: Int = 16
    ) -> [LocalCastMember] {
        var result: [LocalCastMember] = []
        var seen = Set<Int>()
        for member in primary where !seen.contains(member.id) {
            seen.insert(member.id)
            result.append(LocalCastMember(
                id: "tmdb-p-\(member.id)",
                name: member.name,
                role: member.character ?? "",
                profileURL: Self.tmdbImageURL(path: member.profilePath, size: "w342", networkConfig: cfg)
            ))
            if result.count >= limit { return result }
        }
        let sortedAggregate = aggregate.sorted { lhs, rhs in
            if lhs.totalEpisodeCount != rhs.totalEpisodeCount {
                return lhs.totalEpisodeCount > rhs.totalEpisodeCount
            }
            return (lhs.order ?? 9999) < (rhs.order ?? 9999)
        }
        for member in sortedAggregate where !seen.contains(member.id) {
            seen.insert(member.id)
            let role = member.roles.first(where: { !($0.character ?? "").isEmpty })?.character ?? ""
            result.append(LocalCastMember(
                id: "tmdb-p-\(member.id)",
                name: member.name,
                role: role,
                profileURL: Self.tmdbImageURL(path: member.profilePath, size: "w342", networkConfig: cfg)
            ))
            if result.count >= limit { break }
        }
        return result
    }

    private func prefetchSeasons(tvID: Int, seasons: Set<Int>, apiKey: String) async {
        let missing = seasons.filter { seasonCache["\(tvID)-s\($0)"] == nil }
        guard !missing.isEmpty else { return }
        await withTaskGroup(of: (Int, TMDBSeasonDetails?).self) { group in
            for s in missing {
                group.addTask {
                    guard let data = await self.fetchTMDBData(
                        path: "/tv/\(tvID)/season/\(s)",
                        params: ["append_to_response": "credits,aggregate_credits"],
                        apiKey: apiKey
                    ),
                          let decoded = try? JSONDecoder().decode(TMDBSeasonDetails.self, from: data) else {
                        return (s, nil)
                    }
                    return (s, decoded)
                }
            }
            for await (s, details) in group {
                if let details {
                    seasonCache["\(tvID)-s\(s)"] = details
                }
            }
        }
    }

    private func fetchEpisodeMeta(
        resolved: ResolvedEntity,
        season: Int,
        episode: Int,
        cue: ParsedMediaCue,
        tmdbKey: String,
        tmdbReachable: Bool
    ) async -> (title: String, overview: String, airDate: String?, runtimeMinutes: Int?, stillURL: URL?) {
        let cfg = self.networkConfig

        // 1) TMDB 剧集单集（真实 16:9 剧照 + 中文分集名/简介）
        if resolved.kind == .series, let tvID = resolved.tmdbID, tmdbReachable {
            let cacheKey = "\(tvID)-s\(season)"
            let seasonDetails: TMDBSeasonDetails?
            if let cached = seasonCache[cacheKey] {
                seasonDetails = cached
            } else if let data = await fetchTMDBData(path: "/tv/\(tvID)/season/\(season)", params: [:], apiKey: tmdbKey),
                      let decoded = try? JSONDecoder().decode(TMDBSeasonDetails.self, from: data) {
                seasonCache[cacheKey] = decoded
                seasonDetails = decoded
            } else {
                seasonDetails = nil
            }
            if let ep = seasonDetails?.episodes.first(where: { $0.episodeNumber == episode }) {
                return (
                    title: ep.name.isEmpty ? "第 \(episode) 集" : ep.name,
                    overview: ep.overview.isEmpty ? resolved.overview : ep.overview,
                    airDate: ep.airDate,
                    runtimeMinutes: ep.runtime,
                    stillURL: Self.tmdbImageURL(path: ep.stillPath, size: "w780", networkConfig: cfg)
                )
            }
        }

        // 2) TVMaze 剧集单集（每集独立 16:9 剧照 + 真实分集标题/时长/简介，彻底告别每集同图同名！）
        if resolved.kind == .series, let tvmID = resolved.tvmazeID {
            let eps = tvmazeEpisodesCache[tvmID] ?? []
            if let ep = eps.first(where: { $0.season == season && $0.number == episode }) {
                let epOverview = Self.stripHTML(ep.summary ?? "")
                let still = (ep.image?.original ?? ep.image?.medium).flatMap(URL.init(string:))
                return (
                    title: ep.name.isEmpty ? "第 \(episode) 集" : ep.name,
                    overview: epOverview.isEmpty ? resolved.overview : epOverview,
                    airDate: ep.airdate,
                    runtimeMinutes: ep.runtime ?? resolved.runtimeMinutes,
                    stillURL: still
                )
            }
        }

        // 3) Bangumi 番剧单集标题与简介
        if resolved.kind == .series, let bgmID = resolved.bangumiID {
            let eps = bangumiEpisodesCache[bgmID] ?? []
            if let ep = eps.first(where: { Int(($0.ep ?? $0.sort ?? -1).rounded()) == episode && ($0.type ?? 0) == 0 }) {
                let bestTitle = (ep.nameCn?.isEmpty == false ? ep.nameCn : ep.name) ?? "第 \(episode) 集"
                let mins = ep.durationSeconds.flatMap { $0 > 0 ? max(1, $0 / 60) : nil }
                return (
                    title: bestTitle,
                    overview: (ep.desc?.isEmpty == false ? ep.desc! : resolved.overview),
                    airDate: ep.airdate,
                    runtimeMinutes: mins ?? resolved.runtimeMinutes,
                    stillURL: nil // 留空以便触发本地真实视频抽帧，不用竖版海报拉伸充数
                )
            }
        }

        // 4) 电影或无在线单集剧照的剧集：电影可用作品背景图；剧集置 nil 让 LocalStillExtractor 按集抽真实 16:9 画面
        let fallbackTitle: String
        if let part = cue.specialPart?.partLabel {
            fallbackTitle = part
        } else if let sub = cue.subtitleTitle, !sub.isEmpty {
            fallbackTitle = sub
        } else if resolved.kind == .series {
            fallbackTitle = "第 \(episode) 集"
        } else {
            fallbackTitle = resolved.title
        }
        return (
            title: fallbackTitle,
            overview: resolved.overview,
            airDate: resolved.releaseDate,
            runtimeMinutes: resolved.runtimeMinutes,
            stillURL: resolved.kind == .movie ? resolved.backdropURL : nil
        )
    }

    // MARK: - Bangumi v0 Public Free API (Zero Key)

    private func bangumiSearch(keyword: String, limit: Int) async -> [BangumiSubjectSummary] {
        let base = networkConfig.resolvedBangumiAPIBase
        guard let url = URL(string: "\(base)/v0/search/subjects?limit=\(limit)") else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["keyword": keyword, "filter": ["type": [2]]]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(BangumiSearchResponse.self, from: data) else {
            return []
        }
        return decoded.data
    }

    private func prefetchBangumiEpisodes(subjectID: Int) async {
        guard bangumiEpisodesCache[subjectID] == nil else { return }
        let base = networkConfig.resolvedBangumiAPIBase
        guard let url = URL(string: "\(base)/v0/episodes?subject_id=\(subjectID)&limit=100") else { return }
        if let data = await fetchData(url: url),
           let decoded = try? JSONDecoder().decode(BangumiEpisodesResponse.self, from: data) {
            bangumiEpisodesCache[subjectID] = decoded.data
        }
    }

    private func fetchBangumiEntity(
        id: Int,
        kindHint: LocalMediaKind,
        tmdbKey: String,
        tmdbReachable: Bool
    ) async -> ResolvedEntity? {
        let details: BangumiSubjectDetails
        if let cached = bangumiCache[id] {
            details = cached
        } else {
            let base = networkConfig.resolvedBangumiAPIBase
            guard let url = URL(string: "\(base)/v0/subjects/\(id)"),
                  let data = await fetchData(url: url),
                  let decoded = try? JSONDecoder().decode(BangumiSubjectDetails.self, from: data) else {
                return nil
            }
            bangumiCache[id] = decoded
            details = decoded
        }

        if tmdbReachable {
            let linkQueries = [details.nameCn, details.name].filter { !$0.isEmpty }
            let yr = details.date.flatMap { Int($0.prefix(4)) }
            let targetKind: LocalMediaKind = details.isMovieLike ? .movie : kindHint
            for q in linkQueries {
                if targetKind == .movie {
                    let hits = await tmdbSearchMovies(query: q, year: yr, apiKey: tmdbKey)
                    if let first = hits.first,
                       let linked = await fetchTMDBEntity(kind: .movie, id: first.id, sectionHint: .anime, bangumiID: id, apiKey: tmdbKey) {
                        return linked
                    }
                } else {
                    let hits = await tmdbSearchTV(query: q, year: yr, apiKey: tmdbKey)
                    if let first = hits.first,
                       let linked = await fetchTMDBEntity(kind: .series, id: first.id, sectionHint: .anime, bangumiID: id, apiKey: tmdbKey) {
                        return linked
                    }
                }
            }
        }

        let poster = details.posterURL
        return ResolvedEntity(
            canonicalID: "bgm:\(details.id)",
            kind: details.isMovieLike ? .movie : kindHint,
            section: .anime,
            title: details.displayTitle,
            originalTitle: details.name,
            overview: details.summary,
            year: details.date.map { String($0.prefix(4)) },
            releaseDate: details.date,
            rating: details.score,
            contentRating: nil,
            runtimeMinutes: nil,
            genres: ["动画"],
            posterURL: poster,
            backdropURL: nil, // 不把竖版封面强行当作横屏背景图
            logoURL: nil,
            cast: [],
            tmdbID: nil,
            bangumiID: details.id,
            tvmazeID: nil
        )
    }

    // MARK: - TVMaze Public Free Fallback (Fixed Encoding + Backgrounds + Per-Episode Stills)

    private func paceTVMazeIfNeeded() async {
        let now = Date()
        let elapsed = now.timeIntervalSince(lastTVMazeRequestAt)
        if elapsed < 0.16 {
            let waitMs = Int(((0.16 - elapsed) * 1000).rounded())
            try? await Task.sleep(for: .milliseconds(max(20, waitMs)))
        }
        lastTVMazeRequestAt = Date()
    }

    private func fetchTVMazeEntity(query: String, sectionHint: LocalLibrarySection) async -> ResolvedEntity? {
        guard let url = Self.tvmazeSingleSearchURL(query: query) else { return nil }
        await paceTVMazeIfNeeded()
        guard let data = await fetchData(url: url, maxRetries: 3),
              let show = try? JSONDecoder().decode(TVMazeShow.self, from: data) else {
            return nil
        }

        // 并行获取 16:9 横版背景图（避免拿竖版海报强行裁切当详情页大背景）
        await paceTVMazeIfNeeded()
        var horizontalBackdrop: URL?
        var posterURL: URL? = (show.image?.medium ?? show.image?.original).flatMap(URL.init(string:))
        if let imgURL = URL(string: "https://api.tvmaze.com/shows/\(show.id)/images"),
           let imgData = await fetchData(url: imgURL, maxRetries: 2),
           let images = try? JSONDecoder().decode([TVMazeShowImage].self, from: imgData) {
            if let bg = images.first(where: { $0.type == "background" }),
               let bgStr = bg.resolutions?.original?.url ?? bg.resolutions?.medium?.url {
                horizontalBackdrop = URL(string: bgStr)
            }
            if let mainPoster = images.first(where: { $0.type == "poster" && $0.main == true })
                ?? images.first(where: { $0.type == "poster" }),
               let pStr = mainPoster.resolutions?.medium?.url ?? mainPoster.resolutions?.original?.url {
                posterURL = URL(string: pStr)
            }
        }

        let cast = (show.embedded?.cast ?? []).prefix(16).map { item in
            LocalCastMember(
                id: "tvm-\(item.person.id)",
                name: item.person.name,
                role: item.character?.name ?? "",
                profileURL: (item.person.image?.medium ?? item.person.image?.original).flatMap(URL.init(string:))
            )
        }
        let plainSummary = Self.stripHTML(show.summary ?? "")
        return ResolvedEntity(
            canonicalID: "tvmaze:\(show.id)",
            kind: .series,
            section: sectionHint == .anime ? .anime : .series,
            title: show.name,
            originalTitle: show.name,
            overview: plainSummary,
            year: show.premiered.map { String($0.prefix(4)) },
            releaseDate: show.premiered,
            rating: show.rating?.average,
            contentRating: nil,
            runtimeMinutes: show.averageRuntime,
            genres: show.genres,
            posterURL: posterURL,
            backdropURL: horizontalBackdrop,
            logoURL: nil,
            cast: cast,
            tmdbID: nil,
            bangumiID: nil,
            tvmazeID: show.id
        )
    }

    private func prefetchTVMazeEpisodes(showID: Int) async {
        guard tvmazeEpisodesCache[showID] == nil else { return }
        guard let url = URL(string: "https://api.tvmaze.com/shows/\(showID)/episodes") else { return }
        await paceTVMazeIfNeeded()
        if let data = await fetchData(url: url, maxRetries: 3),
           let decoded = try? JSONDecoder().decode([TVMazeEpisode].self, from: data) {
            tvmazeEpisodesCache[showID] = decoded
        }
    }

    private static func stripHTML(_ html: String) -> String {
        html.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func fetchData(url: URL, maxRetries: Int = 2) async -> Data? {
        var req = URLRequest(url: url)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for attempt in 0..<max(1, maxRetries) {
            guard !Task.isCancelled else { return nil }
            guard let (data, response) = try? await session.data(for: req),
                  let http = response as? HTTPURLResponse else {
                if attempt + 1 < maxRetries {
                    try? await Task.sleep(for: .milliseconds(350))
                    continue
                }
                return nil
            }
            if (200...299).contains(http.statusCode) {
                return data
            }
            if http.statusCode == 429 && attempt + 1 < maxRetries {
                let headerDelay = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "")
                let backoff = headerDelay ?? (0.75 * pow(2.0, Double(attempt)))
                try? await Task.sleep(for: .seconds(min(max(backoff, 0.4), 4.0)))
                continue
            }
            return nil
        }
        return nil
    }
}

// MARK: - Wire Models (TMDB / Bangumi / TVMaze)

private struct TMDBSearchResponse<T: Decodable>: Decodable {
    let results: [T]
}

private struct TMDBMovieSummary: Decodable {
    let id: Int
    let title: String
    let originalTitle: String
    let overview: String
    let releaseDate: String?
    let posterPath: String?
    let backdropPath: String?
    let voteAverage: Double
    let popularity: Double

    private enum CodingKeys: String, CodingKey {
        case id, title, overview, popularity
        case originalTitle = "original_title"
        case releaseDate = "release_date"
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
        case voteAverage = "vote_average"
    }
}

private struct TMDBTVSummary: Decodable {
    let id: Int
    let name: String
    let originalName: String
    let overview: String
    let firstAirDate: String?
    let posterPath: String?
    let backdropPath: String?
    let voteAverage: Double
    let popularity: Double

    private enum CodingKeys: String, CodingKey {
        case id, name, overview, popularity
        case originalName = "original_name"
        case firstAirDate = "first_air_date"
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
        case voteAverage = "vote_average"
    }
}

private struct TMDBGenre: Decodable {
    let id: Int
    let name: String
}

private struct TMDBCredits: Decodable {
    let cast: [TMDBCast]
}

private struct TMDBCast: Decodable {
    let id: Int
    let name: String
    let character: String?
    let profilePath: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, character
        case profilePath = "profile_path"
    }
}

private struct TMDBImagesGroup: Decodable {
    let backdrops: [TMDBImageAsset]?
    let logos: [TMDBImageAsset]?

    /// 优先挑选无文字的 16:9 电影剧照（iso_639_1 == nil），避免背景图上出现与标题冲突的大字。
    var bestCleanBackdropPath: String? {
        guard let backdrops, !backdrops.isEmpty else { return nil }
        let textless = backdrops.filter { $0.iso6391 == nil }
        let pool = textless.isEmpty ? backdrops : textless
        return pool.max(by: { ($0.voteAverage ?? 0) < ($1.voteAverage ?? 0) })?.filePath
    }

    /// 优先挑选透明 PNG 官方标题 Logo（中文 > 英文 > 无语言标识）。
    var bestClearLogoPath: String? {
        guard let logos, !logos.isEmpty else { return nil }
        let pngs = logos.filter { !$0.filePath.lowercased().hasSuffix(".svg") }
        let pool = pngs.isEmpty ? logos : pngs
        func langRank(_ lang: String?) -> Int {
            switch lang?.lowercased() {
            case "zh": return 3
            case "en": return 2
            case nil: return 1
            default: return 0
            }
        }
        return pool.max { lhs, rhs in
            let lRank = langRank(lhs.iso6391)
            let rRank = langRank(rhs.iso6391)
            if lRank != rRank { return lRank < rRank }
            return (lhs.voteAverage ?? 0) < (rhs.voteAverage ?? 0)
        }?.filePath
    }
}

private struct TMDBImageAsset: Decodable {
    let filePath: String
    let iso6391: String?
    let voteAverage: Double?

    private enum CodingKeys: String, CodingKey {
        case filePath = "file_path"
        case iso6391 = "iso_639_1"
        case voteAverage = "vote_average"
    }
}

private struct TMDBMovieDetails: Decodable {
    let id: Int
    let title: String
    let originalTitle: String
    let overview: String
    let releaseDate: String?
    let runtime: Int?
    let posterPath: String?
    let backdropPath: String?
    let voteAverage: Double
    let genres: [TMDBGenre]
    let credits: TMDBCredits?
    let releaseDates: ReleaseDatesWrapper?
    let images: TMDBImagesGroup?

    struct ReleaseDatesWrapper: Decodable {
        let results: [CountryRelease]
    }
    struct CountryRelease: Decodable {
        let iso31661: String
        let releaseDates: [ReleaseCert]
        private enum CodingKeys: String, CodingKey {
            case iso31661 = "iso_3166_1"
            case releaseDates = "release_dates"
        }
    }
    struct ReleaseCert: Decodable {
        let certification: String
    }

    var usCertification: String? {
        releaseDates?.results
            .first { $0.iso31661 == "US" }?
            .releaseDates
            .map(\.certification)
            .first { !$0.isEmpty }
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, overview, runtime, genres, credits, images
        case originalTitle = "original_title"
        case releaseDate = "release_date"
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
        case voteAverage = "vote_average"
        case releaseDates = "release_dates"
    }
}

private struct TMDBTVDetails: Decodable {
    let id: Int
    let name: String
    let originalName: String
    let overview: String
    let firstAirDate: String?
    let episodeRunTime: [Int]
    let posterPath: String?
    let backdropPath: String?
    let voteAverage: Double
    let genres: [TMDBGenre]
    let credits: TMDBCredits?
    let aggregateCredits: TMDBAggregateCredits?
    let contentRatings: ContentRatingsWrapper?
    let images: TMDBImagesGroup?

    struct ContentRatingsWrapper: Decodable {
        let results: [CountryRating]
    }
    struct CountryRating: Decodable {
        let iso31661: String
        let rating: String
        private enum CodingKeys: String, CodingKey {
            case iso31661 = "iso_3166_1"
            case rating
        }
    }

    var usContentRating: String? {
        contentRatings?.results.first { $0.iso31661 == "US" && !$0.rating.isEmpty }?.rating
            ?? contentRatings?.results.first { !$0.rating.isEmpty }?.rating
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, overview, genres, credits, images
        case aggregateCredits = "aggregate_credits"
        case originalName = "original_name"
        case firstAirDate = "first_air_date"
        case episodeRunTime = "episode_run_time"
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
        case voteAverage = "vote_average"
        case contentRatings = "content_ratings"
    }
}

private struct TMDBSeasonDetails: Decodable {
    let seasonNumber: Int
    let episodes: [TMDBEpisode]
    let credits: TMDBCredits?
    let aggregateCredits: TMDBAggregateCredits?

    private enum CodingKeys: String, CodingKey {
        case seasonNumber = "season_number"
        case episodes
        case credits
        case aggregateCredits = "aggregate_credits"
    }
}

private struct TMDBAggregateCredits: Decodable {
    let cast: [TMDBAggregateCastMember]
}

private struct TMDBAggregateCastMember: Decodable {
    let id: Int
    let name: String
    let profilePath: String?
    let roles: [Role]
    let totalEpisodeCount: Int
    let order: Int?

    struct Role: Decodable {
        let character: String?
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, roles, order
        case profilePath = "profile_path"
        case totalEpisodeCount = "total_episode_count"
    }
}

private struct TMDBPersonDetailsResponse: Decodable {
    let id: Int
    let name: String
    let birthday: String?
    let deathday: String?
    let placeOfBirth: String?
    let biography: String?
    let knownForDepartment: String?
    let translations: TranslationsWrapper?

    struct TranslationsWrapper: Decodable {
        let translations: [TranslationItem]
    }

    struct TranslationItem: Decodable {
        let iso6391: String?
        let iso31661: String?
        let data: TranslationData?

        private enum CodingKeys: String, CodingKey {
            case iso6391 = "iso_639_1"
            case iso31661 = "iso_3166_1"
            case data
        }
    }

    struct TranslationData: Decodable {
        let biography: String?
    }

    /// 优先简体中文，缺失时按 简中 > 繁中 > 英文 自动从单次响应的 translations 补齐，零额外网络请求。
    var bestBiography: String? {
        if let direct = biography?.trimmingCharacters(in: .whitespacesAndNewlines), !direct.isEmpty {
            return direct
        }
        guard let list = translations?.translations, !list.isEmpty else { return nil }
        let priorities: [(String, String?)] = [
            ("zh", "CN"), ("zh", "SG"), ("zh", "TW"), ("zh", "HK"), ("zh", nil), ("en", "US"), ("en", nil)
        ]
        for (lang, region) in priorities {
            if let hit = list.first(where: { item in
                item.iso6391?.lowercased() == lang
                    && (region == nil || item.iso31661?.uppercased() == region)
                    && !(item.data?.biography?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            }), let text = hit.data?.biography?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return text
            }
        }
        return nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, birthday, deathday, biography, translations
        case placeOfBirth = "place_of_birth"
        case knownForDepartment = "known_for_department"
    }
}

private struct TMDBPersonSearchResponse: Decodable {
    let results: [Item]
    struct Item: Decodable {
        let id: Int
    }
}

private struct TVMazePersonSearchHit: Decodable {
    let person: Person
    struct Person: Decodable {
        let id: Int
        let name: String
        let birthday: String?
        let deathday: String?
        let country: Country?
        struct Country: Decodable {
            let name: String?
        }
    }
}

private struct TMDBEpisode: Decodable {
    let episodeNumber: Int
    let name: String
    let overview: String
    let airDate: String?
    let runtime: Int?
    let stillPath: String?

    private enum CodingKeys: String, CodingKey {
        case name, overview, runtime
        case episodeNumber = "episode_number"
        case airDate = "air_date"
        case stillPath = "still_path"
    }
}

private struct BangumiSearchResponse: Decodable {
    let data: [BangumiSubjectSummary]
}

private struct BangumiSubjectSummary: Decodable {
    let id: Int
    let name: String
    let nameCn: String
    let summary: String
    let date: String?
    let platform: String?
    let images: BangumiImages?
    let rating: BangumiRating?

    var displayTitle: String { nameCn.isEmpty ? name : nameCn }
    var score: Double? { rating?.score.flatMap { $0 > 0 ? $0 : nil } }
    var isMovieLike: Bool { platform == "剧场版" }
    var posterURL: URL? { (images?.large ?? images?.common ?? images?.medium).flatMap(URL.init(string:)) }

    private enum CodingKeys: String, CodingKey {
        case id, name, summary, date, platform, images, rating
        case nameCn = "name_cn"
    }
}

private struct BangumiSubjectDetails: Decodable {
    let id: Int
    let name: String
    let nameCn: String
    let summary: String
    let date: String?
    let platform: String?
    let images: BangumiImages?
    let rating: BangumiRating?

    var displayTitle: String { nameCn.isEmpty ? name : nameCn }
    var score: Double? { rating?.score.flatMap { $0 > 0 ? $0 : nil } }
    var isMovieLike: Bool { platform == "剧场版" }
    var posterURL: URL? { (images?.large ?? images?.common ?? images?.medium).flatMap(URL.init(string:)) }

    private enum CodingKeys: String, CodingKey {
        case id, name, summary, date, platform, images, rating
        case nameCn = "name_cn"
    }
}

private struct BangumiEpisodesResponse: Decodable {
    let data: [BangumiEpisode]
}

private struct BangumiEpisode: Decodable {
    let id: Int
    let type: Int?
    let sort: Double?
    let ep: Double?
    let name: String?
    let nameCn: String?
    let airdate: String?
    let desc: String?
    let durationSeconds: Int?

    private enum CodingKeys: String, CodingKey {
        case id, type, sort, ep, name, airdate, desc
        case nameCn = "name_cn"
        case durationSeconds = "duration_seconds"
    }
}

private struct BangumiImages: Decodable {
    let large: String?
    let common: String?
    let medium: String?
}

private struct BangumiRating: Decodable {
    let score: Double?
}

private struct TVMazeShow: Decodable {
    let id: Int
    let name: String
    let summary: String?
    let premiered: String?
    let averageRuntime: Int?
    let genres: [String]
    let rating: TVMazeRating?
    let image: TVMazeImage?
    let embedded: TVMazeEmbedded?

    private enum CodingKeys: String, CodingKey {
        case id, name, summary, premiered, averageRuntime, genres, rating, image
        case embedded = "_embedded"
    }
}

private struct TVMazeRating: Decodable { let average: Double? }
private struct TVMazeImage: Decodable { let medium: String?; let original: String? }
private struct TVMazeEmbedded: Decodable { let cast: [TVMazeCastItem]? }
private struct TVMazeCastItem: Decodable {
    let person: TVMazePerson
    let character: TVMazeCharacter?
}
private struct TVMazePerson: Decodable { let id: Int; let name: String; let image: TVMazeImage? }
private struct TVMazeCharacter: Decodable { let name: String }

private struct TVMazeShowImage: Decodable {
    let type: String?
    let main: Bool?
    let resolutions: Resolutions?
    struct Resolutions: Decodable {
        let original: Asset?
        let medium: Asset?
    }
    struct Asset: Decodable {
        let url: String?
    }
}

private struct TVMazeEpisode: Decodable {
    let id: Int
    let season: Int
    let number: Int?
    let name: String
    let airdate: String?
    let runtime: Int?
    let image: TVMazeImage?
    let summary: String?
}
