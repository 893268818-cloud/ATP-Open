import Foundation

struct MacCMSEndpoint: Sendable {
    let source: MediaSource
    let host: String
    let baseURL: URL
    let idOffset: Int
    let preferredPlayerHints: [String]
}

struct ArchiveEntry: Sendable {
    let id: Int
    let remoteID: String
    let identifier: String
    let seasonPrefix: String?
    let name: String
    let subtitle: String
    let synopsis: String
    let tags: [String]
    let aliases: [String]
    let poster: URL

    func asCatalogTitle(poster overridePoster: URL? = nil) -> CatalogTitle {
        CatalogTitle(
            id: id,
            name: name,
            poster: overridePoster ?? poster,
            subtitle: subtitle,
            rating: nil,
            sources: [SourceRef(source: .archive, remoteID: remoteID)]
        )
    }

    func matches(query: String) -> Bool {
        let base = SearchShortcut.strippedBaseQuery(query)
        let compactBase = SearchTitleKey.compact(base)
        guard !compactBase.isEmpty else { return false }
        let keys = ([name] + aliases).map(SearchTitleKey.init)
        let romanized = TitleSearchIndex.isRomanized(base)
        if keys.contains(where: { $0.score(compactBase, romanized: romanized) > 0 }) {
            return true
        }
        let tokens = base.split(whereSeparator: \.isWhitespace).map { SearchTitleKey.compact(String($0)) }.filter { !$0.isEmpty }
        guard tokens.count > 1 else { return false }
        return tokens.allSatisfy { token in
            let isRoman = TitleSearchIndex.isRomanized(token)
            return keys.contains { $0.score(token, romanized: isRoman) > 0 }
        }
    }
}

/// 管理免登录直连的英文动漫补充片源（公开苹果 CMS 英文条目 + Internet Archive 公开直链 MP4）。
actor EnglishSourceCatalog {
    static let shared = EnglishSourceCatalog()
    private static let byteLimit = 3_000_000

    static let macCMSEndpoints: [MacCMSEndpoint] = [
        MacCMSEndpoint(
            source: .modu,
            host: "caiji.moduapi.cc",
            baseURL: URL(string: "https://caiji.moduapi.cc/api.php/provide/vod/")!,
            idOffset: 100_000_000,
            preferredPlayerHints: ["modum3u8", "m3u8"]
        ),
        MacCMSEndpoint(
            source: .guangsu,
            host: "api.guangsuapi.com",
            baseURL: URL(string: "https://api.guangsuapi.com/api.php/provide/vod/")!,
            idOffset: 200_000_000,
            preferredPlayerHints: ["gsm3u8", "m3u8"]
        ),
        MacCMSEndpoint(
            source: .subo,
            host: "subocaiji.com",
            baseURL: URL(string: "https://subocaiji.com/api.php/provide/vod/")!,
            idOffset: 300_000_000,
            preferredPlayerHints: ["subm3u8", "m3u8"]
        )
    ]

    static let archiveEntries: [ArchiveEntry] = [
        ArchiveEntry(
            id: 400_000_001,
            remoteID: "octonauts-2010-episodes:S01",
            identifier: "octonauts-2010-episodes",
            seasonPrefix: "S01",
            name: "海底小纵队 第一季 英文版",
            subtitle: "50集全 · 英文原版",
            synopsis: "巴克队长与海底小纵队成员驾驶章鱼堡潜艇探索世界各大海洋、救助海洋生物。Internet Archive 公开英文原声全 50 集。",
            tags: ["2010", "英国", "英语原声", "Archive"],
            aliases: ["海底小纵队", "海底小纵队第一季", "Octonauts", "The Octonauts", "Octonauts Season 1"],
            poster: URL(string: "https://archive.org/services/img/octonauts-2010-episodes")!
        ),
        ArchiveEntry(
            id: 400_000_002,
            remoteID: "octonauts-2010-episodes:S02",
            identifier: "octonauts-2010-episodes",
            seasonPrefix: "S02",
            name: "海底小纵队 第二季 英文版",
            subtitle: "22集全 · 英文原版",
            synopsis: "海底小纵队第二季继续深入极地、深海与珊瑚礁展开海洋科普与救援任务。Internet Archive 公开英文原声全 22 集。",
            tags: ["2012", "英国", "英语原声", "Archive"],
            aliases: ["海底小纵队", "海底小纵队第二季", "Octonauts", "The Octonauts", "Octonauts Season 2"],
            poster: URL(string: "https://archive.org/services/img/octonauts-2010-episodes")!
        ),
        ArchiveEntry(
            id: 400_000_003,
            remoteID: "octonauts-2010-episodes:S03",
            identifier: "octonauts-2010-episodes",
            seasonPrefix: "S03",
            name: "海底小纵队 第三季 英文版",
            subtitle: "20集全 · 英文原版",
            synopsis: "海底小纵队第三季深入亚马孙水域、深海热泉与未知海域执行救援。Internet Archive 公开英文原声全 20 集。",
            tags: ["2013", "英国", "英语原声", "Archive"],
            aliases: ["海底小纵队", "海底小纵队第三季", "Octonauts", "The Octonauts", "Octonauts Season 3"],
            poster: URL(string: "https://archive.org/services/img/octonauts-2010-episodes")!
        ),
        ArchiveEntry(
            id: 400_000_004,
            remoteID: "octonauts-2010-episodes:S04",
            identifier: "octonauts-2010-episodes",
            seasonPrefix: "S04",
            name: "海底小纵队 第四季 英文版",
            subtitle: "24集全 · 英文原版",
            synopsis: "海底小纵队第四季探索沼泽、暗湖与热带海域，结识更多珍稀物种。Internet Archive 公开英文原声全 24 集。",
            tags: ["2015", "英国", "英语原声", "Archive"],
            aliases: ["海底小纵队", "海底小纵队第四季", "Octonauts", "The Octonauts", "Octonauts Season 4"],
            poster: URL(string: "https://archive.org/services/img/octonauts-2010-episodes")!
        ),
        ArchiveEntry(
            id: 400_000_005,
            remoteID: "octonauts-above-and-beyond:ALL",
            identifier: "octonauts-above-and-beyond",
            seasonPrefix: nil,
            name: "海底小纵队：登陆冒险 第一季 英文版",
            subtitle: "13集全 · 英文原版",
            synopsis: "《Octonauts: Above & Beyond》将冒险从海洋拓展至陆地、沙漠与雨林。Internet Archive 公开英文原声全 13 集。",
            tags: ["2021", "英国", "英语原声", "Archive"],
            aliases: ["海底小纵队", "海底小纵队登陆冒险", "Octonauts", "Octonauts Above & Beyond", "Above & Beyond"],
            poster: URL(string: "https://archive.org/services/img/octonauts-above-and-beyond")!
        )
    ]

    private let session: URLSession
    private var detailCache: [SourceRef: (detail: CatalogDetail, expires: Date)] = [:]
    private var archiveMetadataCache: [String: (data: Data, expires: Date)] = [:]
    private var recentMacCMSSearches: [String: (titles: [CatalogTitle], time: Date)] = [:]

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 12
        session = URLSession(configuration: config, delegate: SupplementalRedirects(), delegateQueue: nil)
    }

    /// 供搜索页索引与检索使用：并行查询各公开英文动漫源，单个源异常静默降级。
    func search(_ rawQuery: String, canonicalKeyword: String) async -> [CatalogTitle] {
        let archiveHits = Self.archiveEntries
            .filter { $0.matches(query: rawQuery) || $0.matches(query: canonicalKeyword) }
            .map { $0.asCatalogTitle() }

        let macCMSQuery = SearchShortcut.strippedBaseQuery(canonicalKeyword)
        guard !macCMSQuery.isEmpty else { return archiveHits }

        if let cached = recentMacCMSSearches[macCMSQuery], Date.now.timeIntervalSince(cached.time) < 240 {
            return archiveHits + cached.titles
        }

        let fetched = await withTaskGroup(of: [(title: CatalogTitle, detail: CatalogDetail)].self) { group in
            for endpoint in Self.macCMSEndpoints {
                group.addTask {
                    await self.queryMacCMS(endpoint, keyword: macCMSQuery)
                }
            }
            var all: [(title: CatalogTitle, detail: CatalogDetail)] = []
            for await batch in group {
                all.append(contentsOf: batch)
            }
            return all
        }

        let expiry = Date.now.addingTimeInterval(600)
        for pair in fetched {
            if let ref = pair.title.sources.first {
                detailCache[ref] = (pair.detail, expiry)
            }
        }
        let macCMSTitles = fetched.map(\.title)
        if !macCMSTitles.isEmpty {
            if recentMacCMSSearches.count >= 32,
               let oldest = recentMacCMSSearches.min(by: { $0.value.time < $1.value.time }) {
                recentMacCMSSearches.removeValue(forKey: oldest.key)
            }
            recentMacCMSSearches[macCMSQuery] = (macCMSTitles, .now)
        }
        return archiveHits + macCMSTitles
    }

    /// 读取非主片源的详情与选集，支持从「记录」重启应用后重新解析。
    func detail(for ref: SourceRef) async throws -> CatalogDetail {
        if let cached = detailCache[ref], cached.expires > .now {
            return cached.detail
        }
        let loaded: CatalogDetail
        switch ref.source {
        case .keke:
            throw CatalogError.unexpectedPage
        case .archive:
            guard let entry = Self.archiveEntries.first(where: { $0.remoteID == ref.remoteID }) else {
                throw CatalogError.unavailable
            }
            let data = try await archiveMetadata(identifier: entry.identifier)
            loaded = try Self.parseArchiveMetadata(data, entry: entry)
        case .modu, .guangsu, .subo:
            guard let endpoint = Self.macCMSEndpoints.first(where: { $0.source == ref.source }) else {
                throw CatalogError.unavailable
            }
            var components = URLComponents(url: endpoint.baseURL, resolvingAgainstBaseURL: false)!
            components.queryItems = [
                URLQueryItem(name: "ac", value: "detail"),
                URLQueryItem(name: "ids", value: ref.remoteID)
            ]
            guard let url = components.url else { throw CatalogError.unexpectedPage }
            let data = try await fetchData(url, expectedHost: endpoint.host)
            let parsed = Self.parseMacCMSResponse(data, endpoint: endpoint, requireEnglishTitle: false)
            guard let match = parsed.first(where: { $0.title.sources.first?.remoteID == ref.remoteID }) ?? parsed.first else {
                throw CatalogError.unavailable
            }
            loaded = match.detail
        }
        detailCache[ref] = (loaded, Date.now.addingTimeInterval(600))
        return loaded
    }

    private func queryMacCMS(_ endpoint: MacCMSEndpoint, keyword: String) async -> [(title: CatalogTitle, detail: CatalogDetail)] {
        var components = URLComponents(url: endpoint.baseURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "ac", value: "detail"),
            URLQueryItem(name: "wd", value: keyword)
        ]
        guard let url = components.url else { return [] }
        do {
            let data = try await fetchData(url, expectedHost: endpoint.host, timeout: 6)
            return Self.parseMacCMSResponse(data, endpoint: endpoint, requireEnglishTitle: true)
        } catch {
            return []
        }
    }

    private func archiveMetadata(identifier: String) async throws -> Data {
        if let cached = archiveMetadataCache[identifier], cached.expires > .now {
            return cached.data
        }
        guard let url = URL(string: "https://archive.org/metadata/\(identifier)") else {
            throw CatalogError.unexpectedPage
        }
        let data = try await fetchData(url, expectedHost: "archive.org", timeout: 10)
        archiveMetadataCache[identifier] = (data, Date.now.addingTimeInterval(1800))
        return data
    }

    private func fetchData(_ url: URL, expectedHost: String, timeout: TimeInterval = 8) async throws -> Data {
        guard Self.isAllowedAPIURL(url, host: expectedHost) else { throw CatalogError.unexpectedPage }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("Mozilla/5.0 (Apple TV; CPU tvOS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse,
              let received = http.url,
              Self.isAllowedAPIURL(received, host: expectedHost) else {
            throw CatalogError.unexpectedPage
        }
        if http.statusCode == 429 { throw CatalogError.rateLimited }
        guard http.statusCode == 200 else { throw CatalogError.unavailable }
        guard http.expectedContentLength <= Self.byteLimit else { throw CatalogError.unexpectedPage }
        var data = Data()
        for try await byte in bytes {
            guard data.count < Self.byteLimit else { throw CatalogError.unexpectedPage }
            data.append(byte)
        }
        return data
    }

    static func isAllowedAPIURL(_ url: URL, host: String) -> Bool {
        url.scheme == "https" && url.host?.caseInsensitiveCompare(host) == .orderedSame
            && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }

    static func isAllowedAPIHost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return false }
        return host == "archive.org" || macCMSEndpoints.contains { $0.host.lowercased() == host }
    }

    /// 严格校验直连媒体流地址，只放行 HTTPS 的 `.m3u8` / `.mp4` 流媒体链接。
    static func isDirectMediaURL(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return false }
        let lowerPath = url.path.lowercased()
        if lowerPath.hasSuffix(".m3u8") || lowerPath.hasSuffix(".mp4") {
            return true
        }
        return false
    }

    private static func allowedPosterURL(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw),
              url.scheme == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        return url
    }
}

private final class SupplementalRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.url.map(EnglishSourceCatalog.isAllowedAPIHost) == true ? request : nil)
    }
}

// MARK: - 纯解析逻辑（便于离线单元测试）

extension EnglishSourceCatalog {
    static func parseMacCMSResponse(
        _ data: Data,
        endpoint: MacCMSEndpoint,
        requireEnglishTitle: Bool
    ) -> [(title: CatalogTitle, detail: CatalogDetail)] {
        guard let payload = try? JSONDecoder().decode(MacCMSListResponse.self, from: data) else {
            return []
        }
        var results: [(CatalogTitle, CatalogDetail)] = []
        var seenIDs: Set<Int> = []
        for item in payload.list {
            let name = item.vodName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, let vodID = item.vodID, vodID > 0, seenIDs.insert(vodID).inserted else { continue }
            if requireEnglishTitle && !CatalogTitle.isEnglishTitle(name) {
                continue
            }
            let lines = parseMacCMSLines(
                playFrom: item.vodPlayFrom,
                playURL: item.vodPlayURL,
                endpoint: endpoint
            )
            guard !lines.isEmpty else { continue }

            let synopsis = cleanHTMLText(item.vodContent ?? item.vodBlurb ?? "")
            let tags = uniqueNonEmpty([item.vodYear, item.vodArea, item.vodClass, "英文版"])
            let subtitleParts = uniqueNonEmpty([item.vodRemarks, endpoint.source.lineLabel])
            let title = CatalogTitle(
                id: endpoint.idOffset + vodID,
                name: name,
                poster: allowedPosterURL(item.vodPic),
                subtitle: subtitleParts.joined(separator: " · "),
                rating: nil,
                sources: [SourceRef(source: endpoint.source, remoteID: String(vodID))]
            )
            let detail = CatalogDetail(synopsis: synopsis, tags: tags, lines: lines)
            results.append((title, detail))
        }
        return results
    }

    static func parseMacCMSLines(playFrom: String, playURL: String, endpoint: MacCMSEndpoint) -> [PlaybackLine] {
        let fromParts = playFrom.components(separatedBy: "$$$")
        let urlGroups = playURL.components(separatedBy: "$$$")
        guard !urlGroups.isEmpty else { return [] }

        var preferred: [(label: String, episodes: [Episode])] = []
        var fallback: [(label: String, episodes: [Episode])] = []

        for (index, rawGroup) in urlGroups.enumerated() {
            let playerCode = index < fromParts.count ? fromParts[index].trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : ""
            var episodes: [Episode] = []
            var seenURLs: Set<URL> = []
            for rawEpisode in rawGroup.components(separatedBy: "#") {
                let trimmed = rawEpisode.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let parts = trimmed.split(separator: "$", maxSplits: 1, omittingEmptySubsequences: false)
                let label: String
                let rawAddress: String
                if parts.count == 2 {
                    label = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
                    rawAddress = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    label = ""
                    rawAddress = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard let url = URL(string: rawAddress), isDirectMediaURL(url), seenURLs.insert(url).inserted else {
                    continue
                }
                let finalName = label.isEmpty ? "第\(episodes.count + 1)集" : label
                episodes.append(Episode(id: url, name: finalName))
            }
            guard !episodes.isEmpty else { continue }
            let isPreferred = endpoint.preferredPlayerHints.contains { playerCode.contains($0) }
            let lineLabel = endpoint.source.lineLabel
            if isPreferred {
                preferred.append((lineLabel, episodes))
            } else {
                fallback.append((lineLabel, episodes))
            }
        }

        let chosen = preferred.isEmpty ? fallback : preferred
        return chosen.enumerated().map { index, group in
            let name = chosen.count > 1 ? "\(group.label) \(index + 1)" : group.label
            return PlaybackLine(id: index, name: name, episodes: group.episodes)
        }
    }

    static func parseArchiveMetadata(_ data: Data, entry: ArchiveEntry) throws -> CatalogDetail {
        let payload = try JSONDecoder().decode(ArchiveMetadataResponse.self, from: data)
        if payload.metadata?.isRestricted == true {
            throw CatalogError.unavailable
        }
        let prefix = entry.seasonPrefix?.uppercased()
        let filtered = payload.files.compactMap { file -> (order: Int, name: String, episode: Episode)? in
            let fileName = file.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = fileName.lowercased()
            guard lower.hasSuffix(".mp4"), !lower.hasSuffix(".ia.mp4") else { return nil }
            let baseName = (fileName as NSString).lastPathComponent
            if let prefix, !baseName.uppercased().hasPrefix(prefix) {
                return nil
            }
            guard let url = archiveDownloadURL(identifier: entry.identifier, relativePath: fileName) else { return nil }
            let (order, displayName) = formatArchiveEpisodeName(baseName, seasonPrefix: prefix)
            return (order, displayName, Episode(id: url, name: displayName))
        }
        guard !filtered.isEmpty else { throw CatalogError.unavailable }
        let ordered = filtered.sorted { lhs, rhs in
            if lhs.order != rhs.order { return lhs.order < rhs.order }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        let line = PlaybackLine(id: 0, name: MediaSource.archive.lineLabel, episodes: ordered.map(\.episode))
        return CatalogDetail(synopsis: entry.synopsis, tags: entry.tags, lines: [line])
    }

    static func archiveDownloadURL(identifier: String, relativePath: String) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "archive.org"
        components.path = "/download/\(identifier)/\(relativePath)"
        guard let url = components.url, isDirectMediaURL(url) else { return nil }
        return url
    }

    static func formatArchiveEpisodeName(_ fileName: String, seasonPrefix: String?) -> (order: Int, label: String) {
        let stem = fileName.replacingOccurrences(of: #"\.mp4$"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let regex = try? NSRegularExpression(pattern: #"^S\d+E0*([0-9]{1,3})[\s._\-]*(.*)$"#, options: .caseInsensitive),
           let match = regex.firstMatch(in: stem, range: NSRange(stem.startIndex..., in: stem)),
           let numRange = Range(match.range(at: 1), in: stem),
           let number = Int(stem[numRange]) {
            let tail = Range(match.range(at: 2), in: stem)
                .map { String(stem[$0]).trimmingCharacters(in: CharacterSet(charactersIn: " -._")) } ?? ""
            let code = String(format: "E%02d", number)
            return (number, tail.isEmpty ? code : "\(code) \(tail)")
        }
        if let regex = try? NSRegularExpression(pattern: #"^Episode\s*0*([0-9]{1,3})(.*)$"#, options: .caseInsensitive),
           let match = regex.firstMatch(in: stem, range: NSRange(stem.startIndex..., in: stem)),
           let numRange = Range(match.range(at: 1), in: stem),
           let number = Int(stem[numRange]) {
            let tail = Range(match.range(at: 2), in: stem)
                .map { String(stem[$0]).trimmingCharacters(in: CharacterSet(charactersIn: " -._")) } ?? ""
            return (number, tail.isEmpty ? "Episode \(number)" : "E\(String(format: "%02d", number)) \(tail)")
        }
        return (Int.max, stem)
    }

    private static func cleanHTMLText(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func uniqueNonEmpty(_ values: [String?]) -> [String] {
        var seen: Set<String> = []
        return values.compactMap { value in
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty, seen.insert(trimmed).inserted else { return nil }
            return trimmed
        }
    }
}

// MARK: - 解码结构

private struct MacCMSListResponse: Decodable {
    let list: [MacCMSItem]

    enum CodingKeys: String, CodingKey { case list }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        list = (try? container.decode([MacCMSItem].self, forKey: .list)) ?? []
    }
}

private struct MacCMSItem: Decodable {
    let vodID: Int?
    let vodName: String
    let vodPic: String?
    let vodRemarks: String?
    let vodContent: String?
    let vodBlurb: String?
    let vodYear: String?
    let vodArea: String?
    let vodClass: String?
    let vodPlayFrom: String
    let vodPlayURL: String

    enum CodingKeys: String, CodingKey {
        case vodID = "vod_id"
        case vodName = "vod_name"
        case vodPic = "vod_pic"
        case vodRemarks = "vod_remarks"
        case vodContent = "vod_content"
        case vodBlurb = "vod_blurb"
        case vodYear = "vod_year"
        case vodArea = "vod_area"
        case vodClass = "vod_class"
        case vodPlayFrom = "vod_play_from"
        case vodPlayURL = "vod_play_url"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let intID = try? c.decode(Int.self, forKey: .vodID) {
            vodID = intID
        } else if let strID = try? c.decode(String.self, forKey: .vodID) {
            vodID = Int(strID.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            vodID = nil
        }
        vodName = (try? c.decode(String.self, forKey: .vodName)) ?? ""
        vodPic = try? c.decode(String.self, forKey: .vodPic)
        vodRemarks = try? c.decode(String.self, forKey: .vodRemarks)
        vodContent = try? c.decode(String.self, forKey: .vodContent)
        vodBlurb = try? c.decode(String.self, forKey: .vodBlurb)
        vodYear = try? c.decode(String.self, forKey: .vodYear)
        vodArea = try? c.decode(String.self, forKey: .vodArea)
        vodClass = try? c.decode(String.self, forKey: .vodClass)
        vodPlayFrom = (try? c.decode(String.self, forKey: .vodPlayFrom)) ?? ""
        vodPlayURL = (try? c.decode(String.self, forKey: .vodPlayURL)) ?? ""
    }
}

private struct ArchiveMetadataResponse: Decodable {
    let metadata: ArchiveMetadataFields?
    let files: [ArchiveFileEntry]

    enum CodingKeys: String, CodingKey { case metadata, files }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        metadata = try? c.decode(ArchiveMetadataFields.self, forKey: .metadata)
        files = (try? c.decode([ArchiveFileEntry].self, forKey: .files)) ?? []
    }
}

private struct ArchiveMetadataFields: Decodable {
    let isRestricted: Bool

    enum CodingKeys: String, CodingKey {
        case accessRestrictedItem = "access-restricted-item"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let flag = try? c.decode(Bool.self, forKey: .accessRestrictedItem) {
            isRestricted = flag
        } else if let str = try? c.decode(String.self, forKey: .accessRestrictedItem) {
            isRestricted = str.lowercased() == "true"
        } else {
            isRestricted = false
        }
    }
}

private struct ArchiveFileEntry: Decodable {
    let name: String
}
