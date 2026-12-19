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

enum MediaSource: String, Codable, Hashable, Sendable {
    case keke
    case modu
    case guangsu
    case subo
    case archive

    var lineLabel: String {
        switch self {
        case .keke: "主片源"
        case .modu: "魔都"
        case .guangsu: "光速"
        case .subo: "速播"
        case .archive: "Archive 原版"
        }
    }

    var isDirectStream: Bool {
        self != .keke
    }
}

struct SourceRef: Codable, Hashable, Sendable {
    let source: MediaSource
    let remoteID: String
}

struct CatalogTitle: Codable, Identifiable, Hashable, Sendable {
    let id: Int
    let name: String
    let poster: URL?
    let subtitle: String
    let rating: Double?
    let sources: [SourceRef]

    init(id: Int, name: String, poster: URL?, subtitle: String, rating: Double?, sources: [SourceRef] = []) {
        self.id = id
        self.name = name
        self.poster = poster
        self.subtitle = subtitle
        self.rating = rating
        self.sources = sources
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, poster, subtitle, rating, sources
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        poster = try container.decodeIfPresent(URL.self, forKey: .poster)
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        rating = try container.decodeIfPresent(Double.self, forKey: .rating)
        sources = try container.decodeIfPresent([SourceRef].self, forKey: .sources) ?? []
    }

    /// 兼容旧缓存和历史记录：未显式记录 sources 时指向主片源。
    var resolvedSources: [SourceRef] {
        sources.isEmpty ? [SourceRef(source: .keke, remoteID: String(id))] : sources
    }

    var isEnglishEdition: Bool {
        Self.isEnglishTitle(name)
    }

    /// 英文版跨源合并键：统一季数写法并剥离语言标记，避免同一季英文版重复展示多张卡片。
    var englishMergeKey: String? {
        guard isEnglishEdition else { return nil }
        return Self.normalizedEnglishMergeKey(name)
    }

    /// 合并补充来源引用与更完整的海报/副标题，保留主卡片 ID 以稳定焦点与历史记录。
    func merging(with extra: CatalogTitle) -> CatalogTitle {
        var combined = resolvedSources
        for ref in extra.resolvedSources where !combined.contains(ref) {
            combined.append(ref)
        }
        let chosenPoster = poster ?? extra.poster
        let chosenSubtitle = subtitle.isEmpty ? extra.subtitle : subtitle
        return CatalogTitle(
            id: id,
            name: name,
            poster: chosenPoster,
            subtitle: chosenSubtitle,
            rating: rating ?? extra.rating,
            sources: combined
        )
    }

    /// 仅认定标题明确标注英文/英语/原声且非国语/中文配音的条目，避开“英语老师”“学英语绘本”等误判。
    static func isEnglishTitle(_ raw: String) -> Bool {
        let folded = raw.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !folded.isEmpty else { return false }
        let excludedDubs = ["国语", "國語", "普通话", "普通話", "中文配音", "中配", "粤语", "粵語", "韩语", "韓語", "日语", "日語"]
        if excludedDubs.contains(where: { folded.contains($0) }) {
            return false
        }
        let explicitMarkers = ["英文版", "英语版", "英語版", "英配", "原声版", "原聲版", "纯英文", "純英文", "英语原声", "英文原声"]
        if explicitMarkers.contains(where: { folded.contains($0) }) {
            return true
        }
        if folded.hasSuffix("英语") || folded.hasSuffix("英語") || folded.hasSuffix("英文") || folded.hasSuffix("原声") || folded.hasSuffix("原聲") {
            return true
        }
        if folded.contains("英语第") || folded.contains("英語第") || folded.contains("英文第") {
            return true
        }
        let pattern = #"(?:^|[\s（(\[【·\-/:：])(?:英文|英语|英語|原声|原聲|english)(?:$|[\s）)\]】·\-/:：])"#
        return folded.range(of: pattern, options: .regularExpression) != nil
    }

    static func normalizedEnglishMergeKey(_ raw: String) -> String {
        var text = raw.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        text = text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text
        // 剥离各种英文/英语/原声修饰词，让“第十一季英语”和“英语第十一季”归并到同一键。
        let stripPattern = #"(?:纯英文|英语原声|英文原声|英文版|英语版|原声版|英配|英文|英语|原声|english)"#
        text = text.replacingOccurrences(of: stripPattern, with: "", options: .regularExpression)
        text = normalizeSeasonTokens(in: text)
        let compact = text.filter { $0.isLetter || $0.isNumber }
        return compact.isEmpty ? "" : "\(compact)|en"
    }

    private static func normalizeSeasonTokens(in input: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"第\s*([0-9一二三四五六七八九十百两]+)\s*季|(?:season\s*|s)0*([0-9]{1,2})\b"#, options: .caseInsensitive) else {
            return input
        }
        let nsText = input as NSString
        var result = input
        for match in regex.matches(in: input, range: NSRange(location: 0, length: nsText.length)).reversed() {
            let number: Int?
            if match.range(at: 1).location != NSNotFound {
                number = parseSeasonNumber(nsText.substring(with: match.range(at: 1)))
            } else if match.range(at: 2).location != NSNotFound {
                number = Int(nsText.substring(with: match.range(at: 2)))
            } else {
                number = nil
            }
            if let number, number > 0, let range = Range(match.range, in: result) {
                result.replaceSubrange(range, with: "s\(number)")
            }
        }
        return result
    }

    private static func parseSeasonNumber(_ token: String) -> Int? {
        if let digits = Int(token) { return digits }
        let digits: [Character: Int] = [
            "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        var total = 0
        var current = 0
        for ch in token {
            if let value = digits[ch] {
                current = value
            } else if ch == "十" {
                total += (current == 0 ? 1 : current) * 10
                current = 0
            } else if ch == "百" {
                total += (current == 0 ? 1 : current) * 100
                current = 0
            } else {
                return nil
            }
        }
        let sum = total + current
        return sum > 0 ? sum : nil
    }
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

    var id: String { String(title.id) }

    /// 同一影片只保留最近观看的一集，切集或换线都不产生重复条目。
    static func recording(_ entry: Self, in history: [Self]) -> [Self] {
        Array(merged([entry] + history).prefix(60))
    }

    /// 兼容旧版本已保存的同剧多集记录：按剧集合并，保留最新观看的那一集并按时间倒序排列。
    static func merged(_ history: [Self]) -> [Self] {
        var latestByTitle: [Int: Self] = [:]
        for item in history {
            if let existing = latestByTitle[item.title.id], existing.playedAt >= item.playedAt {
                continue
            }
            latestByTitle[item.title.id] = item
        }
        return latestByTitle.values.sorted { lhs, rhs in
            if lhs.playedAt != rhs.playedAt { return lhs.playedAt > rhs.playedAt }
            return lhs.title.id < rhs.title.id
        }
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
