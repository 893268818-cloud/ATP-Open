"""片库后端测试：索引、搜索排序、播放接口与安全边界。不访问网络。"""
import os
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

TEMP = tempfile.TemporaryDirectory()
os.environ["HLS_DATA_DIR"] = str(Path(TEMP.name) / "data")

from fastapi.testclient import TestClient  # noqa: E402

from keke_online import BASE_URL, OnlineCatalogError, OnlineDetails, OnlineLine, OnlineTitle, PublicPage, RecommendationShelf  # noqa: E402
from media_catalog import MediaItem  # noqa: E402
from resume_store import OnlineResume, ResumeStore  # noqa: E402
from server.main import app  # noqa: E402
from server.providers import episode_numbers, split_year  # noqa: E402
from server.search import split_episode_hint  # noqa: E402

NFO = """<?xml version="1.0" encoding="UTF-8"?>
<tvshow><title>谷雨</title><originaltitle>Grain Rain</originaltitle><year>2024</year>
<plot>一部关于节气的剧。</plot><genre>剧情</genre><genre>家庭</genre><rating>8.4</rating></tvshow>"""


def make_library(root: Path):
    show = root / "谷雨"
    (show / "Season 1").mkdir(parents=True)
    (show / "tvshow.nfo").write_text(NFO, encoding="utf-8")
    (show / "poster.jpg").write_bytes(b"\xff\xd8poster")
    for n in (1, 2, 10):
        (show / "Season 1" / f"谷雨 S01E{n:02d}.mp4").write_bytes(bytes(range(256)) * 8)
    movie = root / "两京十五日 (2023)"
    movie.mkdir()
    (movie / "两京十五日.1080p.mkv").write_bytes(b"x" * 100)
    (root / "notes.txt").write_text("ignored")


class ServerTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.library = Path(TEMP.name) / "videos"
        make_library(cls.library)
        cls.client = TestClient(app)
        cls.client.__enter__()
        r = cls.client.post("/api/sources", json={"path": str(cls.library)})
        assert r.status_code == 201, r.text
        cls.wait_idle()

    @classmethod
    def tearDownClass(cls):
        cls.client.__exit__(None, None, None)

    @classmethod
    def wait_idle(cls):
        for _ in range(100):
            sources = cls.client.get("/api/sources").json()
            if all(s["status"] in {"ready", "error"} for s in sources):
                return
            time.sleep(0.05)
        raise AssertionError("scan did not finish")

    def suggest(self, q):
        return self.client.get("/api/search/suggest", params={"q": q}).json()["items"]

    def title_id(self, name):
        return next(i["id"] for i in self.suggest(name) if i["name"] == name)

    # ---------- 解析 ----------

    def test_label_parsing(self):
        self.assertEqual(episode_numbers("S02E05"), (2, 5))
        self.assertEqual(episode_numbers("第十二集"), (None, 12))
        self.assertEqual(episode_numbers("Season 2 · 第3集"), (2, 3))
        self.assertEqual(split_year("两京十五日 (2023)"), ("两京十五日", 2023))
        self.assertEqual(split_episode_hint("谷雨 第3集"), ("谷雨", 3))
        self.assertEqual(split_episode_hint("guyu ep10"), ("guyu", 10))
        self.assertEqual(split_episode_hint("第3集"), ("第3集", None))

    def test_folder_metadata_and_episode_order(self):
        detail = self.client.get(f"/api/titles/{self.title_id('谷雨')}").json()
        self.assertEqual(detail["kind"], "series")
        self.assertEqual(detail["original_name"], "Grain Rain")
        self.assertEqual(detail["year"], 2024)
        self.assertEqual(detail["rating"], 8.4)
        self.assertEqual(detail["genres"], ["剧情", "家庭"])
        self.assertEqual([e["number"] for e in detail["episodes"]], [1, 2, 10])
        self.assertTrue(all(e["kind"] == "local" and "address" not in e for e in detail["episodes"]))
        poster = self.client.get(detail["poster"])
        self.assertEqual(poster.content, b"\xff\xd8poster")

    def test_movie_uses_folder_name_and_year(self):
        movie = self.client.get(f"/api/titles/{self.title_id('两京十五日')}").json()
        self.assertEqual((movie["kind"], movie["year"]), ("movie", 2023))

    # ---------- 搜索 ----------

    def test_search_variants(self):
        for query in ["谷雨", "谷", "guyu", "gy", "Grain", "家庭", "谷语"]:
            with self.subTest(query=query):
                self.assertEqual(self.suggest(query)[0]["name"], "谷雨")
        self.assertEqual(self.suggest("ljsw")[0]["name"], "两京十五日")
        self.assertEqual(self.suggest("谷语")[0]["matched"], "homophone")
        self.assertEqual(self.suggest("谷")[0]["highlight"], [[0, 1]])

    def test_local_fuzzy_suggestions_allow_misspellings_and_omissions(self):
        match = self.suggest("量京五日")[0]
        self.assertEqual(match["name"], "两京十五日")
        self.assertEqual(match["matched"], "fuzzy")

    def test_episode_jump(self):
        top = self.suggest("谷雨 第10集")[0]
        self.assertEqual(top["jump"]["label"], "S01E10")

    def test_multi_term_is_and(self):
        self.assertEqual(self.suggest("谷雨 两京"), [])

    def test_facets_filters_and_did_you_mean(self):
        data = self.client.get("/api/search", params={"q": "", "kind": "movie"}).json()
        self.assertTrue(all(i["kind"] == "movie" for i in data["items"]))
        self.assertIn("series", data["facets"]["kind"])
        miss = self.client.get("/api/search", params={"q": "两京十五"}).json()
        self.assertEqual(miss["items"][0]["name"], "两京十五日")
        typo = self.client.get("/api/search", params={"q": "Grain Rian"}).json()
        self.assertEqual(typo["total"], 0)

    def test_search_combines_online_and_local_type_counts_and_pages(self):
        categories = ("剧集", "电影", "动漫", "综艺纪录", "短剧", "")
        titles = tuple(OnlineTitle(str(i), f"谷雨 {i}", category=categories[i % len(categories)])
                       for i in range(25))
        options = {"q": "谷雨", "include_online": True, "size": 12}
        with patch("server.main.search_titles", return_value=titles):
            pages = [self.client.get("/api/search", params={**options, "page": i}).json() for i in range(1, 4)]
            self.assertEqual([page["total"] for page in pages], [26, 26, 26])
            self.assertEqual([len(page["online_items"]) for page in pages], [12, 12, 1])
            self.assertEqual([len(page["items"]) for page in pages], [0, 0, 1])
            self.assertEqual([item["id"] for page in pages for item in page["online_items"]],
                             [item.id for item in titles])
            self.assertEqual(pages[2]["items"][0]["name"], "谷雨")
            self.assertEqual(pages[0]["facets"]["kind"],
                             {"series": 6, "movie": 4, "anime": 4, "variety": 4, "shorts": 4, "other": 4})
            anime = self.client.get("/api/search", params={**options, "kind": "anime"}).json()
            self.assertEqual(anime["total"], 4)
            self.assertEqual({item["search_kind"] for item in anime["online_items"]}, {"anime"})
            self.assertEqual(anime["facets"]["kind"], pages[0]["facets"]["kind"])
            self.assertFalse(anime["items"])

    def test_combined_search_keeps_local_results_when_online_unavailable(self):
        with patch("server.main.search_titles", side_effect=OnlineCatalogError("Fixture offline")):
            data = self.client.get("/api/search", params={"q": "谷雨", "include_online": True}).json()
        self.assertEqual(data["online_error"], "Fixture offline")
        self.assertEqual(data["total"], 1)
        self.assertEqual(data["items"][0]["name"], "谷雨")

    def test_recommendations_remain_available_after_provider_failure(self):
        path = "/api/online/recommendations/anime"
        shelf = RecommendationShelf("推荐", "anime", (OnlineTitle("42", "测试动画"),))
        with patch("server.main.recommendations", return_value=(shelf,)):
            live = self.client.get(path).json()
        self.assertEqual(self.client.get(path, params={"cached": True}).json(), live)
        with patch("server.main.recommendations", side_effect=OnlineCatalogError("片源离线")):
            self.assertEqual(self.client.get(path, params={"with_status": True}).json(),
                             {"shelves": live, "error": "片源离线"})

    def test_online_home_resume_recovers_episode_and_uses_next_after_completion(self):
        title = OnlineTitle("900", "在线复看测试")
        episodes = tuple(MediaItem(title.name, f"第{i}集", f"https://example.com/{i}", "", "online-episode",
                                   f"online:900:episode:{i}") for i in (1, 2))
        details = OnlineDetails(title, (OnlineLine("partial", "Partial", episodes[1:]),
                                        OnlineLine("backup", "Backup", episodes)))
        store = app.state.services.desktop_progress
        history = OnlineResume(title.id, title.name, "", "missing", episodes[0].progress_key, "第1集", 60)
        store.save_online(history, 12)
        card = self.client.get("/api/home").json()["online_continue"][0]
        self.assertEqual((card["title_id"], card["seconds"]), ("900", 12))
        options = {"name": title.name, "resume": True, "playback": True}
        with patch("server.main.online_details", return_value=details):
            result = self.client.get("/api/online/titles/900", params=options).json()
            self.assertEqual((result["line_id"], result["resume_index"], result["positions"][0]), ("backup", 0, 12))
            store.save_online(history, 0, finished=True)
            result = self.client.get("/api/online/titles/900", params=options).json()
            self.assertEqual((result["line_id"], result["resume_index"]), ("backup", 1))
            self.assertTrue(self.client.get("/api/home").json()["online_continue"][0]["finished"])

    def test_online_catalog_uses_combined_filters_and_source_ratings(self):
        page = PublicPage()
        page.feed("""
            <div class="filter-row-side"><strong>类型:</strong></div>
            <a class="filter-item" href="/show/1-%E5%89%A7%E6%83%85-%E7%BE%8E%E5%9B%BD--2010_2019-3-1.html">剧情</a>
            <div class="filter-row-side"><strong>地区:</strong></div>
            <a class="filter-item" href="/show/1-%E5%89%A7%E6%83%85-%E7%BE%8E%E5%9B%BD--2010_2019-3-1.html">美国</a>
            <div class="filter-row-side"><strong>年份:</strong></div>
            <a class="filter-item" href="/show/1-%E5%89%A7%E6%83%85-%E7%BE%8E%E5%9B%BD--2024-3-1.html">2024</a>
            <a class="filter-item filter-item-active" href="/show/1-%E5%89%A7%E6%83%85-%E7%BE%8E%E5%9B%BD--2010_2019-3-1.html">10年代</a>
            <div class="module-box-inner">
              <a class="v-item" href="/detail/101.html"><div class="v-item-top-left"><span>豆瓣:8.4分</span></div>
                <div class="v-item-title">有评分</div><div class="v-item-bottom">正片</div></a>
              <a class="v-item" href="/detail/102.html"><div class="v-item-title">没有评分</div></a>
              <a class="v-item" href="/detail/103.html"><div class="v-item-top-left"><span>豆瓣:0.0分</span></div>
                <div class="v-item-title">评分未公布</div></a>
            </div>
            <a class="page-item-prev" href="/show/1-%E5%89%A7%E6%83%85-%E7%BE%8E%E5%9B%BD--2010_2019-3-1.html">上一页</a>
        """)
        with patch("keke_online.public_page", return_value=page) as request:
            response = self.client.get("/api/online/catalog/movies", params={
                "genre": "剧情", "region": "美国", "year": "2010_2019", "page": 2,
            })
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(request.call_args.args[0], BASE_URL + "show/1-%E5%89%A7%E6%83%85-%E7%BE%8E%E5%9B%BD--2010_2019-3-2.html")
        data = response.json()
        self.assertEqual(data["filters"], {
            "genre": [["剧情", "剧情"]], "region": [["美国", "美国"]], "year": [["2024", "2024"], ["2010_2019", "10年代"]],
        })
        self.assertEqual([(item["name"], item["rating"]) for item in data["items"]],
                         [("有评分", 8.4), ("没有评分", None), ("评分未公布", None)])
        self.assertTrue(data["has_previous"])
        self.assertFalse(data["has_next"])

    def test_online_catalog_keeps_available_filters_when_results_are_empty(self):
        page = PublicPage()
        page.feed("""
          <div class="filter-row-side">类型：</div>
          <a class="filter-item" href="/show/6-都市----3-1.html">都市</a>
          <div class="module-box-inner"></div><div class="pagenation-box"></div>
        """)
        with patch("keke_online.public_page", return_value=page):
            response = self.client.get("/api/online/catalog/shorts", params={"genre": "都市"})
            unsupported = self.client.get("/api/online/catalog/shorts", params={"genre": "都市", "region": "美国"})
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(unsupported.status_code, 422, unsupported.text)
        self.assertEqual(response.json(), {
            "items": [], "filters": {"genre": [["都市", "都市"]], "region": [], "year": []},
            "has_previous": False, "has_next": False,
        })

    # ---------- 播放 ----------

    def first_episode(self):
        return self.client.get(f"/api/titles/{self.title_id('谷雨')}").json()["episodes"][0]["id"]

    def test_local_stream_supports_range(self):
        ep = self.first_episode()
        info = self.client.get(f"/api/episodes/{ep}").json()
        self.assertEqual((info["type"], info["relay"]), ("file", None))
        r = self.client.get(info["stream"], headers={"Range": "bytes=10-19"})
        self.assertEqual(r.status_code, 206)
        self.assertEqual(r.content, bytes(range(10, 20)))

    def test_progress_round_trip_and_desktop_sync(self):
        ep = self.first_episode()
        r = self.client.put(f"/api/episodes/{ep}/progress", json={"seconds": 42.5, "duration": 100})
        self.assertEqual(r.status_code, 204)
        info = self.client.get(f"/api/episodes/{ep}").json()
        self.assertEqual(info["resume"], 42.5)
        desktop = ResumeStore(Path(os.environ["HLS_DATA_DIR"]) / "progress.sqlite3")
        self.assertEqual(desktop.position(info["address"]), 42.5)
        home = self.client.get("/api/home").json()
        self.assertIn("谷雨", [c["name"] for c in home["continue"]])
        self.assertEqual(self.client.put(f"/api/episodes/{ep}/progress", json={"seconds": -1}).status_code, 422)

    def test_finished_episode_resumes_next(self):
        detail = self.client.get(f"/api/titles/{self.title_id('谷雨')}").json()
        second, third = detail["episodes"][1]["id"], detail["episodes"][2]["id"]
        self.client.put(f"/api/episodes/{second}/progress", json={"seconds": 99, "duration": 100})
        detail = self.client.get(f"/api/titles/{self.title_id('谷雨')}").json()
        self.assertEqual(detail["resume"]["episode_id"], third)

    def test_clear_progress_resets_library_and_desktop_history(self):
        title = f"/api/titles/{self.title_id('谷雨')}"
        first, second = self.client.get(title).json()["episodes"][:2]
        first_path = f"/api/episodes/{first['id']}"
        second_path = f"/api/episodes/{second['id']}"
        self.assertEqual(self.client.put(f"{first_path}/progress", json={"seconds": 42, "duration": 100}).status_code, 204)
        address = self.client.get(second_path).json()["address"]
        desktop = ResumeStore(Path(os.environ["HLS_DATA_DIR"]) / "progress.sqlite3")
        desktop.save(address, 17)
        self.assertEqual(self.client.get(second_path).json()["resume"], 17)

        self.assertEqual(self.client.delete(f"{title}/progress").status_code, 204)
        self.assertEqual(self.client.get(first_path).json()["resume"], 0)
        self.assertEqual(self.client.get(second_path).json()["resume"], 0)
        self.assertEqual(self.client.get(title).json()["episodes"][0]["seconds"], 0)
        self.assertEqual(ResumeStore(desktop.database).position(address), 0)
        self.assertNotIn("谷雨", [item["name"] for item in self.client.get("/api/home").json()["continue"]])

    def test_online_catalog_order_parameter(self):
        page = PublicPage()
        page.feed("""
            <div class="filter-row-side"><strong>类型:</strong></div>
            <a class="filter-item" href="/show/1-%E5%89%A7%E6%83%85----4-1.html">剧情</a>
            <div class="module-box-inner"></div><div class="pagenation-box"></div>
        """)
        with patch("keke_online.public_page", return_value=page) as request:
            ok = self.client.get("/api/online/catalog/movies", params={"order": "4"})
            bad = self.client.get("/api/online/catalog/shorts", params={"order": "4"})
        self.assertEqual(ok.status_code, 200, ok.text)
        self.assertEqual(request.call_args.args[0], BASE_URL + "show/1-----4-1.html")
        self.assertEqual(bad.status_code, 422)

    def test_online_history_merges_into_home_continue(self):
        r = self.client.put("/api/online/history", json={
            "work_id": "207", "name": "在线剧集样片", "poster": "https://example.com/p.jpg",
            "line_id": "line-1", "episode_label": "第 3 集", "progress_key": "online:207:episode:3",
            "seconds": 320.0, "duration": 2700.0,
        })
        self.assertEqual(r.status_code, 204)
        home = self.client.get("/api/home").json()
        entry = next(item for item in home["continue"] if item.get("kind") == "online" and item["work_id"] == "207")
        self.assertEqual((entry["name"], entry["line_id"], entry["label"], entry["finished"]),
                         ("在线剧集样片", "line-1", "第 3 集", False))

    def test_persistent_search_history_and_empty_suggest(self):
        self.assertEqual(self.client.delete("/api/search/history").status_code, 204)
        self.assertEqual(self.client.post("/api/search/history", json={"query": "庆余年"}).status_code, 204)
        self.assertEqual(self.client.post("/api/search/history", json={"query": "奥本海默"}).status_code, 204)
        hist = self.client.get("/api/search/history").json()["items"]
        self.assertEqual(hist[:2], ["奥本海默", "庆余年"])
        empty_suggest = self.client.get("/api/search/suggest", params={"q": ""}).json()
        self.assertEqual(empty_suggest["recent"][:2], ["奥本海默", "庆余年"])
        self.assertIn("trending", empty_suggest)
        self.assertEqual(self.client.delete("/api/search/history", params={"q": "奥本海默"}).status_code, 204)
        self.assertEqual(self.client.get("/api/search/history").json()["items"], ["庆余年"])
        self.assertEqual(self.client.delete("/api/search/history").status_code, 204)
        self.assertEqual(self.client.get("/api/search/history").json()["items"], [])

    def test_online_watched_toggle_and_history_management(self):
        self.assertEqual(self.client.put("/api/online/history", json={
            "work_id": "309", "name": "测试在线剧", "poster": "https://example.com/a.jpg",
            "line_id": "1-1", "episode_label": "第1集", "progress_key": "online:309:episode:1",
            "seconds": 600.0, "duration": 2400.0,
        }).status_code, 204)
        hist = self.client.get("/api/history").json()["items"]
        item = next(x for x in hist if x.get("kind") == "online" and x["work_id"] == "309")
        self.assertEqual(item["remaining_minutes"], 30)
        self.assertFalse(item["finished"])

        self.assertEqual(self.client.put("/api/online/episodes/watched", json={
            "work_id": "309", "progress_key": "online:309:episode:1",
            "episode_label": "第1集", "watched": True, "duration": 2400.0,
        }).status_code, 204)
        hist_after = self.client.get("/api/history").json()["items"]
        item_after = next(x for x in hist_after if x.get("kind") == "online" and x["work_id"] == "309")
        self.assertTrue(item_after["finished"])

        self.assertEqual(self.client.delete("/api/online/history/309").status_code, 204)
        self.assertFalse(any(x.get("work_id") == "309" for x in self.client.get("/api/history").json()["items"]))

    def test_favorites_online_and_local_crud(self):
        from keke_online import OnlineDetails, OnlineLine, OnlineTitle
        from media_catalog import MediaItem

        # 初始无收藏
        self.assertEqual(self.client.get("/api/favorites").json()["items"], [])
        self.assertEqual(self.client.get("/api/home").json()["favorites"], [])

        # 收藏在线影片 + 校验详情页 favorited 与首页 favorites
        fake_details = OnlineDetails(
            title=OnlineTitle(id="808", name="沙丘2", poster="https://img.example/dune2.jpg", status="HD中字"),
            lines=(
                OnlineLine(
                    id="1-1", name="4K",
                    episodes=(MediaItem("沙丘2", "HD中字", "https://www.kkys20.com/play/808-1-1.html", "在线", "online-episode"),),
                ),
            ),
        )
        with patch("server.main.online_details", return_value=fake_details):
            self.assertFalse(self.client.get("/api/online/titles/808", params={"name": "沙丘2"}).json()["favorited"])

        put_online = self.client.put("/api/favorites", json={
            "kind": "online", "work_id": "808", "name": "沙丘2",
            "poster": "https://img.example/dune2.jpg", "status": "HD中字", "rating": 8.4, "line_id": "1-1",
        })
        self.assertEqual(put_online.status_code, 200)
        self.assertTrue(put_online.json()["favorited"])

        with patch("server.main.online_details", return_value=fake_details):
            self.assertTrue(self.client.get("/api/online/titles/808", params={"name": "沙丘2"}).json()["favorited"])

        # 收藏本地片目 + 校验 /api/titles/{id} favorited
        local_id = self.client.get("/api/home").json()["recent"][0]["id"]
        self.assertFalse(self.client.get(f"/api/titles/{local_id}").json()["favorited"])
        put_local = self.client.put("/api/favorites", json={
            "kind": "local", "title_id": local_id, "name": "本地片测试",
        })
        self.assertEqual(put_local.status_code, 200)
        self.assertTrue(self.client.get(f"/api/titles/{local_id}").json()["favorited"])

        favs = self.client.get("/api/favorites").json()["items"]
        self.assertEqual(len(favs), 2)
        self.assertEqual({item["fav_key"] for item in favs}, {"online:808", f"local:{local_id}"})
        home_favs = self.client.get("/api/home").json()["favorites"]
        self.assertEqual(len(home_favs), 2)

        # 非法参数校验
        self.assertEqual(self.client.put("/api/favorites", json={"kind": "online", "name": "缺编号"}).status_code, 422)
        self.assertEqual(self.client.put("/api/favorites", json={"kind": "local", "name": "缺片目"}).status_code, 422)

        # 单独取消与清空
        self.assertEqual(self.client.delete("/api/favorites/online/808").status_code, 204)
        with patch("server.main.online_details", return_value=fake_details):
            self.assertFalse(self.client.get("/api/online/titles/808", params={"name": "沙丘2"}).json()["favorited"])
        self.assertEqual(len(self.client.get("/api/favorites").json()["items"]), 1)

        self.assertEqual(self.client.delete("/api/favorites").status_code, 204)
        self.assertEqual(self.client.get("/api/favorites").json()["items"], [])

    def test_online_enrich_returns_unavailable_without_key(self):
        with patch.dict(os.environ, {"ATP_TMDB_API_KEY": ""}, clear=False):
            r = self.client.get("/api/online/titles/1001/enrich", params={"name": "庆余年", "episodes": 10})
        self.assertEqual(r.status_code, 200)
        self.assertEqual(r.json(), {"available": False})

    def test_clean_playlist_endpoint_serves_registered_m3u8(self):
        pid = app.state.services.register_clean_playlist("#EXTM3U\n#EXT-X-ENDLIST\n")
        r = self.client.get(f"/api/online/clean/{pid}.m3u8")
        self.assertEqual(r.status_code, 200)
        self.assertIn("mpegurl", r.headers["content-type"])
        self.assertEqual(r.text, "#EXTM3U\n#EXT-X-ENDLIST\n")
        self.assertEqual(self.client.get("/api/online/clean/missing-id.m3u8").status_code, 404)

    # ---------- 安全边界 ----------

    def test_relay_rejects_unsigned_urls(self):
        r = self.client.get("/api/relay", params={"u": "http://127.0.0.1:22/", "s": "0" * 32})
        self.assertEqual(r.status_code, 403)

    def test_relay_rewrites_playlist_with_signed_links(self):
        relay = app.state.services.relay
        body = '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\nseg1.ts\nhttps://cdn.example/seg2.ts\n'
        out = relay.rewrite(body, "https://media.example/show/index.m3u8")
        self.assertIn(relay.link("https://media.example/show/key.bin"), out)
        self.assertIn(relay.link("https://media.example/show/seg1.ts"), out)
        self.assertIn(relay.link("https://cdn.example/seg2.ts"), out)

    def test_stream_refuses_files_outside_source(self):
        services = app.state.services
        outside = Path(TEMP.name) / "secret.mp4"
        outside.write_bytes(b"secret")
        ep = self.first_episode()
        with services.db.connect() as db:
            original = db.execute("SELECT address FROM episode WHERE id=?", (ep,)).fetchone()[0]
            db.execute("UPDATE episode SET address=? WHERE id=?", (str(outside), ep))
        try:
            self.assertEqual(self.client.get(f"/api/episodes/{ep}/stream").status_code, 404)
        finally:
            with services.db.connect() as db:
                db.execute("UPDATE episode SET address=? WHERE id=?", (original, ep))

    def test_bad_source_paths(self):
        self.assertEqual(self.client.post("/api/sources", json={"path": str(self.library)}).status_code, 409)
        self.assertEqual(self.client.post("/api/sources", json={"path": "Z:/nope"}).status_code, 422)

    def test_rescan_removes_deleted_files(self):
        extra = self.library / "临时片 (2020)"
        extra.mkdir()
        (extra / "临时片.mp4").write_bytes(b"1")
        source = next(s for s in self.client.get("/api/sources").json() if s["kind"] == "folder")
        self.client.post(f"/api/sources/{source['id']}/scan")
        self.wait_idle()
        self.assertTrue(self.suggest("临时片"))
        (extra / "临时片.mp4").unlink()
        self.client.post(f"/api/sources/{source['id']}/scan")
        self.wait_idle()
        self.assertFalse(self.suggest("临时片"))

    # ---------- 桌面原生外壳内部接口 ----------

    def test_desktop_playback_title_and_extract_media(self):
        from keke_online import OnlineDetails, OnlineLine, OnlineTitle
        from media_catalog import MediaItem

        details = OnlineDetails(
            title=OnlineTitle(id="42", name="测试剧集"),
            lines=(
                OnlineLine(
                    id="line-1",
                    name="4K蓝光线路",
                    episodes=(
                        MediaItem("测试剧集", "第01集", "https://www.kkys20.com/play/42-1-1.html", "在线", "online-episode", "keke:42:1"),
                    ),
                ),
            ),
        )
        ref = app.state.services.remember_playback_title(details)
        res = self.client.get(f"/api/desktop/playback-title/{ref}")
        self.assertEqual(res.status_code, 200)
        body = res.json()
        self.assertEqual(body["title"]["id"], "42")
        self.assertEqual(body["lines"][0]["quality_hint"], 4)
        self.assertEqual(body["lines"][0]["episodes"][0]["progress_key"], "keke:42:1")
        self.assertEqual(body["lines"][0]["episodes"][0]["label"], "测试剧集 · 第01集")
        self.assertEqual(self.client.get("/api/desktop/playback-title/missing-ref").status_code, 404)

        sample_html = '<script>const playSource = { src: "https://cdn.example/video/index.m3u8" };</script>'
        extracted = self.client.post("/api/desktop/extract-media", json={"html": sample_html})
        self.assertEqual(extracted.status_code, 200)
        self.assertEqual(extracted.json()["url"], "https://cdn.example/video/index.m3u8")
        self.assertEqual(self.client.post("/api/desktop/extract-media", json={"html": "<html>empty</html>"}).status_code, 422)

    def test_desktop_probe_stream_and_ad_filter(self):
        from unittest.mock import patch
        import hls_adfilter
        import stream_prober

        fake_probe = stream_prober.StreamProbeResult(
            source_url="https://cdn.example/master.m3u8",
            play_url="https://cdn.example/1080p/index.m3u8",
            media_url="https://cdn.example/1080p/index.m3u8",
            media_text="#EXTM3U\n#EXTINF:5,\nseg0.ts\n",
            variants=(stream_prober.QualityVariant("https://cdn.example/1080p/index.m3u8", 1920, 1080, 4_000_000, "1080P", 2),),
            width=1920,
            height=1080,
            codec="h264",
            quality_tier=2,
            quality_label="1080P",
            ttfb_ms=210.0,
            speed_kbps=640.0,
            playlist_ms=90.0,
            total_ms=300.0,
            playable=True,
        )
        fake_filter = hls_adfilter.AdFilterResult(
            playlist="#EXTM3U\n#EXTINF:5,\nhttps://cdn.example/1080p/seg0.ts\n",
            removed_blocks=2,
            removed_segments=6,
            removed_seconds=18.0,
            ad_ranges=(),
            media_url="https://cdn.example/1080p/index.m3u8",
        )
        with patch("server.main.stream_prober.probe_stream", return_value=fake_probe), \
             patch("server.main.hls_adfilter.filter_prefetched_m3u8", return_value=fake_filter):
            res = self.client.post("/api/desktop/probe-stream", json={
                "url": "https://cdn.example/master.m3u8",
                "skip_ads": True,
                "is_preferred": True,
            })
        self.assertEqual(res.status_code, 200)
        data = res.json()
        self.assertTrue(data["playable"])
        self.assertEqual(data["quality_label"], "1080P")
        self.assertTrue(data["fast_top_quality"])
        self.assertEqual(data["ad_removed_blocks"], 2)
        self.assertTrue(data["clean_playlist_path"].startswith("/api/online/clean/"))
        clean_resp = self.client.get(data["clean_playlist_path"])
        self.assertEqual(clean_resp.status_code, 200)
        self.assertIn("seg0.ts", clean_resp.text)

    def test_desktop_marquee_and_resume_and_clean_playlists(self):
        import base64

        w, h = 240, 140
        buf = bytearray(w * h * 3)
        # 填充中部明亮正片，底部对称黑边，顶部黑边嵌入高对比白/红字
        for y in range(18, 122):
            for x in range(w):
                idx = (y * w + x) * 3
                buf[idx], buf[idx + 1], buf[idx + 2] = 90, 110, 130
        for y in range(4, 13):
            for x in range(16, 224, 4):
                idx = (y * w + x) * 3
                if x < 100:
                    buf[idx], buf[idx + 1], buf[idx + 2] = 220, 20, 20
                else:
                    buf[idx], buf[idx + 1], buf[idx + 2] = 240, 240, 240
        res = self.client.post("/api/desktop/marquee-detect", json={
            "width": w,
            "height": h,
            "rgb_base64": base64.b64encode(bytes(buf)).decode("ascii"),
            "mode": "auto",
            "osd_dims": {"w": 1280, "h": 720, "ml": 0, "mr": 0, "mt": 0, "mb": 0},
        })
        self.assertEqual(res.status_code, 200)
        payload = res.json()
        self.assertTrue(payload["detection"]["detected"])
        self.assertEqual(payload["action"]["action_kind"], "mask")
        self.assertEqual(payload["action"]["overlay"]["name"], "osd-overlay")

        act = self.client.post("/api/desktop/marquee-action", json={
            "mode": "crop_sym_6",
            "detected": False,
            "osd_dims": {"w": 1280, "h": 720, "ml": 0, "mr": 0, "mt": 0, "mb": 0},
        })
        self.assertEqual(act.status_code, 200)
        self.assertEqual(act.json()["action_kind"], "crop")
        self.assertIn("100%x", act.json()["video_crop"])

        # ResumeStore API
        self.assertEqual(self.client.put("/api/desktop/resume", json={"key": "keke:test:ep1", "seconds": 123.5}).status_code, 204)
        q = self.client.post("/api/desktop/resume/query", json={"key": "keke:test:ep1", "previous_keys": []})
        self.assertEqual(q.status_code, 200)
        self.assertAlmostEqual(q.json()["seconds"], 123.5, places=1)

        # Clean playlists clearing
        pid = app.state.services.register_clean_playlist("#EXTM3U\n#EXTINF:5,\nseg.ts\n")
        self.assertIsNotNone(app.state.services.clean_playlist(pid))
        self.assertEqual(self.client.post("/api/desktop/clear-clean-playlists").status_code, 204)
        self.assertIsNone(app.state.services.clean_playlist(pid))


if __name__ == "__main__":
    unittest.main()
