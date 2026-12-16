import math
import sqlite3
import sys
from pathlib import Path
from urllib.parse import urlsplit

from PySide6.QtCore import QCoreApplication, QEvent, QSettings, Qt, QTimer, Signal
from PySide6.QtGui import QActionGroup, QFont
from PySide6.QtWidgets import (
    QFrame, QHBoxLayout, QLabel, QLineEdit, QMainWindow, QMenu,
    QMessageBox, QPushButton, QSlider, QStackedWidget, QStyle,
    QStyleOptionSlider, QVBoxLayout, QWidget,
)

from atp_config import APP_NAME, DATA, ROOT, create_application
from library_panel import LibraryPanel
from media_catalog import MediaCatalog, MediaItem
from mpv_player import DEFAULT_VOLUME, MpvPlayer
from resume_store import ResumeStore


PROJECT_MPV = ROOT / "runtime" / "mpv" / "mpv.exe"
DEFAULT_MPV = (
    PROJECT_MPV if PROJECT_MPV.is_file()
    else ROOT.parent.parent / "tools" / "mpv-20261204" / "mpv.exe"
)
DATABASE = DATA / "progress.sqlite3"
SLIDER_STEPS = 10_000
PLAYBACK_SPEEDS = (0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0)

STYLE = """
QMainWindow, QWidget#main { background: #12161d; color: #e8ecf2; }
QLabel { color: #e8ecf2; }
QLabel#heading { font-size: 23px; font-weight: 700; }
QLineEdit, QPushButton {
    background: #1d242e; color: #e8ecf2;
    border: 1px solid #354151; border-radius: 8px; padding: 9px 13px;
}
QLineEdit:focus, QPushButton:focus { border-color: #92e0ca; }
QPushButton:hover { background: #283644; }
QPushButton:disabled { color: #687687; background: #192029; border-color: #273141; }
QPushButton#play { background: #91e1cc; color: #10261f; font-weight: 700; }
QPushButton#play:hover { background: #b5efde; }
QPushButton#play:disabled { background: #35574f; color: #b0c4be; }
QListWidget, QMenu { background: #1b222c; color: #e8ecf2; border: 1px solid #354151; border-radius: 7px; }
QListWidget::item { padding: 6px 10px; }
QListWidget::item:selected, QMenu::item:selected { background: #38584f; color: #e8ecf2; }
QFrame#controls {
    background: #1b222c; border: 1px solid #2d3947; border-radius: 12px;
}
QLabel#placeholder { background: #0c0f14; color: #9daebf; font-size: 15px; }
QLabel#status, QLabel#clock { color: #a6b4c3; }
QSlider::groove:horizontal {
    height: 5px; background: #39495a; border-radius: 2px;
}
QSlider::sub-page:horizontal { background: #91e1cc; border-radius: 2px; }
QSlider::handle:horizontal {
    background: #b8efde; width: 13px; margin: -5px 0; border-radius: 6px;
}
QSlider::handle:horizontal:disabled { background: #627180; }
"""


def clock(seconds: float) -> str:
    minutes, secs = divmod(max(0, int(seconds)), 60)
    hours, minutes = divmod(minutes, 60)
    return f"{hours:02d}:{minutes:02d}:{secs:02d}" if hours else f"{minutes:02d}:{secs:02d}"


def number(value) -> float:
    return max(0.0, float(value)) if isinstance(value, (int, float)) and math.isfinite(value) else 0.0


class SeekSlider(QSlider):
    seek_requested = Signal(int)

    def _value_at(self, event):
        option = QStyleOptionSlider()
        self.initStyleOption(option)
        style = self.style()
        groove = style.subControlRect(
            QStyle.ComplexControl.CC_Slider, option,
            QStyle.SubControl.SC_SliderGroove, self,
        )
        handle = style.subControlRect(
            QStyle.ComplexControl.CC_Slider, option,
            QStyle.SubControl.SC_SliderHandle, self,
        )
        span = max(1, groove.width() - handle.width())
        position = round(event.position().x()) - groove.left() - handle.width() // 2
        return QStyle.sliderValueFromPosition(
            self.minimum(), self.maximum(), max(0, min(position, span)), span, option.upsideDown
        )

    def mousePressEvent(self, event):
        if event.button() == Qt.MouseButton.LeftButton and self.isEnabled():
            self.setSliderDown(True)
            self.setSliderPosition(self._value_at(event))
            event.accept()
        else:
            super().mousePressEvent(event)

    def mouseMoveEvent(self, event):
        if self.isSliderDown():
            self.setSliderPosition(self._value_at(event))
            event.accept()
        else:
            super().mouseMoveEvent(event)

    def mouseReleaseEvent(self, event):
        if event.button() == Qt.MouseButton.LeftButton and self.isSliderDown():
            self.setSliderPosition(self._value_at(event))
            self.setSliderDown(False)
            self.seek_requested.emit(self.value())
            event.accept()
        else:
            super().mouseReleaseEvent(event)

    def keyPressEvent(self, event):
        previous = self.value()
        super().keyPressEvent(event)
        if previous != self.value():
            self.seek_requested.emit(self.value())


class PlayerWindow(QMainWindow):
    def __init__(self, store: ResumeStore, executable: Path = DEFAULT_MPV):
        super().__init__()
        self.store = store
        self.settings = QSettings(str(store.database.parent / "player.ini"), QSettings.Format.IniFormat, self)
        self.catalog = MediaCatalog(store.database)
        self.player = MpvPlayer(executable, self)
        self.player.set_volume(self.settings.value("audio/volume", DEFAULT_VOLUME, type=int))
        self.player.set_muted(self.settings.value("audio/muted", False, type=bool))
        speed = self.settings.value("playback/speed", 1.0, type=float)
        self.player.set_speed(speed if speed in PLAYBACK_SPEEDS else 1.0)
        self.url = ""
        self.resume_key = ""
        self.online_player = None
        self.duration = 0.0
        self.position = 0.0
        self.position_known = False
        self.checkpoint = None
        self.saved_checkpoint = None
        self.resume_position = 0.0
        self.loading = False
        self.playable = False
        self.seekable = False
        self.seeking = False
        self.paused = False
        self.buffering = False
        self.seek_target = None
        self.seek_timer = QTimer(self)
        self.seek_timer.setSingleShot(True)
        self.seek_timer.timeout.connect(self._seek_timed_out)

        self.setAttribute(Qt.WidgetAttribute.WA_DeleteOnClose)
        self.setWindowTitle(APP_NAME)
        self.resize(1020, 720)
        self.setMinimumSize(660, 460)
        self._build_ui()
        self.player.property_changed.connect(self._property_changed)
        self.player.loaded.connect(self._loaded)
        self.player.ended.connect(self._ended)
        self.player.failed.connect(self._failed)
        self.player.seek_failed.connect(self._seek_failed)
        self.save_timer = QTimer(self)
        self.save_timer.timeout.connect(self._save_position)
        self.save_timer.start(5000)

    def _build_ui(self):
        main = QWidget()
        main.setObjectName("main")
        layout = QVBoxLayout(main)
        layout.setContentsMargins(22, 18, 22, 20)
        layout.setSpacing(14)

        self.heading = QLabel(APP_NAME)
        self.heading.setObjectName("heading")
        layout.addWidget(self.heading)

        self.library = LibraryPanel(self.catalog, self)
        self.library.play_requested.connect(self.open_library_item)
        layout.addWidget(self.library)

        self.address_bar = QWidget()
        address_row = QHBoxLayout(self.address_bar)
        address_row.setContentsMargins(0, 0, 0, 0)
        address_row.setSpacing(10)
        self.address = QLineEdit()
        self.address.setAccessibleName("播放地址")
        self.address.setPlaceholderText("粘贴 .m3u8 地址")
        self.address.returnPressed.connect(self.open_address)
        address_row.addWidget(self.address, 1)
        self.open_button = QPushButton("播放")
        self.open_button.setObjectName("play")
        self.open_button.setMinimumWidth(86)
        self.open_button.clicked.connect(self.open_address)
        address_row.addWidget(self.open_button)
        layout.addWidget(self.address_bar)

        self.screen = QStackedWidget()
        self.placeholder = QLabel("搜索片名或粘贴播放地址")
        self.placeholder.setObjectName("placeholder")
        self.placeholder.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.screen.addWidget(self.placeholder)
        if sys.platform == "darwin":
            from mac_video import MacVideo

            self.surface = MacVideo()
            self.player.surface = self.surface
        else:
            self.surface = QWidget()
            self.surface.setStyleSheet("background: #0c0f14;")
            self.surface.setAttribute(Qt.WidgetAttribute.WA_DontCreateNativeAncestors)
            self.surface.setAttribute(Qt.WidgetAttribute.WA_NativeWindow)
        self.screen.addWidget(self.surface)
        layout.addWidget(self.screen, 1)

        controls = QFrame()
        controls.setObjectName("controls")
        controls_layout = QVBoxLayout(controls)
        controls_layout.setContentsMargins(13, 11, 13, 9)
        controls_layout.setSpacing(7)
        progress_row = QHBoxLayout()
        progress_row.setSpacing(13)
        self.pause_button = QPushButton("暂停")
        self.pause_button.setFixedWidth(74)
        self.pause_button.setEnabled(False)
        self.pause_button.clicked.connect(lambda: self.player.set_paused(not self.paused))
        progress_row.addWidget(self.pause_button)
        self.progress = SeekSlider(Qt.Orientation.Horizontal)
        self.progress.setAccessibleName("播放进度")
        self.progress.setRange(0, SLIDER_STEPS)
        self.progress.setSingleStep(10)
        self.progress.setEnabled(False)
        self.progress.valueChanged.connect(self._show_time)
        self.progress.seek_requested.connect(self._seek)
        progress_row.addWidget(self.progress, 1)
        self.clock = QLabel("00:00 / --:--")
        self.clock.setObjectName("clock")
        self.clock.setAlignment(Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignVCenter)
        self.clock.setMinimumWidth(126)
        progress_row.addWidget(self.clock)
        self.speed_button = QPushButton(f"倍速 {self.player.speed:g}×")
        self.speed_button.setToolTip("调整播放倍速")
        speed_menu = QMenu(self.speed_button)
        speed_group = QActionGroup(speed_menu)
        for speed in PLAYBACK_SPEEDS:
            action = speed_menu.addAction(f"{speed:g}×")
            action.setData(speed)
            action.setCheckable(True)
            speed_group.addAction(action)
            action.setChecked(speed == self.player.speed)
        speed_group.triggered.connect(lambda action: self._set_speed(action.data()))
        self.speed_button.setMenu(speed_menu)
        progress_row.addWidget(self.speed_button)
        self.mute_button = QPushButton("取消静音" if self.player.muted else "静音")
        self.mute_button.setFixedWidth(78)
        self.mute_button.setCheckable(True)
        self.mute_button.setChecked(self.player.muted)
        self.mute_button.toggled.connect(self._set_muted)
        progress_row.addWidget(self.mute_button)
        self.volume_slider = QSlider(Qt.Orientation.Horizontal)
        self.volume_slider.setAccessibleName("音量")
        self.volume_slider.setRange(0, 100)
        self.volume_slider.setPageStep(10)
        self.volume_slider.setFixedWidth(100)
        self.volume_slider.setValue(self.player.volume)
        self.volume_slider.valueChanged.connect(self._set_volume)
        progress_row.addWidget(self.volume_slider)
        self.volume_label = QLabel(f"音量 {self.player.volume}%")
        self.volume_label.setFixedWidth(76)
        progress_row.addWidget(self.volume_label)
        controls_layout.addLayout(progress_row)
        self.status = QLabel("等待播放")
        self.status.setObjectName("status")
        self.status.setTextFormat(Qt.TextFormat.PlainText)
        self.status.setWordWrap(True)
        controls_layout.addWidget(self.status)
        layout.addWidget(controls)
        self.setCentralWidget(main)
        self.library.query.setFocus()

    def _set_speed(self, speed: float):
        self.player.set_speed(speed)
        self.speed_button.setText(f"倍速 {speed:g}×")
        self.settings.setValue("playback/speed", speed)

    def _set_volume(self, volume: int):
        self.player.set_volume(volume)
        self.volume_label.setText(f"音量 {volume}%")
        self.settings.setValue("audio/volume", volume)
        if volume > 0 and self.mute_button.isChecked():
            self.mute_button.setChecked(False)

    def _set_muted(self, muted: bool):
        self.player.set_muted(muted)
        self.mute_button.setText("取消静音" if muted else "静音")
        self.settings.setValue("audio/muted", muted)

    def open_address(self):
        url = self.address.text().strip()
        try:
            parsed = urlsplit(url)
            valid = parsed.scheme in {"http", "https"} and parsed.hostname and not any(c.isspace() for c in url)
        except ValueError:
            valid = False
        if not valid:
            self.status.setText("请输入完整的 HTTP 或 HTTPS 播放地址。")
            return

        self._play(url)

    def open_library_item(self, item: MediaItem):
        if item.kind != "online-episode":
            self._play(item.address, item.label)
            return

        if self.online_player is None:
            try:
                from online_playback import OnlinePlayback
            except ImportError:
                self.status.setText("当前 PySide6 环境缺少 Qt WebEngine，无法打开在线剧集。")
                return
            self.online_player = OnlinePlayback(self)
            self.online_player.ready.connect(self._online_ready)
            self.online_player.failed.connect(self._online_failed)
        self.status.setText(f"正在打开 {item.label}…")
        self.online_player.open(item)

    def _online_ready(self, item: MediaItem, address: str):
        self._play(address, item.label, item.progress_key or item.address, item.previous_addresses)

    def _online_failed(self, message: str, can_switch: bool = False):
        self.status.setText(message)

    def _play(
        self, url: str, title: str = "", resume_key: str = "",
        previous_addresses: tuple[str, ...] = (),
        *, start_at: float | None = None,
    ):
        if self.online_player is not None and self.online_player.item is not None:
            self.online_player.reset()
        self._save_position()
        self.url = url
        self.resume_key = resume_key or url
        self.setWindowTitle(f"{title} · {APP_NAME}" if title else APP_NAME)
        if start_at is not None:
            self.resume_position = start_at
        else:
            try:
                self.resume_position = self.store.position(self.resume_key, previous_addresses)
            except sqlite3.Error:
                self.resume_position = 0
        self._reset_timeline()
        self.loading = True
        self.screen.setCurrentWidget(self.surface)
        self.status.setText("正在连接视频…")
        window_id = 0 if sys.platform == "darwin" else int(self.surface.winId())
        self.player.load(url, self.resume_position, window_id)

    def _reset_timeline(self):
        self.duration = 0
        self.position = 0
        self.position_known = False
        self.checkpoint = None
        self.saved_checkpoint = None
        self.playable = False
        self.seekable = False
        self.seeking = False
        self.paused = False
        self.buffering = False
        self.seek_target = None
        self.seek_timer.stop()
        self.pause_button.setEnabled(False)
        self.pause_button.setText("暂停")
        self.progress.setEnabled(False)
        self.progress.setValue(0)
        self._show_time()

    def _loaded(self):
        self.loading = False
        self.playable = True
        self.open_button.setEnabled(True)
        self.pause_button.setEnabled(True)
        self._capture_position()
        self._update_progress()
        self.status.setText(
            f"从 {clock(self.resume_position)} 继续播放"
            if self.resume_position and self.seekable else "正在播放"
        )

    def _property_changed(self, name, value):
        if name == "duration" and value is not None:
            self.duration = number(value)
        elif name == "seekable":
            self.seekable = bool(value)
        elif name == "time-pos":
            self.position_known = value is not None
            if self.position_known:
                self.position = number(value)
                if self.seek_target is not None and abs(self.position - self.seek_target) <= 1:
                    self.seek_target = None
                    self.seek_timer.stop()
        elif name == "seeking":
            self.seeking = bool(value)
            if self.playable:
                self.status.setText("正在定位…" if self.seeking else self._playback_status())
        elif name == "pause":
            self.paused = bool(value)
            self.pause_button.setText("继续" if self.paused else "暂停")
            if self.playable and not self.seeking:
                self.status.setText(self._playback_status())
        elif name == "paused-for-cache":
            self.buffering = bool(value)
            if self.playable and not self.seeking:
                self.status.setText(self._playback_status())

        self._capture_position()
        if (name == "pause" and self.paused) or (name == "seeking" and not self.seeking):
            self._save_position()
        self._update_progress()

    def _capture_position(self):
        if (self.playable and self.position_known and self.seekable and self.duration > 0
                and not self.seeking and self.seek_target is None):
            self.checkpoint = self.position

    def _playback_status(self):
        if self.paused:
            return "已暂停"
        return "正在缓冲…" if self.buffering else "正在播放"

    def _update_progress(self):
        self.progress.setEnabled(self.playable and self.seekable and self.duration > 0)
        if self.duration and not self.progress.isSliderDown() and self.seek_target is None:
            self.progress.setValue(min(SLIDER_STEPS, round(self.position / self.duration * SLIDER_STEPS)))
        self._show_time()

    def _show_time(self):
        position = self.position
        if self.progress.isSliderDown():
            position = self.progress.value() * self.duration / SLIDER_STEPS
        elif self.seek_target is not None:
            position = self.seek_target
        text = f"{clock(position)} / {clock(self.duration) if self.duration else '--:--'}"
        if self.clock.text() != text:
            self.clock.setText(text)

    def _seek(self, value):
        if not self.progress.isEnabled():
            return
        self.seek_target = min(value * self.duration / SLIDER_STEPS, max(0, self.duration - 0.25))
        self.seek_timer.start(10_000)
        self.status.setText("正在定位…")
        self._show_time()
        self.player.seek(self.seek_target)

    def _seek_failed(self, message):
        self.seek_timer.stop()
        self.seek_target = None
        self.status.setText(message)
        self._update_progress()

    def _seek_timed_out(self):
        self._seek_failed("这次定位超时，可以再次拖动进度条。")

    def _save_position(self):
        if self.checkpoint is None or self.checkpoint == self.saved_checkpoint:
            return
        try:
            self._write_position(self.checkpoint)
            self.saved_checkpoint = self.checkpoint
        except sqlite3.Error:
            self.status.setText("续播进度暂时无法保存。")

    def _write_position(self, seconds: float):
        self.store.save(self.resume_key, seconds)

    def _ended(self):
        if not self.playable:
            return
        if self.checkpoint is not None and self.duration > 0 and self.duration - self.checkpoint <= 4:
            self.checkpoint = 0
        self._save_position()
        self._reset_timeline()
        self.placeholder.setText("播放结束")
        self.screen.setCurrentWidget(self.placeholder)
        self.status.setText("播放结束")

    def _failed(self, message, can_switch: bool = False):
        self._save_position()
        self.loading = False
        self._reset_timeline()
        self.open_button.setEnabled(True)
        self.placeholder.setText("播放未能开始")
        self.screen.setCurrentWidget(self.placeholder)
        self.status.setText(message)

    def closeEvent(self, event):
        self.save_timer.stop()
        self.library.stop()
        if self.online_player is not None:
            self.online_player.close()
        self._save_position()
        self.player.close()
        super().closeEvent(event)


def main():
    application = create_application()
    if sys.platform == "win32":
        application.setFont(QFont("Microsoft YaHei UI", 10))
    application.setStyleSheet(STYLE)
    try:
        window = PlayerWindow(ResumeStore(DATABASE))
    except (OSError, sqlite3.Error):
        QMessageBox.critical(None, APP_NAME, "无法创建本地续播记录，请检查数据目录的写入权限。")
        return 1
    window.show()
    result = application.exec()
    QCoreApplication.sendPostedEvents(None, QEvent.Type.DeferredDelete)
    return result


if __name__ == "__main__":
    raise SystemExit(main())

