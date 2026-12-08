"""HLS 片库后端：FastAPI + SQLite（FTS5）。

运行：  .venv\\Scripts\\python.exe -m server
环境变量：
  HLS_HOST / HLS_PORT   监听地址，默认 127.0.0.1:8765（只对本机开放）
  HLS_DATA_DIR          数据目录，默认项目下 data/，与桌面端共用续播进度
  HLS_TOKEN             设置后开启访问令牌（局域网共享时务必设置）
"""
import hashlib
import hmac
import html
import json
import logging
import math
import os
import secrets
import time
from collections import Counter
from contextlib import asynccontextmanager
from dataclasses import asdict
from pathlib import Path
from threading import Lock
from typing import Literal

from fastapi import FastAPI, HTTPException, Query, Request
from fastapi.responses import FileResponse, JSONResponse, RedirectResponse, Response
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field

from keke_online import BASE_URL, OnlineCatalogError, OnlineDetails, catalog_page, online_details, recommendations, search_titles
from media_catalog import MediaItem
from resume_store import ResumeStore

from .db import Database
from .indexer import Indexer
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
        self.db = Database(data_dir / "library.sqlite3")
        self.indexer = Indexer(self.db)
        self.search = SearchEngine(self.db)
        self.desktop_progress = ResumeStore(data_dir / "progress.sqlite3")
        self.relay = Relay(data_dir)
        self.playback_titles: dict[str, OnlineDetails] = {}
        self.playback_lock = Lock()

    def remember_playback_title(self, details: OnlineDetails) -> str:
        # 播放页与片库服务在同一进程，传递引用可复用同一份线路列表。
        ref = secrets.token_urlsafe(18)
        with self.playback_lock:
            self.playback_titles[ref] = details
            if len(self.playback_titles) > 24:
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
                    or request.cookies.get("hls_token", ""))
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
    page: int = Query(1, ge=1, le=10000),
):
    """返回分类影片、片源提供的筛选选项和翻页状态。"""
    try:
        result = catalog_page(category, genre, region, year, page)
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
    return {
        **asdict(details.title),
        "source_url": show.address,
        "playback_ref": services.remember_playback_title(details) if playback and selected else "",
        "line_id": selected.id if selected else "",
        "resume_index": resume_index,
        "lines": [{"id": item.id, "name": item.name, "episode_count": len(item.episodes)} for item in details.lines],
        "episodes": [asdict(item) for item in episodes],
        "positions": services.desktop_progress.positions((item.progress_key or item.address, *item.previous_addresses)
                                                         for item in episodes),
    }


@app.get("/api/search/suggest")
def suggest(request: Request, q: str = Query("", max_length=80), limit: int = Query(8, ge=1, le=20)):
    """边输边搜：轻量结果 + 高亮区间；空查询返回热门搜索词。"""
    return svc(request).search.suggest(q, limit)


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
    continuing, seen = [], set()
    for r in rows:
        if r["title_id"] in seen:
            continue
        seen.add(r["title_id"])
        done = r["duration"] and r["seconds"] >= r["duration"] * FINISHED_RATIO
        continuing.append({
            "title_id": r["title_id"], "name": r["name"], "episode_id": r["episode_id"],
            "label": r["label"], "seconds": r["seconds"], "duration": r["duration"], "finished": bool(done),
            "poster": f"/api/titles/{r['title_id']}/poster",
            "updated_at": r["updated_at"],
        })
    everything = engine.search("", sort="added", limit=200, log_query=False)
    genres = [g["value"] for g in everything["facets"]["genre"] if g["count"] >= 2][:6]  # 太稀疏的题材不单独成行
    rows_by_genre = [
        {"genre": g, "items": engine.search("", genre=g, sort="rating", limit=18, log_query=False)["items"]}
        for g in genres
    ]
    featured = max(everything["items"], key=lambda t: (t["rating"] or 0, t["year"] or 0), default=None)
    return {
        "featured": featured,
        "continue": continuing[:12],
        "online_continue": services.desktop_progress.recent_online(),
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


@app.get("/api/relay")
async def relay(request: Request, u: str = Query(max_length=4000), s: str = Query(max_length=64)):
    relay = svc(request).relay
    relay.verify(u, s)
    return await relay.fetch(u, request.headers.get("range"))


class ProgressIn(BaseModel):
    seconds: float = Field(ge=0)
    duration: float | None = Field(None, ge=0)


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


app.mount("/", StaticFiles(directory=STATIC, html=True), name="static")
