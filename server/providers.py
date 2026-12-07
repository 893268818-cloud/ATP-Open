"""片源提供者。每个提供者把一个来源转换为统一的 Entry 流，索引器不关心来源细节。

新增来源时实现 Provider 协议并在 PROVIDERS 中注册即可（例如自建 CMS、对象存储清单）。
"""
import re
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterator, Protocol
from urllib.parse import urlsplit

from media_catalog import SEASON_DIRECTORY, VIDEO_SUFFIXES, episode_parts

IMAGE_NAMES = ("poster", "folder", "cover")
IMAGE_SUFFIXES = (".jpg", ".jpeg", ".png", ".webp")
EXTINF = re.compile(r'^#EXTINF:\s*(?P<duration>-?[\d.]+)?(?P<attrs>(?:[^",]|"[^"]*")*),(?P<name>.*)$', re.I)
ATTR = re.compile(r'([\w-]+)="([^"]*)"')
YEAR = re.compile(r"[\(\[（【\s.]((?:19|20)\d{2})[\)\]）】\s.]?$")
CHINESE_NUMERALS = {c: i for i, c in enumerate("零一二三四五六七八九")} | {"〇": 0, "两": 2}


@dataclass
class Metadata:
    original_name: str = ""
    year: int | None = None
    overview: str = ""
    genres: list[str] = field(default_factory=list)
    rating: float | None = None
    poster: str = ""
    backdrop: str = ""


@dataclass
class Entry:
    title: str
    episode: str
    address: str
    meta: Metadata = field(default_factory=Metadata)


class Provider(Protocol):
    def entries(self, path: Path) -> Iterator[Entry]: ...


def split_year(title: str) -> tuple[str, int | None]:
    match = YEAR.search(title)
    if match and match.start() > 0:
        return title[: match.start()].strip(" .-_"), int(match[1])
    return title, None


def chinese_number(text: str) -> int | None:
    if text.isdecimal():
        return int(text)
    total, current = 0, 0
    for char in text:
        if char in CHINESE_NUMERALS:
            current = CHINESE_NUMERALS[char]
        elif char == "十":
            total += (current or 1) * 10
            current = 0
        elif char == "百":
            total += (current or 1) * 100
            current = 0
        else:
            return None
    return total + current or None


def episode_numbers(label: str) -> tuple[int | None, int | None]:
    """返回 (季, 集)。支持 S01E02、EP03、第十二集、Season 2 · 第3集。"""
    if m := re.search(r"S(\d+)\s*E(\d+)", label, re.I):
        return int(m[1]), int(m[2])
    season = None
    if m := re.search(r"(?:season[ ._-]*|^S)(\d+)|第([0-9一二三四五六七八九十]+)季", label, re.I):
        season = int(m[1]) if m[1] else chinese_number(m[2])
    if m := re.search(r"EP\s*(\d+)", label, re.I):
        return season, int(m[1])
    if m := re.search(r"第\s*([0-9〇零一二三四五六七八九十百两]+)\s*[集话話]", label):
        return season, chinese_number(m[1])
    return season, None


def read_nfo(path: Path) -> Metadata:
    """读取 Kodi / Jellyfin / Emby 通用的 NFO 元数据。"""
    meta = Metadata()
    try:
        root = ET.fromstring(path.read_text(encoding="utf-8-sig", errors="replace"))
    except (ET.ParseError, OSError):
        return meta
    text = lambda tag: (root.findtext(tag) or "").strip()
    meta.original_name = text("originaltitle")
    year = text("year") or text("premiered")[:4]
    meta.year = int(year) if year.isdecimal() else None
    meta.overview = text("plot") or text("outline")
    meta.genres = [g.text.strip() for g in root.findall("genre") if g.text and g.text.strip()]
    rating = text("rating") or root.findtext("ratings/rating/value") or ""
    try:
        meta.rating = round(float(rating), 1) if rating else None
    except ValueError:
        pass
    meta.poster = text("thumb")
    return meta


def find_image(folder: Path, names=IMAGE_NAMES) -> str:
    for name in names:
        for suffix in IMAGE_SUFFIXES:
            candidate = folder / f"{name}{suffix}"
            if candidate.is_file():
                return str(candidate)
    return ""


class FolderProvider:
    """本地目录：剧名/Season 1/剧名 S01E01.mkv、剧名/第1集.mp4、电影名 (2020)/电影名.mkv。"""

    def entries(self, folder: Path) -> Iterator[Entry]:
        if not folder.is_dir():
            raise FileNotFoundError(folder)
        meta_cache: dict[Path, Metadata] = {}
        for file in sorted(folder.rglob("*")):
            if file.suffix.casefold() not in VIDEO_SUFFIXES or not file.is_file():
                continue
            parent = file.parent
            season = parent.name if SEASON_DIRECTORY.fullmatch(parent.name) else ""
            show_dir = parent.parent if season and parent != folder else parent
            fallback = show_dir.name if show_dir != folder else ""
            title, episode = episode_parts(file.stem, fallback)
            if season and episode and not episode.upper().startswith("S"):
                episode = f"{season} · {episode}"
            if not episode and fallback and show_dir != folder:
                # 电影目录：以目录名为片名，更干净（文件名常带分辨率、压制组等）
                title = fallback
            if show_dir not in meta_cache:
                meta_cache[show_dir] = self._folder_meta(show_dir, folder)
            meta = meta_cache[show_dir]
            if not meta.poster:
                meta.poster = find_image(parent, (file.stem, f"{file.stem}-poster"))
            yield Entry(title, episode, str(file.resolve()), meta)

    @staticmethod
    def _folder_meta(show_dir: Path, root: Path) -> Metadata:
        meta = Metadata()
        if show_dir != root:
            for nfo in ("tvshow.nfo", "movie.nfo"):
                if (show_dir / nfo).is_file():
                    meta = read_nfo(show_dir / nfo)
                    break
            meta.poster = meta.poster if meta.poster.startswith("http") else find_image(show_dir)
            meta.backdrop = find_image(show_dir, ("fanart", "backdrop", "background"))
        return meta


class PlaylistProvider:
    """扩展 M3U：支持 tvg-name / tvg-logo / group-title 与本地相对路径。"""

    def entries(self, path: Path) -> Iterator[Entry]:
        lines = path.read_text(encoding="utf-8-sig").splitlines()
        if any(line.lstrip().upper().startswith("#EXT-X-") for line in lines):
            raise ValueError("这是单条 HLS 播放清单，不是片库清单。")
        info = None
        for raw in lines:
            line = raw.strip()
            if not line:
                continue
            if line.upper().startswith("#EXTINF"):
                info = EXTINF.match(line)
                continue
            if line.startswith("#"):
                continue
            if info is None:
                continue
            attrs = dict(ATTR.findall(info["attrs"] or ""))
            name = info["name"].strip() or attrs.get("tvg-name", "")
            info = None
            address = self._address(path, line)
            if not name or not address:
                continue
            title, episode = episode_parts(name)
            meta = Metadata(poster=attrs.get("tvg-logo", ""), overview=attrs.get("x-overview", ""))
            if group := attrs.get("group-title"):
                meta.genres = [g.strip() for g in re.split(r"[/;|,]", group) if g.strip()]
            if year := attrs.get("x-year", ""):
                meta.year = int(year) if year.isdecimal() else None
            yield Entry(title, episode, address, meta)

    @staticmethod
    def _address(path: Path, line: str) -> str:
        try:
            uri = urlsplit(line)
        except ValueError:
            return ""
        if uri.scheme.casefold() in {"http", "https"} and uri.hostname:
            return line
        local = (path.parent / line).resolve()
        if local.suffix.casefold() in VIDEO_SUFFIXES and local.is_file():
            return str(local)
        return ""


PROVIDERS: dict[str, Provider] = {"folder": FolderProvider(), "playlist": PlaylistProvider()}
