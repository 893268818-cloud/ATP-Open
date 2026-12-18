import http.client
import ssl
import tempfile
import unittest
from http.cookiejar import CookieJar
from pathlib import Path
from unittest.mock import MagicMock, patch
from urllib.error import URLError
from urllib.request import HTTPCookieProcessor, ProxyHandler, build_opener

import hls_adfilter
import keke_online
import search_sort
import tmdb_enricher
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

    def _ok_response(self, url: str, body: bytes = b"<html><input type='hidden' name='t' value='ok'></html>"):
        response = MagicMock()
        response.geturl.return_value = url
        response.read.return_value = body
        response.__enter__.return_value = response
        response.__exit__.return_value = False
        return response

    def test_public_page_retries_transient_ssl_eof_and_incomplete_read(self):
        url = f"{keke_online.BASE_URL}channel/1.html"
        for error in (
            URLError(ssl.SSLEOFError(8, "EOF occurred in violation of protocol")),
            http.client.IncompleteRead(b"partial"),
        ):
            with self.subTest(error=type(error).__name__):
                opener = MagicMock()
                opener.open.side_effect = [error, self._ok_response(url)]
                with patch("keke_online.time.sleep"):
                    page = keke_online.public_page(url, opener)
                self.assertEqual(page.search_token, "ok")
                self.assertEqual(opener.open.call_count, 2)

    def test_public_page_does_not_retry_cert_verification_error(self):
        url = f"{keke_online.BASE_URL}channel/1.html"
        opener = MagicMock()
        opener.open.side_effect = URLError(ssl.SSLCertVerificationError(1, "verify failed"))
        with patch("keke_online.time.sleep"):
            with self.assertRaises(keke_online.OnlineCatalogError):
                keke_online.public_page(url, opener)
        self.assertEqual(opener.open.call_count, 1)

    def test_public_page_falls_back_to_direct_when_proxy_refuses_connection(self):
        url = f"{keke_online.BASE_URL}channel/1.html"
        jar = CookieJar()
        proxied = build_opener(ProxyHandler({"https": "http://127.0.0.1:2023"}), HTTPCookieProcessor(jar))
        direct = MagicMock()
        direct.open.return_value = self._ok_response(url)

        with patch.object(proxied, "open", side_effect=URLError(ConnectionRefusedError("refused"))) as proxied_open, \
             patch("keke_online._direct_opener", return_value=direct) as make_direct, \
             patch("keke_online.time.sleep"):
            page = keke_online.public_page(url, proxied)

        self.assertEqual(page.search_token, "ok")
        self.assertEqual(proxied_open.call_count, 1)
        make_direct.assert_called_once_with(proxied)
        self.assertEqual(direct.open.call_count, 1)

    def test_public_page_falls_back_to_direct_after_repeated_proxy_timeouts(self):
        url = f"{keke_online.BASE_URL}channel/1.html"
        jar = CookieJar()
        proxied = build_opener(ProxyHandler({"https": "http://127.0.0.1:2023"}), HTTPCookieProcessor(jar))
        direct = keke_online._direct_opener(proxied)
        self.assertFalse(keke_online._https_proxy_configured(direct))
        cookie_handlers = [h for h in direct.handlers if isinstance(h, HTTPCookieProcessor)]
        self.assertEqual(len(cookie_handlers), 1)
        self.assertIs(cookie_handlers[0].cookiejar, jar)

        direct_mock = MagicMock()
        direct_mock.open.return_value = self._ok_response(url)
        with patch.object(proxied, "open", side_effect=TimeoutError("timed out")) as proxied_open, \
             patch("keke_online._direct_opener", return_value=direct_mock), \
             patch("keke_online.time.sleep"):
            page = keke_online.public_page(url, proxied)

        self.assertEqual(page.search_token, "ok")
        self.assertEqual(proxied_open.call_count, 2)
        self.assertEqual(direct_mock.open.call_count, 1)

    def test_search_result_sorter_matches_tv_rules(self):
        titles = [
            keke_online.OnlineTitle("1", "庆余年之少年风流", category="短剧"),
            keke_online.OnlineTitle("2", "庆余年第二季", category="剧集"),
            keke_online.OnlineTitle("3", "庆余年 特别篇", category="剧集"),
            keke_online.OnlineTitle("4", "庆余年大电影", category="电影"),
            keke_online.OnlineTitle("5", "庆余年 第一季 英文版", category="剧集"),
            keke_online.OnlineTitle("6", "庆余年", category="剧集"),
            keke_online.OnlineTitle("7", "庆余年第一季", category="剧集"),
            keke_online.OnlineTitle("8", "庆余年之少年风流 第二季", category="短剧"),
            keke_online.OnlineTitle("9", "别的剧", cast="庆余年演员"),
        ]
        ordered = search_sort.sort_online_results(titles, "庆余年")
        self.assertEqual([t.name for t in ordered], [
            "庆余年",
            "庆余年第一季",
            "庆余年第二季",
            "庆余年 第一季 英文版",
            "庆余年大电影",
            "庆余年 特别篇",
            "庆余年之少年风流",
            "庆余年之少年风流 第二季",
            "别的剧",
        ])

        english_first = search_sort.sort_online_results(titles, "庆余年 英文")
        self.assertEqual(english_first[0].name, "庆余年 第一季 英文版")

        # 排除「21世纪」误判为季号，且特辑归入特别篇层级
        mixed = [
            keke_online.OnlineTitle("a", "模范出租车3"),
            keke_online.OnlineTitle("b", "模范出租车2终映特辑"),
            keke_online.OnlineTitle("c", "模范出租车2"),
            keke_online.OnlineTitle("d", "模范出租车"),
        ]
        self.assertEqual(
            [t.name for t in search_sort.sort_online_results(mixed, "模范出租车")],
            ["模范出租车", "模范出租车2", "模范出租车3", "模范出租车2终映特辑"],
        )
        self.assertIsNone(search_sort.extract_installment_number("蜘蛛侠21世纪的神话"))

    def test_tmdb_title_and_episode_parsing(self):
        self.assertEqual(tmdb_enricher.parse_online_title("庆余年 第二季 (国语版)", ("2024",)), ("庆余年", 2, 2024))
        self.assertEqual(tmdb_enricher.parse_online_title("蜘蛛侠 S03 英文版"), ("蜘蛛侠", 3, None))
        self.assertEqual(tmdb_enricher.extract_episode_number("第01集"), 1)
        self.assertEqual(tmdb_enricher.extract_episode_number("EP12"), 12)
        self.assertIsNone(tmdb_enricher.extract_episode_number("第20261125期"))

    def test_hls_adfilter_strips_fps_anomaly_and_preserves_normal_blocks(self):
        lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:11"]
        # 构造 40 个伪造 DISCONTINUITY 的 24fps 正片短块，穿插 2 组重复的普通 2 片短块验证零误杀
        for idx in range(40):
            if idx == 18:
                # 模拟 25fps 中插广告（被伪造 DISCONTINUITY 拆成相邻 2 块）
                lines.append("#EXT-X-DISCONTINUITY")
                for n, d in enumerate((6.88, 3.44)):
                    lines.extend([f"#EXTINF:{d:.6f},", f"ad_a_{n}.ts"])
                lines.append("#EXT-X-DISCONTINUITY")
                for n, d in enumerate((2.76, 5.76, 0.92)):
                    lines.extend([f"#EXTINF:{d:.6f},", f"ad_b_{n}.ts"])
                continue
            lines.append("#EXT-X-DISCONTINUITY")
            pair = (4.375, 10.416667) if idx in {3, 12} else (5.25, 10.416667)
            for n, d in enumerate(pair):
                lines.extend([f"#EXTINF:{d:.6f},", f"main_{idx}_{n}.ts"])
        lines.append("#EXT-X-ENDLIST")

        res = hls_adfilter.filter_m3u8("\n".join(lines), "https://cdn.example/show/index.m3u8")
        self.assertEqual(res.removed_blocks, 1)
        self.assertEqual(res.removed_segments, 5)
        self.assertAlmostEqual(res.removed_seconds, 19.76, places=1)
        self.assertNotIn("ad_a_0.ts", res.playlist)
        self.assertNotIn("ad_b_0.ts", res.playlist)
        self.assertIn("https://cdn.example/show/main_3_0.ts", res.playlist)
        self.assertIn("https://cdn.example/show/main_12_0.ts", res.playlist)

    def test_hls_adfilter_strips_sparse_sandwich_and_postroll_and_preserves_keys(self):
        lines = [
            "#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:10",
            '#EXT-X-KEY:METHOD=AES-128,URI="main.key"',
        ]
        # 25fps 正片块 1（160s）
        for i in range(40):
            lines.extend(["#EXTINF:4.000000,", f"p1_{i}.ts"])
        # 30fps 中插广告（17.57s）
        lines.append("#EXT-X-DISCONTINUITY")
        lines.append("#EXT-X-KEY:METHOD=NONE")
        for i, d in enumerate((5.0, 5.0, 5.0, 2.566667)):
            lines.extend([f"#EXTINF:{d:.6f},", f"ad1_{i}.ts"])
        # 25fps 正片块 2（160s），恢复主密钥
        lines.append("#EXT-X-DISCONTINUITY")
        lines.append('#EXT-X-KEY:METHOD=AES-128,URI="main.key"')
        for i in range(40):
            lines.extend(["#EXTINF:4.000000,", f"p2_{i}.ts"])
        # 30fps 片尾重复广告（17.57s）
        lines.append("#EXT-X-DISCONTINUITY")
        lines.append("#EXT-X-KEY:METHOD=NONE")
        for i, d in enumerate((5.0, 5.0, 5.0, 2.566667)):
            lines.extend([f"#EXTINF:{d:.6f},", f"ad2_{i}.ts"])
        lines.append("#EXT-X-ENDLIST")

        res = hls_adfilter.filter_m3u8("\n".join(lines), "https://cdn.example/vod/mixed.m3u8")
        self.assertEqual(res.removed_blocks, 2)
        self.assertEqual(res.removed_segments, 8)
        self.assertNotIn("ad1_0.ts", res.playlist)
        self.assertNotIn("ad2_0.ts", res.playlist)
        self.assertIn('URI="https://cdn.example/vod/main.key"', res.playlist)
        self.assertIn("https://cdn.example/vod/p2_0.ts", res.playlist)

    def test_hls_adfilter_master_playlist_selection_and_audio_rendition_guard(self):
        master = (
            "#EXTM3U\n"
            "#EXT-X-STREAM-INF:BANDWIDTH=1200000\n720/index.m3u8\n"
            "#EXT-X-STREAM-INF:BANDWIDTH=3500000\n1080/index.m3u8\n"
        )
        self.assertEqual(
            hls_adfilter.parse_master_variant(master, "https://cdn.example/v/master.m3u8"),
            "https://cdn.example/v/1080/index.m3u8",
        )
        multi_audio = (
            "#EXTM3U\n"
            '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="ZH",URI="audio.m3u8"\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=3500000,AUDIO="aud"\n1080/index.m3u8\n'
        )
        self.assertIsNone(hls_adfilter.parse_master_variant(multi_audio, "https://cdn.example/v/master.m3u8"))

    def test_stream_prober_master_variants_resolution_priority_and_url_sanitize(self):
        import stream_prober

        master = (
            "#EXTM3U\n"
            "#EXT-X-STREAM-INF:BANDWIDTH=6000000,RESOLUTION=1280x720\n720p/index.m3u8\n"
            "#EXT-X-STREAM-INF:BANDWIDTH=3500000,RESOLUTION=1920x1080\n1080p/第1集.m3u8\n"
            "#EXT-X-STREAM-INF:BANDWIDTH=8000000,RESOLUTION=3840x2160\n4k/index.m3u8\n"
        )
        variants, has_audio = stream_prober.parse_master_variants(master, "https://cdn.example/v/master.m3u8")
        self.assertFalse(has_audio)
        self.assertEqual([v.label for v in variants], ["4K", "1080P", "720P"])
        self.assertEqual(variants[0].url, "https://cdn.example/v/4k/index.m3u8")
        # 非 ASCII 中文路径应被安全转义，避免 urllib 报 ascii 编码错误
        self.assertIn("%E7%AC%AC1%E9%9B%86.m3u8", variants[1].url)
        # 2.39:1 / 2.0:1 宽银幕 1920x958 仍应归类为 1080P
        self.assertEqual(stream_prober.quality_tier_for(1920, 958), (2, "1080P"))
        self.assertEqual(stream_prober.quality_tier_for(1280, 720), (1, "720P"))
        self.assertEqual(stream_prober.quality_tier_for(1080, 606), (0, "606P"))

    def test_stream_prober_score_prefers_highest_smooth_quality_and_strips_payload(self):
        import stream_prober

        def make(tier, label, w, h, ttfb, speed, *, playable=True, text="#EXTM3U\n"):
            return stream_prober.StreamProbeResult(
                source_url="https://cdn.example/a.m3u8", play_url="https://cdn.example/a.m3u8",
                media_url="https://cdn.example/a.m3u8", media_text=text, variants=(),
                width=w, height=h, codec="h264", quality_tier=tier, quality_label=label,
                ttfb_ms=ttfb, speed_kbps=speed, playlist_ms=300.0, total_ms=800.0, playable=playable,
            )

        fast_1080 = make(2, "1080P", 1920, 1080, ttfb=420.0, speed=180.0)
        slow_1080 = make(2, "1080P", 1920, 1080, ttfb=1600.0, speed=50.0)
        crawl_1080 = make(2, "1080P", 1920, 1080, ttfb=3100.0, speed=15.0)
        fast_720 = make(1, "720P", 1280, 720, ttfb=250.0, speed=320.0)
        fast_4k = make(4, "4K", 3840, 2160, ttfb=500.0, speed=300.0)

        # 流畅条件下：4K > 快 1080P > 慢 1080P > 快 720P > 卡顿 1080P
        self.assertGreater(stream_prober.score_probe(fast_4k), stream_prober.score_probe(fast_1080))
        self.assertGreater(stream_prober.score_probe(fast_1080), stream_prober.score_probe(slow_1080))
        self.assertGreater(stream_prober.score_probe(slow_1080), stream_prober.score_probe(fast_720))
        self.assertGreater(stream_prober.score_probe(fast_720), stream_prober.score_probe(crawl_1080))
        # without_payload 剥离大体积清单文本，保留轻量遥测
        light = fast_1080.without_payload()
        self.assertIsNone(light.media_text)
        self.assertEqual(light.quality_label, "1080P")
        self.assertEqual(light.ttfb_ms, 420.0)

    def test_marquee_shield_detects_letterbox_marquee_and_rejects_clean_frames(self):
        import marquee_shield as ms

        w, h = 320, 180

        def make_frame(bar_rows: int, *, picture_rgb=(45, 65, 80), marquee=False) -> bytes:
            buf = bytearray(w * h * 3)
            for y in range(bar_rows, h - bar_rows):
                row_off = y * w * 3
                for x in range(w):
                    buf[row_off + x * 3 : row_off + x * 3 + 3] = bytes(picture_rgb)
            if marquee and bar_rows >= 8:
                # 模拟顶部黑边内的白红高对比度跑马灯文字，保留上下各至少 2 行纯黑边
                for y in range(2, bar_rows - 2):
                    row_off = y * w * 3
                    for x in range(24, w - 24):
                        if (x // 4) % 2 == 0:
                            color = (230, 35, 35) if 100 <= x <= 160 else (245, 245, 245)
                            buf[row_off + x * 3 : row_off + x * 3 + 3] = bytes(color)
            return bytes(buf)

        # 1. 2:1 宽屏剧集（约 6% 黑边）带顶部跑马灯 -> 检出且高度准确
        det = ms.detect_top_marquee_rgb(make_frame(11, marquee=True), w, h)
        self.assertTrue(det.detected)
        self.assertTrue(det.has_bottom_bar)
        self.assertAlmostEqual(det.top_pct, 11 / h, delta=0.015)

        # 2. 2.39:1 电影（约 12.8% 黑边）带顶部跑马灯 -> 检出且对称裁切有效
        det_cin = ms.detect_top_marquee_rgb(make_frame(23, marquee=True), w, h)
        self.assertTrue(det_cin.detected)
        kind, top_p, bot_p = ms.compute_shield_action("auto_crop", det_cin)
        self.assertEqual(kind, "crop")
        self.assertAlmostEqual(top_p, bot_p, delta=0.005)
        self.assertTrue(ms.build_video_crop(top_p, bot_p).startswith("100%x"))

        # 3. 干净 2:1 黑边无跑马灯 -> 不误报
        clean_lb = ms.detect_top_marquee_rgb(make_frame(11, marquee=False), w, h)
        self.assertFalse(clean_lb.detected)

        # 4. 干净 16:9 亮画面无黑边 -> 不误报
        clean_full = ms.detect_top_marquee_rgb(make_frame(0, picture_rgb=(175, 200, 230)), w, h)
        self.assertFalse(clean_full.detected)

        # 5. 纯黑片头场景 -> 标记过暗，不误报
        dark_scene = ms.detect_top_marquee_rgb(make_frame(11, picture_rgb=(0, 0, 0), marquee=True), w, h)
        self.assertFalse(dark_scene.detected)
        self.assertTrue(dark_scene.scene_too_dark)

        # 6. GPU osd-overlay 坐标按 osd-dimensions 精确贴合视频顶部
        overlay = ms.build_top_mask_overlay({"w": 1280, "h": 800, "ml": 0, "mr": 0, "mt": 40, "mb": 40}, 0.06)
        self.assertIsNotNone(overlay)
        self.assertEqual(overlay["name"], "osd-overlay")
        self.assertEqual(overlay["id"], ms.MARQUEE_OVERLAY_ID)
        self.assertIn("m 0 39 l 1280 39 l 1280 84 l 0 84", overlay["data"])

    def test_tmdb_disk_cache_persists_and_keke_cached_coalesces_concurrent_calls(self):
        import concurrent.futures
        import tempfile
        import threading
        import time
        import tmdb_enricher

        # 1. keke_online._cached 并发去重（预取 + 点击合并为一次请求）
        calls = 0
        barrier = threading.Barrier(2)

        def slow_fetch():
            nonlocal calls
            calls += 1
            time.sleep(0.05)
            return ("ok", calls)

        key = ("unit-coalesce-test", time.monotonic_ns())

        def runner():
            barrier.wait(timeout=2)
            return keke_online._cached(key, slow_fetch, ttl=30)

        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            f1 = pool.submit(runner)
            f2 = pool.submit(runner)
            self.assertEqual(f1.result(), ("ok", 1))
            self.assertEqual(f2.result(), ("ok", 1))
        self.assertEqual(calls, 1)

        # 2. TMDB 磁盘持久化缓存命中（重启清内存后仍可零网络返回）
        with tempfile.TemporaryDirectory() as tmp:
            data_dir = Path(tmp)
            (data_dir / "settings.json").write_text('{"tmdb_api_key": "test-key"}', encoding="utf-8")
            fake_payload = {"available": True, "media_type": "tv", "backdrop": "https://image.tmdb.org/t/p/w1280/a.jpg", "logo": "", "episodes": {}}
            with patch.object(tmdb_enricher, "_fetch_tv", return_value=fake_payload) as mock_fetch:
                first = tmdb_enricher.enrich_online_title("998877", "缓存测试剧", episode_count=8, data_dir=data_dir)
                self.assertEqual(first["backdrop"], fake_payload["backdrop"])
                self.assertEqual(mock_fetch.call_count, 1)
                self.assertTrue((data_dir / "tmdb-cache.json").is_file())

                # 模拟重启：清空内存缓存与已加载记录
                with tmdb_enricher._cache_lock:
                    tmdb_enricher._cache.clear()
                    tmdb_enricher._disk_loaded_paths.discard(str(data_dir / "tmdb-cache.json"))

                second = tmdb_enricher.enrich_online_title("998877", "缓存测试剧", episode_count=8, data_dir=data_dir)
                self.assertEqual(second["backdrop"], fake_payload["backdrop"])
                self.assertEqual(mock_fetch.call_count, 1)


