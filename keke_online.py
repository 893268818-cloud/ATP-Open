import json
import logging
import re
import ssl
import time
from collections import OrderedDict, defaultdict
from dataclasses import dataclass, replace
from html.parser import HTMLParser
from http.client import HTTPException
from http.cookiejar import CookieJar
from threading import Event, Lock
from urllib.error import HTTPError, URLError
from urllib.parse import quote, unquote, urlencode, urljoin, urlsplit
from urllib.request import HTTPCookieProcessor, OpenerDirector, ProxyHandler, build_opener, getproxies

import httpx

from media_catalog import MediaItem, keyword_terms, normalized
from search_sort import sort_online_results
from title_match import HAN_TITLE, compact_title, fuzzy_searchable, fuzzy_title_score


log = logging.getLogger("hls.online")
HOST = "www.kkys20.com"
BASE_URL = f"https://{HOST}/"
POSTER_BASE = "https://vres.jzxjlj.com/"
PAGE_LIMIT = 3_000_000
REQUEST_TIMEOUT = 10
RETRY_DELAY = 0.4
DETAIL_PATH = re.compile(r"/detail/(\d+)\.html")
CATALOG_PATH = re.compile(
    r"/show/(?P<channel>\d+)-(?P<genre>[^-]*)-(?P<region>[^-]*)-[^-]*-(?P<year>[^-]*)-[^-]*-(?P<page>\d*)\.html"
)
CATALOG_FILTERS = {"类型": "genre", "地区": "region", "年份": "year"}
DOUBAN_SCORE = re.compile(r"豆瓣\s*[:：]\s*(\d{1,2}(?:\.\d+)?)\s*分")
EPISODE_PATH = re.compile(r"/play/(\d+)-(\d+)-(\d+)\.html")
EPISODE_NUMBER = re.compile(r"第\s*0*(\d+)\s*[集话話]")
EPISODE_TOTAL = re.compile(r"(?:(?:全|共)\s*(\d+)\s*[集话話期]|(\d+)\s*[集话話期]\s*全)")
PLAY_SOURCE = re.compile(
    r'\bconst\s+playSource\s*=\s*\{\s*src\s*:\s*("(?:[^"\\]|\\.)*")'
)
RECOMMENDATION_CHANNELS = {
    "movies": (1, "电影"),
    "series": (2, "电视剧"),
    "anime": (3, "动漫"),
    "variety": (4, "综艺·纪录"),
    "shorts": (6, "短剧"),
}
HOME_SHELVES = {
    "近期热门电影": "movies",
    "近期热门剧集": "series",
    "热播动漫": "anime",
    "热播综艺纪录": "variety",
}


class OnlineCatalogError(ValueError):
    pass


@dataclass(frozen=True)
class OnlineTitle:
    id: str
    name: str
    poster: str = ""
    overview: str = ""
    tags: tuple[str, ...] = ()
    category: str = ""
    cast: str = ""
    director: str = ""
    release: str = ""
    status: str = ""
    matched: str = ""
    rating: float | None = None


@dataclass(frozen=True)
class OnlineLine:
    id: str
    name: str
    episodes: tuple[MediaItem, ...]


@dataclass(frozen=True)
class OnlineDetails:
    title: OnlineTitle
    lines: tuple[OnlineLine, ...]

    @property
    def episodes(self) -> tuple[MediaItem, ...]:
        return self.lines[0].episodes if self.lines else ()


@dataclass(frozen=True)
class RecommendationShelf:
    title: str
    category: str
    items: tuple[OnlineTitle, ...]


@dataclass(frozen=True)
class CatalogPage:
    """对应在线片源的一个影片库结果页。"""

    items: tuple[OnlineTitle, ...]
    filters: dict[str, tuple[tuple[str, str], ...]]
    has_previous: bool
    has_next: bool


def _text(parts):
    return " ".join("".join(parts).split())


def _poster(value: str) -> str:
    if not value or "logo_placeholder" in value:
        return ""
    try:
        address = urljoin(POSTER_BASE if value.startswith("/vod1/") else BASE_URL, value)
        uri = urlsplit(address)
        if uri.scheme == "https" and uri.hostname and uri.username is None and uri.password is None:
            return address
    except ValueError:
        pass
    return ""


class PublicPage(HTMLParser):
    def __init__(self):
        super().__init__()
        self.search_token = ""
        self.links = []
        self.anchor = None
        self.detail = {"fields": {}, "poster": "", "name": ""}
        self.detail_tags = []
        self.tag_text = None
        self.div_depth = 0
        self.fields = []
        self.section_heading = ""
        self.section_capture = None
        self.episode_panels = []
        self.episode_panel_depth = None
        self.line_labels = []
        self.line_label = None
        self.reading_line_label = False
        self.filter_heading = []
        self.filter_links = []
        self.filter_option = None
        self.pagination_links = {}
        self.has_catalog_grid = False

    def _capture(self, fields, name):
        chunks = []
        fields.setdefault(name, []).append(chunks)
        self.fields.append((self.div_depth, chunks))

    def handle_starttag(self, tag, attributes):
        if tag == "br":
            self.handle_data(" ")
            return
        attrs = dict(attributes)
        classes = (attrs.get("class") or "").split()
        if tag == "input" and attrs.get("name") == "t" and attrs.get("type") == "hidden":
            self.search_token = self.search_token or attrs.get("value", "")
        if tag == "a":
            href = attrs.get("href") or ""
            if "filter-item" in classes:
                key = CATALOG_FILTERS.get(_text(self.filter_heading).strip(" :："))
                if key:
                    self.filter_option = []
                    self.filter_links.append((key, href, self.filter_option))
            for direction in ("prev", "next"):
                if f"page-item-{direction}" in classes:
                    self.pagination_links[direction] = href
            if set(classes) & {"search-result-item", "episode-item", "v-item"}:
                self.anchor = {
                    "href": href, "fields": {}, "text": [], "poster": "",
                    "section": self.section_heading if "v-item" in classes else None,
                }
                if "episode-item" in classes and self.episode_panel_depth is not None:
                    self.episode_panels[-1].append(self.anchor)
            if "source-item" in classes:
                self.line_label = []
                self.line_labels.append(self.line_label)
            if "detail-tags-item" in classes:
                self.tag_text = []
                self.detail_tags.append(self.tag_text)
        if tag == "span" and self.line_label is not None and "source-item-label" in classes:
            self.reading_line_label = True
        if tag == "div":
            self.div_depth += 1
            if "filter-row-side" in classes:
                self.filter_heading = []
                self.fields.append((self.div_depth, self.filter_heading))
            if "module-box-inner" in classes:
                self.has_catalog_grid = True
            if "episode-list" in classes:
                self.episode_panels.append([])
                self.episode_panel_depth = self.div_depth
            if "section-header-title" in classes:
                self.section_capture = (self.div_depth, [])
                self.fields.append(self.section_capture)
            for css_class in classes:
                if css_class in {"detail-desc", "detail-info-row"}:
                    self._capture(self.detail["fields"], css_class)
                if self.anchor and css_class in {"title", "tags", "desc", "actors", "search-result-item-header"}:
                    self._capture(self.anchor["fields"], css_class)
                if self.anchor and css_class in {"v-item-title", "v-item-bottom", "v-item-top-left"}:
                    hidden = "hidden" in attrs or re.search(r"display\s*:\s*none\b", attrs.get("style") or "", re.I)
                    if not hidden:
                        self._capture(self.anchor["fields"], css_class)
            if "detail-pic" in classes:
                self.detail["picture_depth"] = self.div_depth
        if tag == "img" and (self.anchor or self.detail.get("picture_depth")):
            poster = _poster(attrs.get("data-original") or attrs.get("src") or "")
            if self.anchor and not self.anchor["poster"] and poster:
                self.anchor["poster"] = poster
            if self.detail.get("picture_depth") and not self.detail["poster"]:
                self.detail["poster"] = poster
                self.detail["name"] = (attrs.get("alt") or "").strip()

    def handle_endtag(self, tag):
        if tag == "div":
            if self.episode_panel_depth == self.div_depth:
                self.episode_panel_depth = None
            if self.section_capture and self.section_capture[0] == self.div_depth:
                self.section_heading = _text(self.section_capture[1])
                self.section_capture = None
            while self.fields and self.fields[-1][0] == self.div_depth:
                self.fields.pop()
            if self.detail.get("picture_depth") == self.div_depth:
                self.detail.pop("picture_depth")
            self.div_depth -= 1
        if tag == "span":
            self.reading_line_label = False
        if tag == "a":
            self.filter_option = None
            self.tag_text = None
            self.line_label = None
            self.reading_line_label = False
            if self.anchor:
                self.links.append(self.anchor)
                self.anchor = None

    def handle_data(self, text):
        if self.filter_option is not None:
            self.filter_option.append(text)
        if self.anchor:
            self.anchor["text"].append(text)
        if self.tag_text is not None:
            self.tag_text.append(text)
        if self.reading_line_label and self.line_label is not None:
            self.line_label.append(text)
        for _, chunks in self.fields:
            chunks.append(text)


class _PooledResponse:
    def __init__(self, response: httpx.Response):
        self._response = response

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self._response.close()
        return False

    def geturl(self) -> str:
        return str(self._response.url)

    def read(self, limit: int = -1) -> bytes:
        if limit is None or limit < 0:
            return self._response.read()
        chunks = bytearray()
        for chunk in self._response.iter_bytes():
            chunks.extend(chunk)
            if len(chunks) >= limit:
                return bytes(chunks[:limit])
        return bytes(chunks)


def _root_cause(exc: BaseException) -> BaseException:
    seen = set()
    cur = exc
    while cur is not None and id(cur) not in seen:
        seen.add(id(cur))
        if isinstance(cur, (ssl.SSLCertVerificationError, ConnectionRefusedError)):
            return cur
        cur = getattr(cur, "__cause__", None) or getattr(cur, "__context__", None) or getattr(cur, "reason", None)
    return exc


class _PooledOpener:
    """复用长连接（HTTP Keep-Alive + TLS 会话复用）的轻量请求器，消除每次点片重复 TLS 握手开销。"""

    def __init__(self, *, direct: bool = False):
        self.direct = direct
        self._client = httpx.Client(
            timeout=REQUEST_TIMEOUT,
            follow_redirects=True,
            trust_env=not direct,
            headers={"User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/126.0.0.0 Safari/537.36"},
            limits=httpx.Limits(max_connections=8, max_keepalive_connections=4, keepalive_expiry=90.0),
        )

    def open(self, url: str, timeout: float = REQUEST_TIMEOUT):
        try:
            req = self._client.build_request(
                "GET", url,
                extensions={"timeout": httpx.Timeout(timeout).as_dict()},
            )
            response = self._client.send(req, stream=True)
        except httpx.HTTPError as exc:
            cause = _root_cause(exc)
            raise URLError(cause) from exc
        if response.status_code >= 400:
            code = response.status_code
            reason = response.reason_phrase or ""
            response.close()
            raise HTTPError(url, code, reason, {}, None)
        return _PooledResponse(response)


_pooled_lock = Lock()
_pooled_proxy_opener: _PooledOpener | None = None
_pooled_direct_opener: _PooledOpener | None = None


def _shared_opener(*, direct: bool = False) -> _PooledOpener:
    global _pooled_proxy_opener, _pooled_direct_opener
    with _pooled_lock:
        if direct:
            if _pooled_direct_opener is None:
                _pooled_direct_opener = _PooledOpener(direct=True)
            return _pooled_direct_opener
        if _pooled_proxy_opener is None:
            _pooled_proxy_opener = _PooledOpener(direct=False)
        return _pooled_proxy_opener


def _https_proxy_configured(opener) -> bool:
    if isinstance(opener, _PooledOpener):
        if opener.direct:
            return False
        proxies = getproxies()
        return bool(proxies.get("https") or proxies.get("all"))
    if not isinstance(opener, OpenerDirector):
        return False
    return any(
        isinstance(handler, ProxyHandler) and (handler.proxies.get("https") or handler.proxies.get("all"))
        for handler in opener.handlers
    )


def _direct_opener(opener):
    if isinstance(opener, _PooledOpener):
        return _shared_opener(direct=True)
    handlers = [ProxyHandler({})]
    for handler in getattr(opener, "handlers", ()):
        if isinstance(handler, HTTPCookieProcessor):
            handlers.append(HTTPCookieProcessor(handler.cookiejar))
            break
    return build_opener(*handlers)


def _is_cert_verification_error(exc: BaseException) -> bool:
    return isinstance(getattr(exc, "reason", exc), ssl.SSLCertVerificationError)


def _is_connection_refused(exc: BaseException) -> bool:
    return isinstance(getattr(exc, "reason", exc), ConnectionRefusedError)


def public_page(url: str, opener) -> PublicPage:
    uri = urlsplit(url)
    if uri.scheme != "https" or uri.netloc != HOST:
        raise OnlineCatalogError("在线片源页面地址无效。")
    has_proxy = _https_proxy_configured(opener)
    client = opener
    used_direct = False
    for attempt in range(3):
        try:
            with client.open(url, timeout=REQUEST_TIMEOUT) as response:
                target = urlsplit(response.geturl())
                if target.scheme != "https" or target.netloc != HOST:
                    raise OnlineCatalogError("在线片源页面跳转到了其他站点。")
                body = response.read(PAGE_LIMIT + 1)
            break
        except HTTPError as exc:
            exc.close()
            log.warning("在线片源 HTTP 错误 (%s, 第 %d 次): %s", url, attempt + 1, exc.code)
            if exc.code == 429:
                raise OnlineCatalogError("在线片源请求较多，请稍后重试。") from exc
            if attempt >= 1 or exc.code not in {408, 500, 502, 503, 504}:
                raise OnlineCatalogError("在线片源网页暂时无法访问。") from exc
            time.sleep(RETRY_DELAY)
        except (OSError, HTTPException) as exc:
            log.warning("在线片源连接异常 (%s, 第 %d 次, direct=%s): %r", url, attempt + 1, used_direct, exc)
            if _is_cert_verification_error(exc):
                raise OnlineCatalogError("在线片源连接失败，请检查网络后重试。") from exc
            if has_proxy and not used_direct and (_is_connection_refused(exc) or attempt == 1):
                client = _direct_opener(opener)
                used_direct = True
                continue
            if used_direct or (not has_proxy and attempt >= 1):
                raise OnlineCatalogError("在线片源连接失败，请检查网络后重试。") from exc
            time.sleep(RETRY_DELAY)
    if len(body) > PAGE_LIMIT:
        raise OnlineCatalogError("在线片源返回的页面超出了读取范围。")
    page = PublicPage()
    page.feed(body.decode("utf-8", errors="replace"))
    return page


_catalog_cache = OrderedDict()
_cache_lock = Lock()
_inflight: dict[object, list] = {}  # key -> [Event, value, error]


def _cached(key, fetch, ttl=60):
    while True:
        with _cache_lock:
            cached = _catalog_cache.get(key)
            if cached and cached[0] > time.monotonic():
                _catalog_cache.move_to_end(key)
                return cached[1]
            _catalog_cache.pop(key, None)
            flight = _inflight.get(key)
            if flight is None:
                flight = [Event(), None, None]
                _inflight[key] = flight
                leader = True
            else:
                leader = False
        if not leader:
            flight[0].wait(timeout=REQUEST_TIMEOUT + 5)
            if flight[2] is not None:
                raise flight[2]
            if flight[1] is not None:
                return flight[1]
            continue
        try:
            value = fetch()
            flight[1] = value
            if value:
                with _cache_lock:
                    _catalog_cache[key] = (time.monotonic() + ttl, value)
                    _catalog_cache.move_to_end(key)
                    if len(_catalog_cache) > 64:
                        _catalog_cache.popitem(last=False)
            return value
        except BaseException as exc:
            flight[2] = exc
            raise
        finally:
            with _cache_lock:
                _inflight.pop(key, None)
            flight[0].set()


def search_online(query: str) -> list[MediaItem]:
    matches = search_titles(query)
    exact = [item for item in matches if normalized(item.name) == normalized(query.strip())]
    return [MediaItem(item.name, "", f"{BASE_URL}detail/{item.id}.html", "", "online-title")
            for item in exact or matches]


def search_titles(query: str) -> tuple[OnlineTitle, ...]:
    terms = tuple(keyword_terms(query))
    return _cached(("search", terms), lambda: _search(terms)) if terms else ()


def _field(fields, name):
    return _text(fields.get(name, [[]])[0])


def _overview(fields, name):
    """把来源简介里的转义换行标签还原为文字分隔。"""
    text = _field(fields, name)
    return " ".join(re.sub(r"<br\s*/?>", " ", text, flags=re.I).split())


def _rating(text: str) -> float | None:
    match = DOUBAN_SCORE.search(text)
    score = float(match[1]) if match else 0
    return score if 0 < score <= 10 else None


def _catalog_item(link, category: str) -> OnlineTitle | None:
    detail = DETAIL_PATH.fullmatch(link["href"])
    fields = link["fields"]
    name = _field(fields, "v-item-title")
    if not detail or not name:
        return None
    return OnlineTitle(
        id=detail[1], name=name, poster=link["poster"], category=RECOMMENDATION_CHANNELS[category][1],
        status=_field(fields, "v-item-bottom"), rating=_rating(_field(fields, "v-item-top-left")),
    )


def catalog_page(category: str, genre: str, region: str, year: str, page: int, order: str = "3") -> CatalogPage:
    """让在线片源组合筛选整座片库，保留它给出的筛选值、排序和翻页状态。"""
    order_code = order if order in {"1", "2", "3", "4"} else "3"
    return _cached(("catalog", category, genre, region, year, order_code, page),
                   lambda: _catalog_page(category, genre, region, year, page, order_code), ttl=300)


def _catalog_page(category: str, genre: str, region: str, year: str, number: int, order: str = "3") -> CatalogPage:
    channel = str(RECOMMENDATION_CHANNELS[category][0])
    # 上游用连字符分隔位置，取值里的连字符也必须转义。
    genre_code, region_code, year_code = (quote(value, safe="").replace("-", "%2D") for value in (genre, region, year))
    address = f"{BASE_URL}show/{channel}-{genre_code}-{region_code}--{year_code}-{order}-{number}.html"
    page = public_page(address, _shared_opener())
    if not page.has_catalog_grid or not page.filter_links:
        raise OnlineCatalogError("在线片库暂时无法加载，请稍后重试。")

    filters = {key: {} for key in CATALOG_FILTERS.values()}
    for key, href, label_parts in page.filter_links:
        path = CATALOG_PATH.fullmatch(href)
        label = _text(label_parts)
        if path and path["channel"] == channel and path[key] and label:
            filters[key][unquote(path[key])] = label

    def has_page(direction: str, expected: int) -> bool:
        path = CATALOG_PATH.fullmatch(page.pagination_links.get(direction, ""))
        return bool(path and path["channel"] == channel and int(path["page"] or "1") == expected)

    items = {}
    for link in page.links:
        if item := _catalog_item(link, category):
            items.setdefault(item.id, item)
    return CatalogPage(
        tuple(items.values()), {key: tuple(choices.items()) for key, choices in filters.items()},
        has_page("prev", number - 1), has_page("next", number + 1),
    )


def recommendations(category: str) -> tuple[RecommendationShelf, ...]:
    return _cached(("recommendations", category), lambda: _recommendations(category), ttl=300)


def _recommendations(category: str) -> tuple[RecommendationShelf, ...]:
    is_home = category == "home"
    address = BASE_URL if is_home else f"{BASE_URL}channel/{RECOMMENDATION_CHANNELS[category][0]}.html"
    page = public_page(address, _shared_opener())
    shelves = defaultdict(dict)
    for link in page.links:
        section = link["section"]
        shelf_category = HOME_SHELVES.get(section) if is_home else category
        if not section or not shelf_category:
            continue
        item = _catalog_item(link, shelf_category)
        if not item:
            continue
        if shelf_category == "shorts" and not item.status:
            continue  # 短剧频道也会刊登只有海报、尚未发布剧集的条目
        shelves[section].setdefault(item.id, item)
    if not shelves:
        raise OnlineCatalogError("在线片源暂时没有提供推荐，请稍后重试。")
    preferred = "排行榜" if category == "shorts" else "热门推荐"
    sections = HOME_SHELVES if is_home else sorted(shelves, key=lambda title: title != preferred)
    return tuple(RecommendationShelf(
        title=title, category=HOME_SHELVES[title] if is_home else category, items=tuple(shelves[title].values()),
    ) for title in sections if title in shelves)


def _search(terms: tuple[str, ...]) -> tuple[OnlineTitle, ...]:
    hits: dict[str, tuple[int, OnlineTitle]] = {}
    candidates: dict[str, OnlineTitle] = {}

    def add_matches(items):
        for item in items:
            candidates.setdefault(item.id, item)
            score = _keyword_score(item, terms)
            if score and (item.id not in hits or score > hits[item.id][0]):
                hits[item.id] = (score, replace(item, matched="") if item.matched else item)

    def fuzzy_matches(query):
        scores = ((fuzzy_title_score(query, item.name), item) for item in candidates.values())
        return sorted((hit for hit in scores if hit[0]), key=lambda hit: -hit[0])

    # 片源按完整输入召回不足时，再用较有区分度的单词补充候选。
    anchors = sorted(dict.fromkeys(terms), key=lambda term: (term.isdecimal(), -len(term)))[:2]
    queries = dict.fromkeys((" ".join(terms), *anchors))
    error = None
    try:
        client = build_opener(HTTPCookieProcessor(CookieJar()))
        token = public_page(BASE_URL, client).search_token
        if not token:
            raise OnlineCatalogError("在线片源搜索入口暂时不可用。")
        for query in queries:
            add_matches(_search_page(query, token, client))
            if len(hits) >= 6:
                break
    except OnlineCatalogError as exc:
        error = exc
    add_matches(_cached_titles())

    approximate = []
    if not hits and len(terms) == 1 and fuzzy_searchable(terms[0]):
        query = compact_title(terms[0])
        approximate = fuzzy_matches(query)
        if error is None and HAN_TITLE.fullmatch(query) and len(query) >= 3 and (not approximate or approximate[0][0] < 85):
            # 上游支持按短词召回，用片名首尾再查一次，候选仍按原输入评分。
            core = query[0] + query[-1] if len(query) <= 4 else query[:2] + query[-2:]
            for variant in dict.fromkeys((core, query[-2:])):
                try:
                    add_matches(_search_page(variant, token, client))
                except OnlineCatalogError:
                    break
                approximate = fuzzy_matches(query)
                if hits or approximate:
                    break

    if hits:
        ordered = tuple(item for _, item in sorted(hits.values(), key=lambda hit: -hit[0]))
        return sort_online_results(ordered, " ".join(terms))
    if approximate:
        return tuple(replace(item, matched="fuzzy") for _, item in approximate)
    if not hits and error:
        raise error
    return ()


def _cached_titles():
    with _cache_lock:
        now = time.monotonic()
        entries = [(key[0], value) for key, (expires, value) in _catalog_cache.items() if expires > now]
    for kind, value in entries:
        if kind == "detail":
            yield value.title
        elif kind == "search":
            yield from value
        elif kind == "recommendations":
            for shelf in value:
                yield from shelf.items
        elif kind == "catalog":
            yield from value.items


def cached_online_titles() -> list[OnlineTitle]:
    """返回当前缓存中去重后的在线片目，供搜索框零延迟拼音/首字母联想使用。"""
    seen: dict[str, OnlineTitle] = {}
    for item in _cached_titles():
        if item.id not in seen:
            seen[item.id] = item
    return list(seen.values())


def cached_trending_titles(limit: int = 8) -> list[OnlineTitle]:
    """仅读取缓存中的首页/频道热播片目并跨分组轮询混排，绝不触发同步网络请求。"""
    with _cache_lock:
        now = time.monotonic()
        home = _catalog_cache.get(("recommendations", "home"))
        shelves = home[1] if home and home[0] > now else ()
        if not shelves:
            for key, (expires, value) in _catalog_cache.items():
                if key[0] == "recommendations" and expires > now and value:
                    shelves = value
                    break
    seen: dict[str, OnlineTitle] = {}
    queues = [list(shelf.items) for shelf in shelves if shelf.items]
    while queues and len(seen) < limit:
        next_queues = []
        for queue in queues:
            while queue:
                item = queue.pop(0)
                if item.id not in seen:
                    seen[item.id] = item
                    break
            if queue:
                next_queues.append(queue)
            if len(seen) >= limit:
                break
        queues = next_queues
    return list(seen.values())


def _search_page(query: str, token: str, client) -> list[OnlineTitle]:
    params = urlencode({"k": query, "t": token})
    page = public_page(urljoin(BASE_URL, f"search?{params}"), client)
    items = []
    for link in page.links:
        detail = DETAIL_PATH.fullmatch(link["href"])
        fields = link["fields"]
        title = _field(fields, "title")
        if detail and title:
            tags = tuple(part.strip() for part in re.split(r"[/,，]", _field(fields, "tags")) if part.strip())
            items.append(OnlineTitle(
                detail[1], title, link["poster"], _overview(fields, "desc"), tags,
                _field(fields, "search-result-item-header"), _field(fields, "actors"),
            ))
    return items


def _keyword_score(item: OnlineTitle, terms: tuple[str, ...]) -> int:
    title = normalized(item.name)
    compact_title = "".join(char for char in title if char.isalnum())
    category = {"剧集": "剧集 电视剧 连续剧", "动漫": "动漫 动画"}.get(item.category, item.category)
    tags = normalized(" ".join((category, *item.tags)))
    cast = normalized(item.cast)
    overview = normalized(item.overview)
    score = 0
    for term in terms:
        compact_term = "".join(char for char in term if char.isalnum())
        if compact_term and compact_title == compact_term:
            score += 100
        elif title.startswith(term) or (compact_term and compact_title.startswith(compact_term)):
            score += 80
        elif term in title or (compact_term and compact_term in compact_title):
            score += 60
        elif term in cast:
            score += 32
        elif term in tags:
            score += 24
        elif term in overview:
            score += 8
        else:
            return 0
    phrase = "".join(char for term in terms for char in term if char.isalnum())
    return score + (len(terms) * 100 if phrase and phrase == compact_title else 0)


def episodes_for(show: MediaItem) -> list[MediaItem]:
    episodes = online_details(show).episodes
    if not episodes:
        raise OnlineCatalogError("在线片源暂时没有可选剧集。")
    return list(episodes)


def online_details(show: MediaItem) -> OnlineDetails:
    uri = urlsplit(show.address)
    detail = DETAIL_PATH.fullmatch(uri.path)
    if not detail or uri.scheme != "https" or uri.netloc != HOST:
        raise OnlineCatalogError("在线影片地址无效。")
    return _cached(("detail", show.address, show.title), lambda: _details(show, detail[1]), ttl=300)


def _details(show: MediaItem, work_id: str) -> OnlineDetails:
    page = public_page(show.address, _shared_opener())
    fields = page.detail["fields"]
    rows = {}
    for chunks in fields.get("detail-info-row", []):
        label, _, value = _text(chunks).replace("：", ":", 1).partition(":")
        rows[label.strip()] = value.strip()
    title = OnlineTitle(
        id=work_id, name=page.detail["name"] or show.title, poster=page.detail["poster"],
        overview=_overview(fields, "detail-desc"), tags=tuple(filter(None, map(_text, page.detail_tags))),
        cast=rows.get("演员", ""), director=rows.get("导演", ""),
        release=rows.get("首映", ""), status=rows.get("备注", ""),
    )
    return OnlineDetails(title, _episode_lines(title, page))


def _episode_lines(title: OnlineTitle, page: PublicPage) -> tuple[OnlineLine, ...]:
    panels = page.episode_panels
    labels = page.line_labels if len(page.line_labels) == len(panels) else []
    if not panels:
        # 旧版页面缺少独立的选集面板时，才使用链接里的供应商编号分组。
        by_source = defaultdict(list)
        for link in page.links:
            if match := EPISODE_PATH.fullmatch(link["href"]):
                by_source[match[2]].append(link)
        panels = list(by_source.values())

    declared = EPISODE_TOTAL.search(title.status)
    total = int(declared[1] or declared[2]) if declared else 0
    previous = defaultdict(dict)
    valid = []
    used_ids = set()
    for index, links in enumerate(panels):
        numbered = {}
        extras = {}
        for link in links:
            path = link["href"]
            match = EPISODE_PATH.fullmatch(path)
            name = _text(link["text"])
            if not match or match[1] != title.id or not name:
                continue
            address = urljoin(BASE_URL, path)
            if number := EPISODE_NUMBER.search(name):
                numbered.setdefault(int(number[1]), (name, address))
            else:
                extras.setdefault(address, name)
        if total:
            if any(number > total for number in numbered):
                continue
            numbered.pop(0, None)
        episodes = [(number, name, address) for number, (name, address) in sorted(numbered.items())]
        if not numbered or not total:
            episodes.extend((None, name, address) for address, name in extras.items())
        if not episodes:
            continue
        first = EPISODE_PATH.fullmatch(urlsplit(episodes[0][2]).path)
        line_id = f"{first[2]}-{first[3]}"
        if line_id in used_ids:
            line_id = f"{line_id}-{index}"
        used_ids.add(line_id)
        label = (_text(labels[index]) if labels else "") or f"线路 {index + 1}"
        valid.append((line_id, label, len(numbered), episodes))
        for number, _, address in episodes:
            if number is not None:
                previous[number][address] = None

    if total or not page.episode_panels:
        valid.sort(key=lambda line: (-line[2], -len(line[3])))

    lines = []
    for line_id, label, _, entries in valid:
        items = []
        for number, name, address in entries:
            key = f"online:{title.id}:episode:{number}" if number is not None else ""
            old_addresses = (address, *(item for item in previous[number] if item != address)) if key else ()
            items.append(MediaItem(title.name, name, address, label, "online-episode", key, old_addresses))
        lines.append(OnlineLine(line_id, label, tuple(items)))
    return tuple(lines)


def exposed_media(html: str) -> str:
    match = PLAY_SOURCE.search(html)
    if not match:
        raise OnlineCatalogError("网页播放器没有提供可直接播放的地址。")
    try:
        address = json.loads(match[1])
        uri = urlsplit(address)
    except (ValueError, TypeError) as exc:
        raise OnlineCatalogError("网页播放器提供的地址格式有误。") from exc
    if uri.scheme != "https" or not uri.hostname or uri.username or uri.password:
        raise OnlineCatalogError("网页播放器提供的地址不可直接播放。")
    return address

