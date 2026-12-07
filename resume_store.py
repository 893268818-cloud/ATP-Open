import hashlib
import math
import sqlite3
from collections.abc import Iterable
from contextlib import closing
from pathlib import Path


class ResumeStore:
    def __init__(self, database: Path):
        self.database = database
        self.database.parent.mkdir(parents=True, exist_ok=True)
        with closing(self._connect()) as db, db:
            db.execute(
                "CREATE TABLE IF NOT EXISTS progress "
                "(media_key TEXT PRIMARY KEY, seconds REAL NOT NULL)"
            )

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
            db.executemany(
                "INSERT INTO progress (media_key, seconds) VALUES (?, ?) "
                "ON CONFLICT(media_key) DO UPDATE SET seconds = excluded.seconds",
                ((self._key(url), position) for url, position in positions),
            )

    def _connect(self):
        return sqlite3.connect(self.database, timeout=0.5)

    @staticmethod
    def _key(url: str) -> str:
        return hashlib.sha256(url.encode("utf-8")).hexdigest()

