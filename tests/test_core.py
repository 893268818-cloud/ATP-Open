import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import keke_online
from media_catalog import MediaCatalog, MediaItem
from resume_store import ResumeStore


class StorageTests(unittest.TestCase):
    def setUp(self):
        data = Path(__file__).resolve().parents[1] / "data"
        data.mkdir(exist_ok=True)
        scratch = tempfile.TemporaryDirectory(dir=data)
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.database = self.root / "test.sqlite3"

    def test_resume_falls_back_to_old_key_but_keeps_explicit_zero(self):
        store = ResumeStore(self.database)
        store.save("old-address", 83.5)

        self.assertEqual(store.position("episode-key", ("old-address",)), 83.5)
        store.save("episode-key", 0)
        store.save("episode-key", float("nan"))

        reopened = ResumeStore(self.database)
        self.assertEqual(reopened.position("episode-key", ("old-address",)), 0)

    def test_catalog_imports_and_sorts_episodes_by_number(self):
        catalog = MediaCatalog(self.database)
        clip = self.root / "云海 第10集.mp4"
        clip.touch()
        catalog.add_folder(str(self.root))

        playlist = self.root / "示例片库.m3u"
        playlist.write_text(
            '#EXTM3U\n#EXTINF:-1 group-title="甲,乙",云海 第2集\n'
            'https://example.invalid/episode2.m3u8\n',
            encoding="utf-8-sig",
        )
        catalog.add_playlist(str(playlist))

        result = MediaCatalog(self.database).search("云海")
        self.assertEqual([item.episode for item in result.items], ["第2集", "第10集"])
        self.assertEqual(result.items[1].address, str(clip))
        self.assertEqual(result.unavailable_sources, 0)


class ProviderTests(unittest.TestCase):
    def test_episode_panels_do_not_merge_and_outlying_line_is_excluded(self):
        page = keke_online.PublicPage()
        labels = "".join(f'<a class="source-item"><span class="source-item-label">{label}</span></a>'
                         for label in ("4K", "蓝光1", "蓝光1-1"))

        def panel(route, start, count):
            episodes = "".join(f'<a class="episode-item" href="/play/9272-{route}-{start + i}.html">第{i}集</a>'
                               for i in range(1, count + 1))
            return f'<div class="episode-list">{episodes}</div>'

        page.feed('<div class="detail-info-row"><div>备注:</div><div>全12集</div></div>' + labels
                  + panel(35, 10, 12) + panel(27, 100, 81) + panel(27, 300, 12))
        show = MediaItem("测试剧", "", f"{keke_online.BASE_URL}detail/9272.html", "", "online-title")
        with patch.object(keke_online, "public_page", return_value=page):
            details = keke_online.online_details(show)

        self.assertEqual([(line.name, len(line.episodes)) for line in details.lines], [("4K", 12), ("蓝光1-1", 12)])
        self.assertEqual(details.episodes[-1].episode, "第12集")
        self.assertEqual(details.lines[1].episodes[0].address, f"{keke_online.BASE_URL}play/9272-27-301.html")
        self.assertNotIn(f"{keke_online.BASE_URL}play/9272-27-101.html", details.episodes[0].previous_addresses)

    def test_online_fuzzy_search_recalls_title_using_shorter_keywords(self):
        home = keke_online.PublicPage()
        home.feed('<input type="hidden" name="t" value="fixture">')
        target = keke_online.OnlineTitle("1", "JOJO的奇妙冒险飙马野郎", category="动漫")
        distraction = keke_online.OnlineTitle("2", "飙速宅男", category="动漫")

        def page(query, *_):
            return [distraction, target] if query == "彪狼" else [distraction]

        with patch.object(keke_online, "public_page", return_value=home), \
             patch.object(keke_online, "_search_page", side_effect=page) as lookup, \
             patch.object(keke_online, "_cached_titles", return_value=()):
            results = keke_online._search(("彪和狼",))

        self.assertEqual([call.args[0] for call in lookup.call_args_list], ["彪和狼", "彪狼"])
        self.assertEqual([(item.name, item.matched) for item in results], [(target.name, "fuzzy")])

    def test_online_keyword_search_mixes_title_actor_and_genre(self):
        home = keke_online.PublicPage()
        home.feed('<input type="hidden" name="t" value="fixture">')
        title_match = keke_online.OnlineTitle("1", "云海风云", tags=("古装",))
        cast_match = keke_online.OnlineTitle("2", "江湖传", tags=("古装",), cast="云海、张奇")
        unrelated = keke_online.OnlineTitle("3", "云海纪实", tags=("纪录片",))

        def page(query, *_):
            return [unrelated, cast_match] if query == "云海 古装" else [cast_match, title_match, unrelated]

        with patch.object(keke_online, "public_page", return_value=home), \
             patch.object(keke_online, "_search_page", side_effect=page), \
             patch.object(keke_online, "_cached_titles", return_value=()):
            results = keke_online._search(("云海", "古装"))

        self.assertEqual([item.id for item in results], ["1", "2"])

    def test_online_exact_title_keeps_other_keyword_candidates(self):
        home = keke_online.PublicPage()
        home.feed('<input type="hidden" name="t" value="fixture">')
        exact = keke_online.OnlineTitle("1", "云海")
        continuation = keke_online.OnlineTitle("2", "云海续篇")
        with patch.object(keke_online, "public_page", return_value=home), \
             patch.object(keke_online, "_search_page", return_value=[continuation, exact]), \
             patch.object(keke_online, "_cached_titles", return_value=()):
            results = keke_online._search(("云海",))

        self.assertEqual(results, (exact, continuation))

    def test_short_recommendations_skip_listings_without_an_update_status(self):
        page = keke_online.PublicPage()
        page.feed(
            '<div class="section-header-title">最新上线</div>'
            '<a href="/detail/123.html" class="v-item"><div class="v-item-title">未发布剧集</div></a>'
            '<div class="section-header-title">排行榜</div>'
            '<a href="/detail/124.html" class="v-item"><div class="v-item-title">全剧</div>'
            '<div class="v-item-bottom">已完结</div></a>'
            '<div class="section-header-title">最近更新</div>'
            '<a href="/detail/125.html" class="v-item"><div class="v-item-title">有更新的剧</div>'
            '<div class="v-item-bottom">更新第10集</div></a>'
        )
        with patch.object(keke_online, "public_page", return_value=page):
            shelves = keke_online._recommendations("shorts")

        self.assertEqual([shelf.title for shelf in shelves], ["排行榜", "最近更新"])
        self.assertEqual([item.id for shelf in shelves for item in shelf.items], ["124", "125"])

    def test_recommendations_keep_visible_titles_in_their_categories(self):
        page = keke_online.PublicPage()
        page.feed(
            '<div class="section-header-title">近期热门电影</div>'
            '<a href="/detail/123.html" class="v-item"><img data-original="/vod1/film.webp">'
            '<div class="v-item-title" style="display: none">站点名</div>'
            '<div class="v-item-title">云海</div><div class="v-item-bottom">正片</div></a>'
            '<div class="section-header-title">热播动漫</div>'
            '<a href="/detail/234.html" class="v-item"><div class="v-item-title">星光</div></a>'
            '<div class="section-header-title">专题列表</div>'
            '<a href="/detail/345.html" class="v-item"><div class="v-item-title">专题</div></a>'
        )
        with patch.object(keke_online, "public_page", return_value=page):
            shelves = keke_online._recommendations("home")

        self.assertEqual([shelf.category for shelf in shelves], ["movies", "anime"])
        self.assertEqual(shelves[0].items[0].name, "云海")
        self.assertEqual(shelves[0].items[0].status, "正片")
        self.assertEqual(shelves[0].items[0].poster, f"{keke_online.POSTER_BASE}vod1/film.webp")
        self.assertEqual(shelves[1].items[0].name, "星光")

    def test_online_title_details_keep_metadata_without_playable_episodes(self):
        page = keke_online.PublicPage()
        page.feed(
            '<div class="detail-pic"><img data-original="/vod1/poster.webp" alt="云海"></div>'
            '<div class="detail-desc"><p>这是剧情简介。&lt;BR /&gt;第一段<br>第二段 A &amp; B</p></div>'
            '<a class="detail-tags-item">2026</a><a class="detail-tags-item">悬疑</a>'
            '<div class="detail-info-row"><div>导演:</div><div><a>张导</a></div></div>'
        )
        show = MediaItem("云海", "", f"{keke_online.BASE_URL}detail/9271.html", "", "online-title")
        with patch.object(keke_online, "public_page", return_value=page):
            info = keke_online.online_details(show)
            with self.assertRaises(keke_online.OnlineCatalogError):
                keke_online.episodes_for(show)

        self.assertEqual(info.title.name, "云海")
        self.assertEqual(info.title.overview, "这是剧情简介。 第一段 第二段 A & B")
        self.assertEqual(info.title.poster, f"{keke_online.POSTER_BASE}vod1/poster.webp")
        self.assertEqual(info.title.tags, ("2026", "悬疑"))
        self.assertEqual(info.title.director, "张导")
        self.assertEqual(info.episodes, ())

    def test_episodes_keep_identity_across_provider_routes(self):
        page = keke_online.PublicPage()
        page.feed(
            '<a class="episode-item" href="/play/891-1-1.html">第01集</a>'
            '<a class="episode-item" href="/play/891-2-1.html">第01集</a>'
            '<a class="episode-item" href="/play/891-2-2.html">第02集</a>'
        )
        base = keke_online.BASE_URL
        show = MediaItem("测试剧", "", f"{base}detail/891.html", "", "online-title")

        with patch.object(keke_online, "public_page", return_value=page):
            episodes = keke_online.episodes_for(show)

        self.assertEqual([item.progress_key for item in episodes],
                         ["online:891:episode:1", "online:891:episode:2"])
        self.assertEqual(episodes[0].address, f"{base}play/891-2-1.html")
        self.assertEqual(episodes[0].previous_addresses,
                         (f"{base}play/891-2-1.html", f"{base}play/891-1-1.html"))

    def test_exposed_media_requires_https(self):
        self.assertEqual(
            keke_online.exposed_media('const playSource = { src: "https://example.invalid/a.m3u8" }'),
            "https://example.invalid/a.m3u8",
        )
        with self.assertRaises(keke_online.OnlineCatalogError):
            keke_online.exposed_media('const playSource = { src: "file:///private.txt" }')
