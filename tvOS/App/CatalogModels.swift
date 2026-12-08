import Foundation

enum Channel: Int, CaseIterable, Identifiable, Sendable {
    case movies = 1, series = 2, animation = 3, variety = 4, shorts = 6

    var id: Int { rawValue }

    /// 短剧片库只提供热度、最新和综合三种排序。
    var catalogOrders: [CatalogOrder] {
        self == .shorts ? [.popular, .latest, .combined] : CatalogOrder.allCases
    }

    var title: String {
        switch self {
        case .movies: "电影"
        case .series: "电视剧"
        case .animation: "动漫"
        case .variety: "综艺·纪录"
        case .shorts: "短剧"
        }
    }
}

enum CatalogFacet: String, CaseIterable, Identifiable, Sendable {
    case region, genre, year

    var id: String { rawValue }

    var title: String {
        switch self {
        case .region: "国家/地区"
        case .genre: "类型"
        case .year: "年份"
        }
    }

    var pathIndex: Int {
        switch self {
        case .region: 2
        case .genre: 1
        case .year: 4
        }
    }
}

struct FilterOption: Identifiable, Hashable, Sendable {
    let value: String
    let label: String
    var id: String { value }

    static let all = FilterOption(value: "", label: "全部")
}

/// 使用片源的排序值，让连续加载的所有影片遵循同一顺序。
enum CatalogOrder: String, CaseIterable, Sendable {
    case popular = "3", rating = "4", latest = "2", combined = "1"

    var title: String {
        switch self {
        case .popular: "热度"
        case .rating: "评分"
        case .latest: "最新"
        case .combined: "综合"
        }
    }
}

struct CatalogSelection: Hashable, Sendable {
    var filters: [CatalogFacet: String] = [:]
    var page = 1
    var order = CatalogOrder.popular
}

struct CatalogTitle: Codable, Identifiable, Hashable, Sendable {
    let id: Int
    let name: String
    let poster: URL?
    let subtitle: String
    let rating: Double?
}

struct CatalogPage: Sendable {
    let titles: [CatalogTitle]
    let filters: [CatalogFacet: [FilterOption]]
    let hasPrevious: Bool
    let hasNext: Bool
}

struct Episode: Codable, Identifiable, Hashable, Sendable {
    let id: URL
    let name: String
}

struct PlaybackLine: Identifiable, Sendable {
    let id: Int
    let name: String
    let episodes: [Episode]
}

struct CatalogDetail: Sendable {
    let synopsis: String
    let tags: [String]
    let lines: [PlaybackLine]

    /// 先按地址恢复历史剧集，片源调整线路后再用唯一集名定位。
    func episode(from history: Episode) -> Episode? {
        if let exact = lines.lazy.compactMap({ $0.episodes.first { $0.id == history.id } }).first {
            return exact
        }
        return lines.lazy.compactMap { line -> Episode? in
            let matches = line.episodes.filter { $0.matchingName == history.matchingName }
            return matches.count == 1 ? matches.first : nil
        }.first
    }

    /// 只用集名确认跨线路的同一集，地址上的编号由各线路独立分配。
    func playbackRequest(for episode: Episode, manualLineID: Int?) -> PlaybackRequest {
        let name = episode.matchingName
        var addresses: Set<URL> = []
        let candidates = lines.compactMap { line -> PlaybackCandidate? in
            if let manualLineID, manualLineID != line.id { return nil }
            let matches = line.episodes.filter { $0.matchingName == name }
            let match = line.episodes.first { $0.id == episode.id } ?? (matches.count == 1 ? matches.first : nil)
            guard let match, addresses.insert(match.id).inserted else { return nil }
            return PlaybackCandidate(line: line.name, episode: match)
        }
        return PlaybackRequest(episode: episode, automatic: manualLineID == nil, candidates: candidates)
    }
}

struct PlaybackCandidate: Sendable {
    let line: String
    let episode: Episode
}

struct PlaybackRequest: Identifiable, Sendable {
    let episode: Episode
    let automatic: Bool
    let candidates: [PlaybackCandidate]

    var id: URL { episode.id }
}

extension Episode {
    var matchingName: String {
        let label = name.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let number = label.replacingOccurrences(
            of: #"^(?:第\s*|ep(?:isode)?\s*)?([0-9]{1,4})(?:\s*[集话話])?$"#,
            with: "$1", options: .regularExpression
        )
        if let episode = Int(number), episode > 0 { return "number:\(episode)" }
        return "name:\(label)"
    }
}

struct PlaybackHistoryEntry: Codable, Hashable, Identifiable {
    let title: CatalogTitle
    let episode: Episode
    let playedAt: Date

    var id: String { "\(title.id):\(episode.matchingName)" }

    /// 同一影片的同一集只保留最近一次，线路变化不产生重复条目。
    static func recording(_ entry: Self, in history: [Self]) -> [Self] {
        Array(([entry] + history.filter { $0.id != entry.id }).prefix(60))
    }
}

enum CatalogError: LocalizedError, Equatable {
    case unavailable
    case rateLimited
    case unexpectedPage
    case noPlayableAddress
    case regionRestricted

    var errorDescription: String? {
        switch self {
        case .unavailable: "片源暂时无法访问，请检查网络后重试。"
        case .rateLimited: "片源请求过多，请稍后再试。"
        case .unexpectedPage: "片源返回了无法读取的页面。"
        case .noPlayableAddress: "这条线路没有提供电视可直接播放的地址，可返回换一条线路。"
        case .regionRestricted: "片源提示当前地区无法在网页播放。"
        }
    }
}
