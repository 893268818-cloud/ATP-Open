import Foundation

struct SearchShortcut: Identifiable {
    let label: String
    let title: String
    var otherNames: [String] = []

    var id: String { label }
    var searchNames: [String] { [title, label] + otherNames }

    static let favorites = [
        Self(label: "超级飞侠", title: "超级飞侠", otherNames: ["Super Wings"]),
        Self(label: "小砾工程队", title: "汪汪队之小砾与工程家族",
             otherNames: ["小砾与工程家族", "小砾和他的工程队", "Rubble & Crew"]),
        Self(label: "海底小纵队", title: "海底小纵队", otherNames: ["Octonauts"])
    ]

    static func canonicalQuery(_ query: String) -> String {
        let key = SearchTitleKey.compact(query)
        guard !key.isEmpty else { return query }
        return favoriteKeys.first { $0.keys.contains { $0.isExact(key) } }?.item.title ?? query
    }

    static func names(for title: String) -> [String] {
        let key = SearchTitleKey.compact(title)
        return favoriteKeys.first { favorite in
            favorite.keys.contains { key.hasPrefix($0.name) }
        }?.item.searchNames ?? []
    }

    private static let favoriteKeys = favorites.map { item in
        (item: item, keys: item.searchNames.map(SearchTitleKey.init))
    }
}

struct SearchDraft: Equatable, Sendable {
    var text: String
    var syllable = ""

    var remoteQuery: String? {
        guard syllable.isEmpty, text.count >= (TitleSearchIndex.isRomanized(text) ? 3 : 2) else {
            return nil
        }
        return SearchShortcut.canonicalQuery(text)
    }
}

/// 汉字、全拼、首字母共用一份片名键，浏览与联想复用相同的匹配规则。
struct SearchTitleKey {
    let name: String
    private let spelling: String
    private let initials: String
    private let alternateInitials: [Int: Set<Character>]
    private static let alternateReadings: [Character: Set<Character>] = [
        "重": ["c", "z"], "长": ["c", "z"], "乐": ["l", "y"], "行": ["h", "x"],
        "藏": ["c", "z"], "单": ["d", "s"], "柏": ["b", "p"], "朝": ["c", "z"]
    ]

    init(_ title: String) {
        name = Self.compact(title)
        let original = Self.simplified(title)
        let latin = original.applyingTransform(.mandarinToLatin, reverse: false) ?? original
        let words = Self.fold(latin).split { !$0.isASCII || (!$0.isLetter && !$0.isNumber) }
        spelling = words.joined()
        initials = String(words.compactMap(\.first))
        if name.count == words.count {
            alternateInitials = Dictionary(uniqueKeysWithValues: name.enumerated().compactMap { index, character in
                Self.alternateReadings[character].map { (index, $0) }
            })
        } else {
            alternateInitials = [:]
        }
    }

    func isExact(_ query: String) -> Bool {
        name == query || spelling == query || initials == query
    }

    func score(_ query: String, pending: String = "", romanized: Bool) -> Int {
        if !pending.isEmpty {
            guard query.isEmpty || name.hasPrefix(query) else { return 0 }
            if query.isEmpty { return score(pending, romanized: true) }
            let tail = SearchTitleKey(String(name.dropFirst(query.count)))
            return tail.spelling.hasPrefix(pending) ? 91 : 0
        }
        guard !query.isEmpty else { return 0 }
        if name == query { return 100 }
        if name.hasPrefix(query) { return 94 }
        if !romanized { return name.contains(query) ? 68 : 0 }
        if spelling == query { return 93 }
        if initials == query { return 92 }
        if spelling.hasPrefix(query) { return 84 }
        if initials.hasPrefix(query) { return 82 }
        guard query.count >= 3 else { return 0 }
        if !alternateInitials.isEmpty, query.count <= initials.count,
           zip(initials, query).enumerated().allSatisfy({ index, pair in
               pair.0 == pair.1 || alternateInitials[index]?.contains(pair.1) == true
           }) {
            return 76
        }
        if initials.contains(query) || spelling.contains(query) { return 69 }
        guard initials.first == query.first else { return 0 }
        var wanted = query.startIndex
        var skipped = 0
        for letter in initials {
            if letter == query[wanted] {
                wanted = query.index(after: wanted)
                if wanted == query.endIndex { return 58 }
            } else {
                skipped += 1
                if skipped > 2 { break }
            }
        }
        return 0
    }

    static func compact(_ value: String) -> String {
        fold(simplified(value)).filter { $0.isLetter || $0.isNumber }
    }

    private static func simplified(_ value: String) -> String {
        value.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? value
    }

    private static func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                      locale: Locale(identifier: "en_US_POSIX"))
    }
}

/// 索引只给片源返回过的影片保存详情地址。常用词独立存放，只作搜索建议。
struct TitleSearchIndex {
    private struct Entry {
        let title: CatalogTitle
        let keys: [SearchTitleKey]
    }

    private static let starterTitles = (
        SearchShortcut.favorites.flatMap(\.searchNames) + [
            "汪汪队立大功", "小猪佩奇", "布鲁伊", "萌鸡小队", "宝宝巴士", "奇奇和蒂蒂",
            "熊出没", "喜羊羊与灰太狼", "猪猪侠", "大头儿子和小头爸爸", "大耳朵图图", "小马宝莉",
            "无敌鹿战队", "螺丝钉", "变形金刚", "蓝精灵", "哆啦A梦", "蜡笔小新", "名侦探柯南",
            "精灵宝可梦", "千与千寻", "龙猫", "疯狂动物城", "冰雪奇缘", "寻梦环游记", "玩具总动员",
            "狮子王", "海绵宝宝", "猫和老鼠", "小羊肖恩", "爱探险的朵拉",
            "模范出租车", "爸爸去哪儿", "庆余年", "琅琊榜", "甄嬛传", "武林外传", "87版红楼梦",
            "繁花", "漫长的季节", "知否知否应是绿肥红瘦", "狂飙", "隐秘的角落", "三体", "莲花楼", "重启人生",
            "爱情公寓", "西游记", "水浒传", "三国演义", "去有风的地方", "唐朝诡事录",
            "流浪地球", "哪吒之魔童降世", "哪吒之魔童闹海", "你好李焕英", "无间道", "霸王别姬",
            "长安三万里", "大圣归来", "让子弹飞", "功夫", "少林足球", "我不是药神",
            "凡人修仙传", "斗破苍穹", "仙逆", "斗罗大陆", "牧神记", "画江湖之不良人",
            "现在就出发", "声生不息", "乘风破浪的姐姐", "奔跑吧", "极限挑战"
        ]).map { (title: SearchShortcut.canonicalQuery($0), key: SearchTitleKey($0)) }

    private var entries: [Int: Entry] = [:]
    private(set) var titles: [CatalogTitle] = []

    mutating func insert(_ incoming: [CatalogTitle]) -> Bool {
        var changed: [CatalogTitle] = []
        var seen: Set<Int> = []
        for title in incoming where seen.insert(title.id).inserted {
            let known = entries[title.id]?.title
            let updated = CatalogTitle(id: title.id, name: title.name, poster: title.poster ?? known?.poster,
                                       subtitle: title.subtitle.isEmpty ? known?.subtitle ?? "" : title.subtitle,
                                       rating: title.rating ?? known?.rating)
            guard known != updated else { continue }
            let names = [updated.name] + SearchShortcut.names(for: updated.name)
            entries[title.id] = Entry(title: updated, keys: names.map(SearchTitleKey.init))
            changed.append(updated)
        }
        guard !changed.isEmpty else { return false }
        let updatedIDs = Set(changed.map(\.id))
        titles = Array((changed + titles.filter { !updatedIDs.contains($0.id) }).prefix(3600))
        if entries.count > titles.count {
            let retained = Set(titles.map(\.id))
            entries = entries.filter { retained.contains($0.key) }
        }
        return true
    }

    func matches(_ query: String) -> [CatalogTitle] {
        ranked(SearchDraft(text: query)).prefix(60).map(\.title)
    }

    /// 有唯一内置片名能匹配完整的缩写时，直接用中文向片源查询。
    func onlineQuery(_ query: String) -> String {
        let canonical = SearchShortcut.canonicalQuery(query)
        let key = SearchTitleKey.compact(query)
        guard canonical == query, key.count >= 3, Self.isRomanized(key) else { return canonical }
        let matches = Set(Self.starterTitles.lazy.filter { $0.key.isExact(key) }.map(\.title))
        return matches.count == 1 ? matches.first ?? canonical : canonical
    }

    func suggestions(_ draft: SearchDraft) -> [String] {
        let text = SearchTitleKey.compact(draft.text)
        let pending = SearchTitleKey.compact(draft.syllable)
        guard !text.isEmpty || !pending.isEmpty else { return [] }
        let romanized = Self.isRomanized(text)
        let local = ranked(draft).prefix(12).map { ($0.title.name, $0.score + 1) }
        let starter = Self.starterTitles.compactMap { item -> (String, Int)? in
            let score = item.key.score(text, pending: pending, romanized: romanized)
            return score > 0 ? (item.title, score) : nil
        }
        let rankedNames = (local + starter).sorted { $0.1 > $1.1 }.map(\.0)
        return Self.mergeSuggestions(rankedNames, [])
    }

    static func mergeSuggestions(_ initial: [String], _ additional: [String]) -> [String] {
        var seen: Set<String> = []
        var titles: [String] = []
        for name in initial + additional {
            if seen.insert(SearchTitleKey.compact(name)).inserted {
                titles.append(name)
                if titles.count == 6 { break }
            }
        }
        return titles
    }

    private func ranked(_ draft: SearchDraft) -> [(title: CatalogTitle, score: Int)] {
        let text = SearchTitleKey.compact(draft.text)
        let pending = SearchTitleKey.compact(draft.syllable)
        guard !text.isEmpty || !pending.isEmpty else { return [] }
        let romanized = Self.isRomanized(text)
        return titles.compactMap { title -> (title: CatalogTitle, score: Int)? in
            let possible = entries[title.id]?.keys.map {
                $0.score(text, pending: pending, romanized: romanized)
            } ?? []
            let score = possible.max() ?? 0
            return score > 0 ? (title, score) : nil
        }.sorted { $0.score > $1.score }
    }

    static func isRomanized(_ text: String) -> Bool {
        let folded = SearchTitleKey.compact(text)
        return folded.contains { $0.isASCII && $0.isLetter } &&
            folded.unicodeScalars.allSatisfy { $0.isASCII }
    }

    /// 中文片名可按末尾两字再查一次，返回结果仍按原片名筛选。
    static func lookupSuffix(for query: String) -> String? {
        guard query.count >= 3, query.range(of: #"^\p{Han}+$"#, options: .regularExpression) != nil else {
            return nil
        }
        return String(query.suffix(2))
    }
}

/// 简体拼音候选由常用字按 Apple 的普通话音译表分组，选字可完全用遥控器完成。
enum PinyinCharacters {
    private static let characters: [String: String] = {
        guard let url = Bundle.main.url(forResource: "PinyinCharacters", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }()

    static func candidates(for syllable: String) -> [Character] {
        guard !syllable.isEmpty else { return [] }
        let key = syllable.replacingOccurrences(of: "v", with: "u")
        if let exact = characters[key] { return Array(exact) }
        return characters.keys.sorted().filter { $0.hasPrefix(key) }.compactMap { characters[$0]?.first }
    }
}
