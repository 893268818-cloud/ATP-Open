"""关键字搜索：中文子串 + 拼音全拼 + 拼音首字母 + 原名 + 简介，统一打分排序。

召回：FTS5 trigram（>=3 字符）与标题字段 LIKE（覆盖 1~2 字的中文短词）取并集。
排序：字段权重 × 匹配位置（完全 > 前缀 > 包含）+ 近期观看/评分轻微加权。
"""
import difflib
import re
import time
from collections import Counter
from dataclasses import dataclass
from typing import Literal

from media_catalog import keyword_terms, normalized
from search_sort import local_relevance_key
from title_match import HAN_TITLE, compact_title, fuzzy_searchable, fuzzy_title_score, phonetic_units

from .indexer import pinyin_keys
from .providers import episode_numbers

EPISODE_HINT = re.compile(r"(第\s*[0-9〇零一二三四五六七八九十百两]+\s*[集话話]|(?<![a-z0-9])(?:S\d+\s*E\d+|EP?\s*\d+)(?![0-9]))", re.I)
CJK = re.compile(r"[一-鿿]")
HOMOPHONE_FACTOR = 0.6  # 同音字（输入法选错字）匹配打折
SearchKind = Literal["", "movie", "series", "anime", "variety", "shorts", "other"]
GENRE_KINDS = {
    "动画": "anime", "動漫": "anime", "动漫": "anime", "animation": "anime", "anime": "anime",
    "短剧": "shorts", "微短剧": "shorts",
    "综艺": "variety", "纪录片": "variety", "documentary": "variety",
}

FIELD_WEIGHTS = {
    # 字段: (完全匹配, 前缀, 包含)
    "name": (100, 80, 60),
    "original_name": (70, 55, 45),
    "initials": (65, 50, 30),
    "pinyin": (60, 48, 35),
    "genres": (25, 25, 20),
    "overview": (0, 0, 8),
}
SORTS = {
    "relevance": None,
    "year": lambda r: (-(r["year"] or 0), r["name"]),
    "rating": lambda r: (-(r["rating"] or 0), r["name"]),
    "added": lambda r: -r["added_at"],
    "name": lambda r: r["sort_name"],
}


def split_episode_hint(query: str) -> tuple[str, int | None]:
    """「谷雨 第3集」「谷雨 ep3」→ ('谷雨', 3)，用于直达剧集。"""
    match = EPISODE_HINT.search(query)
    if not match:
        return query, None
    _, number = episode_numbers(match[1].upper() if match[1][0] in "eEsS" else match[1])
    if number is None and (digits := re.search(r"\d+", match[1])):
        number = int(digits[0])
    rest = (query[: match.start()] + " " + query[match.end():]).strip()
    return (rest, number) if rest else (query, None)


def compact(value: str) -> str:
    return re.sub(r"[\s·._\-:：]+", "", normalized(value or ""))


def search_kind(row: dict) -> str:
    for genre in (row["genres"] or "").split("/"):
        if kind := GENRE_KINDS.get(normalized(genre)):
            return kind
    return row["kind"]


@dataclass
class Hit:
    row: dict
    score: float
    matched: str
    ranges: list[tuple[int, int]]


def _match_field(term: str, text: str, weights) -> tuple[float, int]:
    if not text:
        return 0, -1
    exact, prefix, contains = weights
    if text == term:
        return exact, 0
    if text.startswith(term):
        return prefix, 0
    pos = text.find(term)
    return (contains - min(pos, 10), pos) if pos >= 0 else (0, -1)


def score_row(row: dict, terms: list[str]) -> Hit | None:
    total, best_field, ranges = 0.0, "", []
    name_norm = normalized(row["name"])
    for term in terms:
        best = (0.0, "")
        for field, weights in FIELD_WEIGHTS.items():
            value = row[field] or ""
            text = compact(value) if field in {"name", "original_name"} else normalized(value)
            score, pos = _match_field(compact(term) if field != "overview" else term, text, weights)
            if field == "pinyin" and pos > 0 and len(term) < 3:
                score = 0  # 拼音中段短串（如 xion[gt]u）噪音太大，只认前缀
            if field == "initials" and pos > 0 and len(term) < 2:
                score = 0
            if score > best[0]:
                best = (score, field)
        if best[0] == 0 and CJK.search(term):
            sound, _ = pinyin_keys(term)
            score, _ = _match_field(sound, row["pinyin"] or "", FIELD_WEIGHTS["pinyin"])
            best = (score * HOMOPHONE_FACTOR, "homophone")
        if best[0] == 0:
            return None  # 多关键字为 AND 语义
        total += best[0]
        best_field = best_field or best[1]
        pos = name_norm.find(term)
        if pos >= 0:
            ranges.append((pos, pos + len(term)))
    total += min(row.get("rating") or 0, 10) * 0.3
    if row.get("watched_at"):
        total += 5 if time.time() - row["watched_at"] < 14 * 86400 else 2
    return Hit(row, total / len(terms), best_field, sorted(ranges))


class SearchEngine:
    def __init__(self, database):
        self.db = database

    BASE = """
        SELECT t.*, COUNT(e.id) AS episode_count,
               (SELECT MAX(p.updated_at) FROM progress p
                  JOIN episode pe ON pe.progress_key = p.progress_key
                 WHERE pe.title_id = t.id) AS watched_at
          FROM title t JOIN episode e ON e.title_id = t.id
    """

    def _candidates(self, db, terms: list[str]) -> list[dict]:
        ids: set[int] = set()
        longest = max(terms, key=len)
        if len(longest) >= 3:
            phrase = '"' + longest.replace('"', '""') + '"'
            ids.update(r[0] for r in db.execute(
                "SELECT rowid FROM title_fts WHERE title_fts MATCH ? LIMIT 500", (phrase,)))
        like = f"%{compact(longest)}%"
        ids.update(r[0] for r in db.execute(
            """SELECT id FROM title WHERE
                 replace(replace(lower(name),' ',''),'·','') LIKE ?
                 OR replace(lower(original_name),' ','') LIKE ?
                 OR pinyin LIKE ? OR initials LIKE ? OR lower(genres) LIKE ?
               LIMIT 2000""", (like, like, like, like, f"%{longest}%")))
        if CJK.search(longest) and (sound := pinyin_keys(longest)[0]):
            ids.update(r[0] for r in db.execute(
                "SELECT id FROM title WHERE pinyin LIKE ? LIMIT 500", (f"%{sound}%",)))
        if not ids:
            return []
        marks = ",".join("?" * len(ids))
        rows = db.execute(f"{self.BASE} WHERE t.id IN ({marks}) GROUP BY t.id", tuple(ids))
        return [dict(r) for r in rows]

    def _fuzzy_hits(self, db, query: str) -> list[Hit]:
        if not fuzzy_searchable(query):
            return []
        text = compact_title(query)
        sounds = phonetic_units(text) if HAN_TITLE.fullmatch(text) else ()
        phonetic = (sounds[0], sounds[-1]) if sounds else (text[:2], text[-2:])
        literal = (text[:2], text[-2:])
        params = tuple(f"%{part}%" for part in (*phonetic, *literal, *literal))
        candidates = db.execute(
            """SELECT id, name, original_name FROM title
                WHERE pinyin LIKE ? OR pinyin LIKE ?
                   OR lower(name) LIKE ? OR lower(name) LIKE ?
                   OR lower(original_name) LIKE ? OR lower(original_name) LIKE ?
                LIMIT 1600""", params,
        )
        scores = {}
        for row in candidates:
            score = max(fuzzy_title_score(query, row["name"]), fuzzy_title_score(query, row["original_name"]))
            if score:
                scores[row["id"]] = score
        if not scores:
            return []
        marks = ",".join("?" * len(scores))
        rows = db.execute(f"{self.BASE} WHERE t.id IN ({marks}) GROUP BY t.id", tuple(scores))
        return [Hit(dict(row), scores[row["id"]], "fuzzy", []) for row in rows]

    def search(self, query: str, *, kind: str = "", genre: str = "", year: int | None = None,
               sort: str = "relevance", offset: int = 0, limit: int = 24, log_query: bool = True) -> dict:
        query, episode_hint = split_episode_hint(query)
        terms = keyword_terms(query)
        with self.db.connect() as db:
            if terms:
                hits = [h for row in self._candidates(db, terms) if (h := score_row(row, terms))]
                if not hits and len(terms) == 1:
                    hits = self._fuzzy_hits(db, terms[0])
            else:
                rows = db.execute(f"{self.BASE} GROUP BY t.id").fetchall()
                hits = [Hit(dict(r), 0, "", []) for r in rows]

            facets = self._facets([h.row for h in hits])
            if genre:
                hits = [h for h in hits if genre in (h.row["genres"] or "").split("/")]
            if year:
                hits = [h for h in hits if h.row["year"] == year]
            if genre or year:
                facets["kind"] = dict(Counter(search_kind(h.row) for h in hits))
            if kind:
                hits = [h for h in hits if search_kind(h.row) == kind]

            for h in hits:
                h.row["sort_name"] = h.row["pinyin"] or normalized(h.row["name"])
            key = SORTS.get(sort)
            if key:
                hits.sort(key=lambda h: key(h.row))
            elif terms:
                hits.sort(key=lambda h: local_relevance_key(h, query))
            else:
                hits.sort(key=lambda h: (-h.score, h.row["sort_name"]))

            suggestion = ""
            if terms and not hits:
                suggestion = self._did_you_mean(db, " ".join(terms))
            page = hits[offset: offset + limit]
            jumps = {}
            if episode_hint is not None and page:
                marks = ",".join("?" * len(page))
                jumps = {r[0]: (r[1], r[2]) for r in db.execute(
                    f"SELECT title_id, MIN(id), label FROM episode WHERE number=? AND title_id IN ({marks}) "
                    "GROUP BY title_id", (episode_hint, *[h.row["id"] for h in page]))}
            if terms and log_query and hits:
                db.execute(
                    """INSERT INTO search_log (query, hits, last_at) VALUES (?, 1, ?)
                       ON CONFLICT(query) DO UPDATE SET hits = hits + 1, last_at = excluded.last_at""",
                    (" ".join(terms), time.time()))
        return {
            "query": query,
            "total": len(hits),
            "items": [self._card(h, jumps.get(h.row["id"])) for h in page],
            "episode_hint": episode_hint,
            "facets": facets,
            "suggestion": suggestion,
        }

    def record_query(self, query: str) -> None:
        cleaned = " ".join((query or "").split())[:80]
        if not cleaned:
            return
        with self.db.write_lock, self.db.connect() as db:
            db.execute(
                """INSERT INTO search_log (query, hits, last_at) VALUES (?, 1, ?)
                   ON CONFLICT(query) DO UPDATE SET hits = hits + 1, last_at = excluded.last_at""",
                (cleaned, time.time()),
            )

    def recent_queries(self, limit: int = 10) -> list[str]:
        with self.db.connect() as db:
            return [r[0] for r in db.execute(
                "SELECT query FROM search_log ORDER BY last_at DESC LIMIT ?", (limit,))]

    def delete_query(self, query: str) -> None:
        cleaned = " ".join((query or "").split())
        if not cleaned:
            return
        with self.db.write_lock, self.db.connect() as db:
            db.execute("DELETE FROM search_log WHERE query=?", (cleaned,))

    def clear_queries(self) -> None:
        with self.db.write_lock, self.db.connect() as db:
            db.execute("DELETE FROM search_log")

    def suggest(self, query: str, limit: int = 8) -> dict:
        terms = keyword_terms(query)
        if not terms:
            with self.db.connect() as db:
                recent = [r[0] for r in db.execute(
                    "SELECT query FROM search_log ORDER BY last_at DESC LIMIT 8")]
                popular = [r[0] for r in db.execute(
                    "SELECT query FROM search_log ORDER BY hits DESC, last_at DESC LIMIT 8")]
            return {"query": query, "items": [], "recent": recent, "popular": popular}
        result = self.search(query, limit=limit, log_query=False)
        return {"query": query, "items": result["items"], "total": result["total"],
                "suggestion": result["suggestion"]}

    @staticmethod
    def _card(hit: Hit, jump=None) -> dict:
        r = hit.row
        return {
            "jump": {"episode_id": jump[0], "label": jump[1]} if jump else None,
            "id": r["id"], "name": r["name"], "original_name": r["original_name"], "kind": r["kind"],
            "search_kind": search_kind(r),
            "year": r["year"], "rating": r["rating"],
            "genres": [g for g in (r["genres"] or "").split("/") if g],
            "overview": r["overview"][:160],
            "episode_count": r["episode_count"],
            "poster": f"/api/titles/{r['id']}/poster",
            "matched": hit.matched, "highlight": hit.ranges,
            "score": round(hit.score, 1),
        }

    @staticmethod
    def _facets(rows: list[dict]) -> dict:
        kinds = Counter(search_kind(r) for r in rows)
        genres = Counter(g for r in rows for g in (r["genres"] or "").split("/") if g)
        years = Counter(r["year"] for r in rows if r["year"])
        return {
            "kind": dict(kinds),
            "genre": [{"value": g, "count": c} for g, c in genres.most_common(20)],
            "year": [{"value": y, "count": c} for y, c in sorted(years.items(), reverse=True)],
        }

    @staticmethod
    def _did_you_mean(db, query: str) -> str:
        names = [r[0] for r in db.execute("SELECT name FROM title")]
        variants = {}
        for name in names:  # 中英混排片名分别比对，避免长英文名稀释相似度
            for part in {normalized(name), *normalized(name).split()}:
                variants.setdefault(part, name)
        close = difflib.get_close_matches(normalized(query), list(variants), n=1, cutoff=0.6)
        return variants[close[0]] if close else ""
