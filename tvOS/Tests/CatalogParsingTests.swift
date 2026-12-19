import Foundation
import XCTest
@testable import ATPTV

final class CatalogParsingTests: XCTestCase {
    func testCombinedFiltersAndPagination() throws {
        let selection = CatalogSelection(filters: [.genre: "悬疑", .region: "韩国", .year: "2025"], page: 2)
        XCTAssertEqual(
            KekeCatalog.catalogURL(.series, selection: selection).absoluteString,
            "https://www.kkys20.com/show/2-%E6%82%AC%E7%96%91-%E9%9F%A9%E5%9B%BD--2025-3-2.html"
        )
        let document = try html("""
            <div class="filter-row"><div class="filter-row-side">地区：</div>
              <a class="filter-item" href="/show/2--韩国---3-1.html">韩国</a>
              <a class="filter-item" href="https://example.test/show/2--美国---3-1.html">美国</a>
            </div>
            <div class="module-box-inner">
              <a class="v-item" href="/detail/101.html">
                <div class="v-item-top-left">豆瓣:8.4分</div><img data-original="/vod1/poster.jpg">
                <div class="v-item-title" style="DISPLAY: none">站点名称</div>
                <div class="v-item-title" hidden>隐藏片名</div>
                <div class="v-item-title">悬疑样片</div><div class="v-item-bottom">全2集</div>
              </a>
            </div>
            <a class="page-item-prev" href="/show/2------1.html">上一页</a>
            <a class="page-item-next" href="/show/2------3.html">下一页</a>
            """)
        let result = try KekeCatalog.parseCatalog(document, channel: .series, page: 2)
        XCTAssertEqual(result.filters[.region], [FilterOption(value: "韩国", label: "韩国")])
        XCTAssertEqual(result.titles.first?.name, "悬疑样片")
        XCTAssertEqual(result.titles.first?.rating, 8.4)
        XCTAssertEqual(result.titles.first?.poster?.host, "vres.jzxjlj.com")
        XCTAssertTrue(result.hasPrevious)
        XCTAssertTrue(result.hasNext)
    }

    /// 切换排序后，每一批都要向片源传同一排序值，短剧不显示评分选项。
    func testSourceCatalogOrders() {
        let codes: [(CatalogOrder, String)] = [(.popular, "3"), (.rating, "4"), (.latest, "2"), (.combined, "1")]
        for (order, code) in codes {
            let selection = CatalogSelection(filters: [.year: "2025"], page: 2, order: order)
            XCTAssertEqual(KekeCatalog.catalogURL(.series, selection: selection).path, "/show/2----2025-\(code)-2.html")
        }
        XCTAssertEqual(Channel.shorts.catalogOrders, [.popular, .latest, .combined])
    }

    /// 首页分组遵循片源顺序，短剧排除没有更新状态的条目后再去重。
    func testHotShelvesKeepHomeOrder() throws {
        let document = try html("""
            <div class="section-box"><div class="section-header-title">近期热门日韩剧</div>
              <a class="v-item" href="/detail/10.html"><div class="v-item-title">地区推荐</div></a>
            </div>
            <div class="section-box"><div class="section-header-title">热播动漫</div>
              <a class="v-item" href="/detail/31.html"><div class="v-item-title">首页第一部</div></a>
              <a class="v-item" href="/detail/20.html"><div class="v-item-title">首页第二部</div></a>
              <a class="v-item" href="/detail/31.html"><div class="v-item-title">重复第一部</div></a>
            </div>
            <div class="section-box"><div class="section-header-title">最新上线</div>
              <a class="v-item" href="/detail/49.html"><div class="v-item-title">分组推荐</div><div class="v-item-bottom">已完结</div></a>
            </div>
            <div class="section-box"><div class="section-header-title">排行榜</div>
              <a class="v-item" href="/detail/50.html"><div class="v-item-title">未上线</div></a>
              <a class="v-item" href="/detail/51.html"><div class="v-item-title">状态缺失</div></a>
              <a class="v-item" href="/detail/51.html"><div class="v-item-title">已上线</div><div class="v-item-bottom">全10集</div></a>
            </div>
            """)
        let shelves = KekeCatalog.parseHotShelves(document)
        XCTAssertEqual(shelves[.animation]?.map(\.id), [31, 20])
        XCTAssertNil(shelves[.series])
        XCTAssertEqual(KekeCatalog.parseHotShelves(document, shorts: true)[.shorts]?.map(\.name), ["已上线"])
    }

    func testSearchAndEpisodeLines() throws {
        let results = KekeCatalog.parseSearch(try html("""
            <a class="search-result-item" href="/detail/120.html">
              <div class="title" style="display : none">站点名称</div>
              <div class="title">电视样片</div><div class="tags">2025 / 悬疑</div>
            </a>
            <a class="search-result-item" href="https://example.test/detail/121.html">
              <div class="title">其他来源</div>
            </a>
            """))
        XCTAssertEqual(results.map(\.name), ["电视样片"])
        XCTAssertNil(results.first?.rating)

        let detail = try KekeCatalog.parseDetail(try html("""
            <div class="detail-desc">两条线路。&lt;br&gt;第二段简介。</div>
            <a class="source-item"><span class="source-item-label">主线路</span></a>
            <a class="source-item"><span class="source-item-label">备用</span></a>
            <div class="episode-list">
              <a class="episode-item" href="/play/120-1-1.html">第1集</a>
              <a class="episode-item" href="/play/120-1-2.html">第2集</a>
              <a class="episode-item" href="/play/999-1-1.html">其他影片</a>
            </div>
            <div class="episode-list">
              <a class="episode-item" href="/play/120-2-1.html">第1集</a>
            </div>
            """), titleID: 120)
        XCTAssertEqual(detail.lines.map(\.name), ["主线路", "备用"])
        XCTAssertEqual(detail.lines.map { $0.episodes.count }, [2, 1])
        XCTAssertEqual(detail.synopsis, "两条线路。\n第二段简介。")
    }

    func testDirectMediaRequiresHTTPSAndRespectsRegionNotice() throws {
        let script = #"<script>const playSource = { src: "https:\/\/example.test\/test.m3u8" }</script>"#
        XCTAssertEqual(try KekeCatalog.parseMedia(Data(script.utf8)).absoluteString, "https://example.test/test.m3u8")
        XCTAssertThrowsError(try KekeCatalog.parseMedia(Data(
            "<p>暂不支持你所在的地区</p>\(script)".utf8
        ))) { error in
            XCTAssertEqual(error as? CatalogError, .regionRestricted)
        }
        let insecure = #"<script>const playSource = { src: "http://example.test/test.m3u8" }</script>"#
        XCTAssertThrowsError(try KekeCatalog.parseMedia(Data(insecure.utf8))) { error in
            XCTAssertEqual(error as? CatalogError, .noPlayableAddress)
        }
    }

    func testAutomaticPlaybackOnlyMatchesTheSameEpisode() throws {
        let detail = try KekeCatalog.parseDetail(try html("""
            <div class="episode-list">
              <a class="episode-item" href="/play/120-1-2.html">第2集</a>
            </div>
            <div class="episode-list">
              <a class="episode-item" href="/play/120-2-2.html">第1集</a>
              <a class="episode-item" href="/play/120-2-3.html">EP02</a>
              <a class="episode-item" href="/play/120-2-4.html">第2集预告</a>
            </div>
            <div class="episode-list">
              <a class="episode-item" href="/play/120-3-2.html">02</a>
              <a class="episode-item" href="/play/120-3-3.html">第02集</a>
            </div>
            """), titleID: 120)
        let episode = try XCTUnwrap(detail.lines.first?.episodes.first)
        let automatic = detail.playbackRequest(for: episode, manualLineID: nil)
        XCTAssertTrue(automatic.automatic)
        XCTAssertEqual(automatic.candidates.map { $0.episode.id.lastPathComponent }, ["120-1-2.html", "120-2-3.html"])
        let manual = detail.playbackRequest(for: episode, manualLineID: detail.lines.first?.id)
        XCTAssertFalse(manual.automatic)
        XCTAssertEqual(manual.candidates.map(\.episode), [episode])
    }

    func testPinyinInitialsKeepSeasonsAndMatchFullSpelling() {
        let seasonOne = CatalogTitle(id: 121, name: "模范出租车", poster: nil, subtitle: "2021", rating: 8.2)
        let seasonTwo = CatalogTitle(id: 122, name: "模范出租车第二季", poster: nil, subtitle: "2023", rating: nil)
        let variety = CatalogTitle(id: 123, name: "爸爸去哪儿第一季", poster: nil, subtitle: "", rating: nil)
        var index = TitleSearchIndex()
        XCTAssertTrue(index.insert([seasonTwo, seasonOne, variety]))
        XCTAssertFalse(index.insert([seasonOne]))
        XCTAssertEqual(index.matches("MF CZC"), [seasonOne, seasonTwo])
        XCTAssertEqual(index.matches("mofan chuzuche"), [seasonOne, seasonTwo])
        XCTAssertEqual(index.matches("bbqne"), [variety])
        XCTAssertEqual(Set(index.matches("模范出租车")), [seasonOne, seasonTwo])
        XCTAssertEqual(TitleSearchIndex.lookupSuffix(for: "爸爸去哪儿"), "哪儿")
        XCTAssertNil(TitleSearchIndex.lookupSuffix(for: "mfczc"))
        XCTAssertTrue(PinyinCharacters.candidates(for: "mo").contains("模"))
        XCTAssertTrue(PinyinCharacters.candidates(for: "na").contains("哪"))
    }

    func testTitleSuggestionsWorkBeforeTheFirstNetworkRequest() {
        let index = TitleSearchIndex()
        XCTAssertEqual(index.suggestions(SearchDraft(text: "海底小")).first, "海底小纵队")
        XCTAssertEqual(index.suggestions(SearchDraft(text: "超", syllable: "ji")).first, "超级飞侠")
        XCTAssertEqual(index.suggestions(SearchDraft(text: "xlgcd")).first, "汪汪队之小砾与工程家族")
        XCTAssertTrue(index.suggestions(SearchDraft(text: "cqrs")).contains("重启人生"))
        XCTAssertTrue(index.suggestions(SearchDraft(text: "zqrs")).contains("重启人生"))
        XCTAssertEqual(index.onlineQuery("hd xzd"), "海底小纵队")
        XCTAssertEqual(index.onlineQuery("cjfx"), "超级飞侠")
        XCTAssertEqual(index.onlineQuery("mfczc"), "模范出租车")
        XCTAssertEqual(index.onlineQuery("小礫工程隊"), "汪汪队之小砾与工程家族")
        XCTAssertNil(SearchDraft(text: "超", syllable: "ji").remoteQuery)
        XCTAssertEqual(
            TitleSearchIndex.mergeSuggestions(["海底小縱隊"], ["海底小纵队", "海底小纵队第六季"]),
            ["海底小縱隊", "海底小纵队第六季"]
        )
    }

    func testInitialsFindSeriesWithoutTheFirstWordAndKeepTheSeason() {
        let first = CatalogTitle(id: 1, name: "海底小纵队第一季", poster: nil, subtitle: "", rating: nil)
        let second = CatalogTitle(id: 2, name: "汪汪队之小砾与工程家族第二季", poster: nil, subtitle: "", rating: nil)
        var index = TitleSearchIndex()
        XCTAssertTrue(index.insert([first, second]))
        XCTAssertEqual(index.matches("xzd"), [first])
        XCTAssertEqual(index.matches("hdxd"), [first])
        XCTAssertEqual(index.matches("xlgcd"), [second])
        XCTAssertEqual(index.matches("海底小縱隊"), [first])
    }

    func testHistoryKeepsTheExactSeriesAndEpisodeAcrossLineChanges() throws {
        let title = CatalogTitle(id: 120, name: "剧集第一季", poster: nil, subtitle: "", rating: nil)
        let original = Episode(id: URL(string: "https://www.kkys20.com/play/120-1-2.html")!, name: "第2集")
        let moved = Episode(id: URL(string: "https://www.kkys20.com/play/120-2-3.html")!, name: "EP02")
        let detail = CatalogDetail(synopsis: "", tags: [], lines: [PlaybackLine(id: 2, name: "备用", episodes: [moved])])
        let older = PlaybackHistoryEntry(title: title, episode: original, playedAt: Date(timeIntervalSince1970: 0))
        let latest = PlaybackHistoryEntry(title: title, episode: moved, playedAt: Date(timeIntervalSince1970: 1))
        let history = PlaybackHistoryEntry.recording(latest, in: [older])
        XCTAssertEqual(history, [latest])
        XCTAssertEqual(detail.episode(from: original), moved)
        XCTAssertEqual(try JSONDecoder().decode([PlaybackHistoryEntry].self, from: JSONEncoder().encode(history)), history)
    }

    func testHistoryMergesDifferentEpisodesOfSameSeriesAndLegacyDuplicates() {
        let seriesA = CatalogTitle(id: 120, name: "剧集第一季", poster: nil, subtitle: "", rating: nil)
        let seriesB = CatalogTitle(id: 121, name: "剧集第二季", poster: nil, subtitle: "", rating: nil)
        let ep1 = PlaybackHistoryEntry(
            title: seriesA,
            episode: Episode(id: URL(string: "https://www.kkys20.com/play/120-1-1.html")!, name: "第1集"),
            playedAt: Date(timeIntervalSince1970: 10)
        )
        let ep2 = PlaybackHistoryEntry(
            title: seriesA,
            episode: Episode(id: URL(string: "https://www.kkys20.com/play/120-1-2.html")!, name: "第2集"),
            playedAt: Date(timeIntervalSince1970: 30)
        )
        let other = PlaybackHistoryEntry(
            title: seriesB,
            episode: Episode(id: URL(string: "https://www.kkys20.com/play/121-1-1.html")!, name: "第1集"),
            playedAt: Date(timeIntervalSince1970: 20)
        )
        let ep3 = PlaybackHistoryEntry(
            title: seriesA,
            episode: Episode(id: URL(string: "https://www.kkys20.com/play/120-1-3.html")!, name: "第3集"),
            playedAt: Date(timeIntervalSince1970: 40)
        )

        // 读取旧版未合并的多集记录时，自动合并同一剧集并保留最新观看集数
        XCTAssertEqual(PlaybackHistoryEntry.merged([ep1, other, ep2]), [ep2, other])

        // 继续播放同一剧集的新一集时，覆盖同剧记录并排到最前，不影响其他剧集/季
        XCTAssertEqual(PlaybackHistoryEntry.recording(ep3, in: [ep2, other, ep1]), [ep3, other])
    }

    func testEnglishTitleDetectionAvoidsFalsePositives() {
        XCTAssertTrue(CatalogTitle.isEnglishTitle("超级飞侠第一季英文版"))
        XCTAssertTrue(CatalogTitle.isEnglishTitle("超级飞侠 第七季（英语版）"))
        XCTAssertTrue(CatalogTitle.isEnglishTitle("海底小纵队第十一季英语"))
        XCTAssertTrue(CatalogTitle.isEnglishTitle("海底小纵队英语第十一季"))
        XCTAssertTrue(CatalogTitle.isEnglishTitle("小猪佩奇第一季 英文版"))
        XCTAssertTrue(CatalogTitle.isEnglishTitle("小马宝莉大电影（原声版）"))

        XCTAssertFalse(CatalogTitle.isEnglishTitle("英语老师"))
        XCTAssertFalse(CatalogTitle.isEnglishTitle("英文系主任"))
        XCTAssertFalse(CatalogTitle.isEnglishTitle("小猪佩奇学英语绘本故事"))
        XCTAssertFalse(CatalogTitle.isEnglishTitle("海底小纵队第十一季国语"))
        XCTAssertFalse(CatalogTitle.isEnglishTitle("汪汪队立大功第一季 中文配音"))
    }

    func testSearchPaginationExtractsSameHostNextPageOnly() throws {
        let searchURL = KekeCatalog.searchURL(keyword: "汪汪队立大功", token: "0fq+Msl/==")
        XCTAssertTrue(searchURL.absoluteString.contains("t=0fq%2BMsl"))
        XCTAssertFalse(searchURL.query?.contains("+") == true)

        let valid = KekeCatalog.parseSearchPage(try html("""
            <a class="search-result-item" href="/detail/202573.html">
              <div class="title">超级飞侠第一季英文版</div><div class="tags">2015 / 动漫</div>
            </a>
            <a class="page-item-next" href="/search?k=%E8%B6%85%E7%BA%A7%E9%A3%9E%E4%BE%A0&amp;page=2&amp;t=tok">下一页</a>
            """))
        XCTAssertEqual(valid.titles.map(\.name), ["超级飞侠第一季英文版"])
        XCTAssertEqual(valid.nextPage?.path, "/search")
        XCTAssertTrue(valid.nextPage?.query?.contains("page=2") == true)

        let crossHost = KekeCatalog.parseSearchPage(try html("""
            <a class="page-item-next" href="https://example.test/search?k=a&amp;page=2">下一页</a>
            """))
        XCTAssertNil(crossHost.nextPage)
    }

    func testMacCMSParsingFiltersEnglishAndPrefersHTTPSM3U8() {
        let json = """
        {
          "list": [
            {
              "vod_id": "701",
              "vod_name": "超级飞侠 第七季（英语版）",
              "vod_pic": "https://img.example.test/sw7.jpg",
              "vod_remarks": "第20集",
              "vod_content": "<p>乐迪与伙伴。<br>英文原声。</p>",
              "vod_year": "2020",
              "vod_area": "中国大陆",
              "vod_class": "动漫",
              "vod_play_from": "gsyun$$$gsm3u8",
              "vod_play_url": "第1集$https://example.test/web/1#第2集$http://insecure.test/2.m3u8$$$第01集$https://v.gsuus.com/play/ep1/index.m3u8#第02集$https://v.gsuus.com/play/ep2/index.m3u8"
            },
            {
              "vod_id": 702,
              "vod_name": "超级飞侠 第七季国语",
              "vod_play_from": "gsm3u8",
              "vod_play_url": "第01集$https://v.gsuus.com/play/cn/index.m3u8"
            },
            {
              "vod_id": 703,
              "vod_name": "英语老师",
              "vod_play_from": "gsm3u8",
              "vod_play_url": "正片$https://v.gsuus.com/play/teacher/index.m3u8"
            }
          ]
        }
        """
        let endpoint = EnglishSourceCatalog.macCMSEndpoints.first { $0.source == .guangsu }!
        let parsed = EnglishSourceCatalog.parseMacCMSResponse(Data(json.utf8), endpoint: endpoint, requireEnglishTitle: true)
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].title.id, 200_000_701)
        XCTAssertEqual(parsed[0].title.sources, [SourceRef(source: .guangsu, remoteID: "701")])
        XCTAssertEqual(parsed[0].detail.synopsis, "乐迪与伙伴。\n英文原声。")
        XCTAssertEqual(parsed[0].detail.lines.count, 1)
        XCTAssertEqual(parsed[0].detail.lines[0].name, "光速")
        XCTAssertEqual(parsed[0].detail.lines[0].episodes.map(\.name), ["第01集", "第02集"])
    }

    func testArchiveMetadataSkipsDerivedMP4SortsNumericallyAndBlocksRestricted() throws {
        let entryS1 = EnglishSourceCatalog.archiveEntries[0]
        let okJSON = """
        {
          "metadata": {},
          "files": [
            { "name": "S01E10 The Narwhal.mp4" },
            { "name": "S01E02 The Undersea Storm.ia.mp4" },
            { "name": "S01E02 The Undersea Storm.mp4" },
            { "name": "S01E01 The Whale Shark.mp4" },
            { "name": "S02E01 The Colossal Squid.mp4" }
          ]
        }
        """
        let detail = try EnglishSourceCatalog.parseArchiveMetadata(Data(okJSON.utf8), entry: entryS1)
        XCTAssertEqual(detail.lines.first?.episodes.map(\.name), [
            "E01 The Whale Shark",
            "E02 The Undersea Storm",
            "E10 The Narwhal"
        ])
        XCTAssertEqual(
            detail.lines.first?.episodes.first?.id.absoluteString,
            "https://archive.org/download/octonauts-2010-episodes/S01E01%20The%20Whale%20Shark.mp4"
        )

        let restrictedJSON = """
        {
          "metadata": { "access-restricted-item": "true" },
          "files": [{ "name": "S01E01 The Whale Shark.mp4" }]
        }
        """
        XCTAssertThrowsError(try EnglishSourceCatalog.parseArchiveMetadata(Data(restrictedJSON.utf8), entry: entryS1)) { error in
            XCTAssertEqual(error as? CatalogError, .unavailable)
        }
    }

    func testCrossSourceDeduplicationMergesLinesAndUpgradesArchivePoster() throws {
        let verticalPoster = URL(string: "https://vres.jzxjlj.com/vod1/octo1.jpg")!
        let kekeCN = CatalogTitle(id: 60208, name: "海底小纵队第一季", poster: verticalPoster, subtitle: "50集全", rating: nil)
        let kekeEN11 = CatalogTitle(id: 343099, name: "海底小纵队第十一季英语", poster: nil, subtitle: "26集", rating: nil)
        let moduEN11 = CatalogTitle(
            id: 100_083_764, name: "海底小纵队英语第十一季", poster: nil, subtitle: "26集 · 魔都", rating: nil,
            sources: [SourceRef(source: .modu, remoteID: "83764")]
        )
        let guangsuSW7 = CatalogTitle(
            id: 200_000_010, name: "超级飞侠 第七季（英语版）", poster: nil, subtitle: "20集 · 光速", rating: nil,
            sources: [SourceRef(source: .guangsu, remoteID: "10")]
        )
        let suboSW7 = CatalogTitle(
            id: 300_000_020, name: "超级飞侠 第七季（英语版）", poster: nil, subtitle: "20集 · 速播", rating: nil,
            sources: [SourceRef(source: .subo, remoteID: "20")]
        )
        let archiveS1 = EnglishSourceCatalog.archiveEntries[0].asCatalogTitle()

        let merged = KekeCatalog.mergeCatalogTitles(
            [kekeCN, kekeEN11],
            supplemental: [archiveS1, moduEN11, guangsuSW7, suboSW7],
            preferEnglish: true
        )
        // 英文优先排前面，且 S11 合并为 1 条、SW7 合并为 1 条，共 4 条。
        XCTAssertEqual(merged.count, 4)
        XCTAssertEqual(merged.last?.id, 60208)

        let merged11 = try XCTUnwrap(merged.first { $0.id == 343099 })
        XCTAssertEqual(merged11.resolvedSources, [
            SourceRef(source: .keke, remoteID: "343099"),
            SourceRef(source: .modu, remoteID: "83764")
        ])

        let mergedSW7 = try XCTUnwrap(merged.first { $0.id == 200_000_010 })
        XCTAssertEqual(mergedSW7.resolvedSources, [
            SourceRef(source: .guangsu, remoteID: "10"),
            SourceRef(source: .subo, remoteID: "20")
        ])

        let mergedArchiveS1 = try XCTUnwrap(merged.first { $0.id == archiveS1.id })
        XCTAssertEqual(mergedArchiveS1.poster, verticalPoster)

        // 旧缓存中独立入库的补充源条目，被主源同季英文条目覆盖后不得重复出现。
        var index = TitleSearchIndex()
        XCTAssertTrue(index.insert([moduEN11]))
        XCTAssertTrue(index.insert([merged11]))
        XCTAssertEqual(index.matches("海底小纵队").map(\.id), [343099])
    }

    func testLegacyCatalogTitleJSONDecodesWithoutSourcesAndEnglishQueriesWork() throws {
        let legacyJSON = #"{"id":343099,"name":"海底小纵队第十一季英语","subtitle":"26集"}"#
        let decoded = try JSONDecoder().decode(CatalogTitle.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.resolvedSources, [SourceRef(source: .keke, remoteID: "343099")])
        XCTAssertTrue(decoded.isEnglishEdition)

        let index = TitleSearchIndex()
        XCTAssertEqual(index.onlineQuery("Super Wings"), "超级飞侠")
        XCTAssertTrue(SearchShortcut.prefersEnglish("Super Wings"))
        XCTAssertEqual(index.onlineQuery("Octonauts"), "海底小纵队")
        XCTAssertTrue(SearchShortcut.prefersEnglish("Octonauts"))
        XCTAssertEqual(index.onlineQuery("超级飞侠 英文"), "超级飞侠")
        XCTAssertTrue(SearchShortcut.prefersEnglish("超级飞侠 英文"))
        XCTAssertEqual(index.onlineQuery("PAW Patrol"), "汪汪队立大功")
        XCTAssertEqual(index.onlineQuery("wwd"), "汪汪队立大功")
        XCTAssertEqual(index.onlineQuery("xlgcd"), "汪汪队之小砾与工程家族")
    }

    func testSearchResultSorterOrdersSeasonsMoviesSpecialsAndSpinOffs() {
        let scrambled: [CatalogTitle] = [
            CatalogTitle(id: 10, name: "汪汪队立大功 第十季", poster: nil, subtitle: "2023", rating: nil),
            CatalogTitle(id: 20, name: "汪汪队之小砾与工程家族 第二季", poster: nil, subtitle: "2024", rating: nil),
            CatalogTitle(id: 30, name: "汪汪队立大功大电影2：超能大冒险", poster: nil, subtitle: "2023", rating: nil),
            CatalogTitle(id: 2, name: "汪汪队立大功 第二季", poster: nil, subtitle: "2014", rating: nil),
            CatalogTitle(id: 40, name: "汪汪队立大功特别篇：威力狗", poster: nil, subtitle: "2018", rating: nil),
            CatalogTitle(id: 11, name: "汪汪队立大功 第11季", poster: nil, subtitle: "2024", rating: nil),
            CatalogTitle(id: 21, name: "汪汪队之小砾与工程家族 第一季", poster: nil, subtitle: "2023", rating: nil),
            CatalogTitle(id: 6, name: "汪汪队立大功 第六季 威力狗", poster: nil, subtitle: "2019", rating: nil),
            CatalogTitle(id: 31, name: "汪汪队立大功大电影", poster: nil, subtitle: "2021", rating: nil),
            CatalogTitle(id: 101, name: "汪汪队立大功 第二季 英文版", poster: nil, subtitle: "2014", rating: nil),
            CatalogTitle(id: 1, name: "汪汪队立大功 第一季", poster: nil, subtitle: "2013", rating: nil),
            CatalogTitle(id: 100, name: "汪汪队立大功 第一季 英文版", poster: nil, subtitle: "2013", rating: nil),
            CatalogTitle(id: 50, name: "汪汪队立大功之救援骑士", poster: nil, subtitle: "2021", rating: nil)
        ]

        let sortedCN = SearchResultSorter.sort(scrambled, query: "汪汪队立大功", preferEnglish: false)
        XCTAssertEqual(sortedCN.map(\.name), [
            "汪汪队立大功 第一季",
            "汪汪队立大功 第二季",
            "汪汪队立大功 第六季 威力狗",
            "汪汪队立大功 第十季",
            "汪汪队立大功 第11季",
            "汪汪队立大功 第一季 英文版",
            "汪汪队立大功 第二季 英文版",
            "汪汪队立大功大电影",
            "汪汪队立大功大电影2：超能大冒险",
            "汪汪队立大功特别篇：威力狗",
            "汪汪队之小砾与工程家族 第一季",
            "汪汪队之小砾与工程家族 第二季",
            "汪汪队立大功之救援骑士"
        ])

        // 明确搜英文时，英文版整组优先且内部同样按第1季→第2季顺序排好。
        let sortedEN = SearchResultSorter.sort(scrambled, query: "PAW Patrol", preferEnglish: true)
        XCTAssertEqual(Array(sortedEN.prefix(2)).map(\.name), [
            "汪汪队立大功 第一季 英文版",
            "汪汪队立大功 第二季 英文版"
        ])
        XCTAssertEqual(sortedEN[2].name, "汪汪队立大功 第一季")

        // 直接搜衍生剧本身（「小砾工程队」）时，衍生剧应升为主系列按第1季→第2季排在最前。
        let sortedSpinOffQuery = SearchResultSorter.sort(scrambled, query: "汪汪队之小砾与工程家族", preferEnglish: false)
        XCTAssertEqual(Array(sortedSpinOffQuery.prefix(2)).map(\.name), [
            "汪汪队之小砾与工程家族 第一季",
            "汪汪队之小砾与工程家族 第二季"
        ])
    }

    func testSearchResultSorterHandlesSubtitledSeasonsAndSequelNumbers() {
        let superWings: [CatalogTitle] = [
            CatalogTitle(id: 18, name: "超级飞侠18无限合体", poster: nil, subtitle: "", rating: nil),
            CatalogTitle(id: 12, name: "超级飞侠 第十二季：电能超级飞侠", poster: nil, subtitle: "", rating: nil),
            CatalogTitle(id: 2, name: "超级飞侠2", poster: nil, subtitle: "", rating: nil),
            CatalogTitle(id: 17, name: "超级飞侠17史前大救援", poster: nil, subtitle: "", rating: nil),
            CatalogTitle(id: 10, name: "超级飞侠10：超级宠物", poster: nil, subtitle: "", rating: nil),
            CatalogTitle(id: 20, name: "超级飞侠20之星核危机下", poster: nil, subtitle: "", rating: nil),
            CatalogTitle(id: 1, name: "超级飞侠 第一季", poster: nil, subtitle: "", rating: nil),
            CatalogTitle(id: 99, name: "超级飞侠大电影：乐迪加速", poster: nil, subtitle: "", rating: nil),
            CatalogTitle(id: 9, name: "超级飞侠 第九季", poster: nil, subtitle: "", rating: nil)
        ]
        let sorted = SearchResultSorter.sort(superWings, query: "超级飞侠", preferEnglish: false)
        XCTAssertEqual(sorted.map(\.name), [
            "超级飞侠 第一季",
            "超级飞侠2",
            "超级飞侠 第九季",
            "超级飞侠10：超级宠物",
            "超级飞侠 第十二季：电能超级飞侠",
            "超级飞侠17史前大救援",
            "超级飞侠18无限合体",
            "超级飞侠20之星核危机下",
            "超级飞侠大电影：乐迪加速"
        ])

        let octonauts: [CatalogTitle] = [
            CatalogTitle(id: 5, name: "海底小纵队：登陆冒险 第二季 英文版", poster: nil, subtitle: "", rating: nil),
            CatalogTitle(id: 11, name: "海底小纵队英语第十一季", poster: nil, subtitle: "", rating: nil),
            CatalogTitle(id: 4, name: "海底小纵队：登陆冒险 第一季 英文版", poster: nil, subtitle: "", rating: nil),
            CatalogTitle(id: 2, name: "海底小纵队 第二季 英文版", poster: nil, subtitle: "", rating: nil),
            CatalogTitle(id: 1, name: "海底小纵队 第一季 英文版", poster: nil, subtitle: "", rating: nil)
        ]
        let sortedOcto = SearchResultSorter.sort(octonauts, query: "海底小纵队", preferEnglish: true)
        XCTAssertEqual(sortedOcto.map(\.name), [
            "海底小纵队 第一季 英文版",
            "海底小纵队 第二季 英文版",
            "海底小纵队英语第十一季",
            "海底小纵队：登陆冒险 第一季 英文版",
            "海底小纵队：登陆冒险 第二季 英文版"
        ])
    }

    private func html(_ content: String) throws -> HTMLDocument {
        try HTMLDocument(data: Data("<html><body>\(content)</body></html>".utf8))
    }
}
