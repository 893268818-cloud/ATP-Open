"""片名近似匹配，支持汉字同音、错字和漏字。"""
import re
from difflib import SequenceMatcher
from functools import lru_cache

from media_catalog import normalized

_lazy_pinyin = None
_lazy_pinyin_checked = False


def _get_lazy_pinyin():
    """按需延迟加载 pypinyin，避免服务启动时预先把词典读入内存。"""
    global _lazy_pinyin, _lazy_pinyin_checked
    if not _lazy_pinyin_checked:
        _lazy_pinyin_checked = True
        try:
            from pypinyin import lazy_pinyin as fn
            _lazy_pinyin = fn
        except ImportError:
            _lazy_pinyin = None
    return _lazy_pinyin


HAN_TITLE = re.compile(r"[\u3400-\u9fff\uf900-\ufaff〇]+")


def compact_title(value: str) -> str:
    return "".join(char for char in normalized(value) if char.isalnum())


@lru_cache(maxsize=4096)
def phonetic_units(value: str) -> tuple[str, ...]:
    fn = _get_lazy_pinyin()
    if fn is None:
        return ()
    syllables = fn(value, errors=list)
    cleaned = (re.sub(r"[^0-9a-z]", "", normalized(syllable)) for syllable in syllables)
    return tuple(filter(None, cleaned))


def fuzzy_searchable(query: str) -> bool:
    text = compact_title(query)
    if HAN_TITLE.fullmatch(text):
        return 2 <= len(text) <= 30
    return 4 <= len(text) <= 40 and any(char.isalpha() for char in text)


def fuzzy_title_score(query: str, title: str) -> int:
    if not title or not fuzzy_searchable(query):
        return 0
    text = compact_title(query)
    name = compact_title(title)
    chinese = bool(HAN_TITLE.fullmatch(text))
    needle = (phonetic_units(text) or tuple(text)) if chinese else tuple(text)
    candidate = (phonetic_units(name) or tuple(name)) if chinese else tuple(name)
    length = len(needle)
    variation = 2 if length >= 6 else 1
    longest = min(len(candidate), length + variation)
    best = 0
    for size in range(max(2, length - variation), longest + 1):
        for start in range(len(candidate) - size + 1):
            part = candidate[start:start + size]
            if part == needle:
                return 100
            if length == 2:
                continue
            similarity = SequenceMatcher(None, needle, part, autojunk=False).ratio()
            same_edges = needle[0] == part[0] and needle[-1] == part[-1] and needle[0] != needle[-1]
            # 同音首尾都匹配时，允许中间同时漏字和错字。
            if similarity >= (2 / 3 if chinese else 0.75) or (chinese and same_edges and similarity >= 0.56):
                best = max(best, round(similarity * 90) + (5 if same_edges else 0))
    return best
