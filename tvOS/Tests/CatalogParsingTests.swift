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

    private func html(_ content: String) throws -> HTMLDocument {
        try HTMLDocument(data: Data("<html><body>\(content)</body></html>".utf8))
    }
}
