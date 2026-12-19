"""在线影片静默影院元数据增强器（基于 TMDB v3 API）。

与 Apple TV 端 OnlineMetadataEnricher 保持一致：
- 仅在配置了 TMDB API Key 时后台静默补齐高清宽屏背景图、透明 ClearLogo、
  TMDB 评分/分级/时长/类型、16:9 单集剧照与简介，以及演职员圆形头像。
- 未配置 Key、未匹配或网络受限时静默返回 available=False，绝不阻塞主流程。
"""
import json
import logging
import os
import re
import ssl
import time
import unicodedata
from collections import OrderedDict
from collections.abc import Sequence
from pathlib import Path
from threading import Event, Lock

import httpx

log = logging.getLogger("hls.tmdb")
# 避免 httpx 默认 INFO 日志把查询参数里的 api_key 写入本地 app.log
logging.getLogger("httpx").setLevel(logging.WARNING)
logging.getLogger("httpcore").setLevel(logging.WARNING)

TMDB_API_BASES = (
    "https://api.themoviedb.org/3",
    "https://api.tmdb.org/3",
)
TMDB_IMAGE_BASE = "https://image.tmdb.org/t/p"
REQUEST_TIMEOUT = 6
CACHE_TTL = 7 * 24 * 3600
MISS_CACHE_TTL = 300
CACHE_LIMIT = 200
USER_AGENT = "ATP-Desktop/1.3 (https://github.com/893268818-cloud/ATP-Open)"

_CN_SEASONS = (
    ("第十二季", 12), ("第十一季", 11), ("第十季", 10), ("第九季", 9),
    ("第八季", 8), ("第七季", 7), ("第六季", 6), ("第五季", 5),
    ("第四季", 4), ("第三季", 3), ("第二季", 2), ("第一季", 1),
)
_SEASON_RE = re.compile(r"(?:第\s*(\d{1,2})\s*季|season\s*(\d{1,2})|\bS(\d{1,2})\b)", re.I)
_NOISE_RE = re.compile(
    r"[\(（\[]?\s*(?:英文版|英语版|英語版|国语版|粤语版|日语版|原声版|中字|双语|完整版|未删减版|高清版|修复版|剧场版|english)\s*[\)）\]]?",
    re.I,
)
_YEAR_RE = re.compile(r"(?<!\d)(19\d{2}|20\d{2})(?!\d)")
_DATE_EP_RE = re.compile(r"\d{6,8}")
_EP_PATTERNS = (
    re.compile(r"第\s*0*(\d{1,4})\s*[集话話]"),
    re.compile(r"(?:^|\b)ep?\s*0*(\d{1,4})\b", re.I),
    re.compile(r"^0*(\d{1,4})$"),
)

_cache: OrderedDict[tuple[str, str, int], tuple[float, dict]] = OrderedDict()
_cache_lock = Lock()
_disk_loaded_paths: set[str] = set()
_inflight: dict[tuple[str, str, int], list] = {}
_client_lock = Lock()
_tmdb_proxy_client: httpx.Client | None = None
_tmdb_direct_client: httpx.Client | None = None


def _tmdb_client(*, direct: bool = False) -> httpx.Client:
    global _tmdb_proxy_client, _tmdb_direct_client
    with _client_lock:
        if direct:
            if _tmdb_direct_client is None:
                _tmdb_direct_client = httpx.Client(
                    timeout=REQUEST_TIMEOUT,
                    follow_redirects=True,
                    trust_env=False,
                    headers={"User-Agent": USER_AGENT, "Accept": "application/json"},
                    limits=httpx.Limits(max_connections=8, max_keepalive_connections=4, keepalive_expiry=90.0),
                )
            return _tmdb_direct_client
        if _tmdb_proxy_client is None:
            _tmdb_proxy_client = httpx.Client(
                timeout=REQUEST_TIMEOUT,
                follow_redirects=True,
                trust_env=True,
                headers={"User-Agent": USER_AGENT, "Accept": "application/json"},
                limits=httpx.Limits(max_connections=8, max_keepalive_connections=4, keepalive_expiry=90.0),
            )
        return _tmdb_proxy_client


def _disk_cache_path(data_dir: Path | None) -> Path | None:
    return (data_dir / "tmdb-cache.json") if data_dir is not None else None


def _load_disk_cache(data_dir: Path | None):
    path = _disk_cache_path(data_dir)
    if path is None:
        return
    key_str = str(path)
    with _cache_lock:
        if key_str in _disk_loaded_paths:
            return
        _disk_loaded_paths.add(key_str)
    if not path.is_file():
        return
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(raw, dict):
            return
        now_wall = time.time()
        loaded = []
        for entry_key, entry in raw.items():
            if not isinstance(entry, dict):
                continue
            expires_at = float(entry.get("expires_at") or 0)
            payload = entry.get("payload")
            if expires_at > now_wall and isinstance(payload, dict):
                parts = entry_key.split("\x1f")
                if len(parts) == 3:
                    loaded.append(((parts[0], parts[1], int(parts[2])), expires_at, payload))
        with _cache_lock:
            for ck, exp, payload in loaded[-CACHE_LIMIT:]:
                if ck not in _cache:
                    _cache[ck] = (exp, payload)
            while len(_cache) > CACHE_LIMIT:
                _cache.popitem(last=False)
    except (OSError, ValueError):
        pass


def _save_disk_cache(data_dir: Path | None):
    path = _disk_cache_path(data_dir)
    if path is None:
        return
    now_wall = time.time()
    with _cache_lock:
        snapshot = {
            f"{ck[0]}\x1f{ck[1]}\x1f{ck[2]}": {"expires_at": exp, "payload": payload}
            for ck, (exp, payload) in _cache.items()
            if exp > now_wall and payload.get("available")
        }
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(snapshot, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
        os.replace(tmp, path)
    except OSError:
        pass


def resolve_tmdb_key(data_dir: Path | None = None) -> str:
    if env_key := os.environ.get("ATP_TMDB_API_KEY", "").strip():
        return env_key
    if data_dir is not None:
        settings_file = data_dir / "settings.json"
        if settings_file.is_file():
            try:
                payload = json.loads(settings_file.read_text(encoding="utf-8"))
                if isinstance(payload, dict):
                    key = str(payload.get("tmdb_api_key") or "").strip()
                    if key:
                        return key
            except (OSError, ValueError):
                pass
    return ""


def parse_online_title(raw: str, tags: Sequence[str] = ()) -> tuple[str, int | None, int | None]:
    """剥离在线标题里的季号与语言/版本尾缀，提取干净片名、季号与年份。"""
    name = unicodedata.normalize("NFC", raw or "")
    season: int | None = None
    for token, number in _CN_SEASONS:
        if token in name:
            season = number
            name = name.replace(token, "", 1)
            break
    if season is None and (match := _SEASON_RE.search(name)):
        for group in match.groups():
            if group:
                season = int(group)
                break
        name = name[:match.start()] + name[match.end():]

    name = _NOISE_RE.sub(" ", name)
    name = " ".join(name.split()).strip("-:：()（） ")
    year: int | None = None
    for source in (*tags, raw):
        if match := _YEAR_RE.search(source or ""):
            year = int(match[1])
            break
    return (name or raw.strip(), season, year)


def extract_episode_number(episode_name: str) -> int | None:
    """提取常规分集编号，忽略综艺日期型期号（如第20261125期）。"""
    cleaned = unicodedata.normalize("NFC", (episode_name or "").strip())
    if not cleaned or _DATE_EP_RE.search(cleaned):
        return None
    for pattern in _EP_PATTERNS:
        if match := pattern.search(cleaned):
            number = int(match[1])
            if 0 < number <= 2000:
                return number
    return None


def _tmdb_image(path: str | None, size: str) -> str:
    if not path or not path.startswith("/"):
        return ""
    return f"{TMDB_IMAGE_BASE}/{size}{path}"


def _best_clean_backdrop(images: dict | None, fallback: str | None) -> str | None:
    backdrops = (images or {}).get("backdrops") or []
    if not backdrops:
        return fallback
    clean = [item for item in backdrops if not item.get("iso_639_1") and item.get("file_path")]
    pool = clean or [item for item in backdrops if item.get("file_path")]
    if not pool:
        return fallback
    best = max(pool, key=lambda item: float(item.get("vote_average") or 0))
    return best.get("file_path") or fallback


def _best_clear_logo(images: dict | None) -> str | None:
    logos = [item for item in ((images or {}).get("logos") or []) if item.get("file_path")]
    if not logos:
        return None
    non_svg = [item for item in logos if not str(item["file_path"]).lower().endswith(".svg")]
    pool = non_svg or logos
    lang_rank = {"zh": 3, "en": 2, None: 1, "": 1}
    best = max(
        pool,
        key=lambda item: (
            lang_rank.get((item.get("iso_639_1") or "").lower() or None, 0),
            float(item.get("vote_average") or 0),
        ),
    )
    return best.get("file_path")


def _is_cert_error(exc: BaseException) -> bool:
    seen = set()
    cur = exc
    while cur is not None and id(cur) not in seen:
        seen.add(id(cur))
        if isinstance(cur, ssl.SSLCertVerificationError):
            return True
        cur = getattr(cur, "__cause__", None) or getattr(cur, "__context__", None) or getattr(cur, "reason", None)
    return False


def _tmdb_get(path: str, params: dict[str, str], api_key: str) -> dict | None:
    query = dict(params)
    query["api_key"] = api_key
    query.setdefault("language", "zh-CN")
    clients = (_tmdb_client(direct=False), _tmdb_client(direct=True))
    for base in TMDB_API_BASES:
        url = f"{base}{path}"
        for client in clients:
            try:
                response = client.get(url, params=query)
                if 200 <= response.status_code < 300:
                    return response.json()
                if response.status_code in {401, 404}:
                    return None
                break
            except (httpx.HTTPError, OSError, ValueError) as exc:
                if _is_cert_error(exc):
                    return None
                continue
    return None


def _format_cast(detail: dict) -> list[dict]:
    members = []
    for item in ((detail.get("credits") or {}).get("cast") or [])[:16]:
        name = (item.get("name") or "").strip()
        if not name:
            continue
        members.append({
            "id": item.get("id"),
            "name": name,
            "role": (item.get("character") or "").strip(),
            "avatar": _tmdb_image(item.get("profile_path"), "w235_and_h235_face"),
        })
    return members


def _content_rating(detail: dict) -> str:
    results = (detail.get("content_ratings") or {}).get("results") or []
    for item in results:
        if item.get("iso_3166_1") == "US" and (rating := (item.get("rating") or "").strip()):
            return rating
    for item in results:
        if rating := (item.get("rating") or "").strip():
            return rating
    return ""


def _fetch_tv(query: str, season: int, year: int | None, api_key: str) -> dict | None:
    premiere_year = year if season <= 1 else None
    params = {"query": query, "include_adult": "false"}
    if premiere_year:
        params["first_air_date_year"] = str(premiere_year)
    search = _tmdb_get("/search/tv", params, api_key)
    results = (search or {}).get("results") or []
    if not results and premiere_year:
        search = _tmdb_get("/search/tv", {"query": query, "include_adult": "false"}, api_key)
        results = (search or {}).get("results") or []
    if not results:
        return None
    tmdb_id = results[0].get("id")
    if not tmdb_id:
        return None

    season_key = f"season/{season}"
    detail = _tmdb_get(
        f"/tv/{tmdb_id}",
        {
            "append_to_response": f"credits,content_ratings,images,{season_key}",
            "include_image_language": "zh,en,null",
        },
        api_key,
    )
    if not detail:
        return None
    season_detail = detail.get(season_key)
    if not isinstance(season_detail, dict):
        season_detail = _tmdb_get(f"/tv/{tmdb_id}/season/{season}", {}, api_key)
    episodes = {}
    for ep in (season_detail or {}).get("episodes") or []:
        number = ep.get("episode_number")
        if not isinstance(number, int) or number <= 0:
            continue
        episodes[str(number)] = {
            "episode_number": number,
            "title": (ep.get("name") or "").strip(),
            "overview": (ep.get("overview") or "").strip(),
            "still": _tmdb_image(ep.get("still_path"), "w780"),
            "runtime": ep.get("runtime") if isinstance(ep.get("runtime"), int) and ep.get("runtime") > 0 else None,
            "air_date": (ep.get("air_date") or "").strip(),
        }
    runtimes = detail.get("episode_run_time") or []
    runtime = runtimes[0] if runtimes and isinstance(runtimes[0], int) and runtimes[0] > 0 else None
    vote = float(detail.get("vote_average") or 0)
    backdrop_path = _best_clean_backdrop(detail.get("images"), detail.get("backdrop_path"))
    logo_path = _best_clear_logo(detail.get("images"))
    return {
        "available": True,
        "media_type": "tv",
        "backdrop": _tmdb_image(backdrop_path, "w1280"),
        "logo": _tmdb_image(logo_path, "w500"),
        "rating": round(vote, 1) if 0 < vote <= 10 else None,
        "runtime": runtime,
        "release_date": (detail.get("first_air_date") or "").strip(),
        "content_rating": _content_rating(detail),
        "genres": [g["name"].strip() for g in (detail.get("genres") or []) if g.get("name")],
        "overview": (detail.get("overview") or "").strip(),
        "cast": _format_cast(detail),
        "episodes": episodes,
    }


def _fetch_movie(query: str, year: int | None, api_key: str) -> dict | None:
    params = {"query": query, "include_adult": "false"}
    if year:
        params["year"] = str(year)
    search = _tmdb_get("/search/movie", params, api_key)
    results = (search or {}).get("results") or []
    if not results and year:
        search = _tmdb_get("/search/movie", {"query": query, "include_adult": "false"}, api_key)
        results = (search or {}).get("results") or []
    if not results:
        return None
    tmdb_id = results[0].get("id")
    if not tmdb_id:
        return None
    detail = _tmdb_get(
        f"/movie/{tmdb_id}",
        {"append_to_response": "credits,images", "include_image_language": "zh,en,null"},
        api_key,
    )
    if not detail:
        return None
    runtime = detail.get("runtime") if isinstance(detail.get("runtime"), int) and detail.get("runtime") > 0 else None
    vote = float(detail.get("vote_average") or 0)
    backdrop_path = _best_clean_backdrop(detail.get("images"), detail.get("backdrop_path"))
    logo_path = _best_clear_logo(detail.get("images"))
    return {
        "available": True,
        "media_type": "movie",
        "backdrop": _tmdb_image(backdrop_path, "w1280"),
        "logo": _tmdb_image(logo_path, "w500"),
        "rating": round(vote, 1) if 0 < vote <= 10 else None,
        "runtime": runtime,
        "release_date": (detail.get("release_date") or "").strip(),
        "content_rating": "",
        "genres": [g["name"].strip() for g in (detail.get("genres") or []) if g.get("name")],
        "overview": (detail.get("overview") or "").strip(),
        "cast": _format_cast(detail),
        "episodes": {},
    }


def enrich_online_title(
    work_id: str,
    name: str,
    *,
    tags: Sequence[str] = (),
    episode_count: int = 1,
    data_dir: Path | None = None,
) -> dict:
    api_key = resolve_tmdb_key(data_dir)
    if not api_key or not name.strip():
        return {"available": False}

    _load_disk_cache(data_dir)
    cache_key = (str(work_id), name.strip(), 1 if episode_count > 1 else 0)
    while True:
        now = time.time()
        with _cache_lock:
            cached = _cache.get(cache_key)
            if cached and cached[0] > now:
                _cache.move_to_end(cache_key)
                return cached[1]
            _cache.pop(cache_key, None)
            flight = _inflight.get(cache_key)
            if flight is None:
                flight = [Event(), None]
                _inflight[cache_key] = flight
                leader = True
            else:
                leader = False
        if not leader:
            flight[0].wait(timeout=REQUEST_TIMEOUT * 2 + 2)
            if flight[1] is not None:
                return flight[1]
            continue
        try:
            clean_title, season, year = parse_online_title(name, tags)
            is_series = season is not None or episode_count > 1
            try:
                if is_series:
                    result = _fetch_tv(clean_title, season or 1, year, api_key) or _fetch_movie(clean_title, year, api_key)
                else:
                    result = _fetch_movie(clean_title, year, api_key) or _fetch_tv(clean_title, 1, year, api_key)
            except Exception as exc:
                log.warning("TMDB 增强失败 (%s / %s): %r", work_id, name, exc)
                result = None

            payload = result or {"available": False}
            ttl = CACHE_TTL if payload.get("available") else MISS_CACHE_TTL
            with _cache_lock:
                _cache[cache_key] = (time.time() + ttl, payload)
                _cache.move_to_end(cache_key)
                if len(_cache) > CACHE_LIMIT:
                    _cache.popitem(last=False)
            if payload.get("available"):
                _save_disk_cache(data_dir)
            flight[1] = payload
            return payload
        finally:
            with _cache_lock:
                _inflight.pop(cache_key, None)
            flight[0].set()
