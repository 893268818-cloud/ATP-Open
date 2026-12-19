"""与 Apple TV 端一致的搜索结果分级与自然序排序器。

在线搜索排序规则（对齐 tvOS/App/TitleSearch.swift 的 SearchResultSorter）：
1. 分层：主系列正剧 → 主系列大电影 → 主系列特别篇 → 衍生剧/子系列（同衍生剧各季聚拢） → 标题包含关键词 → 其他相关（演员/题材/简介命中）
2. 语言：搜索明确指定英文/原声时英文版整体置顶；常规中文搜索下，同系列内中文正季连续递增排完，英文版紧跟在后也按季递增
3. 序数：未标季号的首作排在明确标「第1季」之前，其余严格按中文数字 / 阿拉伯数字 / 罗马数字递增，再按上中下篇、年份升序、自然字符序排列
"""
import re
import unicodedata
from collections import Counter
from dataclasses import dataclass

from media_catalog import keyword_terms, normalized

TIER_MAIN_SERIES = 0
TIER_MAIN_MOVIE = 1
TIER_MAIN_SPECIAL = 2
TIER_SPIN_OFF = 3
TIER_RELATED = 4
TIER_OTHER = 5

SUBKIND_SERIES = 0
SUBKIND_MOVIE = 1
SUBKIND_SPECIAL = 2

_ENGLISH_QUERY_MARKERS = ("英文", "英语", "英語", "原声", "原聲", "english")
_ENGLISH_TITLE_RE = re.compile(r"(?:纯英文|英语原声|英文原声|英文版|英语版|英語版|英配|(?:\benglish\b)|英语|英文)", re.I)
_LANG_HINT_RE = re.compile(
    r"(?:英文版|英语版|英語版|原声版|原聲版|纯英文|英文|英语|英語|原声|原聲|\benglish\b)",
    re.I,
)
_PAREN_NOISE_RE = re.compile(
    r"[\(\[（【]\s*(?:纯英文|英语原声|英文原声|英文版|英语版|英語版|原声版|国语版|中文版|中文配音|粤语版|日语版|韩语版|"
    r"英配|中配|双语|普通话|英语|英文|原声|国语|粤语|日语|韩语|english|hd|4k|蓝光|修复版|未删减版|重制版|tv版|动画版|"
    r"(?:19|20)\d{2})\s*[\)\]）】]",
    re.I,
)
_LANG_WORDS_RE = re.compile(
    r"(?:纯英文|英语原声|英文原声|英文版|英语版|英語版|原声版|国语版|中文版|中文配音|粤语版|日语版|韩语版|"
    r"英配|中配|双语版|普通话版|英语|英文|原声|国语|普通话|粤语|双语|\benglish\b)",
    re.I,
)
_TRAILING_YEAR_SEP_RE = re.compile(r"[\s·\-_/]+(?:19|20)\d{2}$")
_SUBPART_TAIL_RE = re.compile(r"[\(\[（【]?\s*(?:上篇|下篇|前篇|后篇|完结篇|上季|下季|[上中下])\s*[\)\]）】]?$")
_TRAILING_YEAR_RE = re.compile(r"(?:19|20)\d{2}$")

_MOVIE_KEYWORDS = ("大电影", "剧场版", "电影版", "the movie")
_MOVIE_RE = re.compile(r"(?:^|[\s:：·\-—])movie(?:$|[\s:：·\-—0-9])|电影$", re.I)
_MOVIE_STRIP_RE = re.compile(r"大电影|剧场版|电影版|电影|themovie|movie", re.I)

_SPECIAL_KEYWORDS = (
    "特别篇", "特别版", "特辑", "特典", "番外", "前传", "后传", "彩蛋", "花絮",
    "合集", "精选", "儿歌", "绘本", "总集篇", "短片", "迷你剧", "小剧场", "玩具",
)
_SPECIAL_RE = re.compile(r"(?:^|[\s:：·\-—(（])(?:ova|oad|sp|special|shorts?)(?:$|[\s:：·\-—)）0-9])", re.I)
_SPECIAL_STRIP_RE = re.compile(
    r"特别篇|特别版|特辑|特典|番外|前传|后传|彩蛋|花絮|合集|精选|儿歌|绘本|总集篇|短片|迷你剧|小剧场|玩具|ova|oad|special|sp",
    re.I,
)

_YEAR_RE = re.compile(r"(?:^|[^\d])((?:19|20)\d{2})(?:$|[^\d])")
_SUBPART_1_RE = re.compile(r"(?:上篇|前篇|part\s*1|[\(\[（【\s]上[\)\]）】]?$)", re.I)
_SUBPART_2_RE = re.compile(r"(?:中篇|part\s*2|[\(\[（【\s]中[\)\]）】]?$)", re.I)
_SUBPART_3_RE = re.compile(r"(?:下篇|后篇|part\s*3|[\(\[（【\s]下[\)\]）】]?$)", re.I)
_SUBPART_4_RE = re.compile(r"(?:完结篇|终篇)")

_EXPLICIT_ORDER_RES = (
    re.compile(r"第\s*([0-9一二三四五六七八九十百两]+)\s*[季辑部]", re.I),
    re.compile(r"(?:^|[\s:：·\-—])([一二三四五六七八九十两]+)\s*季(?=$|[\s:：·\-—])", re.I),
    re.compile(r"(?:^|[\s:：·\-—])(?:season\s*|s)0*([0-9]{1,2})(?=$|[\s:：·\-—])", re.I),
)
_INLINE_ARABIC_RE = re.compile(r"(?<=[\u4e00-\u9fffa-zA-Z])\s*([1-9][0-9]?)(?=$|[\s:：\-—·]|(?![集话話年分秒世])[\u4e00-\u9fff])")
_ROMAN_RE = re.compile(r"(?<=\s)(ii|iii|iv|v|vi|vii|viii|ix|x)(?=$|[\s:：\-—·])", re.I)
_NATURAL_SPLIT_RE = re.compile(r"(\d+)")

_CN_DIGITS = {
    "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
    "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
}
_ROMAN_MAP = {
    "i": 1, "ii": 2, "iii": 3, "iv": 4, "v": 5,
    "vi": 6, "vii": 7, "viii": 8, "ix": 9, "x": 10,
}


def _compact(value: str) -> str:
    return "".join(ch for ch in normalized(value or "") if ch.isalnum())


def _norm_text(value: str) -> str:
    return " ".join(unicodedata.normalize("NFKC", value or "").casefold().split())


def _natural_key(text: str) -> tuple:
    parts = _NATURAL_SPLIT_RE.split(text.casefold())
    return tuple((0, int(p)) if p.isdecimal() else (1, p) for p in parts if p)


def prefers_english(query: str) -> bool:
    folded = _norm_text(query)
    return any(marker in folded for marker in _ENGLISH_QUERY_MARKERS)


def stripped_base_query(query: str) -> str:
    cleaned = " ".join(_LANG_HINT_RE.sub(" ", query or "").split())
    return cleaned or (query or "").strip()


def is_english_edition(name: str, tags: tuple[str, ...] = ()) -> bool:
    combined = " ".join((name, *tags))
    return bool(_ENGLISH_TITLE_RE.search(combined))


def _strip_language_and_noise(text: str) -> str:
    text = _PAREN_NOISE_RE.sub(" ", text)
    text = _LANG_WORDS_RE.sub(" ", text)
    text = _TRAILING_YEAR_SEP_RE.sub("", text)
    return " ".join(text.split())


def _strip_subpart_and_year(text: str) -> str:
    text = _SUBPART_TAIL_RE.sub("", text)
    text = _TRAILING_YEAR_RE.sub("", text)
    return text.strip()


def _contains_movie_keyword(text: str) -> bool:
    return any(kw in text for kw in _MOVIE_KEYWORDS) or bool(_MOVIE_RE.search(text))


def _contains_special_keyword(text: str) -> bool:
    return any(kw in text for kw in _SPECIAL_KEYWORDS) or bool(_SPECIAL_RE.search(text))


def _normalized_group_key(prefix_compact: str) -> str:
    stripped = _SPECIAL_STRIP_RE.sub("", _MOVIE_STRIP_RE.sub("", prefix_compact))
    return stripped or prefix_compact


def _extract_year(text: str) -> int | None:
    match = _YEAR_RE.search(text or "")
    return int(match[1]) if match else None


def _extract_subpart(text: str) -> int:
    if _SUBPART_1_RE.search(text):
        return 1
    if _SUBPART_2_RE.search(text):
        return 2
    if _SUBPART_3_RE.search(text):
        return 3
    if _SUBPART_4_RE.search(text):
        return 4
    return 0


def _parse_number_token(token: str) -> int | None:
    if token.isdecimal():
        value = int(token)
        return value if value > 0 else None
    total = 0
    current = 0
    for ch in token:
        if ch in _CN_DIGITS:
            current = _CN_DIGITS[ch]
        elif ch == "十":
            total += (1 if current == 0 else current) * 10
            current = 0
        elif ch == "百":
            total += (1 if current == 0 else current) * 100
            current = 0
        else:
            return None
    result = total + current
    return result if result > 0 else None


def extract_order_number(text: str, *, is_movie: bool = False) -> tuple[int | None, str | None]:
    for pattern in _EXPLICIT_ORDER_RES:
        if match := pattern.search(text):
            if (value := _parse_number_token(match[1])) is not None:
                return value, text[:match.start()]
    if match := _INLINE_ARABIC_RE.search(text):
        value = int(match[1])
        if 1 <= value <= 30:
            return value, text[:match.start()]
    if is_movie or " " in text:
        if match := _ROMAN_RE.search(text):
            if (value := _ROMAN_MAP.get(match[1].lower())) is not None:
                return value, text[:match.start()]
    return None, None


def extract_installment_number(text: str) -> int | None:
    return extract_order_number(_norm_text(text), is_movie=True)[0]


def _query_anchors(query: str) -> list[str]:
    base = stripped_base_query(query)
    raw = [base, *keyword_terms(base)]
    seen: dict[str, None] = {}
    for candidate in raw:
        key = _compact(candidate)
        if key:
            seen.setdefault(key, None)
    return sorted(seen, key=len, reverse=True)


@dataclass(frozen=True)
class _ParsedOnline:
    item: object
    original_index: int
    tier: int
    sub_kind: int
    group_key: str
    is_english: bool
    has_order_number: bool
    order_number: int
    sub_part: int
    year: int | None


def _parse_online(item, original_index: int, anchors: list[str],
                  query_wants_movie: bool, query_wants_special: bool) -> _ParsedOnline:
    name = getattr(item, "name", "") or ""
    tags = tuple(getattr(item, "tags", ()) or ())
    release = getattr(item, "release", "") or ""
    status = getattr(item, "status", "") or ""
    norm = _norm_text(name)
    english = is_english_edition(name, tags)
    year = _extract_year(norm) or _extract_year(" ".join((*tags, release, status)))

    cleaned = _strip_language_and_noise(norm)
    is_movie = (not query_wants_movie) and _contains_movie_keyword(cleaned)
    is_special = (not query_wants_special) and _contains_special_keyword(cleaned)
    sub_part = _extract_subpart(cleaned)

    number, prefix = extract_order_number(cleaned, is_movie=is_movie)
    if prefix is not None:
        prefix_compact = _compact(prefix)
    else:
        prefix_compact = _compact(_strip_subpart_and_year(cleaned))
    full_compact = _compact(cleaned)

    sub_kind = SUBKIND_MOVIE if is_movie else (SUBKIND_SPECIAL if is_special else SUBKIND_SERIES)
    matched_anchor = next((a for a in anchors if prefix_compact == a or full_compact == a), None)
    starts_anchor = next((a for a in anchors if prefix_compact.startswith(a) or full_compact.startswith(a)), None)
    contains_anchor = next((a for a in anchors if a in full_compact), None)

    if matched_anchor is not None:
        tier = TIER_MAIN_MOVIE if is_movie else (TIER_MAIN_SPECIAL if is_special else TIER_MAIN_SERIES)
        group_key = ""
    elif starts_anchor is not None:
        remainder = prefix_compact[len(starts_anchor):] if prefix_compact.startswith(starts_anchor) else ""
        is_spinoff_branch = remainder.startswith("之")
        if is_movie and not is_spinoff_branch:
            tier, group_key = TIER_MAIN_MOVIE, ""
        elif is_special and not is_spinoff_branch:
            tier, group_key = TIER_MAIN_SPECIAL, ""
        else:
            tier, group_key = TIER_SPIN_OFF, _normalized_group_key(prefix_compact)
    elif contains_anchor is not None:
        tier, group_key = TIER_RELATED, _normalized_group_key(prefix_compact)
    else:
        tier, group_key = TIER_OTHER, _normalized_group_key(prefix_compact)

    return _ParsedOnline(
        item=item,
        original_index=original_index,
        tier=tier,
        sub_kind=sub_kind,
        group_key=group_key,
        is_english=english,
        has_order_number=number is not None,
        order_number=number or 0,
        sub_part=sub_part,
        year=year,
    )


def sort_online_results(items: tuple | list, query: str) -> tuple:
    """按 Apple TV 版同款规则排序在线搜索结果。"""
    if len(items) <= 1:
        return tuple(items)
    anchors = _query_anchors(query)
    want_english = prefers_english(query)
    query_norm = _norm_text(stripped_base_query(query))
    query_wants_movie = _contains_movie_keyword(query_norm)
    query_wants_special = _contains_special_keyword(query_norm)

    parsed = [
        _parse_online(item, idx, anchors, query_wants_movie, query_wants_special)
        for idx, item in enumerate(items)
    ]

    group_first: dict[str, int] = {}
    group_counts: Counter[str] = Counter()
    for entry in parsed:
        if entry.group_key:
            group_first.setdefault(entry.group_key, entry.original_index)
            group_counts[entry.group_key] += 1

    def sort_key(entry: _ParsedOnline):
        english_group_rank = (0 if entry.is_english else 1) if want_english else 0
        if entry.tier >= TIER_SPIN_OFF and entry.group_key:
            group_tuple = (0 if group_counts[entry.group_key] > 1 else 1, group_first[entry.group_key], entry.group_key)
        else:
            group_tuple = (0, 0, "")
        lang_within_series = 0 if want_english else (1 if entry.is_english else 0)
        year_key = (0, entry.year) if entry.year is not None else (1, 0)
        return (
            english_group_rank,
            entry.tier,
            group_tuple,
            entry.sub_kind,
            lang_within_series,
            entry.order_number,
            1 if entry.has_order_number else 0,
            entry.sub_part,
            year_key,
            _natural_key(getattr(entry.item, "name", "") or ""),
            entry.original_index,
        )

    parsed.sort(key=sort_key)
    return tuple(entry.item for entry in parsed)


def local_relevance_key(hit, query: str):
    """本地片库相关度排序键：相关性分档 + 精确命中/剧集优先 + 年份/部数自然序。"""
    anchors = set(_query_anchors(query))
    row = hit.row
    score = hit.score
    bucket = 3 if score >= 90 else (2 if score >= 68 else 1)
    exact = _compact(row.get("name") or "") in anchors
    is_series = row.get("kind") == "series"
    year = row.get("year")
    year_key = (0, year) if year else (1, 0)
    installment = extract_installment_number(row.get("name") or "")
    inst_key = (0, installment) if installment is not None else (1, 0)
    return (
        -bucket,
        0 if exact else 1,
        0 if is_series else 1,
        year_key,
        inst_key,
        -score,
        _natural_key(row.get("name") or ""),
        row.get("sort_name") or "",
    )
