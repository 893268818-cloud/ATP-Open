import Foundation

/// 让电视独立访问现有 ATP 片源。Cookie 仅存于本次 App 会话。
actor KekeCatalog {
    static let shared = KekeCatalog()
    static let host = "www.kkys20.com"
    static let base = URL(string: "https://www.kkys20.com/")!
    static let posterBase = URL(string: "https://vres.jzxjlj.com/")!
    private static let byteLimit = 3_000_000

    private let session: URLSession
    private var searchIndex = TitleSearchIndex()
    private var restoredSearchIndex = false
    private var refreshingSearchIndex = false
    private var retryIndexAfter = Date.distantPast
    private var recentSearches: [String: (titles: [CatalogTitle], time: Date)] = [:]
    private var hotShelves: [URL: (titles: [Channel: [CatalogTitle]], expires: Date)] = [:]
    private var hotShelfRequests: [URL: Task<[Channel: [CatalogTitle]], Never>] = [:]
    private static let indexFile = URL.cachesDirectory.appending(path: "atp-title-index.json")
    private static let refreshDateKey = "atp.tv.catalogSearchRefreshedAt"

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        session = URLSession(configuration: config, delegate: SourceRedirects(), delegateQueue: nil)
    }

    func browse(_ channel: Channel, selection: CatalogSelection) async throws -> CatalogPage {
        let usesHomeOrder = selection.order == .popular && selection.filters.isEmpty && selection.page == 1
        async let featured = usesHomeOrder ? hotShelf(for: channel) : []
        let url = Self.catalogURL(channel, selection: selection)
        let page = try Self.parseCatalog(await document(url), channel: channel, page: selection.page)
        let titles = await featured + page.titles
        remember(titles)
        return CatalogPage(titles: titles, filters: page.filters, hasPrevious: page.hasPrevious, hasNext: page.hasNext)
    }

    /// 和 Mac 一样读取片源首页热播分组，短剧使用它自己的频道榜单。
    private func hotShelf(for channel: Channel) async -> [CatalogTitle] {
        let url = channel == .shorts ? Self.base.appending(path: "channel/6.html") : Self.base
        let cached = hotShelves[url]
        if let cached, cached.expires > .now { return cached.titles[channel] ?? [] }
        if let running = hotShelfRequests[url] { return await running.value[channel] ?? [] }

        let running = Task {
            let shelves = (try? Self.parseHotShelves(await document(url, timeout: 5), shorts: channel == .shorts)) ?? [:]
            return shelves.isEmpty ? cached?.titles ?? [:] : shelves
        }
        hotShelfRequests[url] = running
        let shelves = await running.value
        hotShelves[url] = (shelves, .now.addingTimeInterval(shelves.isEmpty ? 30 : 300))
        hotShelfRequests[url] = nil
        return shelves[channel] ?? []
    }

    func search(_ query: String) async throws -> [CatalogTitle] {
        restoreIndex()
        let keyword = searchIndex.onlineQuery(query)
        let romanized = TitleSearchIndex.isRomanized(query)
        let cachedMatches = indexedMatches(query)
        var online: [CatalogTitle] = []
        var onlineError: (any Error)?
        do {
            online = try await onlineSearch(keyword)
            remember(online)
            if SearchShortcut.favorites.contains(where: { $0.title == keyword }) {
                online = online.filter { Self.namesMatch($0.name, keyword: keyword) }
            }
        } catch {
            try Task.checkCancellation()
            onlineError = error
        }
        if romanized {
            var seen: Set<Int> = []
            let combined = (searchIndex.matches(query) + online)
                .filter { seen.insert($0.id).inserted }
            if !combined.isEmpty { return combined }
        }
        let matchingNames = online.filter { Self.namesMatch($0.name, keyword: keyword) }
        var seen: Set<Int> = []
        let combined = (matchingNames + cachedMatches + online).filter { seen.insert($0.id).inserted }
        if combined.isEmpty, let onlineError { throw onlineError }
        return combined
    }

    func indexedMatches(_ query: String) -> [CatalogTitle] {
        restoreIndex()
        return searchIndex.matches(query)
    }

    func suggestions(_ draft: SearchDraft) -> [String] {
        restoreIndex()
        return searchIndex.suggestions(draft)
    }

    func onlineSuggestions(_ draft: SearchDraft) async -> [String] {
        guard let query = draft.remoteQuery else { return [] }
        let keyword = searchIndex.onlineQuery(query)
        guard let titles = try? await onlineSearch(keyword, supplement: false), !Task.isCancelled else { return [] }
        remember(titles)
        return searchIndex.matches(query).prefix(6).map(\.name)
    }

    private static func namesMatch(_ name: String, keyword: String) -> Bool {
        let text = SearchTitleKey.compact(name)
        return ([keyword] + SearchShortcut.names(for: keyword)).contains { text.contains(SearchTitleKey.compact($0)) }
    }

    private func onlineSearch(_ query: String, supplement: Bool = true) async throws -> [CatalogTitle] {
        var token: String?
        func fetch(_ keyword: String) async throws -> [CatalogTitle] {
            if let cached = recentSearches[keyword], Date.now.timeIntervalSince(cached.time) < 240 {
                return cached.titles
            }
            if token == nil {
                token = try await document(Self.base).query("//input[@name='t' and @type='hidden']").first?.attribute("value")
            }
            guard let token, !token.isEmpty else { throw CatalogError.unexpectedPage }
            var address = URLComponents(url: Self.base, resolvingAgainstBaseURL: false)!
            address.path = "/search"
            address.queryItems = [URLQueryItem(name: "k", value: keyword), URLQueryItem(name: "t", value: token)]
            let titles = try Self.parseSearch(await document(address.url!))
            try Task.checkCancellation()
            if recentSearches.count >= 48, let oldest = recentSearches.min(by: { $0.value.time < $1.value.time }) {
                recentSearches.removeValue(forKey: oldest.key)
            }
            recentSearches[keyword] = (titles, .now)
            return titles
        }

        let suffix = supplement ? Self.supplementalQuery(for: query) : nil
        let results: [CatalogTitle]
        let originalUnavailable: Bool
        do {
            results = try await fetch(query)
            originalUnavailable = false
        } catch CatalogError.unavailable where suffix != nil {
            results = []
            originalUnavailable = true
        }
        guard let suffix, !results.contains(where: { Self.namesMatch($0.name, keyword: query) }) else {
            return results
        }
        do {
            let supplemental = try await fetch(suffix).filter { Self.namesMatch($0.name, keyword: query) }
            return supplemental + results
        } catch {
            if originalUnavailable { throw error }
            return results
        }
    }

    private static func supplementalQuery(for query: String) -> String? {
        if let favorite = SearchShortcut.favorites.first(where: { $0.title == query && $0.label != query }) {
            return String(favorite.label.prefix(2))
        }
        return TitleSearchIndex.lookupSuffix(for: query)
    }

    private func restoreIndex() {
        guard !restoredSearchIndex else { return }
        restoredSearchIndex = true
        guard let data = try? Data(contentsOf: Self.indexFile),
              let titles = try? JSONDecoder().decode([CatalogTitle].self, from: data) else { return }
        _ = searchIndex.insert(titles)
    }

    private func remember(_ titles: [CatalogTitle]) {
        restoreIndex()
        guard searchIndex.insert(titles), let data = try? JSONEncoder().encode(searchIndex.titles) else { return }
        try? data.write(to: Self.indexFile, options: .atomic)
    }

    /// 在搜索页后台补充热门和高评分片名，每日更新且只读取有限页数。
    func prepareSearchIndex() async {
        guard !refreshingSearchIndex, Date.now >= retryIndexAfter else { return }
        if let last = UserDefaults.standard.object(forKey: Self.refreshDateKey) as? Date,
           Date.now.timeIntervalSince(last) < 24 * 60 * 60 {
            restoreIndex()
            if !searchIndex.titles.isEmpty { return }
        }
        refreshingSearchIndex = true
        defer { refreshingSearchIndex = false }
        let pages = Channel.allCases.map { ($0, CatalogOrder.popular, 1) } +
            [Channel.animation, .movies, .series, .variety].flatMap { channel in
                [(CatalogOrder.rating, 1), (.popular, 2), (.rating, 2), (.popular, 3)].map { (channel, $0.0, $0.1) }
            }
        var completed = 0
        for start in stride(from: 0, to: pages.count, by: 2) {
            guard !Task.isCancelled else { break }
            let batch = await withTaskGroup(of: [CatalogTitle]?.self) { group in
                for (channel, sort, number) in pages[start..<min(start + 2, pages.count)] {
                    group.addTask {
                        let url = Self.catalogURL(channel, selection: CatalogSelection(page: number, order: sort))
                        let page = try? Self.parseCatalog(await self.document(url), channel: channel, page: number)
                        return page?.titles
                    }
                }
                return await group.reduce(into: [[CatalogTitle]]()) { pages, titles in
                    if let titles { pages.append(titles) }
                }
            }
            completed += batch.count
            remember(batch.flatMap { $0 })
            if completed == 0 && start >= 4 { break }
        }
        if completed >= pages.count / 2 {
            UserDefaults.standard.set(Date.now, forKey: Self.refreshDateKey)
        } else if !Task.isCancelled {
            retryIndexAfter = Date.now.addingTimeInterval(10 * 60)
        }
    }

    func detail(_ title: CatalogTitle) async throws -> CatalogDetail {
        let address = Self.base.appendingPathComponent("detail/\(title.id).html")
        return try Self.parseDetail(await document(address), titleID: title.id)
    }

    func media(_ episode: Episode) async throws -> URL {
        guard Self.isSource(episode.id),
              Self.episodePath(episode.id.path) != nil else { throw CatalogError.noPlayableAddress }
        let data = try await response(episode.id)
        return try Self.parseMedia(data)
    }

    private func document(_ url: URL, timeout: TimeInterval? = nil) async throws -> HTMLDocument {
        try HTMLDocument(data: await response(url, timeout: timeout))
    }

    private func response(_ url: URL, timeout: TimeInterval? = nil) async throws -> Data {
        guard Self.isSource(url) else { throw CatalogError.unexpectedPage }
        let request = URLRequest(url: url, timeoutInterval: timeout ?? session.configuration.timeoutIntervalForRequest)
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse, let received = response.url,
              Self.isSource(received) else { throw CatalogError.unexpectedPage }
        if response.statusCode == 429 { throw CatalogError.rateLimited }
        guard response.statusCode == 200 else { throw CatalogError.unavailable }
        guard response.expectedContentLength <= Self.byteLimit else { throw CatalogError.unexpectedPage }
        var data = Data()
        for try await byte in bytes {
            guard data.count < Self.byteLimit else { throw CatalogError.unexpectedPage }
            data.append(byte)
        }
        return data
    }

    /// 仅接受片源自己的 HTTPS 页面，跨域跳转也遵守同一规则。
    static func isSource(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == host && url.user == nil && url.password == nil &&
            (url.port == nil || url.port == 443)
    }
}

private final class SourceRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.url.map(KekeCatalog.isSource) == true ? request : nil)
    }
}

extension KekeCatalog {
    /// 组合筛选由片源执行，页码采用片源的顺序。
    static func catalogURL(_ channel: Channel, selection: CatalogSelection) -> URL {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_~")
        func value(_ key: CatalogFacet) -> String {
            (selection.filters[key] ?? "").addingPercentEncoding(withAllowedCharacters: safe) ?? ""
        }
        var address = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        address.percentEncodedPath =
            "/show/\(channel.rawValue)-\(value(.genre))-\(value(.region))--\(value(.year))-\(selection.order.rawValue)-\(selection.page).html"
        return address.url!
    }

    static func parseCatalog(_ document: HTMLDocument, channel: Channel, page: Int) throws -> CatalogPage {
        let css = HTMLDocument.hasClass
        let grid = document.query("//div[\(css("module-box-inner"))]")
        let rows = document.query("//div[\(css("filter-row"))]")
        guard !grid.isEmpty && !rows.isEmpty else { throw CatalogError.unexpectedPage }
        var filters: [CatalogFacet: [FilterOption]] = [:]
        for row in rows {
            let label = row.query(".//div[\(css("filter-row-side"))]").first?.text
                .trimmingCharacters(in: CharacterSet(charactersIn: " :："))
            guard let facet = ["地区": CatalogFacet.region, "类型": .genre, "年份": .year][label ?? ""] else { continue }
            var seen: Set<String> = []
            filters[facet] = row.query(".//a[\(css("filter-item"))]").compactMap { link in
                guard let parts = catalogPath(link.attribute("href"), channel: channel),
                      let value = parts[facet.pathIndex].removingPercentEncoding, !value.isEmpty,
                      !link.text.isEmpty, seen.insert(value).inserted else { return nil }
                return FilterOption(value: value, label: link.text)
            }
        }
        let nodes = grid.flatMap { $0.query(".//a[\(css("v-item"))]") }
        let titles = uniqueTitles(nodes, titleClass: "v-item-title", subtitleClass: "v-item-bottom")

        func containsPage(_ direction: String, expected: Int) -> Bool {
            document.query("//a[\(css("page-item-\(direction)"))]").contains { link in
                catalogPath(link.attribute("href"), channel: channel).map { Int($0[6]) ?? 1 } == expected
            }
        }
        return CatalogPage(titles: titles, filters: filters,
                           hasPrevious: containsPage("prev", expected: page - 1),
                           hasNext: containsPage("next", expected: page + 1))
    }

    static func parseSearch(_ document: HTMLDocument) -> [CatalogTitle] {
        let nodes = document.query("//a[\(HTMLDocument.hasClass("search-result-item"))]")
        return uniqueTitles(nodes, titleClass: "title", subtitleClass: "tags")
    }

    /// 只取 Mac 使用的分组，并保留片源页面上的影片顺序。
    static func parseHotShelves(_ document: HTMLDocument, shorts: Bool = false) -> [Channel: [CatalogTitle]] {
        let channels: [String: Channel] = [
            "近期热门电影": .movies, "近期热门剧集": .series, "热播动漫": .animation,
            "热播综艺纪录": .variety,
        ]
        let css = HTMLDocument.hasClass
        var shelves: [Channel: [CatalogTitle]] = [:]
        var shortFallback: [CatalogTitle] = []
        for section in document.query("//div[\(css("section-box"))]") {
            guard let heading = section.query(".//div[\(css("section-header-title"))]").first?.text,
                  let channel = shorts ? .shorts : channels[heading], shelves[channel] == nil else { continue }
            let cards = section.query(".//a[\(css("v-item"))]")
            let titles = uniqueTitles(cards, titleClass: "v-item-title", subtitleClass: "v-item-bottom", requireSubtitle: shorts)
            guard !titles.isEmpty else { continue }
            if !shorts || heading == "排行榜" {
                shelves[channel] = titles
            } else if shortFallback.isEmpty {
                shortFallback = titles
            }
        }
        if shorts && shelves.isEmpty && !shortFallback.isEmpty { shelves[.shorts] = shortFallback }
        return shelves
    }

    private static func uniqueTitles(_ nodes: [HTMLDocument.Node], titleClass: String, subtitleClass: String,
                                     requireSubtitle: Bool = false) -> [CatalogTitle] {
        let css = HTMLDocument.hasClass
        var seen: Set<Int> = []
        return nodes.compactMap { node in
            let subtitle = visibleText(in: node, className: subtitleClass) ?? ""
            guard !requireSubtitle || !subtitle.isEmpty,
                  let address = sourceURL(node.attribute("href")), let id = titleID(address.path),
                  let name = visibleText(in: node, className: titleClass),
                  seen.insert(id).inserted else { return nil }
            let images = node.query(".//img")
            let poster = images.lazy.compactMap { image in
                posterURL(image.attribute("data-original")) ?? posterURL(image.attribute("src"))
            }.first
            let score = node.query(".//*[\(css("v-item-top-left"))]").first?.text ?? ""
            let match = capture(#"豆瓣\s*[:：]\s*(\d{1,2}(?:\.\d+)?)\s*分"#, in: score).first.flatMap(Double.init)
            return CatalogTitle(id: id, name: name, poster: poster, subtitle: subtitle,
                                rating: match.flatMap { 0 < $0 && $0 <= 10 ? $0 : nil })
        }
    }

    private static func visibleText(in node: HTMLDocument.Node, className: String) -> String? {
        node.query(".//*[\(HTMLDocument.hasClass(className)) and not(@hidden)]")
            .lazy.filter { $0.attribute("style").range(of: #"\bdisplay\s*:\s*none\b"#,
                                                        options: [.regularExpression, .caseInsensitive]) == nil }
            .map(\.text).first { !$0.isEmpty }
    }

    /// 只接受指向当前影片的剧集链接，线路按页面顺序展示。
    static func parseDetail(_ document: HTMLDocument, titleID: Int) throws -> CatalogDetail {
        let css = HTMLDocument.hasClass
        let synopsis = document.query("//div[\(css("detail-desc"))]").first?.text
            .replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression) ?? ""
        let tags = document.query("//a[\(css("detail-tags-item"))]").map(\.text).filter { !$0.isEmpty }
        let labels = document.query("//a[\(css("source-item"))]").map { source in
            source.query(".//span[\(css("source-item-label"))]").first?.text ?? ""
        }
        let panels = document.query("//div[\(css("episode-list"))]")
        let episodeSelector = ".//a[\(css("episode-item"))]"
        var groups = panels.map { $0.query(episodeSelector) }
        if groups.isEmpty {
            let nodes = document.query("//a[\(css("episode-item"))]")
            var groupIndex: [String: Int] = [:]
            for node in nodes {
                guard let url = sourceURL(node.attribute("href")), let path = episodePath(url.path) else { continue }
                let index = groupIndex[path.line, default: groups.count]
                if index == groups.count {
                    groupIndex[path.line] = index
                    groups.append([])
                }
                groups[index].append(node)
            }
        }
        let lines = groups.enumerated().compactMap { index, group -> PlaybackLine? in
            var seen: Set<URL> = []
            let episodes = group.compactMap { link -> Episode? in
                guard let url = sourceURL(link.attribute("href")),
                      episodePath(url.path)?.title == titleID,
                      !link.text.isEmpty, seen.insert(url).inserted else { return nil }
                return Episode(id: url, name: link.text)
            }
            guard !episodes.isEmpty else { return nil }
            let label = labels.count == groups.count ? labels[index] : ""
            return PlaybackLine(id: index, name: label.isEmpty ? "线路 \(index + 1)" : label, episodes: episodes)
        }
        if lines.isEmpty && synopsis.isEmpty && tags.isEmpty { throw CatalogError.unexpectedPage }
        return CatalogDetail(synopsis: synopsis, tags: tags, lines: lines)
    }

    /// 只解读网页直接公布的媒体地址。地区限制和需要网页验证的线路留在本线路报错。
    static func parseMedia(_ data: Data) throws -> URL {
        let document = try HTMLDocument(data: data)
        let visible = document.query(
            "//body//text()[not(ancestor::script or ancestor::style or ancestor::*[@hidden])]"
        ).map(\.text).joined(separator: " ")
        if visible.range(of: #"暂不支持.{0,24}(地区|区域)|仅支持中国大陆"#, options: .regularExpression) != nil {
            throw CatalogError.regionRestricted
        }
        let html = String(decoding: data, as: UTF8.self)
        let captures = capture(#"\bconst\s+playSource\s*=\s*\{\s*src\s*:\s*("(?:[^"\\]|\\.)*")"#, in: html)
        guard let literal = captures.first,
              let address = try? JSONDecoder().decode(String.self, from: Data(literal.utf8)),
              let url = URL(string: address), url.scheme == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { throw CatalogError.noPlayableAddress }
        return url
    }

    private static func sourceURL(_ value: String) -> URL? {
        guard !value.isEmpty, let url = URL(string: value, relativeTo: base)?.absoluteURL, isSource(url) else {
            return nil
        }
        return url
    }

    private static func posterURL(_ value: String) -> URL? {
        guard !value.isEmpty, !value.contains("logo_placeholder"),
              let url = URL(string: value, relativeTo: value.hasPrefix("/vod1/") ? posterBase : base)?.absoluteURL,
              url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url
    }

    private static func titleID(_ path: String) -> Int? {
        capture(#"^/detail/(\d+)\.html$"#, in: path).first.flatMap(Int.init)
    }

    private static func episodePath(_ path: String) -> (title: Int, line: String)? {
        let parts = capture(#"^/play/(\d+)-(\d+)-\d+\.html$"#, in: path)
        guard parts.count == 2, let title = Int(parts[0]) else { return nil }
        return (title, parts[1])
    }

    private static func catalogPath(_ href: String, channel: Channel) -> [String]? {
        guard let url = sourceURL(href),
              let path = URLComponents(url: url, resolvingAgainstBaseURL: true)?.percentEncodedPath,
              path.hasPrefix("/show/"), path.hasSuffix(".html") else { return nil }
        let parts = path.dropFirst(6).dropLast(5).split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 7 && Int(parts[0]) == channel.rawValue ? parts : nil
    }

    private static func capture(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return [] }
        return (1..<match.numberOfRanges).compactMap { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }
}
