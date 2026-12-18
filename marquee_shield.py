"""顶部黑边硬编码跑马灯广告的轻量检测与 GPU 零拷贝遮蔽方案。

工作原则：
1. 不对线路降权，依然让清晰度最高、速度最快的源胜出；
2. 检测只在起播后的极少数采样帧上进行（纯内存缩略图分析，耗时 < 5ms），不开启 CPU 视频滤镜，
   完全保留 macOS VideoToolbox 硬件解码；
3. 遮盖/裁切均通过 mpv 原生 GPU 路径（osd-overlay / video-crop）完成，零额外持续 CPU/内存开销。
"""
from __future__ import annotations

from dataclasses import dataclass
import math


MARQUEE_OVERLAY_ID = 91

# 顶部跑马灯屏蔽模式定义：(mode_id, 显示标题, 类型, 参数)
# 类型:
#   off       - 关闭
#   auto_mask - 自动检测顶部黑边跑马灯并用 GPU 纯黑矩形遮盖（默认）
#   auto_crop - 自动检测并对称裁去上下黑边（单侧黑边则回退为顶部遮罩）
#   mask      - 固定高度顶部纯黑遮罩（参数为占视频高度比例）
#   crop_sym  - 固定上下对称裁去黑边（参数为单侧裁切比例）
#   crop_top  - 固定仅裁去顶部（参数为顶部裁切比例）
SHIELD_MODES: tuple[tuple[str, str, str, float], ...] = (
    ("auto", "自动识别并遮盖顶部跑马灯（推荐）", "auto_mask", 0.0),
    ("auto_crop", "自动识别并裁去黑边（画面放大）", "auto_crop", 0.0),
    ("mask_7", "顶部黑条遮罩 · 窄（6.5%，常见宽屏剧）", "mask", 0.065),
    ("mask_10", "顶部黑条遮罩 · 中（10%）", "mask", 0.10),
    ("mask_14", "顶部黑条遮罩 · 宽（13.5%，超宽电影）", "mask", 0.135),
    ("crop_sym_6", "裁去上下黑边 · 2:1 剧集（画面放大）", "crop_sym", 0.06),
    ("crop_sym_13", "裁去上下黑边 · 2.39:1 电影（画面放大）", "crop_sym", 0.128),
    ("crop_top_7", "仅裁去顶部黑边（7%）", "crop_top", 0.07),
    ("off", "关闭顶部跑马灯屏蔽", "off", 0.0),
)

SHIELD_MODE_MAP: dict[str, tuple[str, str, float]] = {
    mode: (label, kind, value) for mode, label, kind, value in SHIELD_MODES
}


@dataclass(frozen=True)
class MarqueeDetection:
    detected: bool
    top_pct: float = 0.0
    bottom_pct: float = 0.0
    has_bottom_bar: bool = False
    scene_too_dark: bool = False
    reason: str = ""


def normalize_mode(mode: str | None) -> str:
    value = (mode or "auto").strip()
    return value if value in SHIELD_MODE_MAP else "auto"


def _row_stats(rgb: bytes, stride: int, width: int, y: int) -> tuple[float, float, float, int, float]:
    """统计单行 RGB 像素特征。

    返回 (dark_ratio, bright_ratio, vivid_red_ratio, transitions, mean_luma)。
    - dark_ratio: 近纯黑像素占比（luma <= 20 且饱和度低）
    - bright_ratio: 高亮文字像素占比（luma >= 120）
    - vivid_red_ratio: 赌博网址常见醒目红/橙红字占比
    - transitions: 暗↔亮水平笔画跳变次数（文字显著高于自然光斑）
    - mean_luma: 平均亮度
    """
    base = y * stride
    dark = 0
    bright = 0
    vivid_red = 0
    luma_sum = 0
    transitions = 0
    prev_state = 0  # -1=dark, 1=bright, 0=mid
    step = 1 if width <= 480 else 2
    count = 0

    for x in range(0, width, step):
        idx = base + x * 3
        r = rgb[idx]
        g = rgb[idx + 1]
        b = rgb[idx + 2]
        luma = (77 * r + 150 * g + 29 * b) >> 8
        luma_sum += luma
        count += 1

        is_vivid_red = r >= 135 and (r - g) >= 65 and (r - b) >= 55
        if is_vivid_red:
            vivid_red += 1
        if luma <= 20 and max(r, g, b) <= 26:
            dark += 1
            state = -1
        elif luma >= 115 or is_vivid_red:
            bright += 1
            state = 1
        else:
            state = 0

        if state != 0 and prev_state != 0 and state != prev_state:
            transitions += 1
        if state != 0:
            prev_state = state

    if count <= 0:
        return 1.0, 0.0, 0.0, 0, 0.0
    return dark / count, bright / count, vivid_red / count, transitions, luma_sum / count


def detect_top_marquee_rgb(rgb: bytes, width: int, height: int, stride: int | None = None) -> MarqueeDetection:
    """在已裁剪为纯视频区域的 RGB888 缓冲区上检测顶部黑边硬编码跑马灯。

    判定策略兼顾高召回与极低误报：
    1. 若中间正片画面过暗（片头黑屏/转场），标记 scene_too_dark=True 以便稍后重试；
    2. 扫描底部黑边高度 bottom_bar，用于辅助确认宽屏对称黑边（如 2:1 约 5.6%、2.39:1 约 12.8%）；
    3. 在顶部 0..18% 区间内查找符合“黑边底色 + 高对比密集文字笔画 + 清晰水平边界过渡到正片”的区域。
    """
    if width < 64 or height < 48:
        return MarqueeDetection(False, reason="too_small")
    row_stride = stride if stride is not None else width * 3
    if len(rgb) < row_stride * height:
        return MarqueeDetection(False, reason="short_buffer")

    # 1. 检查中部正片区域是否已有可见画面（排除全黑片头/黑屏转场）
    mid_start = int(height * 0.24)
    mid_end = int(height * 0.76)
    mid_step = max(1, (mid_end - mid_start) // 12)
    mid_lumas = []
    mid_non_dark = []
    for y in range(mid_start, mid_end, mid_step):
        dark_r, _br, _vr, _tr, mean_l = _row_stats(rgb, row_stride, width, y)
        mid_lumas.append(mean_l)
        mid_non_dark.append(1.0 - dark_r)
    avg_mid_luma = sum(mid_lumas) / max(1, len(mid_lumas))
    avg_mid_visible = sum(mid_non_dark) / max(1, len(mid_non_dark))
    if avg_mid_luma < 8.5 and avg_mid_visible < 0.22:
        return MarqueeDetection(False, scene_too_dark=True, reason="dark_scene")

    # 2. 扫描底部纯黑边高度（3% ~ 17.5%）
    max_bar_rows = max(4, int(height * 0.18))
    bottom_black_rows = 0
    for offset in range(max_bar_rows):
        y = height - 1 - offset
        dark_r, bright_r, _vr, _tr, _ml = _row_stats(rgb, row_stride, width, y)
        if dark_r >= 0.90 and bright_r <= 0.03:
            bottom_black_rows += 1
        else:
            break
    bottom_pct = bottom_black_rows / height
    has_bottom_bar = 0.032 <= bottom_pct <= 0.175

    # 3. 逐行扫描顶部 0..18.5% 区域
    scan_rows = min(height // 4, max(8, int(height * 0.19)))
    stats = [_row_stats(rgb, row_stride, width, y) for y in range(scan_rows)]

    def is_quiet_black(row_stat) -> bool:
        dark_r, bright_r, vivid_r, _tr, _ml = row_stat
        return dark_r >= 0.90 and bright_r <= 0.02 and vivid_r <= 0.005

    def is_text_on_black(row_stat) -> bool:
        dark_r, bright_r, vivid_r, tr, _ml = row_stat
        # 黑边跑马灯文字特征：同一行至少 32% 仍为纯黑背景，同时存在高亮白/红字及密集笔画跳变
        has_ink = bright_r >= 0.012 or vivid_r >= 0.004
        not_solid_bright = bright_r <= 0.65
        has_strokes = tr >= 10 or (vivid_r >= 0.006 and tr >= 6)
        return dark_r >= 0.32 and has_ink and not_solid_bright and has_strokes

    # 寻找正片上边界：在最后一个连续黑边/文字行之后的明显内容行
    # 如果有对称底部黑边，优先在 bottom_pct ± 2.2% 范围内验证顶部黑边 + 文字特征
    min_text_rows = max(3, int(round(height * 0.014)))

    # 找出顶部所有符合“黑底文字”特征的行
    text_indices = [y for y in range(scan_rows) if is_text_on_black(stats[y])]
    if len(text_indices) < min_text_rows:
        return MarqueeDetection(False, bottom_pct=bottom_pct, has_bottom_bar=has_bottom_bar, reason="no_marquee_text")

    # 要求文字行必须位于顶部合理范围内（起止都在顶部 16.5% 内），并且存在顶部黑边或底部间隔黑行
    first_text = text_indices[0]
    # 聚类：只取顶部第一段跑马灯文字带（允许文字内部最多 2 行小空隙）
    band_rows = [first_text]
    for y in text_indices[1:]:
        if y - band_rows[-1] <= 3:
            band_rows.append(y)
        else:
            break
    if len(band_rows) < min_text_rows:
        return MarqueeDetection(False, bottom_pct=bottom_pct, has_bottom_bar=has_bottom_bar, reason="thin_text_band")

    band_top = band_rows[0]
    band_bottom = band_rows[-1]
    if band_bottom / height > 0.165:
        return MarqueeDetection(False, bottom_pct=bottom_pct, has_bottom_bar=has_bottom_bar, reason="text_too_low")

    # 检查文字带上方与下方是否存在纯黑黑边行（跑马灯嵌在黑边内而非正片画面内）
    quiet_above = sum(1 for y in range(0, band_top) if is_quiet_black(stats[y]))
    # 向下找黑边结束处（纯黑间隔行持续到正片内容出现）
    content_start = band_bottom + 1
    quiet_below = 0
    while content_start < scan_rows and is_quiet_black(stats[content_start]):
        quiet_below += 1
        content_start += 1

    # 统计文字带的平均跳变强度与醒目红字信号
    avg_transitions = sum(stats[y][3] for y in band_rows) / len(band_rows)
    max_transitions = max(stats[y][3] for y in band_rows)
    has_vivid_red = any(stats[y][2] >= 0.004 for y in band_rows)
    top_pct = content_start / height

    # 情况 A：检测到对称底部黑边，且顶部文字带完全落在对称黑边区域内（最高置信度）
    if has_bottom_bar:
        expected_top = bottom_black_rows
        if band_bottom <= expected_top + max(2, int(height * 0.012)):
            # 顶部有黑边间隔（上或下）且文字笔画清晰
            if (quiet_above >= 1 or quiet_below >= 1) and (avg_transitions >= 12 or has_vivid_red):
                final_top = max(content_start, expected_top) / height
                # 防止顶部黑边略大于实测文字底沿太多（例如暗场延伸）
                if final_top > bottom_pct + 0.025:
                    final_top = min(bottom_pct + 0.006, max(content_start / height, bottom_pct))
                final_top = max(0.035, min(0.18, final_top))
                return MarqueeDetection(
                    True,
                    top_pct=final_top,
                    bottom_pct=bottom_pct,
                    has_bottom_bar=True,
                    reason=f"letterbox_marquee(tr={avg_transitions:.0f},red={int(has_vivid_red)})",
                )

    # 情况 B：无明显对称底黑边（例如底部正好有硬字幕或单侧顶部黑条），需满足更严格文本与纯黑上下界特征
    if quiet_above >= 1 and quiet_below >= 1 and 0.032 <= top_pct <= 0.155:
        # 要求下方紧邻区域确为非纯黑正片画面，排除纯黑屏字幕
        below_end = min(height, content_start + max(6, int(height * 0.06)))
        below_non_dark = [
            1.0 - _row_stats(rgb, row_stride, width, y)[0]
            for y in range(content_start, below_end)
        ]
        picture_below = (sum(below_non_dark) / max(1, len(below_non_dark))) >= 0.25
        strong_text = (avg_transitions >= 18 and max_transitions >= 24) or (has_vivid_red and avg_transitions >= 12)
        if picture_below and strong_text:
            return MarqueeDetection(
                True,
                top_pct=max(0.035, min(0.16, top_pct)),
                bottom_pct=bottom_pct,
                has_bottom_bar=has_bottom_bar,
                reason=f"top_strip_marquee(tr={avg_transitions:.0f},red={int(has_vivid_red)})",
            )

    return MarqueeDetection(False, bottom_pct=bottom_pct, has_bottom_bar=has_bottom_bar, reason="below_threshold")


def detect_top_marquee_qimage(image, osd_dims: dict | None = None) -> MarqueeDetection:
    """从 Qt QImage（如 MacVideo.grabFramebuffer）中裁出纯视频区域并检测顶部黑边跑马灯。"""
    from PySide6.QtCore import Qt
    from PySide6.QtGui import QImage

    if image is None or image.isNull():
        return MarqueeDetection(False, reason="null_image")
    iw, ih = image.width(), image.height()
    if iw < 64 or ih < 48:
        return MarqueeDetection(False, reason="small_image")

    crop_x, crop_y, crop_w, crop_h = 0, 0, iw, ih
    if isinstance(osd_dims, dict):
        ow = float(osd_dims.get("w") or 0)
        oh = float(osd_dims.get("h") or 0)
        if ow > 0 and oh > 0:
            ml = max(0.0, float(osd_dims.get("ml") or 0))
            mr = max(0.0, float(osd_dims.get("mr") or 0))
            mt = max(0.0, float(osd_dims.get("mt") or 0))
            mb = max(0.0, float(osd_dims.get("mb") or 0))
            vw = max(1.0, ow - ml - mr)
            vh = max(1.0, oh - mt - mb)
            crop_x = max(0, min(iw - 1, int(round(iw * (ml / ow)))))
            crop_y = max(0, min(ih - 1, int(round(ih * (mt / oh)))))
            crop_w = max(1, min(iw - crop_x, int(round(iw * (vw / ow)))))
            crop_h = max(1, min(ih - crop_y, int(round(ih * (vh / oh)))))

    video_img = image.copy(crop_x, crop_y, crop_w, crop_h)
    target_w = min(480, crop_w)
    target_h = max(90, min(270, int(round(target_w * crop_h / max(1, crop_w)))))
    small = video_img.scaled(
        target_w, target_h,
        Qt.AspectRatioMode.IgnoreAspectRatio,
        Qt.TransformationMode.FastTransformation,
    ).convertToFormat(QImage.Format.Format_RGB888)
    ptr = small.constBits()
    buf = bytes(ptr[: small.bytesPerLine() * small.height()])
    return detect_top_marquee_rgb(buf, small.width(), small.height(), small.bytesPerLine())


def build_top_mask_overlay(osd_dims: dict | None, top_pct: float) -> dict | None:
    """生成覆盖视频顶部 top_pct 区域的 mpv osd-overlay ASS 矢量纯黑矩形参数。"""
    if top_pct <= 0.001 or not isinstance(osd_dims, dict):
        return None
    w = int(round(float(osd_dims.get("w") or 0)))
    h = int(round(float(osd_dims.get("h") or 0)))
    if w <= 0 or h <= 0:
        return None
    ml = max(0, int(math.floor(float(osd_dims.get("ml") or 0))))
    mr = max(0, int(math.floor(float(osd_dims.get("mr") or 0))))
    mt = max(0, int(math.floor(float(osd_dims.get("mt") or 0))))
    mb = max(0, int(math.floor(float(osd_dims.get("mb") or 0))))
    vh = max(1, h - mt - mb)
    pct = max(0.01, min(0.25, float(top_pct)))
    x0 = max(0, ml - 2)
    x1 = min(w, w - mr + 2)
    y0 = max(0, mt - 1)
    y1 = min(h - mb, mt + int(math.ceil(vh * pct)))
    if x1 <= x0 or y1 <= y0:
        return None
    ass = (
        f"{{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H000000&\\1a&H00&\\p1}}"
        f"m {x0} {y0} l {x1} {y0} l {x1} {y1} l {x0} {y1}"
    )
    return {
        "name": "osd-overlay",
        "id": MARQUEE_OVERLAY_ID,
        "format": "ass-events",
        "data": ass,
        "res_x": w,
        "res_y": h,
    }


def build_clear_mask_overlay() -> dict:
    """清除顶部跑马灯纯黑遮罩。"""
    return {
        "name": "osd-overlay",
        "id": MARQUEE_OVERLAY_ID,
        "format": "none",
        "data": "",
    }


def build_video_crop(top_pct: float, bottom_pct: float = 0.0) -> str:
    """构造 mpv 原生 GPU video-crop 百分比参数（零拷贝，不破坏硬解）。"""
    top = max(0.0, min(0.25, float(top_pct)))
    bottom = max(0.0, min(0.25, float(bottom_pct)))
    keep = 1.0 - top - bottom
    if top <= 0.001 and bottom <= 0.001 or keep <= 0.5:
        return ""
    return f"100%x{keep * 100:.2f}%+0+{top * 100:.2f}%"


def compute_shield_action(
    mode: str,
    detection: MarqueeDetection | None,
) -> tuple[str, float, float]:
    """根据当前模式与自动检测结果，返回 (action_kind, top_pct, bottom_pct)。

    action_kind:
      "none" - 不遮罩不裁切
      "mask" - 使用 GPU 顶部纯黑遮罩，高度为 top_pct
      "crop" - 使用 GPU video-crop，顶部裁 top_pct，底部裁 bottom_pct
    """
    normalized = normalize_mode(mode)
    _label, kind, value = SHIELD_MODE_MAP[normalized]
    if kind == "off":
        return "none", 0.0, 0.0
    if kind == "mask":
        return "mask", value, 0.0
    if kind == "crop_sym":
        return "crop", value, value
    if kind == "crop_top":
        return "crop", value, 0.0
    if detection is None or not detection.detected:
        return "none", 0.0, 0.0
    # 自动模式加 0.2% 细微余量，盖住跑马灯底沿抗锯齿残边且尽量不侵入正片画面
    pad_top = min(0.185, detection.top_pct + 0.002)
    if kind == "auto_crop":
        if detection.has_bottom_bar and detection.bottom_pct >= 0.032:
            sym = max(pad_top, min(0.185, detection.bottom_pct + 0.002))
            return "crop", sym, sym
        return "mask", pad_top, 0.0
    return "mask", pad_top, 0.0
