import hashlib
import math
import sqlite3
import time
from collections.abc import Iterable
from contextlib import closing
from dataclasses import astuple, dataclass
from pathlib import Path


@dataclass(frozen=True)
class OnlineResume:
    title_id: str
    name: str
    poster: str
    line_id: str
    episode_key: str
    label: str
    duration: float


class ResumeStore:
    def __init__(self, database: Path):
        self.database = database
        self.database.parent.mkdir(parents=True, exist_ok=True)
        with closing(self._connect()) as db, db:
            db.execute(
                "CREATE TABLE IF NOT EXISTS progress "
                "(media_key TEXT PRIMARY KEY, seconds REAL NOT NULL)"
            )
            db.execute("""
                CREATE TABLE IF NOT EXISTS online_history (
                    title_id TEXT PRIMARY KEY, name TEXT NOT NULL, poster TEXT NOT NULL,
                    line_id TEXT NOT NULL, episode_key TEXT NOT NULL, label TEXT NOT NULL,
                    duration REAL NOT NULL, seconds REAL NOT NULL, finished INTEGER NOT NULL, updated_at REAL NOT NULL
                )
            """)

    def position(self, url: str, previous_addresses: tuple[str, ...] = ()) -> float:
        return self.positions([(url, *previous_addresses)])[0]

    def positions(self, keys: Iterable[tuple[str, ...]]) -> list[float]:
        def find_position(addresses: tuple[str, ...]) -> float:
            for address in addresses:
                row = db.execute(
                    "SELECT seconds FROM progress WHERE media_key = ?",
                    (self._key(address),),
                ).fetchone()
                if row and isinstance(row[0], (int, float)) and math.isfinite(row[0]):
                    return max(0, row[0])
            return 0

        with closing(self._connect()) as db:
            return [find_position(addresses) for addresses in keys]

    def save(self, url: str, position: float):
        if not math.isfinite(position) or position < 0:
            return
        self._write_positions(((url, position),))

    def reset(self, urls: Iterable[str]):
        """将进度显式写为零，防止读取时回退到历史地址。"""
        self._write_positions((url, 0) for url in urls)

    def _write_positions(self, positions: Iterable[tuple[str, float]]):
        with closing(self._connect()) as db, db:
            self._save_positions(db, positions)

    def save_online(self, episode: OnlineResume, position: float, *, finished: bool = False):
        if not math.isfinite(position) or position < 0:
            return
        with closing(self._connect()) as db, db:
            self._save_positions(db, ((episode.episode_key, position),))
            db.execute("""
                INSERT INTO online_history
                    (title_id, name, poster, line_id, episode_key, label, duration, seconds, finished, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(title_id) DO UPDATE SET
                    name=excluded.name, poster=excluded.poster, line_id=excluded.line_id,
                    episode_key=excluded.episode_key, label=excluded.label, duration=excluded.duration,
                    seconds=excluded.seconds, finished=excluded.finished, updated_at=excluded.updated_at
            """, (*astuple(episode), position, finished, time.time()))

    def recent_online(self, limit: int = 12) -> list[dict]:
        with closing(self._connect()) as db:
            db.row_factory = sqlite3.Row
            return [dict(row) for row in db.execute("""
                SELECT title_id, name, poster, line_id, label, duration, seconds, finished, updated_at
                FROM online_history ORDER BY updated_at DESC LIMIT ?
            """, (limit,))]

    def online_entry(self, title_id: str) -> sqlite3.Row | None:
        with closing(self._connect()) as db:
            db.row_factory = sqlite3.Row
            return db.execute("""
                SELECT line_id, episode_key, finished FROM online_history WHERE title_id=?
            """, (title_id,)).fetchone()

    def _save_positions(self, db, positions: Iterable[tuple[str, float]]):
        db.executemany(
            "INSERT INTO progress (media_key, seconds) VALUES (?, ?) "
            "ON CONFLICT(media_key) DO UPDATE SET seconds = excluded.seconds",
            ((self._key(key), position) for key, position in positions),
        )

    def _connect(self):
        return sqlite3.connect(self.database, timeout=0.5)

    @staticmethod
    def _key(url: str) -> str:
        return hashlib.sha256(url.encode("utf-8")).hexdigest()

