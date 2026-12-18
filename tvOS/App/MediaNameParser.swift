import Foundation

/// 针对蓝光拆分剧场版等特殊形态的结构化匹配提示（同时配合 Bangumi 副标题反查兜底）。
struct SpecialPartHint: Hashable, Sendable {
    let groupKey: String
    let preferredQuery: String
    let bangumiQuery: String
    let year: Int?
    let tmdbMovieIDHint: Int?
    let partIndex: Int
    let partLabel: String
}

/// 从文件路径与文件名解析出的结构化线索。
struct ParsedMediaCue: Hashable, Sendable {
    let kindHint: LocalMediaKind
    let sectionHint: LocalLibrarySection
    /// 按优先级排列的检索词（已做 NFC 归一化与噪声剥离，含中文/英文/上级目录/别名展开）。
    let queryCandidates: [String]
    /// 用于批量扫描时先合并同剧多集再统一查一次 API 的轻量分组键。
    let preGroupKey: String
    let displayFallbackTitle: String
    let year: Int?
    let season: Int?
    let episode: Int?
    let subtitleTitle: String?
    let specialPart: SpecialPartHint?
    let specs: LocalTechSpecs
}

/// 智能媒体路径解析器：
/// 1) 全链路 Unicode NFC 归一化（修复 macOS/SMB 日文浊音拆分字符 `まご` 等问题）
/// 2) 剥离发布组、分辨率、HDR、音轨、字幕、站点广告与 CRC 哈希，并同步提炼技术规格标签
/// 3) 向上跳过规格目录（`Season 01`、`S02`、`Old Film (3 sets...)`、`Remake TV...`、`OVA`）回溯真实片名
/// 4) 正确区分电影罗马数字（`Star Wars Episode IV`）与剧集集号（`S01E01`、`第26話`）
enum MediaNameParser {
    private static let containerDirectories: Set<String> = [
        "acg", "movie", "movies", "episode", "episodes", "tv", "series", "hanju", "drama", "anime", "video",
        "宫崎骏", "新海诚", "星球大战", "最终幻想", "攻壳机动队", "谍影重重", "空之境界", "机动警察", "星河战队",
        "ghost.in.the.shell.押井守", "s.a.c.神山健治", "arise"
    ]

    private static let aliasExpansions: [String: [String]] = [
        "eva": ["新世纪福音战士", "Neon Genesis Evangelion"],
        "pantheon": ["万神殿", "Pantheon"],
        "万神殿": ["万神殿", "Pantheon"],
        "鱿鱼": ["鱿鱼游戏", "Squid Game"],
        "罗小黑": ["罗小黑战记", "The Legend of Hei"],
        "四叠半时光机": ["四叠半时光机布鲁斯", "Tatami Time Machine Blues"],
        "星球大战-残次品": ["星球大战：残次品", "Star Wars: The Bad Batch"],
        "进击的巨人oad": ["进击的巨人", "Attack on Titan"],
        "进击的巨人": ["进击的巨人", "Attack on Titan"],
        "尼尔 自动人形": ["尼尔：自动人形 Ver1.1a", "NieR:Automata Ver1.1a"],
        "鬼灭之刃": ["鬼灭之刃", "Demon Slayer: Kimetsu no Yaiba"],
        "女神异闻录": ["女神异闻录5", "Persona 5 the Animation"],
        "少年派": ["少年派的奇幻漂流", "Life of Pi"],
        "壮志凌云2": ["壮志凌云2：独行侠", "Top Gun: Maverick"],
        "奇异博士2": ["奇异博士2：疯狂多元宇宙", "Doctor Strange in the Multiverse of Madness"],
        "银河护卫队2": ["银河护卫队2", "Guardians of the Galaxy Vol. 2"],
        "恶童": ["恶童", "Tekkonkinkreet"],
        "王立宇宙军：欧尼亚米斯之翼": ["王立宇宙军", "Royal Space Force: The Wings of Honneamise"],
        // 简繁/民译差异片名补全
        "追逐星星的孩子": ["追逐繁星的孩子", "Children Who Chase Lost Voices"],
        "青春期猪头少年不做怀梦少女的梦": ["青春猪头少年不会梦到怀梦美少女", "Rascal Does Not Dream of a Dreaming Girl"],
        "13条命": ["十三条命", "Thirteen Lives"],
        "攻壳机动队sss": ["攻壳机动队：SSS", "Ghost in the Shell: Stand Alone Complex - Solid State Society"],
        "攻壳机动队 sss": ["攻壳机动队：SSS", "Ghost in the Shell: Stand Alone Complex - Solid State Society"],
        "子弹列车": ["杀手疾风号", "Bullet Train", "子弹列车"],
        "夏日幽灵": ["夏日幻魂", "Summer Ghost", "夏日幽灵"],
        // 常见中英文剧集与动漫别名补全（确保 TMDB 与 TVMaze 都能双向高命中）
        "摩登家庭": ["摩登家庭", "Modern Family"],
        "怪奇物语": ["怪奇物语", "Stranger Things"],
        "天才女友": ["我的天才女友", "My Brilliant Friend"],
        "我的天才女友": ["我的天才女友", "My Brilliant Friend"],
        "黑镜": ["黑镜", "Black Mirror"],
        "曼达洛人": ["曼达洛人", "The Mandalorian"],
        "波巴费特之书": ["波巴·费特之书", "The Book of Boba Fett"],
        "龙之家族": ["龙之家族", "House of the Dragon"],
        "黄石": ["黄石", "Yellowstone"],
        "猎魔人": ["猎魔人", "The Witcher"],
        "the-witcher": ["The Witcher", "猎魔人"],
        "请回答1988": ["请回答1988", "Reply 1988"],
        "请回答": ["请回答1988", "Reply 1988"],
        "夏日重现": ["夏日重现", "Summer Time Rendering"],
        "咒术回战": ["咒术回战", "Jujutsu Kaisen"],
        "来自深渊": ["来自深渊", "Made in Abyss"],
        "拾荒者统治": ["拾荒者统治", "Scavengers Reign"],
        "赛博朋克：边缘行者": ["赛博朋克：边缘行者", "Cyberpunk: Edgerunners"],
        "有顶天家族": ["有顶天家族", "The Eccentric Family"],
        "超级飞侠": ["超级飞侠", "Super Wings"],
        "爱、死亡和机器人": ["爱、死亡和机器人", "Love, Death & Robots"],
        "爱 死亡 机器人": ["爱、死亡和机器人", "Love, Death & Robots"],
        "欧比旺": ["欧比旺", "Obi-Wan Kenobi"],
        "索玛丽与森林之神": ["索玛丽与森林之神", "Somali and the Forest Spirit"],
        "妄想代理人": ["妄想代理人", "Paranoia Agent"]
    ]

    static func parse(entry: LocalFileEntry) -> ParsedMediaCue {
        let normalizedPath = entry.normalizedRelativePath.precomposedStringWithCanonicalMapping
        let components = normalizedPath.split(separator: "/").map(String.init)
        let fileName = (components.last ?? entry.fileName).precomposedStringWithCanonicalMapping
        let stem = (fileName as NSString).deletingPathExtension
        let parentDirs = Array(components.dropLast())

        let sectionHint = inferSectionHint(components: components)
        let specs = extractSpecs(fileName: fileName, parentDirs: parentDirs, sidecars: entry.sidecarSubtitles)
        let year = extractYear(from: stem) ?? parentDirs.reversed().compactMap { extractYear(from: $0) }.first
        let jpQuote = extractQuotedSubtitle(from: stem)

        // 专项检测：EVA Revival 1998 蓝光分段（Infuse 实测漏刮的两部文件）及同类日文蓝光拆分剧场版
        if let special = detectSpecialTheatricalPart(stem: stem, parentDirs: parentDirs, quotedSubtitle: jpQuote) {
            return ParsedMediaCue(
                kindHint: .movie,
                sectionHint: .anime,
                queryCandidates: [special.preferredQuery, special.bangumiQuery],
                preGroupKey: "special:\(special.groupKey)",
                displayFallbackTitle: special.preferredQuery,
                year: special.year,
                season: 1,
                episode: special.partIndex,
                subtitleTitle: jpQuote,
                specialPart: special,
                specs: specs
            )
        }

        // 识别季与集号（注意排除 Star Wars Episode I..IX 电影罗马数字）
        let se = extractSeasonEpisode(stem: stem, parentDirs: parentDirs)
        let isExplicitTheatrical = containsTheatricalHint(stem: stem, parentDirs: parentDirs)
        let isSeries: Bool
        if isExplicitTheatrical && se.episode == nil {
            isSeries = false
        } else if se.episode != nil {
            isSeries = true
        } else if parentDirs.first?.lowercased() == "episode" || parentDirs.first?.lowercased() == "hanju" {
            isSeries = true
        } else {
            isSeries = false
        }

        let fileCleanTitle = cleanTitle(from: stem, stripEpisodeMarker: isSeries)
        let ancestorTitles = meaningfulAncestorTitles(from: parentDirs)

        var rawQueries: [String] = []
        if isSeries {
            // 剧集优先取「文件名中的剧名」+「上级作品目录名」（针对 S01E01.mp4 这类无片名文件）
            if !fileCleanTitle.isEmpty && !isGenericEpisodeLabel(fileCleanTitle) {
                rawQueries.append(contentsOf: splitBilingualCandidates(fileCleanTitle))
            }
            for dirTitle in ancestorTitles {
                rawQueries.append(contentsOf: splitBilingualCandidates(dirTitle))
            }
        } else {
            // 电影优先取文件名中的片名（支持中英双语拆分），再取直接父目录名
            if !fileCleanTitle.isEmpty {
                rawQueries.append(contentsOf: splitBilingualCandidates(fileCleanTitle))
            }
            for dirTitle in ancestorTitles {
                rawQueries.append(contentsOf: splitBilingualCandidates(dirTitle))
            }
        }

        // 别名展开、连字符规范化、蓝光修订版号归一化（如 Evangelion 1.11 -> 1.0，Patlabor The Movie 1 -> Patlabor The Movie）
        var expanded: [String] = []
        for q in rawQueries {
            let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            if let aliases = aliasExpansions[lower] {
                expanded.append(contentsOf: aliases)
            }
            expanded.append(trimmed)
            if trimmed.contains("-") {
                let spaced = trimmed.replacingOccurrences(of: "-", with: " ")
                    .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !spaced.isEmpty && spaced != trimmed {
                    expanded.append(spaced)
                }
            }
            // 蓝光修订号映射（EVA 1.11/2.22/3.33/3.0+1.01 → 剧场版正式名 1.0/2.0/3.0/3.0+1.0）
            if lower.contains("evangelion") {
                let normalizedEva = trimmed
                    .replacingOccurrences(of: "1.11", with: "1.0")
                    .replacingOccurrences(of: "2.22", with: "2.0")
                    .replacingOccurrences(of: "3.33", with: "3.0")
                    .replacingOccurrences(of: "3.0+1.01", with: "3.0+1.0")
                if normalizedEva != trimmed {
                    expanded.append(normalizedEva)
                }
            }
            // 系列剧场版尾部「The Movie 1 / 3」衍生标准检索词
            if let m = firstMatch(#"(?i)^(.+?)\s+the\s+movie\s+1$"#, in: trimmed), m.count >= 2 {
                expanded.append("\(m[1]) The Movie")
            } else if let m = firstMatch(#"(?i)^(.+?)\s+the\s+movie\s+(\d+)$"#, in: trimmed), m.count >= 3 {
                expanded.append("\(m[1]) \(m[2])")
            }
            // 紧贴英文前缀编号的中文片名如「007无暇赴死」→ 补充「007：无暇赴死」与「无暇赴死」
            if let m = firstMatch(#"^(\d{2,3})([\p{Han}]{2,})$"#, in: trimmed), m.count >= 3 {
                expanded.append("\(m[1]) \(m[2])")
                expanded.append(m[2])
            }
            // 提取「Solid State Society」等带缩写前缀的英文子串
            if lower.contains("solid state society") {
                expanded.append("Solid State Society")
            }
        }
        let queries = deduplicatePreservingOrder(expanded)
        let fallbackTitle = queries.first ?? (fileCleanTitle.isEmpty ? stem : fileCleanTitle)

        let groupSeed = (isSeries ? (ancestorTitles.last ?? queries.first ?? fallbackTitle) : (queries.first ?? fallbackTitle))
            .lowercased()
            .replacingOccurrences(of: #"[\s·:：\-_.、，。！？!?,/]+"#, with: "", options: .regularExpression)
        let preGroupKey = "\(isSeries ? "tv" : "movie"):\(groupSeed):\(isSeries ? 0 : (year ?? 0))"

        return ParsedMediaCue(
            kindHint: isSeries ? .series : .movie,
            sectionHint: sectionHint,
            queryCandidates: queries,
            preGroupKey: preGroupKey,
            displayFallbackTitle: fallbackTitle,
            year: year,
            season: isSeries ? (se.season ?? 1) : nil,
            episode: isSeries ? (se.episode ?? 1) : nil,
            subtitleTitle: jpQuote,
            specialPart: nil,
            specs: specs
        )
    }

    // MARK: - Special Theatrical Split Detection (EVA Revival 1998 etc.)

    private static func detectSpecialTheatricalPart(
        stem: String,
        parentDirs: [String],
        quotedSubtitle: String?
    ) -> SpecialPartHint? {
        let lowerStem = stem.lowercased()
        let fullLowerPath = (parentDirs + [stem]).joined(separator: "/").lowercased()
        let isEVAContext = fullLowerPath.contains("eva") || fullLowerPath.contains("evangelion") || fullLowerPath.contains("福音战士")
        guard isEVAContext else { return nil }

        let isOldFilmDir = parentDirs.contains { $0.lowercased().contains("old film") }

        // Case 1: 劇場版 REVIVAL OF EVANGELION 1 「Air」 (BD 1920x1080 x264 AAC)
        if lowerStem.contains("revival of evangelion") {
            let isPart2 = lowerStem.contains("まごころ") || lowerStem.contains("sincerely") || lowerStem.contains("2 ")
            return SpecialPartHint(
                groupKey: "eva-revival-1998",
                preferredQuery: "新世纪福音战士剧场版：复兴",
                bangumiQuery: "REVIVAL OF EVANGELION",
                year: 1998,
                tmdbMovieIDHint: 54270,
                partIndex: isPart2 ? 2 : 1,
                partLabel: isPart2 ? "第 2 段 · 真心为你" : "第 1 段 · Air"
            )
        }

        // Case 2: 第26話 「まごころを、君に」 (BD 1920x1080 x264 AACx2) inside EVA/Old Film
        if (quotedSubtitle?.contains("まごころ") == true || lowerStem.contains("まごころを、君に") || lowerStem.contains("まごころを,君に"))
            && (isOldFilmDir || lowerStem.contains("第26話") || lowerStem.contains("第26话")) {
            return SpecialPartHint(
                groupKey: "eva-revival-1998",
                preferredQuery: "新世纪福音战士剧场版：复兴",
                bangumiQuery: "REVIVAL OF EVANGELION",
                year: 1998,
                tmdbMovieIDHint: 54270,
                partIndex: 2,
                partLabel: "第 2 段 · 真心为你"
            )
        }

        return nil
    }

    // MARK: - Section & Season/Episode Extraction

    private static func inferSectionHint(components: [String]) -> LocalLibrarySection {
        guard let top = components.first?.lowercased() else { return .movies }
        switch top {
        case "acg", "anime": return .anime
        case "episode", "episodes", "hanju", "tv", "series": return .series
        default: return .movies
        }
    }

    private static func containsTheatricalHint(stem: String, parentDirs: [String]) -> Bool {
        let lower = stem.lowercased()
        if lower.contains("剧场版") || lower.contains("劇場版") || lower.contains("the.movie") || lower.contains("movie") {
            return true
        }
        if parentDirs.contains(where: { d in
            let ld = d.lowercased()
            return ld.contains("new film") || ld.contains("old film") || ld.contains("新剧场版")
        }) {
            return true
        }
        return false
    }

    private static func extractSeasonEpisode(stem: String, parentDirs: [String]) -> (season: Int?, episode: Int?) {
        // 先排除电影罗马数字如 Star.Wars.Episode.IV
        let romanEpisodePattern = #"(?i)\bepisode[\s._-]+(?:ix|iv|v?i{1,3}|x)\b"#
        if stem.range(of: romanEpisodePattern, options: .regularExpression) != nil {
            return (nil, nil)
        }

        // 1) 标准 S01E02 / s04e01 / S00E17
        if let m = firstMatch(#"(?i)(?:^|[^a-z0-9])s(\d{1,2})[\s._-]*e(\d{1,3})(?:[^0-9]|$)"#, in: stem),
           m.count >= 3, let s = Int(m[1]), let e = Int(m[2]) {
            // 特殊处理进击的巨人完结篇前/后篇 _s01e01 位于「进击的巨人」根目录：归入特别篇避免撞第1季第1集
            if stem.contains("完结篇") || stem.contains("完結編") {
                let isPart2 = stem.contains("后篇") || stem.contains("後編")
                return (0, isPart2 ? 2 : 1)
            }
            return (s, e)
        }

        // 2) EP01 / E01 / 第01集 / 第26話
        var seasonFromDir = extractSeasonNumber(fromDirs: parentDirs)
        if parentDirs.contains(where: { isSpecialDir($0) }) {
            seasonFromDir = 0
        }

        if let m = firstMatch(#"(?i)(?:^|[\s._\-\[\(])ep?(\d{1,3})(?:$|[\s._\-\]\)])"#, in: stem),
           m.count >= 2, let e = Int(m[1]) {
            return (seasonFromDir ?? 1, e)
        }
        if let m = firstMatch(#"第\s*(\d{1,3})\s*[集话話期]"#, in: stem),
           m.count >= 2, let e = Int(m[1]) {
            return (seasonFromDir ?? 1, e)
        }

        // 3) 动漫组方括号集号 [01] / [60]（仅在位于剧集目录或非年份两位数字时）
        if seasonFromDir != nil || parentDirs.first?.lowercased() == "episode" || parentDirs.first?.lowercased() == "hanju" {
            if let m = firstMatch(#"\[(\d{2,3})\]"#, in: stem),
               m.count >= 2, let e = Int(m[1]), e < 400, !(1950...2035).contains(e) {
                return (seasonFromDir ?? 1, e)
            }
        }

        return (seasonFromDir, nil)
    }

    private static func extractSeasonNumber(fromDirs dirs: [String]) -> Int? {
        for dir in dirs.reversed() {
            let nfc = dir.precomposedStringWithCanonicalMapping
            if let m = firstMatch(#"(?i)(?:season|s)[\s._-]*(\d{1,2})\b"#, in: nfc), m.count >= 2, let s = Int(m[1]) {
                return s
            }
            if let m = firstMatch(#"第\s*(\d{1,2})\s*季"#, in: nfc), m.count >= 2, let s = Int(m[1]) {
                return s
            }
            let cnMap: [(String, Int)] = [
                ("第十季", 10), ("第九季", 9), ("第八季", 8), ("第七季", 7), ("第六季", 6),
                ("第五季", 5), ("第四季", 4), ("第三季", 3), ("第二季", 2), ("第一季", 1)
            ]
            for (word, num) in cnMap where nfc.contains(word) {
                return num
            }
        }
        return nil
    }

    private static func isSpecialDir(_ dir: String) -> Bool {
        let lower = dir.lowercased()
        return lower == "ova" || lower == "oad" || lower == "sp" || lower == "specials" || lower.hasSuffix("oad") || lower.hasSuffix("ova")
    }

    // MARK: - Title Cleaning & Ancestor Context

    private static func meaningfulAncestorTitles(from parentDirs: [String]) -> [String] {
        var result: [String] = []
        for dir in parentDirs.reversed() {
            let nfc = dir.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = nfc.lowercased()
            if containerDirectories.contains(lower) { continue }
            if isSpecOrSeasonOnlyDir(nfc) { continue }
            let cleaned = cleanTitle(from: nfc, stripEpisodeMarker: true)
            if !cleaned.isEmpty && !containerDirectories.contains(cleaned.lowercased()) {
                result.append(cleaned)
            }
        }
        return deduplicatePreservingOrder(result)
    }

    private static func isSpecOrSeasonOnlyDir(_ dir: String) -> Bool {
        let lower = dir.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [
            #"^(?:season|s)[\s._-]*\d{1,2}$"#,
            #"^第\s*[0-9一二三四五六七八九十]+\s*季(?:part\d+)?$"#,
            #"^(?:ova|oad|sp|specials?)$"#,
            #"^(?:old|new)\s*film\b"#,
            #"^remake\s*tv\b"#,
            #"^(?:无限列车篇|游郭篇|锻刀村篇|柱训练篇)$"#,
            #"^part\s*\d+$"#
        ]
        return patterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }

    private static func isGenericEpisodeLabel(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let lower = trimmed.lowercased()
        if lower.range(of: #"^(?:s\d{1,2}e\d{1,3}|e\d{1,3}|ep\d{1,3}|\d{1,3})$"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    static func cleanTitle(from raw: String, stripEpisodeMarker: Bool) -> String {
        var s = raw.precomposedStringWithCanonicalMapping
        // 剥离开头常见压制组前缀 [Sakurato] / [CoolComic404] / [Koten_Gars]
        s = s.replacingOccurrences(of: #"^\[([A-Za-z0-9_\-.\s&]+)\]\s*"#, with: "", options: .regularExpression)
        // 先剔除中文技术/版本/音轨方括号标签，如 [1995版] [日英双语] [中英双字] [国粤日] [内封中字]
        s = s.replacingOccurrences(of: #"\[[^\]]*(?:\d{4}版|双语|三语|四语|\d语|中字|双字|字幕|蓝光|原盘|国日|日英|国英|国粤|日粤|特效|完整版|未删减|修复版|66影视)[^\]]*\]"#, with: " ", options: [.regularExpression, .caseInsensitive])
        // 把真实中文片名外围方括号转为空格，如 [谍影重重5]Jason.Bourne -> 谍影重重5 Jason.Bourne
        s = s.replacingOccurrences(of: #"\[([^\]]*[\p{Han}][^\]]*)\]"#, with: " $1 ", options: .regularExpression)
        // 剥离其余纯非中文方括号发布/规格标签，如 [Hakubo][Movie][BDRip][1080p][JPSC][PRiME][rartv]
        s = s.replacingOccurrences(of: #"\[[^\]]+\]"#, with: " ", options: .regularExpression)
        // 剥离技术圆括号块（保留纯英文副标题括号如 You Are (Not) Alone）
        s = s.replacingOccurrences(of: #"\([^\)]*(?:1920x1080|1440x1080|1080p|2160p|720p|480p|bd|dvd|x264|x265|h264|flac|aac|opus|episode|sets|ビデオフォーマット|オンエアフォーマット)[^\)]*\)"#, with: " ", options: [.regularExpression, .caseInsensitive])

        // 剧集截断 S01E01 / S01 及其之后的分集标题/技术尾缀（兼容中文紧贴 S01E01 如「咒术回战S01E01」）
        if stripEpisodeMarker {
            if let range = s.range(of: #"(?i)(?:(?:^|[\s._\-])|(?<=[\p{Han}]))(?:s\d{1,2}[\s._-]*e\d{1,3}|s\d{1,2}(?:$|[\s._\-])|ep\d{1,2}[\-\s]*\d{0,2}|第\s*[0-9一二三四五六七八九十]+\s*[季集话話]|全\d+[集话話]|season\s*\d+)"#, options: .regularExpression) {
                s = String(s[..<range.lowerBound])
            }
        }

        // 在常见画质/来源/音轨/字幕技术标记处截断尾部
        let techCut = #"(?i)(?:^|[\s._\-\(\[])(?:2160p|1080p|720p|480p|hd1080p|hd720p|bd2160p|bd1080p|bd720p|uhd|4k|imax|3d|bluray|blu-ray|bdrip|webrip|web-dl|web\.dl|web|hr-hdtv|hdtv|hdrip|remux|x264|x265|h\.?264|h\.?265|hevc|avc|10bit|8bit|hdr10?|dv|sdr|dts|truehd|atmos|ddp?5\.?1|dd2\.?0|aac|flac|opus|lpcm|proper|repack|蓝光[^\s._\-]*|bd中[^\s._\-]*|hd中[^\s._\-]*|中文字幕|双语字幕|中英双字|中日双字|中英字幕|内封中字|外挂字幕|国日双语|日英双语|国英双语|日粤双语|国粤[^\s._\-]*|国日[^\s._\-]*|日语中字|混剪完整版|chs|eng|japanese|korean|german|italian)(?:$|[\s._\-\)\]])"#
        if let cut = s.range(of: techCut, options: .regularExpression) {
            s = String(s[..<cut.lowerBound])
        }

        // 剥离年份 (2021) / .2021 / -2022（以及「1995版」类尾缀）
        s = s.replacingOccurrences(of: #"[\(\[]?\b(?:19\d{2}|20[0-3]\d)版?\b[\)\]]?"#, with: " ", options: .regularExpression)
        // 剥离开头序号 01. / 02.
        s = s.replacingOccurrences(of: #"^\d{2}\.\s*"#, with: "", options: .regularExpression)
        // 清理分隔符：保留数字之间的小数点（如 1.11 / 2.0 / 3.0+1.01），仅把非小数点句点与下划线转空格
        s = s.replacingOccurrences(of: #"(?<!\d)\.(?!\d)|_+"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—:：/")))
    }

    /// 把中英/英中/中日混排片名双向拆出独立搜索候选（如「夏娃的时间 Eve no jikan」「The Godfather Part III 教父3」「色戒 Lust Caution」）。
    static func splitBilingualCandidates(_ text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var candidates: [String] = []
        let hasHan = trimmed.range(of: #"\p{Han}"#, options: .regularExpression) != nil
        let hasKana = trimmed.range(of: #"[\p{Hiragana}\p{Katakana}]"#, options: .regularExpression) != nil
        let hasLatin = trimmed.range(of: #"[A-Za-z]{3,}"#, options: .regularExpression) != nil

        // 若英文只是短副标题后缀（如「空之境界 未来福音 extra chorus」「路人女主的养成方法 Fine」），优先保留完整原名
        let trailingShortSub = trimmed.range(of: #"(?i)\s+(?:extra\s+chorus|fine|ver[\d.a-z]+|ova|oad)$"#, options: .regularExpression) != nil
        if trailingShortSub {
            candidates.append(trimmed)
        }

        if hasHan && hasLatin {
            // 1) 中文在前 + 英文在后（空格分隔）
            if let splitIdx = trimmed.range(of: #"(?<=[\p{Han}\d：:！!？?）)\-])\s+(?=[A-Za-z])"#, options: .regularExpression) {
                let left = String(trimmed[..<splitIdx.lowerBound]).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-")))
                let right = String(trimmed[splitIdx.upperBound...]).trimmingCharacters(in: .whitespaces)
                if left.count >= 2 && !trailingShortSub { candidates.append(left) }
                if right.count >= 3 { candidates.append(right) }
            }
            // 2) 中文在前 + 英文紧邻无空格（如「沙丘Dune」「色戒Lust Caution」）
            if let splitIdx = trimmed.range(of: #"(?<=[\p{Han}])(?=[A-Z][a-z]{2,})"#, options: .regularExpression) {
                let left = String(trimmed[..<splitIdx.lowerBound]).trimmingCharacters(in: .whitespaces)
                let right = String(trimmed[splitIdx.upperBound...]).trimmingCharacters(in: .whitespaces)
                if left.count >= 2 { candidates.append(left) }
                if right.count >= 3 { candidates.append(right) }
            }
            // 3) 英文在前 + 中文在后（如「The Godfather Part III 教父3」「The Godfather 教父」）
            if let splitIdx = trimmed.range(of: #"(?<=[A-Za-z0-9])\s+(?=[\p{Han}])"#, options: .regularExpression) {
                let left = String(trimmed[..<splitIdx.lowerBound]).trimmingCharacters(in: .whitespaces)
                let right = String(trimmed[splitIdx.upperBound...]).trimmingCharacters(in: .whitespaces)
                if left.count >= 3 { candidates.append(left) }
                if right.count >= 2 { candidates.append(right) }
            }
        }

        if hasHan && hasKana {
            // 如「普罗米亚 プロメア」「音乐 音楽」
            if let splitIdx = trimmed.range(of: #"\s+(?=[\p{Hiragana}\p{Katakana}])"#, options: .regularExpression) {
                let left = String(trimmed[..<splitIdx.lowerBound]).trimmingCharacters(in: .whitespaces)
                let right = String(trimmed[splitIdx.upperBound...]).trimmingCharacters(in: .whitespaces)
                if left.count >= 2 { candidates.append(left) }
                if right.count >= 2 { candidates.append(right) }
            }
        }

        candidates.append(trimmed)
        return deduplicatePreservingOrder(candidates)
    }

    // MARK: - Specs, Year & Quoted Subtitle

    static func extractSpecs(fileName: String, parentDirs: [String], sidecars: [LocalSubtitleFile]) -> LocalTechSpecs {
        let context = (fileName + " " + (parentDirs.last ?? "")).precomposedStringWithCanonicalMapping
        let lower = context.lowercased()

        let resolution: String?
        if lower.contains("2160p") || lower.contains("4k") || lower.contains("uhd") {
            resolution = "4K"
        } else if lower.contains("1080p") || lower.contains("1920x1080") || lower.contains("1440x1080") || lower.contains("bd-1080") {
            resolution = "1080p"
        } else if lower.contains("720p") {
            resolution = "720p"
        } else if lower.contains("480p") {
            resolution = "480p"
        } else {
            resolution = nil
        }

        let dynamicRange: String?
        if lower.range(of: #"(?:^|[\s._\-\[\(])dv(?:$|[\s._\-\]\)])"#, options: .regularExpression) != nil || lower.contains("dolby.vision") || lower.contains("dovi") {
            dynamicRange = "DV"
        } else if lower.contains("hdr10+") {
            dynamicRange = "HDR10+"
        } else if lower.contains("hdr") {
            dynamicRange = "HDR"
        } else {
            dynamicRange = nil
        }

        let videoCodec: String?
        if lower.contains("hevc") || lower.contains("x265") || lower.contains("h265") || lower.contains("h.265") {
            videoCodec = "HEVC"
        } else if lower.contains("x264") || lower.contains("h264") || lower.contains("h.264") || lower.contains("avc") {
            videoCodec = "H.264"
        } else {
            videoCodec = nil
        }

        let audioSummary: String?
        if lower.contains("truehd") && lower.contains("atmos") {
            audioSummary = "TrueHD 7.1"
        } else if lower.contains("truehd") {
            audioSummary = lower.contains("5.1") ? "TrueHD 5.1" : "TrueHD"
        } else if lower.contains("dts-x") || lower.contains("dts:x") {
            audioSummary = "DTS:X 7.1"
        } else if lower.contains("dts-hd") {
            audioSummary = lower.contains("7.1") ? "DTS-HD 7.1" : "DTS-HD 5.1"
        } else if lower.contains("dts") {
            audioSummary = "DTS"
        } else if lower.contains("ddp5.1") || lower.contains("dd+5.1") {
            audioSummary = "DD+ 5.1"
        } else if lower.contains("dd5.1") {
            audioSummary = "DD 5.1"
        } else if lower.contains("dd2.0") {
            audioSummary = "DD 2.0"
        } else if lower.contains("flac") {
            audioSummary = lower.contains("5.1") ? "FLAC 5.1" : "FLAC"
        } else if lower.contains("lpcm") {
            audioSummary = lower.contains("5.1") ? "LPCM 5.1" : "LPCM"
        } else if lower.contains("opus") {
            audioSummary = "OPUS"
        } else if lower.contains("aacx2") {
            audioSummary = "AAC 双音轨"
        } else if lower.contains("aac5.1") {
            audioSummary = "AAC 5.1"
        } else if lower.contains("aac") {
            audioSummary = "AAC 2.0"
        } else {
            audioSummary = nil
        }

        let hasSubtitles = !sidecars.isEmpty
            || lower.contains("中字")
            || lower.contains("双字")
            || lower.contains("chs")
            || lower.contains("sub")
            || lower.contains("ass")

        return LocalTechSpecs(
            resolution: resolution,
            dynamicRange: dynamicRange,
            videoCodec: videoCodec,
            audioSummary: audioSummary,
            audioLanguages: nil,
            hasSubtitles: hasSubtitles
        )
    }

    static func extractYear(from text: String) -> Int? {
        guard let m = firstMatch(#"(?:^|[^0-9])(19[5-9]\d|20[0-2]\d)(?:[^0-9]|$)"#, in: text),
              m.count >= 2, let year = Int(m[1]) else { return nil }
        // 避免把《请回答1988》这种片名年份当过滤条件导致误排，此处仍安全提取供加权而非硬过滤
        return year
    }

    static func extractQuotedSubtitle(from text: String) -> String? {
        if let m = firstMatch(#"「([^」]+)」"#, in: text), m.count >= 2 {
            return m[1].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange) else { return nil }
        return (0..<match.numberOfRanges).map { idx in
            let r = match.range(at: idx)
            guard r.location != NSNotFound, let swiftRange = Range(r, in: text) else { return "" }
            return String(text[swiftRange])
        }
    }

    private static func deduplicatePreservingOrder(_ items: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for item in items {
            let key = item.lowercased()
            if seen.insert(key).inserted {
                result.append(item)
            }
        }
        return result
    }
}
