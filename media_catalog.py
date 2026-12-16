import re
import sqlite3
import unicodedata
from contextlib import closing
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlsplit


VIDEO_SUFFIXES = {
    ".3gp", ".avi", ".flv", ".m2ts", ".m4v", ".mkv", ".mov", ".mp4",
    ".mpeg", ".mpg", ".mts", ".rmvb", ".ts", ".vob", ".webm", ".wmv",
}
LIST_SUFFIXES = {".m3u", ".m3u8"}
EPISODE_LABEL = re.compile(
    r"^(?P<title>.*?)(?P<episode>第\s*[0-9〇零一二三四五六七八九十百两]+\s*[集话話]"
    r"|(?<![A-Za-z0-9])S\d{1,3}[ ._-]*E\d{1,4}(?:E\d{1,4})?"
    r"|(?<![A-Za-z0-9])EP\d{1,4})(?!\d)",
    re.IGNORECASE,
)
EXTINF_TITLE = re.compile(r'^#EXTINF:(?:[^",]|"[^"]*")*,(.*)$', re.IGNORECASE)
SEASON_DIRECTORY = re.compile(r"^(?:season[ ._-]*\d+|s\d+|第[0-9一二三四五六七八九十]+季)$", re.IGNORECASE)


@dataclass(frozen=True)
class MediaItem:
    title: str
    episode: str
    address: str
    source: str
    kind: str = "media"
    progress_key: str = ""
    previous_addresses: tuple[str, ...] = ()

    @property
    def label(self) -> str:
        return f"{self.title} · {self.episode}" if self.episode else self.title


@dataclass(frozen=True)
class SearchResult:
    items: list[MediaItem]
    unavailable_sources: int


def normalized(value: str) -> str:
    return unicodedata.normalize("NFKC", value).casefold()


def keyword_terms(query: str) -> list[str]:
    return [term for term in re.split(r"[\s,、;/]+", normalized(query).strip()) if term]


def episode_parts(name: str, fallback: str = "") -> tuple[str, str]:
    match = EPISODE_LABEL.match(name)
    if not match:
        return name.strip(), ""
    title = re.sub(r"[._]+", " ", match["title"]).strip(" -·")
    episode = re.sub(r"\s+", "", match["episode"]).upper()
    return title or fallback or name.strip(), episode


def natural_order(value: str) -> list[tuple[int, int | str]]:
    return [(0, int(part)) if part.isdecimal() else (1, part)
            for part in re.split(r"(\d+)", normalized(value))]


class MediaCatalog:
    def __init__(self, database: Path):
        self.database = database
        with closing(self._connect()) as db, db:
            db.execute(
                "CREATE TABLE IF NOT EXISTS library_source "
                "(path TEXT PRIMARY KEY, kind TEXT NOT NULL)"
            )

    def add_folder(self, directory: str):
        folder = Path(directory).resolve()
        if not folder.is_dir():
            raise ValueError("找不到选中的视频文件夹。")
        self._add_source(folder, "folder")

    def add_playlist(self, filename: str):
        path = Path(filename).resolve()
        if path.suffix.casefold() not in LIST_SUFFIXES:
            raise ValueError("请选择 M3U 或 M3U8 片库文件。")
        if not self._playlist_items(path):
            raise ValueError("这份片库里没有可播放的条目。")
        self._add_source(path, "playlist")

    def search(self, title: str, limit: int = 80) -> SearchResult:
        terms = keyword_terms(title)
        if not terms:
            return SearchResult([], 0)
        matches = {}
        unavailable = 0

        def add(item: MediaItem):
            searchable = normalized(item.label)
            if all(term in searchable for term in terms):
                matches[item.title, item.episode, item.address] = item

        with closing(self._connect()) as db:
            sources = db.execute("SELECT path, kind FROM library_source ORDER BY path").fetchall()

        for source, kind in sources:
            path = Path(source)
            try:
                items = self._folder_items(path) if kind == "folder" else self._playlist_items(path)
                for item in items:
                    add(item)
            except (OSError, ValueError):
                unavailable += 1

        query = normalized(title.strip())
        ordered = sorted(
            matches.values(),
            key=lambda item: (
                normalized(item.title) != query,
                not normalized(item.title).startswith(query),
                natural_order(item.title),
                natural_order(item.episode),
                normalized(item.source),
            ),
        )
        return SearchResult(ordered[:limit], unavailable)

    def _add_source(self, path: Path, kind: str):
        with closing(self._connect()) as db, db:
            db.execute(
                "INSERT INTO library_source (path, kind) VALUES (?, ?) "
                "ON CONFLICT(path) DO UPDATE SET kind = excluded.kind",
                (str(path), kind),
            )

    def _connect(self):
        return sqlite3.connect(self.database, timeout=0.5)

    @staticmethod
    def _folder_items(folder: Path):
        if not folder.is_dir():
            raise FileNotFoundError(folder)
        for entry in folder.rglob("*"):
            if entry.suffix.casefold() not in VIDEO_SUFFIXES or not entry.is_file():
                continue
            parent = entry.parent
            season = parent.name if SEASON_DIRECTORY.fullmatch(parent.name) else ""
            title_folder = parent.parent if season and parent != folder else parent
            title, episode = episode_parts(entry.stem, title_folder.name)
            if season and episode and not episode.startswith("S"):
                episode = f"{season} · {episode}"
            yield MediaItem(title, episode, str(entry), folder.name)

    @staticmethod
    def _playlist_items(path: Path) -> list[MediaItem]:
        lines = path.read_text(encoding="utf-8-sig").splitlines()
        if any(line.lstrip().upper().startswith("#EXT-X-") for line in lines):
            raise ValueError("这是单条 HLS 播放清单。请在下方播放地址栏粘贴该地址。")
        result = []
        name = ""
        for raw in lines:
            line = raw.strip()
            if not line:
                continue
            if line.upper().startswith("#EXTINF:"):
                match = EXTINF_TITLE.match(line)
                name = match[1].strip() if match else ""
            elif not line.startswith("#"):
                try:
                    uri = urlsplit(line)
                    network = uri.scheme.casefold() in {"http", "https"} and bool(uri.hostname)
                except ValueError:
                    name = ""
                    continue
                local = path.parent / line
                if name and network:
                    title, episode = episode_parts(name)
                    result.append(MediaItem(title, episode, line, path.stem))
                elif name and local.suffix.casefold() in VIDEO_SUFFIXES and local.is_file():
                    title, episode = episode_parts(name)
                    result.append(MediaItem(title, episode, str(local.resolve()), path.stem))
                name = ""
        return result

