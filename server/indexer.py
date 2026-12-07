"""增量索引：扫描来源 → 合并到 title / episode。扫描在后台线程执行，写入串行化。"""
import logging
import re
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from media_catalog import natural_order, normalized
from title_match import phonetic_units

from .db import Database
from .providers import PROVIDERS, Entry, episode_numbers, split_year

log = logging.getLogger("hls.indexer")

def pinyin_keys(name: str) -> tuple[str, str]:
    """返回 (全拼, 首字母)，例如 谷雨 → ('guyu', 'gy')。非汉字原样保留。"""
    clean = phonetic_units(name)
    return "".join(clean), "".join(s[0] for s in clean)


def slug_of(name: str) -> str:
    return re.sub(r"[\s·._\-:：]+", "", normalized(name))


def sort_key(label: str) -> str:
    parts = natural_order(label)
    return "|".join(f"{p:010d}" if kind == 0 else str(p) for kind, p in parts)


class Indexer:
    def __init__(self, database: Database):
        self.db = database
        self.pool = ThreadPoolExecutor(max_workers=1, thread_name_prefix="indexer")
        self.running: set[int] = set()
        self.lock = threading.Lock()

    def schedule(self, source_id: int):
        with self.lock:
            if source_id in self.running:
                return
            self.running.add(source_id)
        with self.db.connect() as db:
            db.execute("UPDATE source SET status='scanning', message='' WHERE id=?", (source_id,))
        self.pool.submit(self._run, source_id)

    def schedule_all(self):
        with self.db.connect() as db:
            ids = [row[0] for row in db.execute("SELECT id FROM source")]
        for source_id in ids:
            self.schedule(source_id)

    def _run(self, source_id: int):
        try:
            self.scan(source_id)
        except Exception:  # 扫描失败只影响该来源
            log.exception("scan failed: %s", source_id)
        finally:
            with self.lock:
                self.running.discard(source_id)

    def scan(self, source_id: int):
        with self.db.connect() as db:
            row = db.execute("SELECT kind, path FROM source WHERE id=?", (source_id,)).fetchone()
        if row is None:
            return
        started = time.time()
        try:
            entries = list(PROVIDERS[row["kind"]].entries(Path(row["path"])))
        except (OSError, ValueError, UnicodeDecodeError) as exc:
            message = str(exc) if isinstance(exc, ValueError) else "来源无法读取，请检查路径是否存在。"
            with self.db.connect() as db:
                db.execute(
                    "UPDATE source SET status='error', message=?, scanned_at=? WHERE id=?",
                    (message, started, source_id),
                )
            return
        with self.db.write_lock, self.db.connect() as db:
            self._merge(db, source_id, entries, started)
        log.info("source %s indexed: %d entries in %.2fs", source_id, len(entries), time.time() - started)

    def _merge(self, db, source_id: int, entries: list[Entry], now: float):
        seen = set()
        for entry in entries:
            name, year = split_year(entry.title.strip())
            if not name:
                continue
            title_id = self._upsert_title(db, name, year, entry, now)
            season, number = episode_numbers(entry.episode)
            db.execute(
                """
                INSERT INTO episode (title_id, source_id, label, season, number, sort_key, address, progress_key)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(source_id, title_id, label, address) DO UPDATE SET
                    season=excluded.season, number=excluded.number, sort_key=excluded.sort_key
                """,
                (title_id, source_id, entry.episode, season, number,
                 f"{season or 0:04d}|{number or 0:06d}|{sort_key(entry.episode)}",
                 entry.address, entry.address),
            )
            seen.add((title_id, entry.episode, entry.address))

        stale = [r[0] for r in db.execute(
            "SELECT id, title_id, label, address FROM episode WHERE source_id=?", (source_id,))
            if tuple(r)[1:] not in seen]
        db.executemany("DELETE FROM episode WHERE id=?", [(i,) for i in stale])
        db.execute("DELETE FROM title WHERE id NOT IN (SELECT DISTINCT title_id FROM episode)")
        db.execute(
            """UPDATE title SET kind = CASE WHEN (SELECT COUNT(*) FROM episode e WHERE e.title_id=title.id
                   AND e.label != '') > 0 THEN 'series' ELSE 'movie' END"""
        )
        db.execute(
            "UPDATE source SET status='ready', message='', item_count=?, scanned_at=? WHERE id=?",
            (len(seen), now, source_id),
        )

    @staticmethod
    def _upsert_title(db, name: str, year: int | None, entry: Entry, now: float) -> int:
        slug = slug_of(name)
        meta = entry.meta
        row = db.execute("SELECT * FROM title WHERE slug=?", (slug,)).fetchone()
        if row is None:
            full, initials = pinyin_keys(name)
            cursor = db.execute(
                """INSERT INTO title (slug, name, original_name, year, overview, genres, rating,
                       poster, backdrop, pinyin, initials, added_at, updated_at)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
                (slug, name, meta.original_name, year or meta.year, meta.overview, "/".join(meta.genres),
                 meta.rating, meta.poster, meta.backdrop, full, initials, now, now),
            )
            return cursor.lastrowid
        # 只补空字段，不用空值覆盖已有元数据（多个来源合并同一部剧）
        updates = {
            "original_name": meta.original_name, "year": year or meta.year, "overview": meta.overview,
            "genres": "/".join(meta.genres), "rating": meta.rating, "poster": meta.poster,
            "backdrop": meta.backdrop,
        }
        changes = {k: v for k, v in updates.items() if v and not row[k]}
        if changes:
            assignments = ", ".join(f"{k}=?" for k in changes)
            db.execute(f"UPDATE title SET {assignments}, updated_at=? WHERE id=?",
                       (*changes.values(), now, row["id"]))
        return row["id"]
