"""SQLite 存储层：版本化迁移、WAL、每请求独立连接。"""
import sqlite3
import threading
from contextlib import contextmanager
from pathlib import Path

MIGRATIONS = [
    # v1
    """
    CREATE TABLE source (
        id          INTEGER PRIMARY KEY,
        kind        TEXT NOT NULL CHECK (kind IN ('folder', 'playlist')),
        path        TEXT NOT NULL UNIQUE,
        name        TEXT NOT NULL,
        status      TEXT NOT NULL DEFAULT 'pending',
        message     TEXT NOT NULL DEFAULT '',
        item_count  INTEGER NOT NULL DEFAULT 0,
        scanned_at  REAL
    );

    CREATE TABLE title (
        id              INTEGER PRIMARY KEY,
        slug            TEXT NOT NULL UNIQUE,      -- 稳定键：规范化片名
        name            TEXT NOT NULL,
        original_name   TEXT NOT NULL DEFAULT '',
        kind            TEXT NOT NULL DEFAULT 'movie' CHECK (kind IN ('movie', 'series')),
        year            INTEGER,
        overview        TEXT NOT NULL DEFAULT '',
        genres          TEXT NOT NULL DEFAULT '',  -- 以 / 分隔
        rating          REAL,
        poster          TEXT NOT NULL DEFAULT '',  -- URL 或本地文件路径
        backdrop        TEXT NOT NULL DEFAULT '',
        pinyin          TEXT NOT NULL DEFAULT '',
        initials        TEXT NOT NULL DEFAULT '',
        added_at        REAL NOT NULL,
        updated_at      REAL NOT NULL
    );

    CREATE TABLE episode (
        id          INTEGER PRIMARY KEY,
        title_id    INTEGER NOT NULL REFERENCES title(id) ON DELETE CASCADE,
        source_id   INTEGER NOT NULL REFERENCES source(id) ON DELETE CASCADE,
        label       TEXT NOT NULL DEFAULT '',
        season      INTEGER,
        number      INTEGER,
        sort_key    TEXT NOT NULL,
        address     TEXT NOT NULL,
        progress_key TEXT NOT NULL,                -- 与桌面端 ResumeStore 一致的稳定键
        UNIQUE (source_id, title_id, label, address)
    );
    CREATE INDEX episode_title ON episode(title_id, sort_key);

    CREATE TABLE progress (
        progress_key TEXT PRIMARY KEY,
        seconds      REAL NOT NULL,
        duration     REAL,
        updated_at   REAL NOT NULL
    );
    CREATE INDEX progress_recent ON progress(updated_at DESC);

    CREATE TABLE search_log (
        query       TEXT PRIMARY KEY,
        hits        INTEGER NOT NULL DEFAULT 1,
        last_at     REAL NOT NULL
    );

    -- trigram 分词对中文按任意子串匹配，无需额外分词器（需 SQLite >= 3.34）
    CREATE VIRTUAL TABLE title_fts USING fts5(
        name, original_name, pinyin, initials, overview, genres,
        content='title', content_rowid='id', tokenize='trigram'
    );
    CREATE TRIGGER title_ai AFTER INSERT ON title BEGIN
        INSERT INTO title_fts(rowid, name, original_name, pinyin, initials, overview, genres)
        VALUES (new.id, new.name, new.original_name, new.pinyin, new.initials, new.overview, new.genres);
    END;
    CREATE TRIGGER title_ad AFTER DELETE ON title BEGIN
        INSERT INTO title_fts(title_fts, rowid, name, original_name, pinyin, initials, overview, genres)
        VALUES ('delete', old.id, old.name, old.original_name, old.pinyin, old.initials, old.overview, old.genres);
    END;
    CREATE TRIGGER title_au AFTER UPDATE ON title BEGIN
        INSERT INTO title_fts(title_fts, rowid, name, original_name, pinyin, initials, overview, genres)
        VALUES ('delete', old.id, old.name, old.original_name, old.pinyin, old.initials, old.overview, old.genres);
        INSERT INTO title_fts(rowid, name, original_name, pinyin, initials, overview, genres)
        VALUES (new.id, new.name, new.original_name, new.pinyin, new.initials, new.overview, new.genres);
    END;
    """,
    # v2
    """
    CREATE TABLE IF NOT EXISTS online_history (
        work_id       TEXT PRIMARY KEY,
        name          TEXT NOT NULL,
        poster        TEXT NOT NULL DEFAULT '',
        line_id       TEXT NOT NULL DEFAULT '',
        episode_label TEXT NOT NULL DEFAULT '',
        progress_key  TEXT NOT NULL DEFAULT '',
        seconds       REAL NOT NULL,
        duration      REAL,
        updated_at    REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS online_history_recent ON online_history(updated_at DESC);
    """,
    # v3
    """
    CREATE TABLE IF NOT EXISTS online_episode_state (
        progress_key  TEXT PRIMARY KEY,
        work_id       TEXT NOT NULL,
        episode_label TEXT NOT NULL DEFAULT '',
        seconds       REAL NOT NULL DEFAULT 0,
        duration      REAL,
        watched       INTEGER NOT NULL DEFAULT 0,
        updated_at    REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS online_episode_work ON online_episode_state(work_id, updated_at DESC);
    """,
    # v4
    """
    CREATE TABLE IF NOT EXISTS favorite (
        fav_key     TEXT PRIMARY KEY,
        kind        TEXT NOT NULL CHECK (kind IN ('online', 'local')),
        work_id     TEXT NOT NULL DEFAULT '',
        title_id    INTEGER,
        name        TEXT NOT NULL,
        poster      TEXT NOT NULL DEFAULT '',
        status      TEXT NOT NULL DEFAULT '',
        rating      REAL,
        line_id     TEXT NOT NULL DEFAULT '',
        created_at  REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS favorite_recent ON favorite(created_at DESC);
    """,
    # v5 — merged from the Windows/mobile line. IF NOT EXISTS makes the migration
    # safe for databases that already created this table under its old v2 slot.
    """
    CREATE TABLE IF NOT EXISTS recommendation_cache (
        category TEXT PRIMARY KEY,
        shelves  TEXT NOT NULL
    );
    """,
]


class Database:
    def __init__(self, path: Path):
        self.path = path
        path.parent.mkdir(parents=True, exist_ok=True)
        self.write_lock = threading.Lock()
        with self.connect() as db:
            db.execute("PRAGMA journal_mode=WAL")
            self._migrate(db)

    def _open(self) -> sqlite3.Connection:
        db = sqlite3.connect(self.path, timeout=5, check_same_thread=False)
        db.row_factory = sqlite3.Row
        db.execute("PRAGMA foreign_keys=ON")
        db.execute("PRAGMA synchronous=NORMAL")
        return db

    @contextmanager
    def connect(self):
        db = self._open()
        try:
            yield db
            db.commit()
        except BaseException:
            db.rollback()
            raise
        finally:
            db.close()

    @staticmethod
    def _migrate(db: sqlite3.Connection):
        version = db.execute("PRAGMA user_version").fetchone()[0]
        if version == 2:
            # Both development lines used user_version=2 for different schemas.
            # Detect the former windows-mobile branch and replay the shared v2–v4
            # migrations idempotently before applying the unified v5 cache table.
            tables = {row[0] for row in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
            if "recommendation_cache" in tables and "online_history" not in tables:
                version = 1
        for index, script in enumerate(MIGRATIONS[version:], start=version + 1):
            db.executescript(f"BEGIN;{script};PRAGMA user_version={index};COMMIT;")
