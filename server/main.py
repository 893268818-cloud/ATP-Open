"""HLS 片库后端：FastAPI + SQLite（FTS5）。

运行：  .venv\\Scripts\\python.exe -m server
环境变量：
  HLS_HOST / HLS_PORT   监听地址，默认 127.0.0.1:8765（只对本机开放）
  HLS_DATA_DIR          数据目录，默认项目下 data/，与桌面端共用续播进度
  HLS_TOKEN             设置后开启访问令牌（局域网共享时务必设置）
"""
import base64
import gc
import hashlib
import hmac
import html
import json
import logging
import math
import os
import secrets
import time
from collections import Counter, OrderedDict
from contextlib import asynccontextmanager
from dataclasses import asdict
from pathlib import Path
from threading import Lock
from typing import Literal
from urllib.parse import quote, urlsplit

from fastapi import FastAPI, HTTPException, Query, Request
from fastapi.responses import FileResponse, JSONResponse, RedirectResponse, Response
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field

import hls_adfilter
from keke_online import (
    BASE_URL, OnlineCatalogError, OnlineDetails, cached_online_titles, cached_trending_titles,
    catalog_page, exposed_media, online_details, recommendations, search_titles,
)
import marquee_shield
from media_catalog import MediaItem, normalized
from resume_store import ResumeStore
import stream_prober
from tmdb_enricher import enrich_online_title, extract_episode_number

from .db import Database
from .indexer import Indexer, pinyin_keys
from .relay import Relay
from .search import SearchEngine, SearchKind

ROOT = Path(__file__).resolve().parent.parent
VERSION = (ROOT / "VERSION").read_text(encoding="ascii").strip()
STATIC = Path(__file__).resolve().parent / "static"
LEGACY_DEMO = Path(__file__).resolve().parent / "demo" / "demo.m3u"
DATA = Path(os.environ.get("HLS_DATA_DIR", ROOT / "data"))
TOKEN = os.environ.get("HLS_TOKEN", "")
FINISHED_RATIO = 0.95
ONLINE_SEARCH_KINDS = {
    "电影": "movie", "剧集": "series", "电视剧": "series", "连续剧": "series",
    "动漫": "anime", "动画": "anime", "短剧": "shorts",
    "综艺纪录": "variety", "综艺·纪录": "variety", "综艺": "variety", "纪录片": "variety",
}

log = logging.getLogger("hls.server")


class Services:
    def __init__(self, data_dir: Path):
        self.data_dir = data_dir
        self.db = Database(data_dir / "library.sqlite3")
        self.indexer = Indexer(self.db)
        self.search = SearchEngine(self.db)
        self.desktop_progress = ResumeStore(data_dir / "progress.sqlite3")
        self.relay = Relay(data_dir)
        self.playback_titles: dict[str, OnlineDetails] = {}
        self.playback_lock = Lock()
        self.clean_playlists: OrderedDict[str, str] = OrderedDict()
        self.clean_lock = Lock()

    def register_clean_playlist(self, playlist: str) -> str:
        playlist_id = secrets.token_urlsafe(24)
        with self.clean_lock:
            self.clean_playlists[playlist_id] = playlist
            self.clean_playlists.move_to_end(playlist_id)
            while len(self.clean_playlists) > 6:
                self.clean_playlists.popitem(last=False)
        return playlist_id

    def clear_clean_playlists(self):
        with self.clean_lock:
            self.clean_playlists.clear()

    def clean_playlist(self, playlist_id: str) -> str | None:
        with self.clean_lock:
            return self.clean_playlists.get(playlist_id)

    def remember_playback_title(self, details: OnlineDetails) -> str:
        # 播放页与片库服务在同一进程，传递引用可复用同一份线路列表。
        ref = secrets.token_urlsafe(18)
        with self.playback_lock:
            self.playback_titles[ref] = details
            if len(self.playback_titles) > 16:
                self.playback_titles.pop(next(iter(self.playback_titles)))
        return ref

    def playback_title(self, ref: str) -> OnlineDetails | None:
        with self.playback_lock:
            return self.playback_titles.get(ref)


@asynccontextmanager
async def lifespan(app: FastAPI):
    services = Services(DATA)
    app.state.services = services
    with services.db.write_lock, services.db.connect() as db:
        removed = db.execute("DELETE FROM source WHERE kind='playlist' AND path=?", (str(LEGACY_DEMO),))
        if removed.rowcount:
            db.execute("DELETE FROM title WHERE id NOT IN (SELECT DISTINCT title_id FROM episode)")
    services.indexer.schedule_all()
    yield
    services.indexer.pool.shutdown(wait=False, cancel_futures=True)
    await services.relay.close()


app = FastAPI(title="ATP", version=VERSION, lifespan=lifespan)


def svc(request: Request) -> Services:
    return request.app.state.services


# ---------- 中间件：令牌与安全响应头 ----------

@app.middleware("http")
async def guard(request: Request, call_next):
    path = request.url.path
    if TOKEN and path.startswith("/api/") and path != "/api/health":
        supplied = (request.headers.get("authorization", "").removeprefix("Bearer ").strip()
                    or request.cookies.get("hls_token", "")
                    or (request.query_params.get("token", "") if path.startswith("/api/online/clean/") else ""))
        if not hmac.compare_digest(supplied.encode(), TOKEN.encode()):
            return JSONResponse({"detail": "需要访问令牌"}, status_code=401)
    response = await call_next(request)
    response.headers.setdefault("X-Content-Type-Options", "nosniff")
    response.headers.setdefault("Referrer-Policy", "no-referrer")
    if not path.startswith("/api/"):
        response.headers.setdefault(
            "Content-Security-Policy",
            "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
            "img-src 'self' data: https: http:; media-src * blob:; connect-src *; frame-ancestors 'none'",
        )
    return response


@app.get("/api/health")
def health(request: Request):
    with svc(request).db.connect() as db:
        titles = db.execute("SELECT COUNT(*) FROM title").fetchone()[0]
    return {"ok": True, "titles": titles, "auth": bool(TOKEN), "scanning": len(svc(request).indexer.running),
            "version": app.version}


# ---------- 搜索 ----------

@app.get("/api/online/recommendations/{category}")
def online_recommendations(request: Request, category: Literal["home", "movies", "series", "anime", "variety", "shorts"],
                           cached: bool = False, with_status: bool = False):
    database = svc(request).db

    def last_shelves():
        with database.connect() as db:
            row = db.execute("SELECT shelves FROM recommendation_cache WHERE category=?", (category,)).fetchone()
        return json.loads(row["shelves"]) if row else []

    if cached:
        return last_shelves()
    try:
        shelves = [asdict(shelf) for shelf in recommendations(category)]
    except OnlineCatalogError as exc:
        shelves = last_shelves()
        if shelves:
            return {"shelves": shelves, "error": str(exc)} if with_status else shelves
        raise HTTPException(502, str(exc)) from exc
    if shelves:
        with database.write_lock, database.connect() as db:
            db.execute("""
                INSERT INTO recommendation_cache (category, shelves) VALUES (?, ?)
                ON CONFLICT(category) DO UPDATE SET shelves=excluded.shelves
            """, (category, json.dumps(shelves, ensure_ascii=False)))
    return {"shelves": shelves, "error": ""} if with_status else shelves


@app.get("/api/online/search")
def online_search(q: str = Query(min_length=1, max_length=80), limit: int = Query(20, ge=1, le=50)):
    try:
        matches = search_titles(q)
    except OnlineCatalogError as exc:
        raise HTTPException(502, str(exc)) from exc
    return [asdict(item) for item in matches[:limit]]


@app.get("/api/online/catalog/{category}")
def online_catalog(
    category: Literal["movies", "series", "anime", "variety", "shorts"],
    genre: str = Query("", max_length=40),
    region: str = Query("", max_length=40),
    year: str = Query("", max_length=40),
    order: Literal["1", "2", "3", "4"] = Query("3"),
    page: int = Query(1, ge=1, le=10000),
):
    """返回分类影片、片源提供的筛选选项和翻页状态。"""
    if category == "shorts" and order == "4":
        raise HTTPException(422, "短剧片源暂不支持按评分排序。")
    try:
        result = catalog_page(category, genre, region, year, page, order=order)
    except OnlineCatalogError as exc:
        raise HTTPException(502, str(exc)) from exc
    for key, value in (("genre", genre), ("region", region), ("year", year)):
        if value and not any(option == value for option, _ in result.filters[key]):
            raise HTTPException(422, "片源未提供所选筛选条件，请清空后重试。")
    return asdict(result)


@app.get("/api/online/titles/{work_id}")
def online_title(request: Request, work_id: int, name: str = Query(min_length=1, max_length=240),
                 line: str = Query("", max_length=64), playback: bool = False, resume: bool = False):
    show = MediaItem(name, "", f"{BASE_URL}detail/{work_id}.html", "", "online-title")
    try:
        details = online_details(show)
    except OnlineCatalogError as exc:
        raise HTTPException(502, str(exc)) from exc
    services = svc(request)
    default = details.lines[0] if details.lines else None
    selected = next((available for available in details.lines if available.id == line), default)
    resume_index = None
    entry = services.desktop_progress.online_entry(str(work_id)) if resume else None
    if entry:
        preferred = next((available for available in details.lines if available.id == entry["line_id"]), selected)
        selected = preferred
        for available in sorted(details.lines, key=lambda available: available is not preferred):
            matches = [index for index, item in enumerate(available.episodes)
                       if (item.progress_key or item.address) == entry["episode_key"]]
            if len(matches) == 1:
                next_index = matches[0] + bool(entry["finished"])
                if next_index < len(available.episodes):
                    selected, resume_index = available, next_index
                    break
    episodes = selected.episodes if selected else ()
    positions = services.desktop_progress.positions(
        (item.progress_key or item.address, *item.previous_addresses) for item in episodes
    )
    with services.db.connect() as db:
        state_rows = {
            row["progress_key"]: dict(row)
            for row in db.execute("SELECT * FROM online_episode_state WHERE work_id=?", (str(work_id),))
        }
        history_row = db.execute(
            "SELECT progress_key, seconds, duration FROM online_history WHERE work_id=?",
            (str(work_id),),
        ).fetchone()
        favorited = db.execute(
            "SELECT 1 FROM favorite WHERE fav_key=?",
            (f"online:{work_id}",),
        ).fetchone() is not None
    episode_states = []
    for item, pos in zip(episodes, positions):
        keys = (item.progress_key or item.address, *item.previous_addresses)
        saved = next((state_rows[k] for k in keys if k in state_rows), None)
        hist_match = history_row if (history_row and history_row["progress_key"] in keys) else None
        seconds = float(pos or (saved["seconds"] if saved else 0) or (hist_match["seconds"] if hist_match else 0) or 0)
        duration = (saved["duration"] if saved and saved["duration"] else None) or (
            hist_match["duration"] if hist_match and hist_match["duration"] else None
        )
        watched = bool(saved["watched"]) if saved else False
        if not watched and duration and seconds >= duration * FINISHED_RATIO:
            watched = True
        episode_states.append({
            "seconds": 0.0 if watched and pos == 0 else seconds,
            "duration": duration,
            "watched": watched,
            "episode_number": extract_episode_number(item.episode),
        })
    return {
        **asdict(details.title),
        "source_url": show.address,
        "playback_ref": services.remember_playback_title(details) if playback and selected else "",
        "line_id": selected.id if selected else "",
        "resume_index": resume_index,
        "lines": [{"id": item.id, "name": item.name, "episode_count": len(item.episodes)} for item in details.lines],
        "episodes": [asdict(item) for item in episodes],
        "positions": positions,
        "episode_states": episode_states,
        "favorited": favorited,
    }


@app.get("/api/online/titles/{work_id}/enrich")
def online_title_enrich(
    request: Request,
    work_id: int,
    name: str = Query(min_length=1, max_length=240),
    tags: str = Query("", max_length=400),
    episodes: int = Query(1, ge=1, le=5000),
):
    """后台静默通过 TMDB 补齐在线影片的影院级元数据（高清背景、Logo、分集剧照与演职员）。"""
    tag_list = [part.strip() for part in tags.split(",") if part.strip()]
    return enrich_online_title(
        str(work_id),
        name,
        tags=tag_list,
        episode_count=episodes,
        data_dir=svc(request).data_dir,
    )


def _match_cached_online(query: str, limit: int = 4) -> list[dict]:
    term = normalized(query).replace(" ", "")
    if not term:
        return []
    scored = []
    for item in cached_online_titles():
        name_norm = normalized(item.name).replace(" ", "")
        pinyin, initials = pinyin_keys(item.name)
        score = 0
        matched = ""
        if name_norm == term:
            score = 100
        elif name_norm.startswith(term):
            score = 88
        elif term in name_norm:
            score = 72
        elif term.isascii():
            if initials == term:
                score, matched = 86, "initials"
            elif initials.startswith(term) and len(term) >= 2:
                score, matched = 76, "initials"
            elif pinyin == term:
                score, matched = 84, "pinyin"
            elif pinyin.startswith(term) and len(term) >= 2:
                score, matched = 70, "pinyin"
        if score:
            scored.append((score, item, matched))
    scored.sort(key=lambda entry: (-entry[0], entry[1].name))
    return [{**asdict(item), "matched": matched or item.matched} for _, item, matched in scored[:limit]]


class SearchHistoryIn(BaseModel):
    query: str = Field(min_length=1, max_length=80)


@app.get("/api/search/history")
def get_search_history(request: Request, limit: int = Query(12, ge=1, le=30)):
    return {"items": svc(request).search.recent_queries(limit)}


@app.post("/api/search/history", status_code=204)
def add_search_history(request: Request, body: SearchHistoryIn):
    svc(request).search.record_query(body.query)
    return Response(status_code=204)


@app.delete("/api/search/history", status_code=204)
def remove_search_history(request: Request, q: str = Query("", max_length=80)):
    engine = svc(request).search
    if q.strip():
        engine.delete_query(q)
    else:
        engine.clear_queries()
    return Response(status_code=204)


@app.get("/api/search/suggest")
def suggest(request: Request, q: str = Query("", max_length=80), limit: int = Query(8, ge=1, le=20)):
    """边输边搜：轻量结果 + 高亮区间；空查询返回持久化最近搜索与热播发现。"""
    payload = svc(request).search.suggest(q, limit)
    if not q.strip():
        payload["trending"] = [asdict(item) for item in cached_trending_titles(8)]
    else:
        payload["online_instant"] = _match_cached_online(q, min(limit, 5))
    return payload


@app.get("/api/search")
def search(
    request: Request,
    q: str = Query("", max_length=80),
    kind: SearchKind = "",
    genre: str = Query("", max_length=40),
    year: int | None = Query(None, ge=1900, le=2100),
    sort: Literal["relevance", "year", "rating", "added", "name"] = "relevance",
    page: int = Query(1, ge=1, le=1000),
    size: int = Query(24, ge=1, le=100),
    include_online: bool = False,
    preview: bool = False,
):
    offset = (page - 1) * size
    online_page = []
    online_counts = Counter()
    online_total = 0
    online_error = ""
    if include_online and q.strip() and not genre and year is None:
        try:
            classified = [(item, ONLINE_SEARCH_KINDS.get(item.category.strip(), "other")) for item in search_titles(q)]
            online_counts.update(category for _, category in classified)
            matches = [(item, category) for item, category in classified if not kind or category == kind]
            online_total = len(matches)
            online_page = [{**asdict(item), "search_kind": category} for item, category in matches[offset:offset + size]]
        except OnlineCatalogError as exc:
            online_error = str(exc)

    result = svc(request).search.search(q, kind=kind, genre=genre, year=year, sort=sort,
                                        offset=max(0, offset - online_total), limit=size - len(online_page),
                                        log_query=not preview)
    result.update(page=page, size=size)
    if include_online:
        if q.strip() and (online_total > 0 or result["total"] > 0):
            svc(request).search.record_query(q)
        online_counts.update(result["facets"]["kind"])
        result["facets"]["kind"] = dict(online_counts)
        result.update(local_total=result["total"], total=result["total"] + online_total,
                      online_total=online_total, online_items=online_page, online_error=online_error)
    return result


# ---------- 首页与详情 ----------

def _finished(p: dict) -> bool:
    return bool(p.get("duration") and p["seconds"] >= p["duration"] * FINISHED_RATIO)


def _progress_map(db, keys: list[str], services: Services) -> dict[str, dict]:
    if not keys:
        return {}
    marks = ",".join("?" * len(keys))
    found = {r["progress_key"]: dict(r) for r in db.execute(
        f"SELECT * FROM progress WHERE progress_key IN ({marks})", keys)}
    for key in keys:  # 回落到桌面播放器记录的进度
        if key not in found:
            seconds = services.desktop_progress.position(key)
            if seconds > 0:
                found[key] = {"seconds": seconds, "duration": None, "updated_at": 0}
    return found


@app.get("/api/home")
def home(request: Request):
    services = svc(request)
    engine = services.search
    with services.db.connect() as db:
        rows = db.execute(
            """SELECT p.*, e.id AS episode_id, e.label, e.title_id, t.name
                 FROM progress p JOIN episode e ON e.progress_key = p.progress_key
                 JOIN title t ON t.id = e.title_id
                ORDER BY p.updated_at DESC LIMIT 60""").fetchall()
        online_rows = db.execute(
            "SELECT * FROM online_history ORDER BY updated_at DESC LIMIT 20"
        ).fetchall()
        favorite_items = _favorite_items(db, limit=18)
    continuing, seen = [], set()
    for r in rows:
        if r["title_id"] in seen:
            continue
        seen.add(r["title_id"])
        done = r["duration"] and r["seconds"] >= r["duration"] * FINISHED_RATIO
        continuing.append((r["updated_at"], {
            "kind": "local",
            "title_id": r["title_id"], "name": r["name"], "episode_id": r["episode_id"],
            "label": r["label"], "seconds": r["seconds"], "duration": r["duration"], "finished": bool(done),
            "poster": f"/api/titles/{r['title_id']}/poster",
            "updated_at": r["updated_at"],
        }))
    for r in online_rows:
        done = r["duration"] and r["seconds"] >= r["duration"] * FINISHED_RATIO
        continuing.append((r["updated_at"], {
            "kind": "online",
            "work_id": r["work_id"], "name": r["name"], "line_id": r["line_id"],
            "label": r["episode_label"], "seconds": r["seconds"], "duration": r["duration"],
            "finished": bool(done), "poster": r["poster"], "updated_at": r["updated_at"],
        }))
    continuing.sort(key=lambda pair: pair[0], reverse=True)
    merged_continue = [item for _, item in continuing[:12]]
    everything = engine.search("", sort="added", limit=200, log_query=False)
    genres = [g["value"] for g in everything["facets"]["genre"] if g["count"] >= 2][:6]  # 太稀疏的题材不单独成行
    rows_by_genre = [
        {"genre": g, "items": engine.search("", genre=g, sort="rating", limit=18, log_query=False)["items"]}
        for g in genres
    ]
    featured = max(everything["items"], key=lambda t: (t["rating"] or 0, t["year"] or 0), default=None)
    return {
        "featured": featured,
        "continue": merged_continue,
        "online_continue": services.desktop_progress.recent_online(),
        "favorites": favorite_items,
        "recent": everything["items"][:18],
        "genres": rows_by_genre,
        "total": everything["total"],
    }


def _title_row(db, title_id: int):
    row = db.execute("SELECT * FROM title WHERE id=?", (title_id,)).fetchone()
    if row is None:
        raise HTTPException(404, "片目不存在")
    return row


@app.get("/api/titles/{title_id}")
def title_detail(request: Request, title_id: int):
    services = svc(request)
    with services.db.connect() as db:
        row = _title_row(db, title_id)
        episodes = [dict(e) for e in db.execute(
            """SELECT e.id, e.label, e.season, e.number, e.address, e.progress_key, s.name AS source
                 FROM episode e JOIN source s ON s.id = e.source_id
                WHERE e.title_id=? ORDER BY e.sort_key, s.name""", (title_id,))]
        progress = _progress_map(db, [e["progress_key"] for e in episodes], services)
        favorited = db.execute(
            "SELECT 1 FROM favorite WHERE fav_key=?",
            (f"local:{title_id}",),
        ).fetchone() is not None
    resume = None
    latest = 0
    for index, ep in enumerate(episodes):
        p = progress.get(ep.pop("progress_key"))
        ep["kind"] = "local" if not ep["address"].startswith("http") else "remote"
        ep.pop("address")
        ep["seconds"] = p["seconds"] if p else 0
        ep["duration"] = p["duration"] if p else None
        ep["finished"] = bool(p and p["duration"] and p["seconds"] >= p["duration"] * FINISHED_RATIO)
        if p and p["updated_at"] >= latest:
            latest = p["updated_at"]
            target = episodes[index + 1] if ep["finished"] and index + 1 < len(episodes) else ep
            resume = {"episode_id": target["id"], "label": target["label"]}
    seasons = sorted({e["season"] for e in episodes if e["season"]})
    return {
        **{k: row[k] for k in ("id", "name", "original_name", "kind", "year", "overview", "rating")},
        "genres": [g for g in row["genres"].split("/") if g],
        "poster": f"/api/titles/{title_id}/poster",
        "backdrop": f"/api/titles/{title_id}/backdrop" if row["backdrop"] else "",
        "seasons": seasons,
        "episodes": episodes,
        "resume": resume or ({"episode_id": episodes[0]["id"], "label": episodes[0]["label"]} if episodes else None),
        "favorited": favorited,
    }


def _image(row, field: str):
    value = row[field]
    if value.startswith(("http://", "https://")):
        return RedirectResponse(value, status_code=307)
    if value and Path(value).is_file():
        return FileResponse(value, headers={"Cache-Control": "public, max-age=86400"})
    return None


@app.get("/api/titles/{title_id}/poster")
def poster(request: Request, title_id: int):
    with svc(request).db.connect() as db:
        row = _title_row(db, title_id)
    if image := _image(row, "poster"):
        return image
    # 无海报时生成稳定配色的 SVG 占位图
    hue = int(hashlib.sha1(row["name"].encode()).hexdigest()[:4], 16) % 360
    name = html.escape(row["name"].split(" ")[0][:8])
    sub = html.escape(" · ".join(filter(None, [str(row["year"] or ""), row["genres"].split("/")[0]])))
    svg = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 300 450">
<defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1">
<stop offset="0" stop-color="hsl({hue},45%,30%)"/><stop offset="1" stop-color="hsl({(hue + 40) % 360},55%,12%)"/>
</linearGradient></defs><rect width="300" height="450" fill="url(#g)"/>
<text x="24" y="380" fill="#fff" font-family="system-ui,'Microsoft YaHei',sans-serif" font-size="34" font-weight="700">{name}</text>
<text x="24" y="414" fill="rgba(255,255,255,.7)" font-family="system-ui,'Microsoft YaHei',sans-serif" font-size="18">{sub}</text>
</svg>"""
    return Response(svg, media_type="image/svg+xml", headers={"Cache-Control": "public, max-age=3600"})


@app.get("/api/titles/{title_id}/backdrop")
def backdrop(request: Request, title_id: int):
    with svc(request).db.connect() as db:
        row = _title_row(db, title_id)
    return _image(row, "backdrop") or Response(status_code=404)


# ---------- 播放 ----------

def _episode(db, episode_id: int):
    row = db.execute(
        """SELECT e.*, t.name, s.path AS source_path, s.kind AS source_kind
             FROM episode e JOIN title t ON t.id=e.title_id JOIN source s ON s.id=e.source_id
            WHERE e.id=?""", (episode_id,)).fetchone()
    if row is None:
        raise HTTPException(404, "剧集不存在")
    return row


@app.get("/api/episodes/{episode_id}")
def episode_info(request: Request, episode_id: int):
    """播放信息。桌面端可直接拿 address + resume 交给 mpv。"""
    services = svc(request)
    with services.db.connect() as db:
        row = _episode(db, episode_id)
        p = _progress_map(db, [row["progress_key"]], services).get(row["progress_key"])
        siblings = [r[0] for r in db.execute(
            "SELECT id FROM episode WHERE title_id=? ORDER BY sort_key", (row["title_id"],))]
    i = siblings.index(episode_id)
    remote = row["address"].startswith(("http://", "https://"))
    return {
        "id": episode_id, "title_id": row["title_id"], "name": row["name"], "label": row["label"],
        "address": row["address"],
        "stream": f"/api/episodes/{episode_id}/stream",
        # 片源不支持跨域时，前端自动改走同源中继
        "relay": f"/api/episodes/{episode_id}/relay.m3u8" if remote else None,
        "type": "hls" if remote and ".m3u8" in row["address"].lower() else ("remote" if remote else "file"),
        "resume": 0 if not p or _finished(p) else p["seconds"],  # 看完的集重看从头开始
        "duration": p["duration"] if p else None,
        "previous": siblings[i - 1] if i > 0 else None,
        "next": siblings[i + 1] if i + 1 < len(siblings) else None,
    }


@app.get("/api/episodes/{episode_id}/stream")
def stream(request: Request, episode_id: int):
    with svc(request).db.connect() as db:
        row = _episode(db, episode_id)
    address = row["address"]
    if address.startswith(("http://", "https://")):
        return RedirectResponse(address, status_code=307)
    file = Path(address).resolve()
    root = Path(row["source_path"]).resolve()
    root = root.parent if row["source_kind"] == "playlist" else root
    # 只允许读取已登记来源目录下的文件，防止路径穿越
    if not file.is_relative_to(root) or not file.is_file():
        raise HTTPException(404, "视频文件不存在或已移动，请重新扫描来源")
    return FileResponse(file)  # Starlette 自动处理 Range 请求，支持拖动


@app.get("/api/episodes/{episode_id}/relay.m3u8")
async def relay_episode(request: Request, episode_id: int):
    with svc(request).db.connect() as db:
        address = _episode(db, episode_id)["address"]
    if not address.startswith(("http://", "https://")):
        raise HTTPException(400, "本地文件无需中继")
    return await svc(request).relay.fetch(address)


@app.get("/api/online/clean/{playlist_id}.m3u8")
def serve_clean_playlist(request: Request, playlist_id: str):
    playlist = svc(request).clean_playlist(playlist_id)
    if playlist is None:
        raise HTTPException(404, "过滤后的播放清单已过期")
    return Response(
        playlist,
        media_type="application/vnd.apple.mpegurl",
        headers={"Cache-Control": "no-store"},
    )


@app.get("/api/relay")
async def relay(request: Request, u: str = Query(max_length=4000), s: str = Query(max_length=64)):
    relay = svc(request).relay
    relay.verify(u, s)
    return await relay.fetch(u, request.headers.get("range"))


class ProgressIn(BaseModel):
    seconds: float = Field(ge=0)
    duration: float | None = Field(None, ge=0)


class OnlineHistoryIn(BaseModel):
    work_id: str = Field(min_length=1, max_length=40)
    name: str = Field(min_length=1, max_length=240)
    poster: str = Field("", max_length=1000)
    line_id: str = Field("", max_length=64)
    episode_label: str = Field("", max_length=120)
    progress_key: str = Field("", max_length=500)
    seconds: float = Field(ge=0)
    duration: float | None = Field(None, ge=0)


@app.put("/api/online/history", status_code=204)
def save_online_history(request: Request, body: OnlineHistoryIn):
    if not math.isfinite(body.seconds):
        raise HTTPException(422, "进度无效")
    duration = body.duration if body.duration is not None and math.isfinite(body.duration) else None
    watched = 1 if duration and body.seconds >= duration * FINISHED_RATIO else 0
    now = time.time()
    services = svc(request)
    with services.db.write_lock, services.db.connect() as db:
        db.execute(
            """INSERT INTO online_history
               (work_id, name, poster, line_id, episode_label, progress_key, seconds, duration, updated_at)
               VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
               ON CONFLICT(work_id) DO UPDATE SET
                 name=excluded.name,
                 poster=CASE WHEN excluded.poster != '' THEN excluded.poster ELSE online_history.poster END,
                 line_id=excluded.line_id,
                 episode_label=excluded.episode_label,
                 progress_key=excluded.progress_key,
                 seconds=excluded.seconds,
                 duration=COALESCE(excluded.duration, online_history.duration),
                 updated_at=excluded.updated_at""",
            (body.work_id, body.name, body.poster, body.line_id, body.episode_label,
             body.progress_key, body.seconds, duration, now),
        )
        if body.progress_key:
            db.execute(
                """INSERT INTO online_episode_state
                   (progress_key, work_id, episode_label, seconds, duration, watched, updated_at)
                   VALUES (?, ?, ?, ?, ?, ?, ?)
                   ON CONFLICT(progress_key) DO UPDATE SET
                     episode_label=CASE WHEN excluded.episode_label != '' THEN excluded.episode_label ELSE online_episode_state.episode_label END,
                     seconds=excluded.seconds,
                     duration=COALESCE(excluded.duration, online_episode_state.duration),
                     watched=CASE WHEN excluded.watched = 1 THEN 1
                                  WHEN excluded.seconds >= 5 THEN 0
                                  ELSE online_episode_state.watched END,
                     updated_at=excluded.updated_at""",
                (body.progress_key, body.work_id, body.episode_label, body.seconds, duration, watched, now),
            )
    return Response(status_code=204)


class OnlineWatchedIn(BaseModel):
    work_id: str = Field(min_length=1, max_length=40)
    progress_key: str = Field(min_length=1, max_length=500)
    previous_keys: list[str] = Field(default_factory=list, max_length=30)
    episode_label: str = Field("", max_length=120)
    watched: bool
    duration: float | None = Field(None, ge=0)


@app.put("/api/online/episodes/watched", status_code=204)
def set_online_episode_watched(request: Request, body: OnlineWatchedIn):
    """手动切换在线单集的已看/未看状态（同步清零桌面端续播点，重播从头开始）。"""
    duration = body.duration if body.duration is not None and math.isfinite(body.duration) else None
    now = time.time()
    services = svc(request)
    keys = {body.progress_key, *(k for k in body.previous_keys if k)}
    with services.db.write_lock, services.db.connect() as db:
        db.execute(
            """INSERT INTO online_episode_state
               (progress_key, work_id, episode_label, seconds, duration, watched, updated_at)
               VALUES (?, ?, ?, 0, ?, ?, ?)
               ON CONFLICT(progress_key) DO UPDATE SET
                 episode_label=CASE WHEN excluded.episode_label != '' THEN excluded.episode_label ELSE online_episode_state.episode_label END,
                 seconds=0,
                 duration=COALESCE(excluded.duration, online_episode_state.duration),
                 watched=excluded.watched,
                 updated_at=excluded.updated_at""",
            (body.progress_key, body.work_id, body.episode_label, duration, 1 if body.watched else 0, now),
        )
        services.desktop_progress.reset(keys)
        row = db.execute(
            "SELECT progress_key, duration FROM online_history WHERE work_id=?",
            (body.work_id,),
        ).fetchone()
        if row and row["progress_key"] in keys:
            target_duration = row["duration"] or duration or (1.0 if body.watched else None)
            target_seconds = target_duration if (body.watched and target_duration) else 0.0
            db.execute(
                "UPDATE online_history SET seconds=?, duration=COALESCE(?, duration), updated_at=? WHERE work_id=?",
                (target_seconds, target_duration, now, body.work_id),
            )
    return Response(status_code=204)


def _remaining_minutes(seconds: float, duration: float | None, finished: bool) -> int | None:
    if finished or not duration or duration <= 0:
        return None
    left = max(0.0, duration - seconds)
    return max(1, int(round(left / 60))) if left >= 30 else None


@app.get("/api/history")
def watch_history(request: Request, limit: int = Query(60, ge=1, le=120)):
    """返回合并后的全部观看记录（在线 + 本地），供独立「记录」页展示。"""
    services = svc(request)
    with services.db.connect() as db:
        local_rows = db.execute(
            """SELECT p.*, e.id AS episode_id, e.label, e.title_id, t.name
                 FROM progress p JOIN episode e ON e.progress_key = p.progress_key
                 JOIN title t ON t.id = e.title_id
                ORDER BY p.updated_at DESC LIMIT ?""",
            (limit * 2,),
        ).fetchall()
        online_rows = db.execute(
            "SELECT * FROM online_history ORDER BY updated_at DESC LIMIT ?",
            (limit,),
        ).fetchall()
    entries, seen_local = [], set()
    for r in local_rows:
        if r["title_id"] in seen_local:
            continue
        seen_local.add(r["title_id"])
        done = bool(r["duration"] and r["seconds"] >= r["duration"] * FINISHED_RATIO)
        entries.append((r["updated_at"], {
            "kind": "local",
            "title_id": r["title_id"],
            "name": r["name"],
            "episode_id": r["episode_id"],
            "label": r["label"],
            "seconds": r["seconds"],
            "duration": r["duration"],
            "finished": done,
            "remaining_minutes": _remaining_minutes(r["seconds"], r["duration"], done),
            "poster": f"/api/titles/{r['title_id']}/poster",
            "updated_at": r["updated_at"],
        }))
    for r in online_rows:
        done = bool(r["duration"] and r["seconds"] >= r["duration"] * FINISHED_RATIO)
        entries.append((r["updated_at"], {
            "kind": "online",
            "work_id": r["work_id"],
            "name": r["name"],
            "line_id": r["line_id"],
            "label": r["episode_label"],
            "seconds": r["seconds"],
            "duration": r["duration"],
            "finished": done,
            "remaining_minutes": _remaining_minutes(r["seconds"], r["duration"], done),
            "poster": r["poster"],
            "updated_at": r["updated_at"],
        }))
    entries.sort(key=lambda pair: pair[0], reverse=True)
    return {"items": [item for _, item in entries[:limit]]}


@app.delete("/api/online/history/{work_id}", status_code=204)
def delete_online_history(request: Request, work_id: str):
    """移除单部在线影片的观看记录与单集已看/续播状态。"""
    services = svc(request)
    with services.db.write_lock, services.db.connect() as db:
        keys = {
            row[0]
            for row in db.execute(
                "SELECT progress_key FROM online_history WHERE work_id=? AND progress_key != '' "
                "UNION SELECT progress_key FROM online_episode_state WHERE work_id=?",
                (work_id, work_id),
            )
            if row[0]
        }
        db.execute("DELETE FROM online_history WHERE work_id=?", (work_id,))
        db.execute("DELETE FROM online_episode_state WHERE work_id=?", (work_id,))
        if keys:
            services.desktop_progress.reset(keys)
    return Response(status_code=204)


@app.delete("/api/history", status_code=204)
def clear_all_history(request: Request):
    """清空全部在线与本地观看记录及续播点。"""
    services = svc(request)
    with services.db.write_lock, services.db.connect() as db:
        keys = {
            row[0]
            for row in db.execute(
                "SELECT progress_key FROM progress "
                "UNION SELECT progress_key FROM online_history WHERE progress_key != '' "
                "UNION SELECT progress_key FROM online_episode_state"
            )
            if row[0]
        }
        db.execute("DELETE FROM progress")
        db.execute("DELETE FROM online_history")
        db.execute("DELETE FROM online_episode_state")
        if keys:
            services.desktop_progress.reset(keys)
    return Response(status_code=204)


def _favorite_items(db, limit: int = 120) -> list[dict]:
    rows = db.execute(
        """SELECT f.*, t.id AS local_exists, t.name AS local_name, t.rating AS local_rating,
                  t.year AS local_year, t.kind AS local_kind
             FROM favorite f
        LEFT JOIN title t ON f.kind = 'local' AND t.id = f.title_id
            ORDER BY f.created_at DESC
            LIMIT ?""",
        (limit,),
    ).fetchall()
    items = []
    for r in rows:
        if r["kind"] == "local":
            if r["local_exists"] is None:
                continue
            status = r["status"] or " · ".join(
                str(part) for part in (r["local_year"], "剧集" if r["local_kind"] == "series" else "电影") if part
            )
            items.append({
                "fav_key": r["fav_key"],
                "kind": "local",
                "title_id": r["title_id"],
                "name": r["local_name"] or r["name"],
                "poster": f"/api/titles/{r['title_id']}/poster",
                "status": status,
                "rating": r["local_rating"] if r["local_rating"] is not None else r["rating"],
                "created_at": r["created_at"],
            })
        else:
            items.append({
                "fav_key": r["fav_key"],
                "kind": "online",
                "work_id": r["work_id"],
                "name": r["name"],
                "poster": r["poster"],
                "status": r["status"],
                "rating": r["rating"],
                "line_id": r["line_id"],
                "created_at": r["created_at"],
            })
    return items


class FavoriteIn(BaseModel):
    kind: Literal["online", "local"]
    work_id: str = Field("", max_length=40)
    title_id: int | None = Field(None, ge=1)
    name: str = Field(min_length=1, max_length=240)
    poster: str = Field("", max_length=1000)
    status: str = Field("", max_length=120)
    rating: float | None = Field(None, ge=0, le=10)
    line_id: str = Field("", max_length=64)


@app.get("/api/favorites")
def list_favorites(request: Request, limit: int = Query(120, ge=1, le=300)):
    """返回全部收藏影片（在线 + 本地），按收藏时间倒序排列。"""
    services = svc(request)
    with services.db.connect() as db:
        return {"items": _favorite_items(db, limit=limit)}


@app.put("/api/favorites")
def save_favorite(request: Request, body: FavoriteIn):
    """收藏单部在线或本地影片。"""
    if body.kind == "online":
        ref = body.work_id.strip()
        if not ref:
            raise HTTPException(422, "缺少在线影片编号")
        fav_key, work_id, title_id = f"online:{ref}", ref, None
    else:
        if not body.title_id:
            raise HTTPException(422, "缺少本地片目编号")
        fav_key, work_id, title_id = f"local:{body.title_id}", "", body.title_id
    rating = body.rating if body.rating is not None and math.isfinite(body.rating) and body.rating > 0 else None
    now = time.time()
    services = svc(request)
    with services.db.write_lock, services.db.connect() as db:
        if body.kind == "local":
            _title_row(db, title_id)
        db.execute(
            """INSERT INTO favorite
               (fav_key, kind, work_id, title_id, name, poster, status, rating, line_id, created_at)
               VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
               ON CONFLICT(fav_key) DO UPDATE SET
                 name=excluded.name,
                 poster=CASE WHEN excluded.poster != '' THEN excluded.poster ELSE favorite.poster END,
                 status=CASE WHEN excluded.status != '' THEN excluded.status ELSE favorite.status END,
                 rating=COALESCE(excluded.rating, favorite.rating),
                 line_id=CASE WHEN excluded.line_id != '' THEN excluded.line_id ELSE favorite.line_id END,
                 created_at=excluded.created_at""",
            (fav_key, body.kind, work_id, title_id, body.name.strip(), body.poster, body.status, rating, body.line_id, now),
        )
    return {"favorited": True, "fav_key": fav_key}


@app.delete("/api/favorites/{kind}/{ref}", status_code=204)
def delete_favorite(request: Request, kind: Literal["online", "local"], ref: str):
    """取消单部影片收藏。"""
    ref = ref.strip()
    if not ref or len(ref) > 40:
        raise HTTPException(422, "收藏标识无效")
    services = svc(request)
    with services.db.write_lock, services.db.connect() as db:
        db.execute("DELETE FROM favorite WHERE fav_key=?", (f"{kind}:{ref}",))
    return Response(status_code=204)


@app.delete("/api/favorites", status_code=204)
def clear_all_favorites(request: Request):
    """清空全部收藏影片。"""
    services = svc(request)
    with services.db.write_lock, services.db.connect() as db:
        db.execute("DELETE FROM favorite")
    return Response(status_code=204)


@app.put("/api/episodes/{episode_id}/progress", status_code=204)
def save_progress(request: Request, episode_id: int, body: ProgressIn):
    if not math.isfinite(body.seconds):
        raise HTTPException(422, "进度无效")
    services = svc(request)
    with services.db.write_lock:
        with services.db.connect() as db:
            row = _episode(db, episode_id)
            db.execute(
                """INSERT INTO progress (progress_key, seconds, duration, updated_at) VALUES (?, ?, ?, ?)
                   ON CONFLICT(progress_key) DO UPDATE SET seconds=excluded.seconds,
                     duration=COALESCE(excluded.duration, progress.duration), updated_at=excluded.updated_at""",
                (row["progress_key"], body.seconds, body.duration, time.time()))
        finished = _finished({"seconds": body.seconds, "duration": body.duration})
        services.desktop_progress.save(row["progress_key"], 0 if finished else body.seconds)  # 桌面端同步续播
    return Response(status_code=204)


@app.delete("/api/titles/{title_id}/progress", status_code=204)
def clear_progress(request: Request, title_id: int):
    """清除影片各集在片库和桌面播放器中的续播进度。"""
    services = svc(request)
    with services.db.write_lock, services.db.connect() as db:
        episodes = db.execute(
            "SELECT progress_key, address FROM episode WHERE title_id=?", (title_id,),
        ).fetchall()
        services.desktop_progress.reset({key for episode in episodes for key in episode if key})
        db.execute("DELETE FROM progress WHERE progress_key IN "
                   "(SELECT progress_key FROM episode WHERE title_id=?)", (title_id,))
    return Response(status_code=204)


# ---------- 来源管理 ----------

class SourceIn(BaseModel):
    path: str = Field(min_length=1, max_length=1000)
    name: str = Field("", max_length=60)


@app.get("/api/sources")
def list_sources(request: Request):
    with svc(request).db.connect() as db:
        return [dict(r) for r in db.execute("SELECT * FROM source ORDER BY name")]


@app.post("/api/sources", status_code=201)
def add_source(request: Request, body: SourceIn):
    path = Path(body.path.strip().strip('"')).expanduser()
    if path.is_dir():
        kind = "folder"
    elif path.is_file() and path.suffix.casefold() in {".m3u", ".m3u8"}:
        kind = "playlist"
    else:
        raise HTTPException(422, "请填写存在的视频文件夹，或 M3U / M3U8 片库文件路径")
    path = path.resolve()
    services = svc(request)
    with services.db.connect() as db:
        if db.execute("SELECT 1 FROM source WHERE path=?", (str(path),)).fetchone():
            raise HTTPException(409, "这个来源已经添加过了")
        cursor = db.execute("INSERT INTO source (kind, path, name) VALUES (?, ?, ?)",
                            (kind, str(path), body.name.strip() or path.stem or str(path)))
        source_id = cursor.lastrowid
    services.indexer.schedule(source_id)
    return {"id": source_id, "kind": kind}


@app.post("/api/sources/{source_id}/scan", status_code=202)
def rescan(request: Request, source_id: int):
    svc(request).indexer.schedule(source_id)
    return {"ok": True}


@app.delete("/api/sources/{source_id}", status_code=204)
def remove_source(request: Request, source_id: int):
    services = svc(request)
    with services.db.write_lock, services.db.connect() as db:
        db.execute("DELETE FROM source WHERE id=?", (source_id,))
        db.execute("DELETE FROM title WHERE id NOT IN (SELECT DISTINCT title_id FROM episode)")
    return Response(status_code=204)


# ---------- 桌面原生外壳内部接口（受 Bearer Token 保护） ----------

class DesktopExtractMediaIn(BaseModel):
    html: str = Field(min_length=1, max_length=1_200_000)


class DesktopProbeStreamIn(BaseModel):
    url: str = Field(min_length=1, max_length=2000)
    skip_ads: bool = True
    forced_variant_url: str = Field("", max_length=2000)
    is_preferred: bool = False
    has_pending_4k_hint: bool = False
    register_clean: bool = True


class DesktopMarqueeDetectIn(BaseModel):
    width: int = Field(ge=64, le=1024)
    height: int = Field(ge=48, le=1024)
    stride: int | None = Field(None, ge=192, le=4096)
    rgb_base64: str = Field(min_length=16, max_length=2_000_000)
    mode: str = Field("auto", max_length=32)
    osd_dims: dict | None = None


class DesktopMarqueeActionIn(BaseModel):
    mode: str = Field("auto", max_length=32)
    detected: bool = False
    top_pct: float = Field(0.0, ge=0.0, le=0.5)
    bottom_pct: float = Field(0.0, ge=0.0, le=0.5)
    has_bottom_bar: bool = False
    osd_dims: dict | None = None


class DesktopResumeQueryIn(BaseModel):
    key: str = Field(min_length=1, max_length=1000)
    previous_keys: list[str] = Field(default_factory=list, max_length=30)


class DesktopResumeSaveIn(BaseModel):
    key: str = Field(min_length=1, max_length=1000)
    seconds: float = Field(ge=0.0)


@app.get("/api/desktop/playback-title/{ref}")
def desktop_playback_title(request: Request, ref: str):
    details = svc(request).playback_title(ref)
    if details is None:
        raise HTTPException(404, "剧集列表已过期，请刷新详情后重新选集。")
    return {
        "title": asdict(details.title),
        "lines": [
            {
                "id": line.id,
                "name": line.name,
                "quality_hint": stream_prober.line_name_quality_hint(line.name),
                "episodes": [{**asdict(ep), "label": ep.label} for ep in line.episodes],
            }
            for line in details.lines
        ],
    }


@app.post("/api/desktop/extract-media")
def desktop_extract_media(body: DesktopExtractMediaIn):
    try:
        address = exposed_media(body.html)
    except OnlineCatalogError as exc:
        raise HTTPException(422, str(exc)) from exc
    return {"url": address}


@app.post("/api/desktop/probe-stream")
def desktop_probe_stream(request: Request, body: DesktopProbeStreamIn):
    services = svc(request)
    source_url = stream_prober.sanitize_url(body.url)
    target_url = stream_prober.sanitize_url(body.forced_variant_url) if body.forced_variant_url else source_url
    probe = stream_prober.probe_stream(target_url)

    clean_playlist_path = ""
    ad_removed_blocks = 0
    ad_removed_seconds = 0.0
    ad_summary = ""
    if body.skip_ads:
        filtered = None
        if probe.playable and probe.media_text and not probe.has_separate_audio:
            filtered = hls_adfilter.filter_prefetched_m3u8(probe.media_text, probe.media_url)
        elif not probe.playable:
            parsed = urlsplit(target_url)
            if parsed.scheme in {"http", "https"} and ".m3u8" in parsed.path.lower():
                filtered = hls_adfilter.prepare_clean_playlist(target_url, timeout=4.0)
        if filtered is not None and filtered.removed_blocks > 0:
            ad_removed_blocks = filtered.removed_blocks
            ad_removed_seconds = round(float(filtered.removed_seconds), 1)
            ad_summary = f"已过滤 {ad_removed_blocks} 段插播广告（约 {max(1, round(ad_removed_seconds))} 秒）"
            if body.register_clean:
                playlist_id = services.register_clean_playlist(filtered.playlist)
                token_qs = f"?token={quote(TOKEN, safe='')}" if TOKEN else ""
                clean_playlist_path = f"/api/online/clean/{playlist_id}.m3u8{token_qs}"

    score = list(stream_prober.score_probe(probe, is_preferred=body.is_preferred))
    fast_top = stream_prober.is_fast_top_quality(probe, has_pending_4k_hint=body.has_pending_4k_hint)
    return {
        "source_url": source_url,
        "play_url": probe.play_url,
        "media_url": probe.media_url,
        "clean_playlist_path": clean_playlist_path,
        "variants": [asdict(v) for v in probe.variants],
        "width": probe.width,
        "height": probe.height,
        "codec": probe.codec,
        "quality_tier": probe.quality_tier,
        "quality_label": probe.quality_label,
        "ttfb_ms": probe.ttfb_ms,
        "speed_kbps": probe.speed_kbps,
        "playlist_ms": probe.playlist_ms,
        "total_ms": probe.total_ms,
        "playable": probe.playable,
        "has_separate_audio": probe.has_separate_audio,
        "error": probe.error,
        "score": score,
        "fast_top_quality": fast_top,
        "summary": stream_prober.format_probe_summary(probe),
        "ad_removed_blocks": ad_removed_blocks,
        "ad_removed_seconds": ad_removed_seconds,
        "ad_summary": ad_summary,
    }


def _marquee_action_payload(
    mode: str,
    detection: marquee_shield.MarqueeDetection | None,
    osd_dims: dict | None,
) -> dict:
    action_kind, top_pct, bottom_pct = marquee_shield.compute_shield_action(mode, detection)
    overlay = None
    video_crop = ""
    summary = ""
    if action_kind == "crop":
        video_crop = marquee_shield.build_video_crop(top_pct, bottom_pct)
        summary = f"已裁去黑边（{round(top_pct * 100)}%）"
    elif action_kind == "mask":
        overlay = marquee_shield.build_top_mask_overlay(osd_dims, top_pct)
        summary = f"已遮盖顶部跑马灯（{round(top_pct * 100)}%）"
    return {
        "action_kind": action_kind,
        "top_pct": top_pct,
        "bottom_pct": bottom_pct,
        "video_crop": video_crop,
        "overlay": overlay,
        "clear_overlay": marquee_shield.build_clear_mask_overlay(),
        "summary": summary,
    }


@app.post("/api/desktop/marquee-detect")
def desktop_marquee_detect(body: DesktopMarqueeDetectIn):
    try:
        raw = base64.b64decode(body.rgb_base64, validate=True)
    except (ValueError, TypeError) as exc:
        raise HTTPException(422, "图像数据无效") from exc
    detection = marquee_shield.detect_top_marquee_rgb(raw, body.width, body.height, body.stride)
    action = _marquee_action_payload(body.mode, detection if detection.detected else None, body.osd_dims)
    return {
        "detection": asdict(detection),
        "action": action,
    }


@app.post("/api/desktop/marquee-action")
def desktop_marquee_action(body: DesktopMarqueeActionIn):
    detection = (
        marquee_shield.MarqueeDetection(
            detected=True,
            top_pct=body.top_pct,
            bottom_pct=body.bottom_pct,
            has_bottom_bar=body.has_bottom_bar,
        )
        if body.detected
        else None
    )
    return _marquee_action_payload(body.mode, detection, body.osd_dims)


@app.post("/api/desktop/resume/query")
def desktop_resume_query(request: Request, body: DesktopResumeQueryIn):
    seconds = svc(request).desktop_progress.position(body.key, tuple(body.previous_keys))
    return {"seconds": float(seconds)}


@app.put("/api/desktop/resume", status_code=204)
def desktop_resume_save(request: Request, body: DesktopResumeSaveIn):
    if not math.isfinite(body.seconds):
        raise HTTPException(422, "进度无效")
    svc(request).desktop_progress.save(body.key, body.seconds)
    return Response(status_code=204)


@app.post("/api/desktop/clear-clean-playlists", status_code=204)
def desktop_clear_clean_playlists(request: Request):
    svc(request).clear_clean_playlists()
    gc.collect()
    return Response(status_code=204)


app.mount("/", StaticFiles(directory=STATIC, html=True), name="static")
