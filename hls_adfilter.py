"""HLS（.m3u8）在线片源插播广告识别与无感过滤。

结合在线片源多条线路的实际播放清单特征，采用四重高精度规则识别中插/片尾广告片段：
1. 帧率网格异常（对抗高频伪造 #EXT-X-DISCONTINUITY 的线路，如 24fps 正片里混入 25fps/30fps 广告）；
2. 重复广告指纹（同一集内多处插入完全相同切片时长组合的广告块，即便广告与正片同帧率也能识别）；
3. 稀疏不连续夹心块（常规线路里夹在长正片块之间的 4~45 秒短不连续片段）；
4. 独立广告域名/路径特征块。

安全保护：
- 仅对点播清单（含 #EXT-X-ENDLIST 且时长 >= 3 分钟）启用；
- 保留独立音轨/多码率以外的完整关键帧与密钥（#EXT-X-KEY / #EXT-X-MAP），所有保留切片改写为绝对 URL；
- 总移除时长超过正片 15% 或 5 分钟时自动放弃过滤并回退原始地址，绝不误删正片。
"""
from dataclasses import dataclass
import logging
import re
import ssl
from collections import Counter
from http.client import HTTPException
from statistics import median
from urllib.error import HTTPError
from urllib.parse import urljoin, urlsplit
from urllib.request import ProxyHandler, Request, build_opener

from stream_prober import parse_master_variants, sanitize_url

log = logging.getLogger("hls.adfilter")

USER_AGENT = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
PLAYLIST_LIMIT = 5_000_000
FETCH_TIMEOUT = 5.0
MIN_VOD_SECONDS = 180.0
MIN_VOD_SEGMENTS = 20
MAX_AD_SECONDS_PER_BLOCK = 60.0
MAX_REMOVED_RATIO = 0.15
MAX_REMOVED_TOTAL_SECONDS = 300.0

_URI_ATTR_RE = re.compile(r'URI="([^"]+)"')
_BANDWIDTH_RE = re.compile(r"BANDWIDTH=(\d+)")
_AD_PATH_RE = re.compile(r"(?:^|/)(?:ad|ads|advert|adverts|guanggao|promo|sponsor)(?:/|_|-|\.)", re.I)
_FPS_GRID = (24.0, 25.0, 30.0, 24000.0 / 1001.0, 30000.0 / 1001.0)
_FPS_TOLERANCE = 0.035


@dataclass(frozen=True)
class Segment:
    duration: float
    uri: str
    extinf_line: str
    extra_lines: tuple[str, ...]
    key_line: str | None
    map_line: str | None


@dataclass(frozen=True)
class AdFilterResult:
    playlist: str
    removed_blocks: int
    removed_segments: int
    removed_seconds: float
    ad_ranges: tuple[tuple[float, float], ...]
    media_url: str


def _resolve_attr_uri(line: str, base_url: str) -> str:
    return _URI_ATTR_RE.sub(lambda m: f'URI="{urljoin(base_url, m[1])}"', line)


def _fits_fps(duration: float, fps: float) -> bool:
    if duration <= 0:
        return False
    frames = duration * fps
    return abs(frames - round(frames)) <= _FPS_TOLERANCE


def _dominant_fps(durations: list[float]) -> tuple[float, float]:
    if not durations:
        return 0.0, 0.0
    best_fps = 0.0
    best_count = -1
    for fps in _FPS_GRID:
        count = sum(1 for d in durations if _fits_fps(d, fps))
        if count > best_count:
            best_count = count
            best_fps = fps
    return best_fps, best_count / len(durations)


def _url_group(uri: str) -> tuple[str, str]:
    parsed = urlsplit(uri)
    path = parsed.path or ""
    parent = path.rsplit("/", 1)[0] if "/" in path else ""
    return (parsed.netloc.lower(), parent)


def _is_nontrivial_signature(sig: tuple[float, ...], *, dense_blocks: bool) -> bool:
    distinct = set(sig)
    if dense_blocks:
        # 伪造高频 DISCONTINUITY 的线路（上百个 2~5 片短块）要求至少 4 个互异非整数时长，杜绝相邻正常短块偶然撞签名
        non_int = sum(1 for v in sig if abs(v - round(v)) > 0.02)
        return len(sig) >= 4 and len(distinct) >= 4 and non_int >= 4
    if len(sig) >= 3 and len(distinct) >= 2:
        return True
    non_int = sum(1 for v in sig if abs(v - round(v)) > 0.02)
    return len(sig) >= 2 and len(distinct) >= 2 and non_int >= 2


def parse_master_variant(text: str, base_url: str) -> str | None:
    """若是主播放清单（Master Playlist），返回清晰度与码率最高的子清单地址；含独立音轨时返回 None。"""
    variants, has_audio = parse_master_variants(text, base_url)
    if not variants or has_audio:
        return None
    return variants[0].url


def _parse_media_playlist(text: str, base_url: str) -> tuple[list[str], list[list[Segment]], bool]:
    raw_lines = text.lstrip("\ufeff").splitlines()
    headers: list[str] = []
    blocks: list[list[Segment]] = [[]]
    has_endlist = False
    seen_segment = False
    active_key: str | None = None
    active_map: str | None = None
    pending_extinf: str | None = None
    pending_dur: float | None = None
    pending_extra: list[str] = []

    for raw in raw_lines:
        line = raw.strip()
        if not line:
            continue
        if line == "#EXT-X-ENDLIST":
            has_endlist = True
            continue
        if line == "#EXT-X-DISCONTINUITY":
            if blocks[-1]:
                blocks.append([])
            continue
        if line.startswith("#EXT-X-KEY:"):
            active_key = _resolve_attr_uri(line, base_url)
            continue
        if line.startswith("#EXT-X-MAP:"):
            active_map = _resolve_attr_uri(line, base_url)
            continue
        if line.startswith("#EXTINF:"):
            pending_extinf = line
            try:
                pending_dur = float(line.split(":", 1)[1].split(",", 1)[0])
            except ValueError:
                pending_dur = 0.0
            continue
        if line.startswith("#"):
            if not seen_segment and not line.startswith(("#EXT-X-BYTERANGE:", "#EXT-X-PROGRAM-DATE-TIME:")):
                headers.append(line)
            elif pending_extinf is not None or line.startswith(("#EXT-X-BYTERANGE:", "#EXT-X-PROGRAM-DATE-TIME:")):
                pending_extra.append(line)
            continue
        if pending_extinf is not None:
            seen_segment = True
            blocks[-1].append(Segment(
                duration=max(0.0, pending_dur or 0.0),
                uri=urljoin(base_url, line),
                extinf_line=pending_extinf,
                extra_lines=tuple(pending_extra),
                key_line=active_key,
                map_line=active_map,
            ))
            pending_extinf = None
            pending_dur = None
            pending_extra = []

    non_empty = [block for block in blocks if block]
    return headers, non_empty, has_endlist


def _detect_ad_blocks(blocks: list[list[Segment]]) -> set[int]:
    all_segments = [seg for block in blocks for seg in block]
    total_segs = len(all_segments)
    total_dur = sum(seg.duration for seg in all_segments)
    if total_segs < MIN_VOD_SEGMENTS or total_dur < MIN_VOD_SECONDS or len(blocks) < 2:
        return set()

    durations = [seg.duration for seg in all_segments if seg.duration > 0]
    if not durations:
        return set()
    med_seg_dur = median(durations)
    dom_fps, dom_coverage = _dominant_fps(durations)
    block_durs = [sum(seg.duration for seg in block) for block in blocks]
    block_count = len(blocks)

    ad_indices: set[int] = set()

    # 规则 1：帧率网格异常（支持合并被伪造 DISCONTINUITY 拆成相邻 2~3 块的同一段广告）
    if dom_coverage >= 0.88 and total_segs >= 30:
        non_dom_counts = [sum(1 for seg in block if not _fits_fps(seg.duration, dom_fps)) for block in blocks]
        anomalous = [
            (non_dom_counts[i] / len(blocks[i])) >= 0.60
            for i in range(block_count)
        ]
        i = 0
        while i < block_count:
            if not anomalous[i]:
                i += 1
                continue
            j = i
            while j < block_count and anomalous[j]:
                j += 1
            run_segs = sum(len(blocks[k]) for k in range(i, j))
            run_dur = sum(block_durs[k] for k in range(i, j))
            run_non_dom = sum(non_dom_counts[k] for k in range(i, j))
            avg_dur = run_dur / max(1, run_segs)
            is_valid_run = (
                4.0 <= run_dur <= MAX_AD_SECONDS_PER_BLOCK
                and run_segs <= 16
                and (run_non_dom >= 2 or (run_non_dom >= 1 and run_dur >= 8.0 and avg_dur >= med_seg_dur * 1.8))
            )
            if is_valid_run and not (i == 0 and run_non_dom < 2):
                ad_indices.update(range(i, j))
            i = j

    # 规则 2：同一集内重复出现的非平凡时长指纹（含相邻短块拼接，可识别与正片同帧率的重复广告）
    dense_blocks = block_count > 24
    sig_occurrences: dict[tuple[float, ...], list[tuple[int, int]]] = {}
    for i in range(block_count):
        if 2 <= len(blocks[i]) <= 12 and 5.0 <= block_durs[i] <= MAX_AD_SECONDS_PER_BLOCK:
            sig = tuple(round(seg.duration, 2) for seg in blocks[i])
            if _is_nontrivial_signature(sig, dense_blocks=dense_blocks):
                sig_occurrences.setdefault(sig, []).append((i, i + 1))
        if i + 1 < block_count and len(blocks[i]) <= 8 and len(blocks[i + 1]) <= 8:
            pair_segs = len(blocks[i]) + len(blocks[i + 1])
            pair_dur = block_durs[i] + block_durs[i + 1]
            if 3 <= pair_segs <= 12 and 5.0 <= pair_dur <= MAX_AD_SECONDS_PER_BLOCK:
                sig = tuple(round(seg.duration, 2) for seg in (*blocks[i], *blocks[i + 1]))
                if _is_nontrivial_signature(sig, dense_blocks=dense_blocks):
                    sig_occurrences.setdefault(sig, []).append((i, i + 2))

    for spans in sig_occurrences.values():
        non_overlapping: list[tuple[int, int]] = []
        last_end = -1
        for start, end in spans:
            if start >= last_end:
                non_overlapping.append((start, end))
                last_end = end
        if len(non_overlapping) >= 2:
            for start, end in non_overlapping:
                ad_indices.update(range(start, end))

    # 规则 3：稀疏不连续夹心块（常见资源站中插广告）
    main_blocks_dur = sorted(block_durs)
    upper_median_block = main_blocks_dur[len(main_blocks_dur) // 2]
    if block_count <= 24 and (upper_median_block >= 45.0 or sum(1 for d in block_durs if d >= 90.0) >= 2):
        group_counts = Counter(_url_group(seg.uri) for seg in all_segments)
        dom_group, _ = group_counts.most_common(1)[0]
        for i in range(1, block_count - 1):
            if i in ad_indices:
                continue
            b_segs = blocks[i]
            b_dur = block_durs[i]
            if not (4.0 <= b_dur <= 45.0 and 1 <= len(b_segs) <= 15):
                continue
            prev_dur, next_dur = block_durs[i - 1], block_durs[i + 1]
            if prev_dur < 45.0 or next_dur < 45.0:
                continue
            avg_dur = b_dur / len(b_segs)
            fps_mismatch = dom_coverage >= 0.85 and any(not _fits_fps(s.duration, dom_fps) for s in b_segs)
            dur_outlier = avg_dur >= med_seg_dur * 1.6 or avg_dur <= med_seg_dur * 0.5
            group_outlier = all(_url_group(s.uri) != dom_group for s in b_segs)
            key_outlier = (
                b_segs[0].key_line != blocks[i - 1][-1].key_line
                and blocks[i - 1][-1].key_line == blocks[i + 1][0].key_line
            )
            classic_sandwich = b_dur <= 35.0 and prev_dur >= 90.0 and next_dur >= 90.0
            if fps_mismatch or dur_outlier or group_outlier or key_outlier or classic_sandwich:
                ad_indices.add(i)

    # 规则 4：独立广告域名/路径特征块
    group_counts = Counter(_url_group(seg.uri) for seg in all_segments)
    dom_group, dom_group_count = group_counts.most_common(1)[0]
    if dom_group_count / total_segs >= 0.90:
        for i, block in enumerate(blocks):
            if i in ad_indices:
                continue
            b_dur = block_durs[i]
            if not (4.0 <= b_dur <= MAX_AD_SECONDS_PER_BLOCK and 1 <= len(block) <= 15):
                continue
            diff_host = all(urlsplit(s.uri).netloc.lower() != dom_group[0] for s in block)
            ad_path = all(_AD_PATH_RE.search(urlsplit(s.uri).path or "") for s in block)
            if diff_host or ad_path:
                ad_indices.add(i)

    # 全局安全上限：防止异常片源被误删正片
    removed_dur = sum(block_durs[i] for i in ad_indices)
    if removed_dur > min(MAX_REMOVED_TOTAL_SECONDS, total_dur * MAX_REMOVED_RATIO):
        return set()
    return ad_indices


def filter_m3u8(text: str, base_url: str) -> AdFilterResult:
    """分析并过滤 HLS 点播清单中的插播广告，返回重写为绝对地址的干净清单。"""
    headers, blocks, has_endlist = _parse_media_playlist(text, base_url)
    if not has_endlist or not blocks:
        return AdFilterResult(text, 0, 0, 0.0, (), base_url)

    ad_indices = _detect_ad_blocks(blocks)
    if not ad_indices:
        return AdFilterResult(text, 0, 0, 0.0, (), base_url)

    ad_ranges: list[tuple[float, float]] = []
    removed_segments = 0
    removed_seconds = 0.0
    cursor = 0.0
    for i, block in enumerate(blocks):
        dur = sum(seg.duration for seg in block)
        if i in ad_indices:
            removed_segments += len(block)
            removed_seconds += dur
            if ad_ranges and abs(ad_ranges[-1][1] - cursor) < 0.05:
                ad_ranges[-1] = (ad_ranges[-1][0], cursor + dur)
            else:
                ad_ranges.append((cursor, cursor + dur))
        cursor += dur

    out: list[str] = list(headers) if headers else ["#EXTM3U", "#EXT-X-VERSION:3"]
    if not out or not out[0].startswith("#EXTM3U"):
        out.insert(0, "#EXTM3U")

    emitted_any = False
    last_block_idx: int | None = None
    emitted_key: str | None = None
    emitted_map: str | None = None

    for i, block in enumerate(blocks):
        if i in ad_indices:
            continue
        if emitted_any and last_block_idx is not None and i != last_block_idx:
            out.append("#EXT-X-DISCONTINUITY")
        for seg in block:
            if seg.key_line != emitted_key:
                out.append(seg.key_line or "#EXT-X-KEY:METHOD=NONE")
                emitted_key = seg.key_line
            if seg.map_line and seg.map_line != emitted_map:
                out.append(seg.map_line)
                emitted_map = seg.map_line
            out.extend(seg.extra_lines)
            out.append(seg.extinf_line)
            out.append(seg.uri)
            emitted_any = True
        last_block_idx = i

    if not emitted_any:
        return AdFilterResult(text, 0, 0, 0.0, (), base_url)
    out.append("#EXT-X-ENDLIST")
    return AdFilterResult(
        playlist="\n".join(out) + "\n",
        removed_blocks=len(ad_ranges),
        removed_segments=removed_segments,
        removed_seconds=round(removed_seconds, 2),
        ad_ranges=tuple((round(a, 2), round(b, 2)) for a, b in ad_ranges),
        media_url=base_url,
    )


def _fetch_text(url: str, timeout: float = FETCH_TIMEOUT) -> tuple[str, str]:
    safe = sanitize_url(url)
    openers = [build_opener(), build_opener(ProxyHandler({}))]
    last_error: Exception | None = None
    for opener in openers:
        try:
            req = Request(safe, headers={"User-Agent": USER_AGENT, "Accept": "*/*"})
            with opener.open(req, timeout=timeout) as resp:
                raw = resp.read(PLAYLIST_LIMIT + 1)
                if len(raw) > PLAYLIST_LIMIT:
                    raise ValueError("playlist too large")
                final_url = sanitize_url(resp.geturl() or safe)
                return raw.decode("utf-8", errors="replace"), final_url
        except HTTPError as exc:
            exc.close()
            raise
        except (OSError, HTTPException, ValueError) as exc:
            reason = getattr(exc, "reason", exc)
            if isinstance(reason, ssl.SSLCertVerificationError):
                raise
            last_error = exc
            continue
    if last_error is not None:
        raise last_error
    raise OSError("无法获取播放清单")


def filter_prefetched_m3u8(media_text: str, media_url: str) -> AdFilterResult | None:
    """直接对多路探测已拉取到内存的媒体清单执行广告过滤，免去二次网络请求。"""
    if not media_text or not media_text.lstrip("\ufeff").startswith("#EXTM3U"):
        return None
    try:
        return filter_m3u8(media_text, media_url)
    except Exception as exc:
        log.info("跳过已拉取 HLS 广告分析: %r", exc)
        return None


def prepare_clean_playlist(url: str, *, timeout: float = FETCH_TIMEOUT) -> AdFilterResult | None:
    """拉取在线 .m3u8 播放清单并执行广告识别与过滤；非 HLS 或拉取失败时返回 None。"""
    safe = sanitize_url(url)
    parsed = urlsplit(safe)
    if parsed.scheme not in {"http", "https"} or ".m3u8" not in parsed.path.lower():
        return None
    try:
        text, final_url = _fetch_text(safe, timeout=timeout)
        if not text.lstrip("\ufeff").startswith("#EXTM3U"):
            return None
        variant = parse_master_variant(text, final_url)
        if variant:
            text, final_url = _fetch_text(variant, timeout=timeout)
            if not text.lstrip("\ufeff").startswith("#EXTM3U"):
                return None
        return filter_m3u8(text, final_url)
    except Exception as exc:
        log.info("跳过 HLS 广告分析 (%s): %r", parsed.netloc, exc)
        return None
