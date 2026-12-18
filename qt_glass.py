"""PySide6 HiDPI 抗锯齿连续曲率（Squircle）液态玻璃自绘样式。

Qt QSS 在同时使用 border-radius 与不同颜色的 border-top-color 时会退化成四段斜切描边，
造成圆角锯齿与断裂；本模块改用 QPainter 抗锯齿路径绘制与 Web 端一致的 superellipse(2)
连续曲率圆角和 138° 镜面高光边。
"""

import math

from PySide6.QtCore import QEvent, QObject, QRectF, Qt
from PySide6.QtGui import QColor, QFont, QLinearGradient, QPainter, QPainterPath, QPen
from PySide6.QtWidgets import QFrame, QPushButton


_ARC_CACHE: dict[tuple[float, int], list[tuple[float, float]]] = {}


def _unit_superellipse_arc(n: float = 4.0, steps: int = 16) -> list[tuple[float, float]]:
    key = (n, steps)
    arc = _ARC_CACHE.get(key)
    if arc is None:
        exp = 2.0 / n
        arc = [
            (math.cos(t) ** exp, math.sin(t) ** exp)
            for t in (i * (math.pi / 2.0) / steps for i in range(steps + 1))
        ]
        _ARC_CACHE[key] = arc
    return arc


def squircle_path(rect: QRectF, radius: float, n: float = 4.0, steps: int = 16) -> QPainterPath:
    """构造与 CSS corner-shape: squircle (superellipse(2), n=4) 数学等价的连续曲率路径。"""
    w, h = rect.width(), rect.height()
    r = min(radius, w / 2.0, h / 2.0)
    path = QPainterPath()
    if r <= 0.5:
        path.addRect(rect)
        return path

    x0, y0, x1, y1 = rect.left(), rect.top(), rect.right(), rect.bottom()
    arc = _unit_superellipse_arc(n, steps)
    path.moveTo(x0 + r, y0)
    path.lineTo(x1 - r, y0)
    for cx, cy in reversed(arc):
        path.lineTo(x1 - r + r * cx, y0 + r - r * cy)
    path.lineTo(x1, y1 - r)
    for cx, cy in arc:
        path.lineTo(x1 - r + r * cx, y1 - r + r * cy)
    path.lineTo(x0 + r, y1)
    for cx, cy in reversed(arc):
        path.lineTo(x0 + r - r * cx, y1 - r + r * cy)
    path.lineTo(x0, y0 + r)
    for cx, cy in arc:
        path.lineTo(x0 + r - r * cx, y0 + r - r * cy)
    path.closeSubpath()
    return path


class _GlassChrome(QObject):
    def __init__(self, widget, *, variant: str = "glass", radius: float = 13.0, circle: bool = False):
        super().__init__(widget)
        self.variant = variant
        self.radius = radius
        self.circle = circle
        self.hovered = False
        widget.setAttribute(Qt.WidgetAttribute.WA_Hover, True)
        if isinstance(widget, QPushButton):
            widget.setCursor(Qt.CursorShape.PointingHandCursor)
        widget.installEventFilter(self)

    def eventFilter(self, obj, event):
        kind = event.type()
        if kind == QEvent.Type.HoverEnter:
            self.hovered = True
            obj.update()
        elif kind == QEvent.Type.HoverLeave:
            self.hovered = False
            obj.update()
        elif kind in (
            QEvent.Type.DynamicPropertyChange,
            QEvent.Type.EnabledChange,
            QEvent.Type.FocusIn,
            QEvent.Type.FocusOut,
        ):
            obj.update()
        elif kind == QEvent.Type.Paint:
            if isinstance(obj, QPushButton):
                self._paint_button(obj)
            else:
                self._paint_panel(obj)
            return True
        return False

    def _paint_panel(self, frame: QFrame):
        painter = QPainter(frame)
        painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        rect = QRectF(frame.rect()).adjusted(0.5, 0.5, -0.5, -0.5)
        path = squircle_path(rect, self.radius)

        fill = QLinearGradient(rect.topLeft(), rect.bottomLeft())
        fill.setColorAt(0.0, QColor(28, 30, 36, 228))
        fill.setColorAt(1.0, QColor(14, 15, 19, 240))
        painter.fillPath(path, fill)

        rim = QLinearGradient(rect.topLeft(), rect.bottomRight())
        rim.setColorAt(0.0, QColor(255, 255, 255, 64))
        rim.setColorAt(0.24, QColor(255, 255, 255, 20))
        rim.setColorAt(0.54, QColor(255, 255, 255, 9))
        rim.setColorAt(1.0, QColor(255, 255, 255, 36))
        painter.setPen(QPen(rim, 1.0))
        painter.drawPath(path)
        painter.end()

    def _paint_button(self, btn: QPushButton):
        painter = QPainter(btn)
        painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        painter.setRenderHint(QPainter.RenderHint.TextAntialiasing, True)

        rect = QRectF(btn.rect()).adjusted(0.5, 0.5, -0.5, -0.5)
        enabled = btn.isEnabled()
        active_prop = btn.property("active")
        is_active = active_prop is True or active_prop == "true"
        checked = (btn.isCheckable() and btn.isChecked()) or is_active
        menu = btn.menu()
        menu_open = bool(menu and menu.isVisible())
        pressed = btn.isDown() and enabled
        hovered = (self.hovered or menu_open) and enabled
        focused = btn.hasFocus() and enabled

        if self.circle:
            path = QPainterPath()
            path.addEllipse(rect)
        else:
            path = squircle_path(rect, self.radius)

        draw_surface = self.variant != "ghost" or hovered or pressed or focused
        if draw_surface:
            fill = QLinearGradient(rect.topLeft(), rect.bottomLeft())
            if self.variant == "primary":
                if not enabled:
                    fill.setColorAt(0.0, QColor(255, 255, 255, 22))
                    fill.setColorAt(1.0, QColor(255, 255, 255, 14))
                elif pressed:
                    fill.setColorAt(0.0, QColor(225, 229, 236, 235))
                    fill.setColorAt(1.0, QColor(210, 214, 222, 230))
                elif hovered:
                    fill.setColorAt(0.0, QColor(255, 255, 255, 255))
                    fill.setColorAt(1.0, QColor(246, 247, 250, 246))
                else:
                    fill.setColorAt(0.0, QColor(255, 255, 255, 242))
                    fill.setColorAt(1.0, QColor(235, 238, 244, 228))
            elif not enabled:
                fill.setColorAt(0.0, QColor(255, 255, 255, 10))
                fill.setColorAt(1.0, QColor(255, 255, 255, 6))
            elif checked:
                fill.setColorAt(0.0, QColor(255, 255, 255, 52 if hovered else 42))
                fill.setColorAt(1.0, QColor(255, 255, 255, 34 if hovered else 26))
            elif pressed:
                fill.setColorAt(0.0, QColor(255, 255, 255, 20))
                fill.setColorAt(1.0, QColor(255, 255, 255, 12))
            elif hovered:
                fill.setColorAt(0.0, QColor(255, 255, 255, 48))
                fill.setColorAt(1.0, QColor(255, 255, 255, 30))
            else:
                fill.setColorAt(0.0, QColor(255, 255, 255, 30))
                fill.setColorAt(1.0, QColor(255, 255, 255, 18))
            painter.fillPath(path, fill)

            if self.variant != "primary" or not enabled or focused:
                if focused and self.variant == "primary":
                    painter.setPen(QPen(QColor("#f5b857"), 1.5))
                    painter.drawPath(path)
                else:
                    rim = QLinearGradient(rect.topLeft(), rect.bottomRight())
                    if not enabled:
                        rim.setColorAt(0.0, QColor(255, 255, 255, 26))
                        rim.setColorAt(0.5, QColor(255, 255, 255, 8))
                        rim.setColorAt(1.0, QColor(255, 255, 255, 16))
                    elif focused:
                        rim.setColorAt(0.0, QColor(255, 232, 180, 210))
                        rim.setColorAt(0.5, QColor(245, 184, 87, 155))
                        rim.setColorAt(1.0, QColor(255, 224, 160, 195))
                    elif checked:
                        rim.setColorAt(0.0, QColor(255, 236, 190, 145))
                        rim.setColorAt(0.24, QColor(245, 184, 87, 68))
                        rim.setColorAt(0.52, QColor(255, 255, 255, 14))
                        rim.setColorAt(0.80, QColor(245, 184, 87, 46))
                        rim.setColorAt(1.0, QColor(255, 224, 160, 96))
                    elif hovered:
                        rim.setColorAt(0.0, QColor(255, 255, 255, 152))
                        rim.setColorAt(0.22, QColor(255, 255, 255, 58))
                        rim.setColorAt(0.50, QColor(255, 255, 255, 16))
                        rim.setColorAt(0.78, QColor(255, 255, 255, 36))
                        rim.setColorAt(1.0, QColor(255, 255, 255, 96))
                    else:
                        rim.setColorAt(0.0, QColor(255, 255, 255, 102))
                        rim.setColorAt(0.22, QColor(255, 255, 255, 34))
                        rim.setColorAt(0.50, QColor(255, 255, 255, 10))
                        rim.setColorAt(0.78, QColor(255, 255, 255, 22))
                        rim.setColorAt(1.0, QColor(255, 255, 255, 62))
                    pen = QPen(rim, 1.0)
                    pen.setJoinStyle(Qt.PenJoinStyle.RoundJoin)
                    painter.setPen(pen)
                    painter.drawPath(path)

        if self.variant == "primary":
            text_color = QColor("#0c0d10") if enabled else QColor("#6b707e")
        elif not enabled:
            text_color = QColor("#6b707e")
        elif checked:
            text_color = QColor("#f5c46b")
        elif self.variant == "ghost" and not hovered:
            text_color = QColor("#a6aab5")
        else:
            text_color = QColor("#f5f5f7")

        painter.setPen(text_color)
        font = btn.font()
        if self.variant == "primary" or checked:
            font.setWeight(QFont.Weight.DemiBold)
        painter.setFont(font)

        if self.circle:
            painter.drawText(btn.rect(), Qt.AlignmentFlag.AlignCenter, btn.text())
        else:
            text_rect = btn.rect().adjusted(8, 0, -8, 0)
            label = painter.fontMetrics().elidedText(
                btn.text(), Qt.TextElideMode.ElideRight, max(1, text_rect.width()),
            )
            painter.drawText(text_rect, Qt.AlignmentFlag.AlignCenter, label)
        painter.end()


def install_glass_button(
    button: QPushButton,
    *,
    variant: str = "glass",
    radius: float = 13.0,
    circle: bool = False,
) -> QPushButton:
    """为 QPushButton 安装 HiDPI 抗锯齿液态玻璃自绘外观。"""
    button._glass_chrome = _GlassChrome(button, variant=variant, radius=radius, circle=circle)
    return button


def install_glass_panel(frame: QFrame, *, radius: float = 18.0) -> QFrame:
    """为 QFrame 容器安装 HiDPI 抗锯齿连续曲率液态玻璃面板外观。"""
    frame._glass_chrome = _GlassChrome(frame, variant="panel", radius=radius)
    return frame
