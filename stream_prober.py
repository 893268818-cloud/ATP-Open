"""在线视频流并发侦测、真实分辨率解析与画质/速度综合优选。

职责：
1. 对解析出的 HLS（.m3u8）或直链流执行轻量级探测：拉取主清单/媒体清单，解析全部可选清晰度档位；
2. 仅下载首片前 64 KB（避免多路并发抢占带宽），实测首字节延迟（TTFB）与吞吐速度；
3. 内置纯 Python MPEG-TS / H.264 & HEVC SPS 解析器，无需外部 ffprobe 即可识别真实画面宽高，
   避免被“蓝光3 实为 720p / 主清单虚标 1080x608”等假标签误导；
4. 按“流畅可用前提下清晰度最高，同档清晰度速度最快”综合打分，并缓存已拉取的媒体清单供去广告模块零耗时复用。
"""

from __future__ import annotations

from dataclasses import dataclass
from http.client import HTTPException
import logging
import re
import ssl
import time
from urllib.error import HTTPError
from urllib.parse import quote, urljoin, urlsplit, urlunsplit
from urllib.request import ProxyHandler, Request, build_opener

log = logging.getLogger("hls.prober")

USER_AGENT = (
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
    "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
)
PLAYLIST_LIMIT = 4_000_000
PROBE_SAMPLE_BYTES = 65_536
DEFAULT_TIMEOUT = 3.5
SEGMENT_TIMEOUT = 2.5

_RESOLUTION_RE = re.compile(r"RESOLUTION=(\d+)x(\d+)", re.I)
_BANDWIDTH_RE = re.compile(r"BANDWIDTH=(\d+)", re.I)
_NAME_RE = re.compile(r'NAME="([^"]+)"')
_QUALITY_HINT_4K = re.compile(r"(?:4k|2160p?|uhd|原画)", re.I)
_QUALITY_HINT_1080 = re.compile(r"(?:1080p?|蓝光|超清|fhd|hd|臻彩)", re.I)
_QUALITY_HINT_720 = re.compile(r"(?:720p?|高清)", re.I)
_QUALITY_HINT_SD = re.compile(r"(?:480p?|360p?|标清|流畅|抢先|tc|ts)", re.I)


@dataclass(frozen=True)
class QualityVariant:
    url: str
    width: int
    height: int
    bandwidth: int
    label: str
    tier: int


@dataclass(frozen=True)
class StreamProbeResult:
    source_url: str
    play_url: str
    media_url: str
    media_text: str | None
    variants: tuple[QualityVariant, ...]
    width: int
    height: int
    codec: str
    quality_tier: int
    quality_label: str
    ttfb_ms: float
    speed_kbps: float
    playlist_ms: float
    total_ms: float
    playable: bool
    has_separate_audio: bool = False
    error: str = ""

    def without_payload(self) -> StreamProbeResult:
        """返回剥离清单正文后的轻量遥测副本，避免缓存占用内存。"""
        if self.media_text is None:
            return self
        return StreamProbeResult(
            source_url=self.source_url, play_url=self.play_url, media_url=self.media_url,
            media_text=None, variants=self.variants, width=self.width, height=self.height,
            codec=self.codec, quality_tier=self.quality_tier, quality_label=self.quality_label,
            ttfb_ms=self.ttfb_ms, speed_kbps=self.speed_kbps, playlist_ms=self.playlist_ms,
            total_ms=self.total_ms, playable=self.playable,
            has_separate_audio=self.has_separate_audio, error=self.error,
        )


def sanitize_url(url: str) -> str:
    """对 URL 路径中的非 ASCII 字符做百分号转义，避免中文片名路径导致 urllib 报错。"""
    parts = urlsplit(url)
    path = quote(parts.path, safe="/:@!$&'()*+,;=-._~%")
    query = quote(parts.query, safe="=&/:@!$'()*+,;?-._~%")
    return urlunsplit((parts.scheme, parts.netloc, path, query, parts.fragment))


def quality_tier_for(width: int, height: int) -> tuple[int, str]:
    """根据真实画面宽高映射标准画质档位（兼容 2.39:1 宽银幕，如 1920x800/1920x958 仍属 1080P）。"""
    if width <= 0 and height <= 0:
        return 0, ""
    # 按 16:9 等效高度综合判断，避免宽银幕电影被误判降档
    eff_h = max(height, round(width * 9 / 16))
    if width >= 3400 or eff_h >= 1900:
        return 4, "4K"
    if width >= 2300 or eff_h >= 1300:
        return 3, "2K"
    if width >= 1700 or eff_h >= 960:
        return 2, "1080P"
    if width >= 1150 or eff_h >= 660:
        return 1, "720P"
    return 0, f"{height or eff_h}P"


def line_name_quality_hint(name: str) -> int:
    """探测前仅依据线路名称给出的预排参考分（实际分辨率永远优先于名称猜测）。"""
    text = (name or "").strip()
    if not text:
        return 1
    if _QUALITY_HINT_4K.search(text):
        return 4
    if _QUALITY_HINT_1080.search(text):
        return 3
    if _QUALITY_HINT_SD.search(text):
        return 0
    if _QUALITY_HINT_720.search(text):
        return 2
    return 2


def parse_master_variants(text: str, base_url: str) -> tuple[tuple[QualityVariant, ...], bool]:
    """解析 HLS 主清单全部清晰度档位，返回 (按清晰度与码率降序排列的档位, 是否含独立音轨)。"""
    lines = [line.strip() for line in text.lstrip("\ufeff").splitlines() if line.strip()]
    if not any(line.startswith("#EXT-X-STREAM-INF:") for line in lines):
        return (), False
    has_audio = any(
        line.startswith("#EXT-X-MEDIA:") and "TYPE=AUDIO" in line and 'URI="' in line
        for line in lines
    )
    variants: list[QualityVariant] = []
    seen_urls: set[str] = set()
    pending_inf: str | None = None
    for line in lines:
        if line.startswith("#EXT-X-STREAM-INF:"):
            pending_inf = line
        elif pending_inf is not None and not line.startswith("#"):
            res_match = _RESOLUTION_RE.search(pending_inf)
            bw_match = _BANDWIDTH_RE.search(pending_inf)
            name_match = _NAME_RE.search(pending_inf)
            width = int(res_match[1]) if res_match else 0
            height = int(res_match[2]) if res_match else 0
            bandwidth = int(bw_match[1]) if bw_match else 0
            tier, tier_label = quality_tier_for(width, height)
            if name_match and name_match[1].strip():
                label = name_match[1].strip()
            elif tier_label:
                label = tier_label
            elif bandwidth > 0:
                label = f"{bandwidth / 1_000_000:.1f}M" if bandwidth >= 1_000_000 else f"{bandwidth // 1000}K"
            else:
                label = f"线路档位 {len(variants) + 1}"
            target_url = sanitize_url(urljoin(base_url, line))
            if target_url not in seen_urls:
                seen_urls.add(target_url)
                variants.append(QualityVariant(
                    url=target_url,
                    width=width,
                    height=height,
                    bandwidth=bandwidth,
                    label=label,
                    tier=tier,
                ))
            pending_inf = None

    variants.sort(key=lambda v: (v.tier, v.width * v.height, v.bandwidth), reverse=True)
    # 若存在同画质档位多码率，附上码率区分显示名称
    label_counts: dict[str, int] = {}
    for v in variants:
        label_counts[v.label] = label_counts.get(v.label, 0) + 1
    if any(count > 1 for count in label_counts.values()):
        deduped: list[QualityVariant] = []
        for v in variants:
            if label_counts[v.label] > 1 and v.bandwidth > 0:
                mbps = f"{v.bandwidth / 1_000_000:.1f}M" if v.bandwidth >= 1_000_000 else f"{v.bandwidth // 1000}K"
                deduped.append(QualityVariant(v.url, v.width, v.height, v.bandwidth, f"{v.label} · {mbps}", v.tier))
            else:
                deduped.append(v)
        variants = deduped
    return tuple(variants), has_audio


# ---------- 纯 Python H.264 / HEVC SPS 真实分辨率解析 ----------

class _BitReader:
    __slots__ = ("data", "pos", "length")

    def __init__(self, data: bytes):
        self.data = data
        self.pos = 0
        self.length = len(data) * 8

    def read_bits(self, n: int) -> int:
        if n == 0:
            return 0
        if self.pos + n > self.length:
            raise ValueError("EOF")
        value = 0
        for _ in range(n):
            byte = self.data[self.pos >> 3]
            bit = (byte >> (7 - (self.pos & 7))) & 1
            value = (value << 1) | bit
            self.pos += 1
        return value

    def read_ue(self) -> int:
        zeros = 0
        while self.pos < self.length and self.read_bits(1) == 0:
            zeros += 1
            if zeros > 31:
                raise ValueError("UE overflow")
        if zeros == 0:
            return 0
        return (1 << zeros) - 1 + self.read_bits(zeros)

    def read_se(self) -> int:
        code = self.read_ue()
        return (code + 1) // 2 if code & 1 else -(code // 2)


def _strip_epb(nal: bytes) -> bytes:
    """移除 H.264/HEVC RBSP 防竞争字节 00 00 03 -> 00 00。"""
    return nal.replace(b"\x00\x00\x03", b"\x00\x00")


def _parse_h264_sps(rbsp: bytes) -> tuple[int, int] | None:
    try:
        br = _BitReader(rbsp)
        profile_idc = br.read_bits(8)
        br.read_bits(8)  # constraint flags
        br.read_bits(8)  # level_idc
        br.read_ue()  # seq_parameter_set_id
        chroma_format_idc = 1
        separate_colour_plane = 0
        if profile_idc in {100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135}:
            chroma_format_idc = br.read_ue()
            if chroma_format_idc == 3:
                separate_colour_plane = br.read_bits(1)
            br.read_ue()  # bit_depth_luma_minus8
            br.read_ue()  # bit_depth_chroma_minus8
            br.read_bits(1)  # qpprime_y_zero_transform_bypass_flag
            if br.read_bits(1):  # seq_scaling_matrix_present_flag
                count = 8 if chroma_format_idc != 3 else 12
                for i in range(count):
                    if br.read_bits(1):
                        size = 16 if i < 6 else 64
                        last_scale, next_scale = 8, 8
                        for _ in range(size):
                            if next_scale != 0:
                                delta = br.read_se()
                                next_scale = (last_scale + delta + 256) % 256
                            last_scale = next_scale if next_scale != 0 else last_scale
        br.read_ue()  # log2_max_frame_num_minus4
        poc_type = br.read_ue()
        if poc_type == 0:
            br.read_ue()
        elif poc_type == 1:
            br.read_bits(1)
            br.read_se()
            br.read_se()
            for _ in range(br.read_ue()):
                br.read_se()
        br.read_ue()  # max_num_ref_frames
        br.read_bits(1)  # gaps_in_frame_num_value_allowed_flag
        pic_w_mbs = br.read_ue() + 1
        pic_h_map_units = br.read_ue() + 1
        frame_mbs_only = br.read_bits(1)
        if not frame_mbs_only:
            br.read_bits(1)
        br.read_bits(1)  # direct_8x8_inference_flag
        crop_left = crop_right = crop_top = crop_bottom = 0
        if br.read_bits(1):  # frame_cropping_flag
            crop_left = br.read_ue()
            crop_right = br.read_ue()
            crop_top = br.read_ue()
            crop_bottom = br.read_ue()
        if separate_colour_plane or chroma_format_idc == 0:
            sub_x, sub_y = 1, 1
        elif chroma_format_idc == 1:
            sub_x, sub_y = 2, 2
        elif chroma_format_idc == 2:
            sub_x, sub_y = 2, 1
        else:
            sub_x, sub_y = 1, 1
        crop_unit_x = sub_x
        crop_unit_y = sub_y * (2 - frame_mbs_only)
        width = pic_w_mbs * 16 - (crop_left + crop_right) * crop_unit_x
        height = (2 - frame_mbs_only) * pic_h_map_units * 16 - (crop_top + crop_bottom) * crop_unit_y
        if 160 <= width <= 8192 and 90 <= height <= 4320:
            return width, height
    except ValueError:
        return None
    return None


def _parse_hevc_sps(rbsp: bytes) -> tuple[int, int] | None:
    try:
        br = _BitReader(rbsp)
        br.read_bits(4)  # sps_video_parameter_set_id
        max_sub_layers_minus1 = br.read_bits(3)
        br.read_bits(1)  # sps_temporal_id_nesting_flag
        # profile_tier_level(1, max_sub_layers_minus1)
        br.read_bits(2 + 1 + 5 + 32 + 48 + 8)  # general profile/compat/constraints/level
        sub_profile_present = [br.read_bits(1) for _ in range(max_sub_layers_minus1)]
        sub_level_present = [br.read_bits(1) for _ in range(max_sub_layers_minus1)]
        if max_sub_layers_minus1 > 0:
            for _ in range(max_sub_layers_minus1, 8):
                br.read_bits(2)
        for i in range(max_sub_layers_minus1):
            if sub_profile_present[i]:
                br.read_bits(88)
            if sub_level_present[i]:
                br.read_bits(8)
        br.read_ue()  # sps_seq_parameter_set_id
        chroma_format_idc = br.read_ue()
        if chroma_format_idc == 3:
            br.read_bits(1)
        width = br.read_ue()
        height = br.read_ue()
        if br.read_bits(1):  # conformance_window_flag
            left = br.read_ue()
            right = br.read_ue()
            top = br.read_ue()
            bottom = br.read_ue()
            sub_x = 2 if chroma_format_idc in (1, 2) else 1
            sub_y = 2 if chroma_format_idc == 1 else 1
            width -= (left + right) * sub_x
            height -= (top + bottom) * sub_y
        if 160 <= width <= 8192 and 90 <= height <= 4320:
            return width, height
    except ValueError:
        return None
    return None


def _extract_ts_video_es(chunk: bytes) -> bytes:
    """从 MPEG-TS 片段中抽出非 PAT/PMT/音频的连续视频基本流字节，兼容伪装头（如前置 PNG 头）。"""
    sync = -1
    limit = min(len(chunk) - 376, 4096)
    for offset in range(max(0, limit)):
        if chunk[offset] == 0x47 and chunk[offset + 188] == 0x47 and chunk[offset + 376] == 0x47:
            sync = offset
            break
    if sync < 0:
        return chunk

    # 按 PID 归集有效载荷，优先挑选包含 Annex-B 起始码（00 00 01）的视频 PID
    by_pid: dict[int, bytearray] = {}
    pos = sync
    end = len(chunk) - 188
    while pos <= end:
        if chunk[pos] != 0x47:
            pos += 1
            continue
        b1, b2, b3 = chunk[pos + 1], chunk[pos + 2], chunk[pos + 3]
        pid = ((b1 & 0x1F) << 8) | b2
        if pid in (0, 0x1FFF):
            pos += 188
            continue
        pusi = bool(b1 & 0x40)
        afc = (b3 >> 4) & 0x03
        idx = pos + 4
        if afc in (2, 3):
            adapt_len = chunk[idx]
            idx += 1 + adapt_len
        if afc in (1, 3) and idx < pos + 188:
            payload = chunk[idx:pos + 188]
            if pusi and len(payload) >= 9 and payload[0:3] == b"\x00\x00\x01":
                stream_id = payload[3]
                # 0xE0..0xEF 为标准 MPEG-TS 视频流 PES
                if 0xE0 <= stream_id <= 0xEF:
                    pes_hdr_len = payload[8]
                    payload = payload[9 + pes_hdr_len:]
                else:
                    pos += 188
                    continue
            buf = by_pid.get(pid)
            if buf is None:
                buf = bytearray()
                by_pid[pid] = buf
            buf.extend(payload)
        pos += 188

    # 优先返回含 00 00 01 起始码的 PID 缓冲区
    for buf in sorted(by_pid.values(), key=len, reverse=True):
        if b"\x00\x00\x01" in buf:
            return bytes(buf)
    return chunk


def parse_video_resolution(chunk: bytes) -> tuple[int, int, str]:
    """从首片视频字节（MPEG-TS 或裸 Annex-B）中解析真实 (width, height, codec)。"""
    if not chunk:
        return 0, 0, ""
    es = _extract_ts_video_es(chunk)
    i = 0
    n = len(es)
    while i < n - 5:
        pos = es.find(b"\x00\x00\x01", i)
        if pos < 0 or pos + 5 >= n:
            break
        start = pos + 3
        next_pos = es.find(b"\x00\x00\x01", start)
        nal_end = next_pos if next_pos > start else min(n, start + 256)
        if next_pos > 0 and es[next_pos - 1] == 0:
            nal_end = next_pos - 1
        nal = es[start:nal_end]
        if nal:
            h264_type = nal[0] & 0x1F
            if h264_type == 7 and len(nal) >= 4:
                dims = _parse_h264_sps(_strip_epb(nal[1:]))
                if dims:
                    return dims[0], dims[1], "h264"
            hevc_type = (nal[0] >> 1) & 0x3F
            if hevc_type == 33 and len(nal) >= 16:
                dims = _parse_hevc_sps(_strip_epb(nal[2:]))
                if dims:
                    return dims[0], dims[1], "hevc"
        i = start
    return 0, 0, ""


# ---------- 轻量并发网络探测与综合优选打分 ----------

def _open_stream(url: str, timeout: float):
    safe = sanitize_url(url)
    openers = [build_opener(), build_opener(ProxyHandler({}))]
    last_exc: Exception | None = None
    for idx, opener in enumerate(openers):
        req = Request(safe, headers={"User-Agent": USER_AGENT})
        try:
            return opener.open(req, timeout=timeout)
        except HTTPError:
            raise
        except (OSError, HTTPException, ssl.SSLError) as exc:
            last_exc = exc
            if idx == 0 and isinstance(getattr(exc, "reason", exc), ssl.SSLCertVerificationError):
                raise
            continue
    assert last_exc is not None
    raise last_exc


def _first_media_segment(text: str, base_url: str) -> tuple[str | None, bool]:
    """提取媒体清单里第一条可下载切片 URL 及是否加密。"""
    encrypted = False
    pending_extinf = False
    for raw in text.lstrip("\ufeff").splitlines():
        line = raw.strip()
        if not line:
            continue
        if line.startswith("#EXT-X-KEY:") and "METHOD=NONE" not in line.upper():
            encrypted = True
        elif line.startswith("#EXTINF:"):
            pending_extinf = True
        elif pending_extinf and not line.startswith("#"):
            return sanitize_url(urljoin(base_url, line)), encrypted
    return None, encrypted


def _is_dummy_master_tag(variant: QualityVariant, total_variants: int) -> bool:
    """识别常见聚合源主清单里的固定虚标头（如单档 1080x608 / 800000bps，实片可能是 720p 或 1080p）。"""
    return total_variants == 1 and variant.width == 1080 and variant.height == 608 and variant.bandwidth == 800_000


def probe_stream(
    url: str,
    *,
    timeout: float = DEFAULT_TIMEOUT,
    segment_timeout: float = SEGMENT_TIMEOUT,
    sample_bytes: int = PROBE_SAMPLE_BYTES,
) -> StreamProbeResult:
    """探测单条播放地址的可用性、清晰度档位、真实分辨率与下载速度。"""
    started = time.monotonic()
    safe = sanitize_url(url)
    parsed = urlsplit(safe)
    is_hls = ".m3u8" in parsed.path.lower() or "m3u8" in parsed.query.lower()

    if not is_hls:
        # 直链 MP4/MKV 等：仅拉前 sample_bytes 测首字节与速度
        try:
            with _open_stream(safe, timeout=segment_timeout) as resp:
                ttfb_ms = (time.monotonic() - started) * 1000.0
                final_url = sanitize_url(resp.geturl())
                chunk = resp.read(sample_bytes)
            total_ms = (time.monotonic() - started) * 1000.0
            dl_s = max(0.001, (total_ms - ttfb_ms) / 1000.0)
            speed_kbps = (len(chunk) / 1024.0) / max(0.005, total_ms / 1000.0) if chunk else 0.0
            return StreamProbeResult(
                source_url=safe, play_url=final_url, media_url=final_url, media_text=None,
                variants=(), width=0, height=0, codec="", quality_tier=0, quality_label="",
                ttfb_ms=round(ttfb_ms, 1), speed_kbps=round(speed_kbps, 1),
                playlist_ms=round(ttfb_ms, 1), total_ms=round(total_ms, 1),
                playable=bool(chunk),
            )
        except Exception as exc:
            return StreamProbeResult(
                source_url=safe, play_url=safe, media_url=safe, media_text=None,
                variants=(), width=0, height=0, codec="", quality_tier=0, quality_label="",
                ttfb_ms=0.0, speed_kbps=0.0, playlist_ms=0.0,
                total_ms=round((time.monotonic() - started) * 1000.0, 1),
                playable=False, error=str(exc),
            )

    try:
        t_pl = time.monotonic()
        with _open_stream(safe, timeout=timeout) as resp:
            raw = resp.read(PLAYLIST_LIMIT + 1)
            final_url = sanitize_url(resp.geturl())
        if len(raw) > PLAYLIST_LIMIT:
            raise ValueError("播放清单体积超出上限")
        text = raw.decode("utf-8", errors="replace")
        if "#EXTM3U" not in text[:256]:
            raise ValueError("返回的不是有效 HLS 清单")

        variants, has_separate_audio = parse_master_variants(text, final_url)
        media_url = final_url
        media_text = text
        selected_variant: QualityVariant | None = None
        if variants:
            selected_variant = variants[0]
            with _open_stream(selected_variant.url, timeout=timeout) as resp:
                sub_raw = resp.read(PLAYLIST_LIMIT + 1)
                media_url = sanitize_url(resp.geturl())
            if len(sub_raw) > PLAYLIST_LIMIT:
                raise ValueError("子播放清单体积超出上限")
            media_text = sub_raw.decode("utf-8", errors="replace")
            if "#EXTM3U" not in media_text[:256]:
                raise ValueError("子播放清单无效")
        playlist_ms = (time.monotonic() - t_pl) * 1000.0

        seg_url, encrypted = _first_media_segment(media_text, media_url)
        if not seg_url:
            raise ValueError("播放清单里没有可播放视频切片")

        t_seg = time.monotonic()
        with _open_stream(seg_url, timeout=segment_timeout) as resp:
            ttfb_ms = (time.monotonic() - t_seg) * 1000.0
            chunk = resp.read(sample_bytes)
        seg_elapsed = max(0.005, time.monotonic() - t_seg)
        if not chunk:
            raise ValueError("首片视频数据为空")
        speed_kbps = (len(chunk) / 1024.0) / seg_elapsed

        width = height = 0
        codec = ""
        if not encrypted:
            width, height, codec = parse_video_resolution(chunk)
        if width <= 0 and selected_variant and not _is_dummy_master_tag(selected_variant, len(variants)):
            width, height = selected_variant.width, selected_variant.height

        tier, q_label = quality_tier_for(width, height)
        play_url = final_url if has_separate_audio else media_url
        total_ms = (time.monotonic() - started) * 1000.0
        return StreamProbeResult(
            source_url=safe,
            play_url=play_url,
            media_url=media_url,
            media_text=media_text,
            variants=variants,
            width=width,
            height=height,
            codec=codec,
            quality_tier=tier,
            quality_label=q_label,
            ttfb_ms=round(ttfb_ms, 1),
            speed_kbps=round(speed_kbps, 1),
            playlist_ms=round(playlist_ms, 1),
            total_ms=round(total_ms, 1),
            playable=True,
            has_separate_audio=has_separate_audio,
        )
    except Exception as exc:
        return StreamProbeResult(
            source_url=safe, play_url=safe, media_url=safe, media_text=None,
            variants=(), width=0, height=0, codec="", quality_tier=0, quality_label="",
            ttfb_ms=0.0, speed_kbps=0.0, playlist_ms=0.0,
            total_ms=round((time.monotonic() - started) * 1000.0, 1),
            playable=False, error=str(exc),
        )


def score_probe(result: StreamProbeResult, *, is_preferred: bool = False) -> tuple[int, int, float, float, int]:
    """综合打分键（越大越优）：优先流畅可用的最高清晰度，同档优先速度最快、延迟最低。

    - 若某高画质源极慢（首字节 > 2.8s 或吞吐 < 75 KB/s），降到非流畅档，避免为了虚高画质卡死起播；
    - 流畅档内：4K(4) > 2K(3) > 1080P(2) > 720P(1) > 未知/标清(0)；
    - 同画质档位内：按综合速度分（吞吐优先、首字节与清单耗时惩罚）择优。
    """
    if not result.playable:
        return (-1, -1, -1e9, -1e9, 0)
    smooth = 1 if (result.ttfb_ms <= 2500.0 and result.speed_kbps >= 35.0) else 0
    # 清晰度档位：已验证分辨率优先于未知（未知记 0.5，排在 720P 之后、已验证标清 606P 之前）
    if result.quality_tier > 0:
        quality_rank = result.quality_tier * 2
    elif result.width == 0 and result.height == 0:
        quality_rank = 1  # 未解出分辨率（如加密片或直链），高于已知 480P/606P 标清，低于已验证 720P
    else:
        quality_rank = 0  # 已验证低于 720P 的标清流（如 1080x606）

    # 速度综合分：吞吐（KB/s，封顶 4000 避免局域网/瞬时抖动盖过延迟）减去首字节延迟惩罚
    effective_speed = min(result.speed_kbps, 4000.0) - (result.ttfb_ms * 0.12) - (result.playlist_ms * 0.04)
    return (smooth, quality_rank, round(effective_speed, 1), -result.total_ms, 1 if is_preferred else 0)


def is_fast_top_quality(result: StreamProbeResult, *, has_pending_4k_hint: bool = False) -> bool:
    """判断该探测结果是否已达到“可立即起播、无需再等慢源”的高画质快源标准。"""
    if not result.playable:
        return False
    fast_enough = result.ttfb_ms <= 900.0 and result.speed_kbps >= 80.0
    if not fast_enough:
        return False
    if result.quality_tier >= 4:
        return True
    return result.quality_tier >= 2 and not has_pending_4k_hint


def format_probe_summary(result: StreamProbeResult) -> str:
    """格式化简洁清晰度与耗时摘要，供播放器状态栏和线路菜单展示。"""
    parts: list[str] = []
    if result.quality_label:
        parts.append(result.quality_label)
    if result.speed_kbps >= 1024:
        parts.append(f"{result.speed_kbps / 1024:.1f} MB/s")
    elif result.speed_kbps > 0:
        parts.append(f"{round(result.speed_kbps)} KB/s")
    if result.ttfb_ms > 0:
        parts.append(f"{result.ttfb_ms / 1000:.1f}s" if result.ttfb_ms >= 1000 else f"{round(result.ttfb_ms)}ms")
    return " · ".join(parts)
