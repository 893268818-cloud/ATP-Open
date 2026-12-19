"""ATP 桌面程序入口。

一个窗口两页：
  片库页  Qt WebEngine 显示片库界面（server/static），后端在本进程内启动，只监听 127.0.0.1 随机端口，
          并用每次启动随机生成的令牌保护接口（本机其他程序无法调用）。
  播放页  复用 app.PlayerWindow 的 mpv 播放器，支持 MKV / HEVC 等全部格式，续播进度与片库共用。

片库页通过 Qt WebChannel 向窗口发送播放或添加片源的动作。
"""
import gc
import json
import logging
import os
from pathlib import Path
import secrets
import shutil
import socket
import sqlite3
import sys
import threading
import time
import urllib.request
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlsplit

from atp_config import APP_NAME, DATA, create_application

DATA.mkdir(parents=True, exist_ok=True)
TOKEN = secrets.token_urlsafe(32)
os.environ["HLS_DATA_DIR"] = str(DATA)
os.environ["HLS_TOKEN"] = TOKEN  # 必须在导入 server.main 之前设置

logging.basicConfig(
    filename=DATA / "app.log", level=logging.INFO, encoding="utf-8",
    format="%(asctime)s %(levelname)s %(name)s %(message)s",
)

import shiboken6  # noqa: E402
from PySide6.QtCore import QCoreApplication, QEvent, QFile, QObject, QSettings, Qt, QTimer, QUrl, Signal, Slot  # noqa: E402
from PySide6.QtGui import QColor, QCursor, QDesktopServices, QFont, QKeySequence, QShortcut  # noqa: E402
from PySide6.QtNetwork import QNetworkCookie  # noqa: E402
from PySide6.QtWebChannel import QWebChannel  # noqa: E402
from PySide6.QtWebEngineCore import QWebEnginePage, QWebEngineProfile, QWebEngineScript  # noqa: E402
from PySide6.QtWebEngineWidgets import QWebEngineView  # noqa: E402
from PySide6.QtWidgets import (  # noqa: E402
    QFileDialog, QFrame, QHBoxLayout, QLabel, QMenu, QMessageBox, QPushButton,
    QSizePolicy, QSlider, QStackedWidget, QWidget,
)

from app import DATABASE, STYLE, PlayerWindow  # noqa: E402
from downloads import DownloadsDialog, link_kind  # noqa: E402
import hls_adfilter  # noqa: E402
from keke_online import OnlineDetails, OnlineLine  # noqa: E402
from line_speed import LINE_LIMIT, LineSpeedRace  # noqa: E402
import marquee_shield  # noqa: E402
from media_catalog import VIDEO_SUFFIXES, MediaItem, normalized  # noqa: E402
from online_playback import OnlinePlayback, clear_probe_cache  # noqa: E402
from qt_glass import install_glass_button, install_glass_panel  # noqa: E402
from resume_store import OnlineResume, ResumeStore  # noqa: E402
import stream_prober  # noqa: E402

if sys.platform == "darwin":
    import mac_window  # noqa: E402

log = logging.getLogger("hls.desktop")
NEXT_EPISODE_DELAY = 3000
AUTO_LINE_LIMIT = 4
MAC_AUTO_LINE = sys.platform == "darwin"
AUTO_PROBE_LIMIT = 3
PROBE_COLLECT_MS = 850
PROBE_FAST_GRACE_MS = 350
WEBENGINE_CACHE_MAX_BYTES = 32 * 1024 * 1024
WEBENGINE_CACHE_TRIM_BYTES = 48 * 1024 * 1024
MARQUEE_SAMPLE_DELAYS_MS = (900, 2600, 5500, 10_500, 18_500)
BUFFER_SWITCH_DELAY = 10_000
HUD_HIDE_DELAY = 2500
SPEED_OPTIONS = (0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0)
PREVIOUS_KEY = QKeySequence("Ctrl+Left")
NEXT_KEY = QKeySequence("Ctrl+Right")
FULLSCREEN_HINT = "Ctrl+⌘+F / F11" if sys.platform == "darwin" else "F11"

DESKTOP_STYLE = STYLE + """
QFrame#playerbar { background: transparent; border: 0; }
QFrame#playerbar QPushButton {
    padding: 6px 14px; background: transparent; border: 0; color: #f5f5f7;
}
QPushButton::menu-indicator { image: none; width: 0px; }
QFrame#barSep { background: rgba(255, 255, 255, 28); max-width: 1px; min-width: 1px; }
QLabel#playertitle { font-size: 16px; font-weight: 700; color: #f5f5f7; }
QFrame#controls QPushButton#controlChip {
    padding: 5px 12px; background: transparent; border: 0; color: #e4e7ef; font-size: 13px;
}
QFrame#controls QPushButton#shortcutHelp {
    padding: 0; background: transparent; border: 0; color: #c2c6d1; font-weight: 700; font-size: 12px;
}
QSlider#volumeSlider::groove:horizontal { height: 4px; background: rgba(255, 255, 255, 36); border-radius: 2px; }
QSlider#volumeSlider::sub-page:horizontal { background: #f5b857; border-radius: 2px; }
QSlider#volumeSlider::handle:horizontal {
    background: #f5f5f7; border: 1px solid #120d04; width: 11px; height: 11px;
    margin: -4px 0; border-radius: 6px;
}
"""


class ApiError(Exception):
    pass


class EmbeddedServer:
    """在后台线程运行 uvicorn。先绑定端口 0 再把套接字交给 uvicorn，避免端口竞争。"""

    def __init__(self):
        import uvicorn
        from server.main import app

        self.app = app
        self.socket = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.socket.bind(("127.0.0.1", 0))
        self.port = self.socket.getsockname()[1]
        self.base = f"http://127.0.0.1:{self.port}"
        config = uvicorn.Config(app, log_config=None, log_level="warning", lifespan="on")
        self.server = uvicorn.Server(config)
        self.thread = threading.Thread(
            target=self.server.run, kwargs={"sockets": [self.socket]}, name="library-server", daemon=True)
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))  # 本机请求不走系统代理

    def start(self):
        self.thread.start()

    @property
    def ready(self) -> bool:
        return self.server.started

    def stop(self):
        self.server.should_exit = True
        self.thread.join(timeout=3)

    def playback_title(self, ref: str) -> OnlineDetails | None:
        return self.app.state.services.playback_title(ref)

    def register_clean_playlist(self, playlist: str) -> str:
        playlist_id = self.app.state.services.register_clean_playlist(playlist)
        return f"{self.base}/api/online/clean/{playlist_id}.m3u8?token={quote(TOKEN, safe='')}"

    def clear_clean_playlists(self):
        # The library may be starting lazily in the background on first entry.
        services = getattr(getattr(self.app, "state", None), "services", None)
        if services is not None:
            services.clear_clean_playlists()

    def api(self, method: str, path: str, body: dict | None = None):
        request = urllib.request.Request(
            self.base + path, method=method,
            data=json.dumps(body).encode() if body is not None else None,
            headers={"Authorization": f"Bearer {TOKEN}", "Content-Type": "application/json"},
        )
        try:
            with self.opener.open(request, timeout=5) as response:
                payload = response.read()
        except HTTPError as exc:
            try:
                detail = json.loads(exc.read() or b"{}").get("detail")
            except ValueError:
                detail = None
            raise ApiError(detail if isinstance(detail, str) else f"片库服务出错（{exc.code}）") from exc
        except (URLError, OSError) as exc:
            raise ApiError("片库服务没有响应，请重启程序。") from exc
        return json.loads(payload) if payload else None


class LibraryBridge(QObject):
    action = Signal(str, dict)
    window_action = Signal(str)

    @Slot(str, "QVariantMap")
    def send(self, action: str, params: dict):
        if action in {"window-drag", "window-zoom"}:
            self.window_action.emit(action)
        else:
            self.action.emit(action, params)


class LibraryPage(QWebEnginePage):
    def __init__(self, profile, origin: QUrl, parent=None):
        super().__init__(profile, parent)
        self.origin = origin
        self.bridge = LibraryBridge(self)
        self.channel = QWebChannel(self)
        self.channel.registerObject("library", self.bridge)
        world = QWebEngineScript.ScriptWorldId.MainWorld.value
        self.setWebChannel(self.channel, world)

        if sys.platform == "darwin":
            chrome_script = QWebEngineScript()
            chrome_script.setInjectionPoint(QWebEngineScript.InjectionPoint.DocumentCreation)
            chrome_script.setWorldId(world)
            chrome_script.setSourceCode('document.documentElement.classList.add("mac-immersive");')
            self.scripts().insert(chrome_script)

        # 随片库文档加载 Qt 自带的客户端脚本，网页可等待桥接初始化完成。
        script_file = QFile(":/qtwebchannel/qwebchannel.js")
        if not script_file.open(QFile.OpenModeFlag.ReadOnly):
            raise OSError("无法读取 Qt WebChannel 客户端脚本。")
        client_source = bytes(script_file.readAll()).decode("utf-8")
        script_file.close()
        script = QWebEngineScript()
        script.setInjectionPoint(QWebEngineScript.InjectionPoint.DocumentReady)
        script.setWorldId(world)
        script.setSourceCode(client_source + f"""
if (location.origin === {json.dumps(origin.toString())}) {{
  window.desktopBridge = new Promise(resolve => {{
    new QWebChannel(qt.webChannelTransport, channel => resolve(channel.objects.library));
  }});
  document.dispatchEvent(new Event("atp-desktop-ready"));
}}
""")
        self.scripts().insert(script)

    def acceptNavigationRequest(self, url: QUrl, nav_type, is_main_frame: bool) -> bool:
        same_origin = (url.scheme(), url.host(), url.port()) == (
            self.origin.scheme(), self.origin.host(), self.origin.port(),
        )
        if url.scheme() in {"http", "https"} and not same_origin:
            QDesktopServices.openUrl(url)  # 外部链接交给系统浏览器
            return False
        return super().acceptNavigationRequest(url, nav_type, is_main_frame)

    def javaScriptConsoleMessage(self, level, message, line, source):
        if level == QWebEnginePage.JavaScriptConsoleMessageLevel.ErrorMessageLevel:
            log.warning("js: %s (%s:%s)", message, source, line)


class DesktopWindow(PlayerWindow):
    ad_filter_finished = Signal(int, object, str, object, object)
    stream_probed = Signal(int, object, int, object)

    def __init__(self, store: ResumeStore, server: EmbeddedServer | None = None):
        super().__init__(store)
        self.server = server
        self.view = None
        self.downloads = None
        self.download_resolver = None
        self.episode = None
        self.online_details: OnlineDetails | None = None
        self.online_line: OnlineLine | None = None
        self.online_index = 0
        self.online_source_url = ""
        self.ad_filter_generation = 0
        self.ad_filter_summary = ""
        self.ad_filter_finished.connect(self._on_ad_filter_finished, Qt.ConnectionType.QueuedConnection)
        self.stream_probed.connect(self._on_stream_probed, Qt.ConnectionType.QueuedConnection)
        self.online_start_at: float | None = None
        self.online_paused = False
        self.online_tried_lines: set[str] = set()
        self.online_auto_switches = 0
        self.online_probes: dict[OnlinePlayback, tuple[OnlineLine, int]] = {}
        self.probe_generation = 0
        self.probe_results: dict[str, tuple[OnlineLine, int, stream_prober.StreamProbeResult]] = {}
        self.probe_inflight_streams = 0
        self.probe_preferred_line_id = ""
        self.probe_collect_timer = QTimer(self)
        self.probe_collect_timer.setSingleShot(True)
        self.probe_collect_timer.timeout.connect(self._commit_best_probe)
        self.line_probe_history: dict[str, stream_prober.StreamProbeResult] = {}
        self.line_health: dict[str, tuple[int, int]] = {}
        self.current_variants: tuple[stream_prober.QualityVariant, ...] = ()
        self.current_variant_url = ""
        self.current_quality_summary = ""
        self.online_probe_started = 0.0
        self.online_probe_failure: tuple[str, bool] | None = None
        self.buffer_switch_timer = QTimer(self)
        self.buffer_switch_timer.setSingleShot(True)
        self.buffer_switch_timer.setInterval(BUFFER_SWITCH_DELAY)
        self.buffer_switch_timer.timeout.connect(self._buffer_switch_due)
        self.progress.sliderPressed.connect(self._update_buffer_switch_timer)
        self.progress.sliderReleased.connect(self._update_buffer_switch_timer)
        self.progress.sliderPressed.connect(self._schedule_chrome_hide)
        self.progress.sliderReleased.connect(self._schedule_chrome_hide)
        self.line_speed = LineSpeedRace(self)
        self.line_speed.selected.connect(self._fastest_line_ready)
        self.line_speed.unavailable.connect(self._open_requested_line)
        self.settings = QSettings(str(DATA / "player.ini"), QSettings.Format.IniFormat)
        self.skip_ads_enabled = self.settings.value("online/skip_ads", True, type=bool)
        self.marquee_mode = marquee_shield.normalize_mode(
            self.settings.value("player/marquee_mode", "auto", type=str)
        )
        self.marquee_detection: marquee_shield.MarqueeDetection | None = None
        self.marquee_summary = ""
        self.osd_dims: dict | None = None
        self.marquee_sample_step = 0
        self.marquee_seek_checks = 0
        self.marquee_detect_timer = QTimer(self)
        self.marquee_detect_timer.setSingleShot(True)
        self.marquee_detect_timer.timeout.connect(self._run_marquee_sample)
        saved_volume = self.settings.value(
            "player/volume" if self.settings.contains("player/volume") else "audio/volume", 50, type=int,
        )
        self.volume = max(0, min(100, saved_volume))
        self.muted = self.settings.value(
            "player/muted" if self.settings.contains("player/muted") else "audio/muted", False, type=bool,
        )
        saved_speed = self.settings.value(
            "player/speed" if self.settings.contains("player/speed") else "playback/speed", 1.0, type=float,
        )
        self.playback_speed = saved_speed if saved_speed in SPEED_OPTIONS else 1.0
        self.tracks: list[dict] = []
        self.audio_id = None
        self.sub_id = None
        self.hud_visible = True
        self._last_pointer_pos = None
        self._chrome_hidden_at = 0.0
        self.hud_timer = QTimer(self)
        self.hud_timer.setSingleShot(True)
        self.hud_timer.setInterval(HUD_HIDE_DELAY)
        self.hud_timer.timeout.connect(self._hide_fullscreen_chrome)
        self.next_timer = QTimer(self)
        self.next_timer.setSingleShot(True)
        self.next_timer.timeout.connect(self._play_next)

        self.setWindowTitle(APP_NAME)
        self.resize(1360, 860)
        self.setMinimumSize(1000, 680)
        if sys.platform == "darwin":
            self.setWindowFlags(
                self.windowFlags()
                | Qt.WindowType.ExpandedClientAreaHint
                | Qt.WindowType.NoTitleBarBackgroundHint
            )
            self.setAttribute(Qt.WidgetAttribute.WA_ContentsMarginsRespectsSafeArea, False)

        # 播放页：沿用 PlayerWindow 的界面，隐藏旧的搜索区和地址栏，加上返回栏与播控增强
        player_page = self.takeCentralWidget()
        self.player_page = player_page
        self._floating_hud = sys.platform == "darwin"
        if sys.platform == "darwin":
            player_page.setAttribute(Qt.WidgetAttribute.WA_ContentsMarginsRespectsSafeArea, False)
            player_page.setMouseTracking(True)
            self.screen.setMouseTracking(True)
        for widget in (self.heading, self.library, self.address_bar):
            widget.hide()
        self.player_bar = self._build_player_bar()
        self.player_top_row = QWidget()
        self.player_top_row.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        top_row_layout = QHBoxLayout(self.player_top_row)
        top_row_layout.setContentsMargins(0, 0, 0, 0)
        top_row_layout.setSpacing(0)
        self.traffic_light_spacer = QWidget()
        self.traffic_light_spacer.setFixedWidth(70)
        self.traffic_light_spacer.setVisible(sys.platform == "darwin")
        top_row_layout.addWidget(self.traffic_light_spacer)
        top_row_layout.addWidget(self.player_bar, 1)
        self._build_extra_controls()
        if self._floating_hud:
            # macOS 下顶栏与底栏悬浮在视频之上，隐藏/唤出时画面零抖动，且不挤压观影视野
            self.main_layout.removeWidget(self.controls)
            self.player_top_row.setParent(player_page)
            self.controls.setParent(player_page)
            self.controls.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
            self.player_top_row.raise_()
            self.controls.raise_()
        else:
            player_page.layout().insertWidget(0, self.player_top_row)
        self._apply_player_margins()

        self.stack = QStackedWidget()
        self.stack.addWidget(player_page)
        self.setCentralWidget(self.stack)
        self._mac_chrome_applied = False
        self._build_shortcuts()
        if app := QCoreApplication.instance():
            app.installEventFilter(self)
        if server is not None:
            self._open_library()

    def _open_library(self):
        """Lazily start the local library so direct file playback stays lightweight."""
        if self.server is None:
            self.server = EmbeddedServer()
            self.server.start()
        # 片库页
        self.origin = QUrl(self.server.base)
        cache_dir = DATA / "webengine-cache"
        # 必须在初始化 QWebEngineProfile 前按阈值清理超限磁盘缓存，避免异步 clearHttpCache 干扰首屏请求
        if self._dir_size(cache_dir) > WEBENGINE_CACHE_TRIM_BYTES:
            shutil.rmtree(cache_dir, ignore_errors=True)
        self.profile = QWebEngineProfile("library", self)
        self.profile.setPersistentStoragePath(str(DATA / "webengine"))
        self.profile.setCachePath(str(cache_dir))
        self.profile.setHttpCacheMaximumSize(WEBENGINE_CACHE_MAX_BYTES)
        self.profile.downloadRequested.connect(lambda request: request.cancel())
        cookie = QNetworkCookie(b"hls_token", TOKEN.encode())
        cookie.setHttpOnly(True)
        cookie.setPath("/")
        self.profile.cookieStore().setCookie(cookie, self.origin)
        self.page = LibraryPage(self.profile, self.origin, self)
        self.page.bridge.action.connect(self._handle_action, Qt.ConnectionType.QueuedConnection)
        self.page.bridge.window_action.connect(self._handle_window_action, Qt.ConnectionType.DirectConnection)
        self.page.loadFinished.connect(self._on_page_loaded)
        self.view = QWebEngineView()
        self.view.setPage(self.page)
        self.view.setContextMenuPolicy(Qt.ContextMenuPolicy.NoContextMenu)
        self.view.setStyleSheet("background: #08090b;")
        self.page.setBackgroundColor(QColor("#08090b"))
        if sys.platform == "darwin":
            self.view.setAttribute(Qt.WidgetAttribute.WA_ContentsMarginsRespectsSafeArea, False)
            self.stack.setAttribute(Qt.WidgetAttribute.WA_ContentsMarginsRespectsSafeArea, False)
        self.stack.insertWidget(0, self.view)
        self.stack.setCurrentWidget(self.view)
        self._wait_for_server()

    # ---------- 界面 ----------

    def _build_player_bar(self) -> QWidget:
        bar = QFrame()
        bar.setObjectName("playerbar")
        install_glass_panel(bar, radius=18.0)
        row = QHBoxLayout(bar)
        row.setContentsMargins(10, 8, 12, 8)
        row.setSpacing(8)
        back = QPushButton("← 返回片库")
        back.setObjectName("backButton")
        install_glass_button(back, variant="ghost", radius=13.0)
        back.setToolTip("返回片库 (Esc)")
        back.clicked.connect(self.show_library)
        row.addWidget(back)
        self.player_title = QLabel()
        self.player_title.setTextFormat(Qt.TextFormat.PlainText)
        self.player_title.setObjectName("playertitle")
        self.player_title.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Preferred)
        row.addWidget(self.player_title, 1)
        self.line_button = QPushButton("线路")
        self.line_button.setMaximumWidth(176)
        install_glass_button(self.line_button, radius=13.0)
        self.line_menu = QMenu(self.line_button)
        self.line_menu.aboutToShow.connect(self._fill_line_menu)
        self.line_menu.aboutToShow.connect(self._schedule_chrome_hide)
        self.line_menu.aboutToHide.connect(self._schedule_chrome_hide)
        self.line_menu.aboutToShow.connect(self.line_button.update)
        self.line_menu.aboutToHide.connect(self.line_button.update)
        self.line_button.setMenu(self.line_menu)
        self.line_button.hide()
        row.addWidget(self.line_button)
        self.auto_line_button = QPushButton()
        self.auto_line_button.setObjectName("autoLineButton")
        self.auto_line_button.setCheckable(True)
        install_glass_button(self.auto_line_button, radius=13.0)
        self.auto_line_button.setChecked(self.settings.value("online/auto_line", True, type=bool))
        self.auto_line_button.setText(self._auto_line_text(self.auto_line_button.isChecked()))
        self.auto_line_button.setToolTip(
            "起播时多路并发侦测清晰度与网速，自动优选清晰度最高、加载最快的线路，持续缓冲 10 秒时自动换线。"
            if MAC_AUTO_LINE else f"播放失败时，最多自动尝试 {AUTO_LINE_LIMIT} 条有本集的备用线路"
        )
        self.auto_line_button.toggled.connect(self._set_auto_line)
        self.auto_line_button.hide()
        row.addWidget(self.auto_line_button)
        self.fastest_line_button = QPushButton("测速优选")
        self.fastest_line_button.setObjectName("fastestLineButton")
        self.fastest_line_button.setCheckable(True)
        install_glass_button(self.fastest_line_button, radius=13.0)
        self.fastest_line_button.setChecked(self.settings.value("online/fastest_line", True, type=bool))
        self.fastest_line_button.setToolTip(f"打开在线剧集时并行测试最多 {LINE_LIMIT} 条有本集的线路")
        self.fastest_line_button.toggled.connect(self._set_fastest_line)
        self.fastest_line_button.hide()
        row.addWidget(self.fastest_line_button)
        self.skip_ads_button = QPushButton()
        self.skip_ads_button.setObjectName("skipAdsButton")
        install_glass_button(self.skip_ads_button, radius=13.0)
        self.skip_ads_menu = QMenu(self.skip_ads_button)
        self.skip_ads_menu.aboutToShow.connect(self._fill_skip_ads_menu)
        self.skip_ads_menu.aboutToShow.connect(self._schedule_chrome_hide)
        self.skip_ads_menu.aboutToHide.connect(self._schedule_chrome_hide)
        self.skip_ads_menu.aboutToShow.connect(self.skip_ads_button.update)
        self.skip_ads_menu.aboutToHide.connect(self.skip_ads_button.update)
        self.skip_ads_button.setMenu(self.skip_ads_menu)
        self._sync_skip_ads_button()
        self.skip_ads_button.hide()
        row.addWidget(self.skip_ads_button)
        self.line_sep = QFrame()
        self.line_sep.setObjectName("barSep")
        self.line_sep.setFixedHeight(18)
        self.line_sep.hide()
        row.addWidget(self.line_sep)
        self.prev_button = QPushButton("上一集")
        install_glass_button(self.prev_button, radius=13.0)
        self.prev_button.setToolTip(f"上一集 ({PREVIOUS_KEY.toString(QKeySequence.SequenceFormat.NativeText)})")
        self.prev_button.clicked.connect(lambda: self._play_sibling("previous"))
        row.addWidget(self.prev_button)
        self.next_button = QPushButton("下一集")
        install_glass_button(self.next_button, radius=13.0)
        self.next_button.setToolTip(f"下一集 ({NEXT_KEY.toString(QKeySequence.SequenceFormat.NativeText)})")
        self.next_button.clicked.connect(lambda: self._play_sibling("next"))
        row.addWidget(self.next_button)
        self.download_button = QPushButton("下载")
        install_glass_button(self.download_button, radius=13.0)
        self.download_button.setEnabled(False)
        self.download_button.clicked.connect(self._download_current)
        row.addWidget(self.download_button)
        self.full_button = QPushButton("全屏")
        self.full_button.setFixedWidth(92)
        install_glass_button(self.full_button, radius=13.0)
        self.full_button.setToolTip(f"全屏 ({FULLSCREEN_HINT})")
        self.full_button.clicked.connect(self._toggle_fullscreen)
        row.addWidget(self.full_button)
        return bar

    def _build_extra_controls(self):
        """在底部控制栏补充音量、倍速、音轨、字幕与快捷键提示。"""
        footer = self.controls_footer

        self.mute_button = QPushButton()
        self.mute_button.setObjectName("controlChip")
        install_glass_button(self.mute_button, radius=12.0)
        self.mute_button.setToolTip("静音 / 取消静音 (M)")
        self.mute_button.clicked.connect(self._toggle_mute)
        footer.addWidget(self.mute_button)

        self.volume_slider = QSlider(Qt.Orientation.Horizontal)
        self.volume_slider.setObjectName("volumeSlider")
        self.volume_slider.setAccessibleName("音量")
        self.volume_slider.setRange(0, 100)
        self.volume_slider.setFixedWidth(84)
        self.volume_slider.setValue(0 if self.muted else self.volume)
        self.volume_slider.valueChanged.connect(self._on_volume_slider)
        footer.addWidget(self.volume_slider)

        self.speed_button = QPushButton("1.0x ▾")
        self.speed_button.setObjectName("controlChip")
        install_glass_button(self.speed_button, radius=12.0)
        self.speed_button.setToolTip("播放倍速")
        self.speed_menu = QMenu(self.speed_button)
        self.speed_menu.aboutToShow.connect(self._fill_speed_menu)
        self.speed_menu.aboutToShow.connect(self._schedule_chrome_hide)
        self.speed_menu.aboutToHide.connect(self._schedule_chrome_hide)
        self.speed_menu.aboutToShow.connect(self.speed_button.update)
        self.speed_menu.aboutToHide.connect(self.speed_button.update)
        self.speed_button.setMenu(self.speed_menu)
        footer.addWidget(self.speed_button)

        self.quality_button = QPushButton("画质 ▾")
        self.quality_button.setObjectName("controlChip")
        install_glass_button(self.quality_button, radius=12.0)
        self.quality_button.setToolTip("切换清晰度档位（默认自动选择最高清晰度）")
        self.quality_menu = QMenu(self.quality_button)
        self.quality_menu.aboutToShow.connect(self._fill_quality_menu)
        self.quality_menu.aboutToShow.connect(self._schedule_chrome_hide)
        self.quality_menu.aboutToHide.connect(self._schedule_chrome_hide)
        self.quality_menu.aboutToShow.connect(self.quality_button.update)
        self.quality_menu.aboutToHide.connect(self.quality_button.update)
        self.quality_button.setMenu(self.quality_menu)
        self.quality_button.hide()
        footer.addWidget(self.quality_button)

        self.audio_button = QPushButton("音轨 ▾")
        self.audio_button.setObjectName("controlChip")
        install_glass_button(self.audio_button, radius=12.0)
        self.audio_button.setToolTip("切换音轨")
        self.audio_menu = QMenu(self.audio_button)
        self.audio_menu.aboutToShow.connect(self._fill_audio_menu)
        self.audio_menu.aboutToShow.connect(self._schedule_chrome_hide)
        self.audio_menu.aboutToHide.connect(self._schedule_chrome_hide)
        self.audio_menu.aboutToShow.connect(self.audio_button.update)
        self.audio_menu.aboutToHide.connect(self.audio_button.update)
        self.audio_button.setMenu(self.audio_menu)
        self.audio_button.setEnabled(False)
        footer.addWidget(self.audio_button)

        self.sub_button = QPushButton("字幕 ▾")
        self.sub_button.setObjectName("controlChip")
        install_glass_button(self.sub_button, radius=12.0)
        self.sub_button.setToolTip("切换字幕")
        self.sub_menu = QMenu(self.sub_button)
        self.sub_menu.aboutToShow.connect(self._fill_sub_menu)
        self.sub_menu.aboutToShow.connect(self._schedule_chrome_hide)
        self.sub_menu.aboutToHide.connect(self._schedule_chrome_hide)
        self.sub_menu.aboutToShow.connect(self.sub_button.update)
        self.sub_menu.aboutToHide.connect(self.sub_button.update)
        self.sub_button.setMenu(self.sub_menu)
        self.sub_button.setEnabled(False)
        footer.addWidget(self.sub_button)

        self.shortcut_button = QPushButton("?")
        self.shortcut_button.setObjectName("shortcutHelp")
        self.shortcut_button.setFixedSize(28, 28)
        install_glass_button(self.shortcut_button, circle=True)
        self.shortcut_button.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        prev_label = PREVIOUS_KEY.toString(QKeySequence.SequenceFormat.NativeText)
        next_label = NEXT_KEY.toString(QKeySequence.SequenceFormat.NativeText)
        self.shortcut_button.setToolTip(
            "播放快捷键\n"
            "空格：暂停 / 继续\n"
            "← / →：快退 / 快进 10 秒\n"
            "↑ / ↓：音量 +5% / -5%\n"
            "M：静音开关\n"
            f"{prev_label} / {next_label}：上一集 / 下一集\n"
            f"双击画面 / {FULLSCREEN_HINT}：全屏开关\n"
            "Esc：退出全屏或返回片库"
        )
        footer.addWidget(self.shortcut_button)
        self._sync_volume_ui()
        self._sync_speed_ui()
        self._fill_speed_menu()

    def _build_shortcuts(self):
        QShortcut(QKeySequence(Qt.Key.Key_F11), self, self._toggle_fullscreen)
        if sys.platform == "darwin":
            QShortcut(QKeySequence("Meta+Ctrl+F"), self, self._toggle_fullscreen)
        QShortcut(QKeySequence("Ctrl+J"), self, self._show_downloads)
        # 只在播放页生效，避免在片库搜索框里打空格、方向键时被截走
        self.player_shortcuts = [
            QShortcut(QKeySequence(Qt.Key.Key_Escape), self, self._escape),
            QShortcut(QKeySequence(Qt.Key.Key_Space), self, lambda: self.playable and self.player.set_paused(not self.paused)),
            QShortcut(QKeySequence(Qt.Key.Key_Right), self, lambda: self._nudge(10)),
            QShortcut(QKeySequence(Qt.Key.Key_Left), self, lambda: self._nudge(-10)),
            QShortcut(QKeySequence(Qt.Key.Key_Up), self, lambda: self._step_volume(5)),
            QShortcut(QKeySequence(Qt.Key.Key_Down), self, lambda: self._step_volume(-5)),
            QShortcut(QKeySequence(Qt.Key.Key_M), self, self._toggle_mute),
            QShortcut(NEXT_KEY, self, lambda: self._play_sibling("next")),
            QShortcut(PREVIOUS_KEY, self, lambda: self._play_sibling("previous")),
        ]
        self._enable_player_shortcuts(False)

    def _enable_player_shortcuts(self, enabled: bool):
        for shortcut in self.player_shortcuts:
            shortcut.setEnabled(enabled)

    def _wait_for_server(self, deadline: float | None = None):
        if deadline is None:
            deadline = time.monotonic() + 30
        if self.server.ready:
            self.view.load(QUrl(self.server.base + "/"))
        elif time.monotonic() >= deadline or not self.server.thread.is_alive():
            QMessageBox.critical(self, APP_NAME, f"片库服务启动失败，详情见 {DATA / 'app.log'}。")
        else:
            QTimer.singleShot(50, self, lambda: self._wait_for_server(deadline))

    # ---------- 来自片库页的动作 ----------

    def _handle_action(self, action: str, params: dict):
        try:
            if action == "play":
                self.play_episode(int(params["episode"]))
            elif action in {"play-online", "download-online"}:
                details = self.server.playback_title(params["ref"])
                if details is None:
                    raise ApiError("剧集列表已过期，请刷新详情后重新选集。")
                line = next((line for line in details.lines if line.id == params["line"]), None)
                index = int(params["index"])
                if line is None or not 0 <= index < len(line.episodes):
                    raise ApiError("这条线路上没有找到所选剧集。")
                if action == "play-online":
                    self.play_online_episode(line, index, details=details, choose_fastest=not params.get("manual"))
                else:
                    self._resolve_download(line.episodes[index])
            elif action == "downloads":
                self._show_downloads()
            elif action == "add-source":
                self._add_source(params.get("kind", "folder"))
        except (KeyError, TypeError, ValueError):
            log.warning("bad action: %s", action)
        except ApiError as exc:
            QMessageBox.warning(self, APP_NAME, str(exc))

    def _handle_window_action(self, action: str):
        if action == "window-drag":
            if sys.platform == "darwin":
                mac_window.start_window_drag(self)
            elif handle := self.windowHandle():
                handle.startSystemMove()
        elif action == "window-zoom":
            if sys.platform == "darwin":
                mac_window.perform_window_zoom(self)
            elif self.isMaximized():
                self.showNormal()
            else:
                self.showMaximized()

    def _layout_floating_hud(self):
        if not getattr(self, "_floating_hud", False) or not hasattr(self, "player_page"):
            return
        w = self.player_page.width()
        h = self.player_page.height()
        if w <= 0 or h <= 0:
            return
        is_fs = self.isFullScreen()
        mx = 20 if is_fs else 16
        top_y = 14 if is_fs else 6
        bot_m = 16
        top_h = max(46, self.player_top_row.sizeHint().height())
        bot_h = max(72, self.controls.sizeHint().height())
        self.player_top_row.setGeometry(mx, top_y, max(200, w - mx * 2), top_h)
        self.controls.setGeometry(mx, max(top_y + top_h + 8, h - bot_h - bot_m), max(200, w - mx * 2), bot_h)
        self.player_top_row.raise_()
        self.controls.raise_()

    def _apply_player_margins(self):
        if getattr(self, "_floating_hud", False):
            self.main_layout.setContentsMargins(0, 0, 0, 0)
            self.main_layout.setSpacing(0)
            self._layout_floating_hud()
            return
        if not self.hud_visible:
            self.main_layout.setContentsMargins(0, 0, 0, 0)
            self.main_layout.setSpacing(0)
            return
        if sys.platform == "darwin" and not self.isFullScreen():
            self.main_layout.setContentsMargins(16, 6, 16, 16)
        else:
            self.main_layout.setContentsMargins(20, 14, 20, 16)
        self.main_layout.setSpacing(12)

    def _sync_mac_chrome(self):
        if sys.platform != "darwin":
            return
        is_fs = self.isFullScreen()
        mac_window.set_fullscreen_chrome(self, is_fs)
        if not is_fs:
            mac_window.set_traffic_lights_visible(self, self.hud_visible or self.stack.currentIndex() != 1)
        if hasattr(self, "traffic_light_spacer"):
            self.traffic_light_spacer.setVisible(not is_fs)
        self._apply_player_margins()
        if hasattr(self, "page") and self.page is not None:
            self.page.runJavaScript(
                f'document.documentElement.classList.add("mac-immersive");'
                f'document.documentElement.classList.toggle("mac-fullscreen", {json.dumps(is_fs)});'
            )

    def _on_page_loaded(self, ok: bool):
        if ok:
            self._sync_mac_chrome()

    def showEvent(self, event):
        super().showEvent(event)
        if sys.platform == "darwin" and not self._mac_chrome_applied:
            self._mac_chrome_applied = mac_window.apply_immersive_titlebar(self)
            self._sync_mac_chrome()

    def _show_downloads(self, address="", title=""):
        """打开下载面板，并在有具体剧集时预填地址。"""
        if self.downloads is None:
            self.downloads = DownloadsDialog(self)
            self.downloads.finished.connect(self._dismiss_downloads)
        self.downloads.present(address, title)
        if sys.platform == "darwin":
            mac_window.apply_dark_titlebar(self.downloads)

    def _resolve_download(self, item: MediaItem):
        """使用独立的网页解析任务获取所选剧集的媒体链接。"""
        self._show_downloads()
        self.downloads.set_resolving(True)
        if self.download_resolver is None:
            self.download_resolver = OnlinePlayback(self)
            self.download_resolver.ready.connect(lambda media, address: self._show_downloads(address, media.label))
            self.download_resolver.failed.connect(self._download_resolve_failed)
        self.download_resolver.open(item)

    def _download_resolve_failed(self, message, _):
        """解析失败后可重新粘贴地址或选择其他剧集。"""
        self.downloads.set_resolving(False)
        self.downloads.set_message(message)

    def _dismiss_downloads(self):
        """关面板时取消尚未确认的剧集解析，保留实际下载任务。"""
        if self.download_resolver is not None and self.download_resolver.item is not None:
            self.download_resolver.reset()
            self.downloads.set_resolving(False)
            self.downloads.set_message("")

    def _download_current(self):
        """将当前剧集已经解析出的地址交给下载面板。"""
        target = self.online_source_url or self.url
        if link_kind(target):
            self._dismiss_downloads()
            self._show_downloads(target, self.player_title.text())

    def _play(self, url, *args, **kwargs):
        self.download_button.setEnabled(bool(link_kind(self.online_source_url or url)))
        super()._play(url, *args, **kwargs)

    def _add_source(self, kind: str):
        if kind == "playlist":
            path, _ = QFileDialog.getOpenFileName(self, "选择 M3U 片库", "", "M3U 片库 (*.m3u *.m3u8)")
        else:
            path = QFileDialog.getExistingDirectory(self, "选择视频文件夹")
        if not path:
            return
        try:
            self.server.api("POST", "/api/sources", {"path": path})
            message, error = "已添加，正在后台扫描。", False
        except ApiError as exc:
            message, error = str(exc), True
        self.page.runJavaScript(
            f"window.desktopSourceMessage && desktopSourceMessage({json.dumps(message)}, {json.dumps(error)})")

    # ---------- 播放 ----------

    def play_local_file(self, filename: str):
        """Play a video passed on the command line without starting the library."""
        path = Path(filename)
        if path.suffix.lower() not in VIDEO_SUFFIXES:
            QMessageBox.warning(self, APP_NAME, "不支持这个视频文件格式。")
            return
        try:
            path = path.resolve(strict=True)
            if not path.is_file():
                raise OSError("Not a file")
        except (OSError, ValueError, RuntimeError):
            QMessageBox.warning(self, APP_NAME, "找不到这个视频文件，或当前无法读取。")
            return

        self.next_timer.stop()
        self.line_speed.cancel()
        self._cancel_online_probes()
        self.buffer_switch_timer.stop()
        self._save_position()
        self.episode = None
        self.online_details = None
        self.online_line = None
        self.online_source_url = ""
        self.ad_filter_generation += 1
        self.ad_filter_summary = ""
        self.current_variants = ()
        self.current_variant_url = ""
        self.current_quality_summary = ""
        self._sync_quality_button()
        self._reset_marquee_state()
        self._show_player(path.stem, False, False)
        self._play(str(path), path.stem)

    def play_episode(self, episode_id: int):
        info = self.server.api("GET", f"/api/episodes/{episode_id}")
        self.next_timer.stop()
        self._cancel_online_probes()
        self.line_speed.cancel()
        self.buffer_switch_timer.stop()
        self._save_position()  # 先给上一集记账，再切换 self.episode
        self.episode = info
        self.online_details = None
        self.online_line = None
        self.online_source_url = ""
        self.ad_filter_generation += 1
        self.ad_filter_summary = ""
        self.current_variants = ()
        self.current_variant_url = ""
        self.current_quality_summary = ""
        self._sync_quality_button()
        self._reset_marquee_state()
        label = f"{info['name']} · {info['label']}" if info["label"] else info["name"]
        self._show_player(label, info["previous"] is not None, info["next"] is not None)
        self._play(info["address"], label, info["address"])
        self.setWindowTitle(f"{label} · {APP_NAME}")

    def play_online_episode(self, line: OnlineLine, index: int, *, details: OnlineDetails | None = None,
                            same_episode: bool = False, probe_backups: bool = False,
                            message: str = "", choose_fastest: bool = False):
        self.next_timer.stop()
        self.line_speed.cancel()
        self._cancel_online_probes()
        self.buffer_switch_timer.stop()
        if self.online_player is not None and self.online_player.item is not None:
            self.online_player.reset()
        if same_episode:
            self._remember_online_position()
        else:
            self.online_start_at = None
            self.online_paused = False
            self.online_tried_lines.clear()
            self.online_auto_switches = 0
        self._save_position()
        self.episode = None
        if details is not None:
            self.online_details = details
        self.online_line = line
        self.online_index = index
        self.online_source_url = ""
        self.ad_filter_generation += 1
        self.ad_filter_summary = ""
        self.current_variants = ()
        self.current_variant_url = ""
        self.current_quality_summary = ""
        self._sync_quality_button()
        self._reset_marquee_state()
        self.player.stop()
        self._reset_timeline()
        self.loading = True
        item = line.episodes[index]
        self._show_player(item.label, index > 0, index + 1 < len(line.episodes))
        self.placeholder.setText("正在加载在线剧集…")
        self.screen.setCurrentWidget(self.placeholder)
        if MAC_AUTO_LINE and self.auto_line_button.isChecked() and (not same_episode or probe_backups):
            alternatives = [choice for choice in self._backup_episodes() if choice[0].id not in self.online_tried_lines]
            if alternatives:
                candidates = self._select_probe_candidates((line, index), alternatives)
                self._probe_online_lines(candidates, preferred_line_id=line.id)
                return
        choices = self._backup_episodes() if choose_fastest and self.fastest_line_button.isChecked() else []
        if choices:
            self.status.setText("正在比较本集线路，优先使用最快响应的片源…")
            self.line_speed.start([(line, index), *choices])
            return
        self.online_tried_lines.add(line.id)
        self.open_library_item(item)
        if message and self.loading and self.online_line is line and self.online_index == index:
            self.status.setText(message)

    def _open_requested_line(self):
        if self.online_line is not None:
            self.online_tried_lines.add(self.online_line.id)
            self.open_library_item(self.online_line.episodes[self.online_index])

    def _fastest_line_ready(self, line: OnlineLine, index: int, address: str):
        self.online_line = line
        self.online_index = index
        self.online_tried_lines.add(line.id)
        item = line.episodes[index]
        self._show_player(item.label, index > 0, index + 1 < len(line.episodes))
        self._online_ready(item, address)
        self.status.setText(f"已选测速最快的线路 · {line.name}")

    def _select_probe_candidates(
        self,
        primary: tuple[OnlineLine, int],
        alternatives: list[tuple[OnlineLine, int]],
    ) -> list[tuple[OnlineLine, int]]:
        """按历史健康度与画质标签预排候选线路，优先并发探测清晰度高且稳定的源。"""
        def sort_key(pair: tuple[int, tuple[OnlineLine, int]]):
            order, (ln, _idx) = pair
            ok_balance, best_tier = self.line_health.get(ln.name, (0, 0))
            failed_before = 1 if ok_balance < 0 else 0
            hint = stream_prober.line_name_quality_hint(ln.name)
            return (failed_before, -best_tier, -ok_balance, -hint, order)

        ranked_alts = [choice for _, choice in sorted(enumerate(alternatives), key=sort_key)]
        return [primary, *ranked_alts[: max(0, AUTO_PROBE_LIMIT - 1)]]

    def _probe_online_lines(self, choices: list[tuple[OnlineLine, int]], *, preferred_line_id: str = ""):
        """多路并发解析并实测清晰度与首片速度，优先选择清晰度最高且加载最快的源。"""
        self.probe_generation += 1
        self.probe_results.clear()
        self.probe_inflight_streams = 0
        self.probe_preferred_line_id = preferred_line_id
        self.probe_collect_timer.stop()
        self.status.setText(f"正在多路侦测清晰度与网速（{len(choices)} 路）…")
        self.online_probe_started = time.monotonic()
        self.online_probe_failure = None
        for line, index in choices:
            resolver = OnlinePlayback(self)
            self.online_probes[resolver] = (line, index)
            resolver.ready.connect(lambda item, address, probe=resolver: self._probe_ready(probe, item, address))
            resolver.failed.connect(lambda error, can_switch, probe=resolver: self._probe_failed(probe, error, can_switch))
        for resolver, (line, index) in list(self.online_probes.items()):
            if resolver in self.online_probes:
                resolver.open(line.episodes[index])

    def _cancel_online_probes(self):
        """换集、手动换线或退出时取消未完成探测并释放探测缓存。"""
        self.probe_generation += 1
        self.probe_collect_timer.stop()
        self.probe_results.clear()
        self.probe_inflight_streams = 0
        probes, self.online_probes = self.online_probes, {}
        for resolver in probes:
            resolver.close()
            resolver.deleteLater()
        if probes:
            clear_probe_cache()

    def _record_line_health(self, line_name: str, *, ok: bool, quality_tier: int = 0):
        ok_balance, best_tier = self.line_health.get(line_name, (0, 0))
        next_balance = min(3, ok_balance + 1) if ok else max(-3, ok_balance - 1)
        self.line_health[line_name] = (next_balance, max(best_tier, quality_tier))
        if len(self.line_health) > 32:
            self.line_health.pop(next(iter(self.line_health)))

    def _probe_ready(self, resolver: OnlinePlayback, item: MediaItem, address: str):
        choice = self.online_probes.pop(resolver, None)
        if choice is None:
            return
        # 页面拿到真实播放地址后立即释放该路 Chromium 探测页，降低峰值内存
        resolver.close()
        resolver.deleteLater()
        line, index = choice
        generation = self.probe_generation
        self.probe_inflight_streams += 1

        def worker():
            result = stream_prober.probe_stream(address)
            self.stream_probed.emit(generation, line, index, result)

        threading.Thread(target=worker, name="stream-probe", daemon=True).start()

    def _on_stream_probed(self, generation: int, line: OnlineLine, index: int, result: stream_prober.StreamProbeResult):
        if generation != self.probe_generation:
            return
        self.probe_inflight_streams = max(0, self.probe_inflight_streams - 1)
        self.line_probe_history[line.id] = result.without_payload()
        self._record_line_health(line.name, ok=result.playable, quality_tier=result.quality_tier)

        if result.playable:
            # 仅在当前最优或尚未确定胜出者时保留清单正文，避免多路清单同时驻留内存
            new_score = stream_prober.score_probe(result, is_preferred=(line.id == self.probe_preferred_line_id))
            best_existing = max(
                (stream_prober.score_probe(r, is_preferred=(ln.id == self.probe_preferred_line_id))
                 for ln, _, r in self.probe_results.values()),
                default=None,
            )
            if best_existing is not None and new_score > best_existing:
                for k, (ln_old, idx_old, r_old) in list(self.probe_results.items()):
                    self.probe_results[k] = (ln_old, idx_old, r_old.without_payload())
                self.probe_results[line.id] = (line, index, result)
            elif best_existing is None:
                self.probe_results[line.id] = (line, index, result)
            else:
                self.probe_results[line.id] = (line, index, result.without_payload())

            summary = stream_prober.format_probe_summary(result)
            if summary:
                self.status.setText(f"已测得 {line.name}（{summary}），正在择优…")

            pending_lines = [ln for ln, _ in self.online_probes.values()]
            has_pending_4k = any(stream_prober.line_name_quality_hint(ln.name) >= 4 for ln in pending_lines)
            all_done = not self.online_probes and self.probe_inflight_streams == 0
            if all_done or stream_prober.is_fast_top_quality(result, has_pending_4k_hint=has_pending_4k):
                self._commit_best_probe()
            elif has_pending_4k and result.quality_tier >= 2 and result.ttfb_ms <= 900.0:
                if not self.probe_collect_timer.isActive() or self.probe_collect_timer.remainingTime() > PROBE_FAST_GRACE_MS:
                    self.probe_collect_timer.start(PROBE_FAST_GRACE_MS)
            elif not self.probe_collect_timer.isActive():
                self.probe_collect_timer.start(PROBE_COLLECT_MS)
            return

        self.online_tried_lines.add(line.id)
        if self.online_probe_failure is None:
            self.online_probe_failure = (result.error or "该线路流媒体不可用。", True)
        if not self.online_probes and self.probe_inflight_streams == 0:
            if self.probe_results:
                self._commit_best_probe()
            else:
                self._online_failed(*self.online_probe_failure)

    def _commit_best_probe(self):
        if not self.probe_results:
            return
        candidates = list(self.probe_results.values())
        line, index, winner = max(
            candidates,
            key=lambda entry: stream_prober.score_probe(
                entry[2], is_preferred=(entry[0].id == self.probe_preferred_line_id),
            ),
        )
        elapsed = time.monotonic() - self.online_probe_started
        self._cancel_online_probes()
        self.online_line, self.online_index = line, index
        self.online_tried_lines.add(line.id)
        item = line.episodes[index]
        self.current_variants = winner.variants
        self.current_variant_url = winner.play_url
        self.current_quality_summary = stream_prober.format_probe_summary(winner)
        log.info(
            "多路优选 %s（%s），总耗时 %.2f 秒",
            line.name, self.current_quality_summary or "默认画质", elapsed,
        )
        self._show_player(item.label, index > 0, index + 1 < len(line.episodes))
        self._sync_quality_button()
        self._online_ready(item, winner.source_url, prefetched=winner)

    def _probe_failed(self, resolver: OnlinePlayback, message: str, can_switch: bool):
        choice = self.online_probes.pop(resolver, None)
        if choice is None:
            return
        resolver.close()
        resolver.deleteLater()
        self.online_tried_lines.add(choice[0].id)
        self._record_line_health(choice[0].name, ok=False)
        if self.online_probe_failure is None or can_switch and not self.online_probe_failure[1]:
            self.online_probe_failure = (message, can_switch)
        if not self.online_probes and self.probe_inflight_streams == 0:
            if self.probe_results:
                self._commit_best_probe()
            else:
                self._online_failed(*self.online_probe_failure)

    def _online_ready(
        self,
        item: MediaItem,
        address: str,
        *,
        prefetched: stream_prober.StreamProbeResult | None = None,
        forced_variant_url: str = "",
    ):
        if not self.online_line or self.online_line.episodes[self.online_index] != item:
            return
        safe_address = stream_prober.sanitize_url(address)
        self.online_source_url = safe_address
        self.ad_filter_generation += 1
        self.ad_filter_summary = ""
        target_url = stream_prober.sanitize_url(forced_variant_url) if forced_variant_url else safe_address
        parsed = urlsplit(target_url)
        is_remote_hls = (
            parsed.scheme in {"http", "https"}
            and parsed.hostname not in {None, "127.0.0.1", "localhost", "::1"}
            and ".m3u8" in parsed.path.lower()
        )
        if prefetched is not None and not forced_variant_url:
            play_url = prefetched.play_url
            if self.skip_ads_enabled and prefetched.media_text and not prefetched.has_separate_audio:
                filtered = hls_adfilter.filter_prefetched_m3u8(prefetched.media_text, prefetched.media_url)
                if filtered is not None and filtered.removed_blocks > 0:
                    play_url = self.server.register_clean_playlist(filtered.playlist)
                    secs = max(1, round(filtered.removed_seconds))
                    self.ad_filter_summary = f"已过滤 {filtered.removed_blocks} 段插播广告（约 {secs} 秒）"
                    log.info("HLS 去广告 %s: %s", item.label, self.ad_filter_summary)
            self._start_online_media(item, play_url)
            return

        if is_remote_hls:
            generation = self.ad_filter_generation
            skip_ads = self.skip_ads_enabled
            self.status.setText("正在解析清晰度并过滤插播广告…" if skip_ads else "正在解析清晰度与播放地址…")

            def worker():
                probe = stream_prober.probe_stream(target_url)
                filtered = None
                if skip_ads and probe.playable and probe.media_text and not probe.has_separate_audio:
                    filtered = hls_adfilter.filter_prefetched_m3u8(probe.media_text, probe.media_url)
                elif skip_ads and not probe.playable:
                    filtered = hls_adfilter.prepare_clean_playlist(target_url, timeout=4.0)
                self.ad_filter_finished.emit(generation, item, target_url, filtered, probe.without_payload())

            threading.Thread(target=worker, name="hls-prepare", daemon=True).start()
            return
        self._start_online_media(item, target_url)

    def _on_ad_filter_finished(self, generation: int, item: MediaItem, address: str, result, probe):
        if generation != self.ad_filter_generation:
            return
        if not self.online_line or self.online_line.episodes[self.online_index] != item:
            return
        play_url = address
        if isinstance(probe, stream_prober.StreamProbeResult) and probe.playable:
            self.line_probe_history[self.online_line.id] = probe
            self._record_line_health(self.online_line.name, ok=True, quality_tier=probe.quality_tier)
            if not self.current_variants and probe.variants:
                self.current_variants = probe.variants
            self.current_variant_url = probe.play_url
            self.current_quality_summary = stream_prober.format_probe_summary(probe)
            play_url = probe.play_url
            q_badge = f" · {probe.quality_label}" if probe.quality_label else ""
            self.line_button.setText(f"线路 · {self.online_line.name}{q_badge} ▾")
            self.line_button.setToolTip(f"当前线路 {self.online_line.name}（{self.current_quality_summary}）" if self.current_quality_summary else f"当前线路 {self.online_line.name}")
            self._sync_quality_button()
        if result is not None and result.removed_blocks > 0:
            play_url = self.server.register_clean_playlist(result.playlist)
            secs = max(1, round(result.removed_seconds))
            self.ad_filter_summary = f"已过滤 {result.removed_blocks} 段插播广告（约 {secs} 秒）"
            log.info("HLS 去广告 %s: %s", item.label, self.ad_filter_summary)
        self._start_online_media(item, play_url)

    def _start_online_media(self, item: MediaItem, play_url: str):
        self._play(play_url, item.label, item.progress_key or item.address, item.previous_addresses,
                   start_at=self.online_start_at)
        self.setWindowTitle(f"{item.label} · {APP_NAME}")

    def _online_failed(self, message: str, can_switch: bool = False):
        if self.online_line:
            self._failed(message, can_switch)

    def _reset_timeline(self):
        super()._reset_timeline()
        if hasattr(self, "audio_button"):
            self.tracks = []
            self.audio_id = None
            self.sub_id = None
            self._sync_track_buttons()

    def _playback_status(self):
        base = super()._playback_status()
        if base != "正在播放":
            return base
        notes = [p for p in (self.current_quality_summary, self.ad_filter_summary, self.marquee_summary) if p]
        return f"{base} · {' · '.join(notes)}" if notes else base

    def _loaded(self):
        super()._loaded()
        self.player.set_volume(self.volume)
        self.player.set_mute(self.muted)
        self.player.set_speed(self.playback_speed)
        if self.online_line and self.online_paused:
            self.player.set_paused(True)
        self.marquee_detection = None
        self.marquee_sample_step = 0
        self.marquee_seek_checks = 0
        self._layout_floating_hud()
        self._apply_marquee_shield(update_status=False)
        self._schedule_marquee_detection(reset=True)
        notes = [p for p in (self.current_quality_summary, self.ad_filter_summary, self.marquee_summary) if p]
        if notes:
            self.status.setText(f"{self.status.text()} · {' · '.join(notes)}")
        self._update_buffer_switch_timer()
        self._schedule_chrome_hide()

    def _property_changed(self, name, value):
        was_locating = self.seek_target is not None
        if name == "osd-dimensions" and isinstance(value, dict):
            self.osd_dims = value
            action_kind, _top, _bot = marquee_shield.compute_shield_action(
                self.marquee_mode, self.marquee_detection
            )
            if action_kind == "mask":
                self._apply_marquee_shield()
            return
        if name == "volume" and isinstance(value, (int, float)):
            self.volume = max(0, min(100, round(value)))
            self._sync_volume_ui()
            return
        if name == "mute" and value is not None:
            self.muted = bool(value)
            self._sync_volume_ui()
            return
        if name == "speed" and isinstance(value, (int, float)) and value > 0:
            self.playback_speed = float(value)
            self._sync_speed_ui()
            return
        if name == "track-list" and isinstance(value, list):
            self.tracks = [item for item in value if isinstance(item, dict)]
            self._sync_track_buttons()
            return
        if name == "aid":
            self.audio_id = value
            self._sync_track_buttons()
            return
        if name == "sid":
            self.sub_id = value
            self._sync_track_buttons()
            return
        super()._property_changed(name, value)
        if was_locating and self.seek_target is None:
            if (sys.platform == "darwin" and self.playable
                    and self.marquee_mode in {"auto", "auto_crop"}
                    and not (self.marquee_detection and self.marquee_detection.detected)
                    and self.marquee_seek_checks < 3):
                self.marquee_seek_checks += 1
                self.marquee_detect_timer.start(750)
        if name in {"paused-for-cache", "pause", "seeking"} or (was_locating and self.seek_target is None):
            self._update_buffer_switch_timer()
        if name == "pause":
            self._schedule_chrome_hide()

    def _sync_volume_ui(self):
        self.mute_button.setText("静音" if self.muted or self.volume == 0 else f"音量 {self.volume}%")
        self.mute_button.setProperty("active", bool(self.muted))
        self.mute_button.style().unpolish(self.mute_button)
        self.mute_button.style().polish(self.mute_button)
        self.volume_slider.blockSignals(True)
        self.volume_slider.setValue(0 if self.muted else self.volume)
        self.volume_slider.blockSignals(False)
        self.volume_slider.setToolTip("已静音 (M)" if self.muted else f"音量 {self.volume}% (↑/↓)")

    def _on_volume_slider(self, value: int):
        self.volume = max(0, min(100, value))
        self.muted = self.volume == 0
        self.settings.setValue("player/volume", self.volume)
        self.settings.setValue("player/muted", self.muted)
        self.player.set_volume(self.volume)
        self.player.set_mute(self.muted)
        self._sync_volume_ui()

    def _step_volume(self, delta: int):
        if self.muted and delta > 0:
            self.muted = False
        target = max(0, min(100, self.volume + delta))
        self.volume = target
        self.muted = target == 0
        self.settings.setValue("player/volume", self.volume)
        self.settings.setValue("player/muted", self.muted)
        self.player.set_volume(self.volume)
        self.player.set_mute(self.muted)
        self._sync_volume_ui()
        self._reveal_fullscreen_chrome()

    def _toggle_mute(self):
        self.muted = not self.muted
        if not self.muted and self.volume == 0:
            self.volume = 50
            self.settings.setValue("player/volume", self.volume)
            self.player.set_volume(self.volume)
        self.settings.setValue("player/muted", self.muted)
        self.player.set_mute(self.muted)
        self._sync_volume_ui()
        self._reveal_fullscreen_chrome()

    def _sync_speed_ui(self):
        label = f"{self.playback_speed:.2f}".rstrip("0").rstrip(".") + "x ▾"
        self.speed_button.setText(label)
        self.speed_button.setProperty("active", abs(self.playback_speed - 1.0) > 0.01)
        self.speed_button.style().unpolish(self.speed_button)
        self.speed_button.style().polish(self.speed_button)

    def _fill_speed_menu(self):
        self.speed_menu.clear()
        for rate in SPEED_OPTIONS:
            label = f"{rate:.2f}".rstrip("0").rstrip(".") + "x"
            action = self.speed_menu.addAction(f"✓ {label}" if abs(self.playback_speed - rate) < 0.01 else f"    {label}")
            action.setData(rate)
            action.triggered.connect(lambda checked=False, value=rate: self._set_speed(value))

    def _set_speed(self, rate: float):
        self.playback_speed = rate
        self.player.set_speed(rate)
        self.settings.setValue("player/speed", rate)
        self._sync_speed_ui()

    @staticmethod
    def _track_label(track: dict, fallback_prefix: str) -> str:
        parts = []
        if title := str(track.get("title") or "").strip():
            parts.append(title)
        if lang := str(track.get("lang") or "").strip():
            if lang not in parts:
                parts.append(lang.upper() if len(lang) <= 3 else lang)
        if not parts:
            parts.append(f"{fallback_prefix} {track.get('id', '')}".strip())
        return " · ".join(parts)

    def _tracks_of(self, kind: str) -> list[dict]:
        return [t for t in self.tracks if t.get("type") == kind and t.get("id") is not None]

    def _sync_track_buttons(self):
        audio = self._tracks_of("audio")
        subs = self._tracks_of("sub")
        self.audio_button.setEnabled(len(audio) > 1)
        self.audio_button.setToolTip(f"切换音轨（共 {len(audio)} 条）" if len(audio) > 1 else "当前视频仅一条音轨")
        self.sub_button.setEnabled(bool(subs))
        sub_on = bool(subs) and self.sub_id not in (None, False, "no", 0)
        self.sub_button.setProperty("active", sub_on)
        self.sub_button.style().unpolish(self.sub_button)
        self.sub_button.style().polish(self.sub_button)
        self.sub_button.setToolTip(f"切换字幕（共 {len(subs)} 条）" if subs else "当前视频无内封字幕")

    def _fill_audio_menu(self):
        self.audio_menu.clear()
        tracks = self._tracks_of("audio")
        if not tracks:
            self.audio_menu.addAction("无可选音轨").setEnabled(False)
            return
        for track in tracks:
            tid = track["id"]
            selected = track.get("selected") or tid == self.audio_id
            label = self._track_label(track, "音轨")
            action = self.audio_menu.addAction(f"✓ {label}" if selected else f"    {label}")
            action.triggered.connect(lambda checked=False, track_id=tid: self.player.set_audio_track(track_id))

    def _fill_sub_menu(self):
        self.sub_menu.clear()
        tracks = self._tracks_of("sub")
        if not tracks:
            self.sub_menu.addAction("无可选字幕").setEnabled(False)
            return
        off = self.sub_id in (None, False, "no", 0)
        close_action = self.sub_menu.addAction("✓ 关闭字幕" if off else "    关闭字幕")
        close_action.triggered.connect(lambda: self.player.set_subtitle_track("no"))
        self.sub_menu.addSeparator()
        for track in tracks:
            tid = track["id"]
            selected = (not off) and (track.get("selected") or tid == self.sub_id)
            label = self._track_label(track, "字幕")
            action = self.sub_menu.addAction(f"✓ {label}" if selected else f"    {label}")
            action.triggered.connect(lambda checked=False, track_id=tid: self.player.set_subtitle_track(track_id))

    def _any_player_menu_open(self) -> bool:
        return any(
            menu.isVisible()
            for menu in (
                self.line_menu, self.skip_ads_menu, self.quality_menu,
                self.speed_menu, self.audio_menu, self.sub_menu,
            )
        )

    def _pointer_over_chrome(self) -> bool:
        if not self.hud_visible:
            return False
        global_pos = QCursor.pos()
        for panel in (self.player_top_row, self.controls):
            if panel.isVisible() and panel.rect().contains(panel.mapFromGlobal(global_pos)):
                return True
        return False

    def _can_auto_hide_chrome(self) -> bool:
        return (
            self.stack.currentIndex() == 1
            and self.playable
            and not self.paused
            and not self.progress.isSliderDown()
            and not self._any_player_menu_open()
            and not self._pointer_over_chrome()
        )

    def _set_chrome_visible(self, visible: bool):
        if self.hud_visible == visible:
            return
        self.hud_visible = visible
        if visible:
            self._layout_floating_hud()
        self.player_top_row.setVisible(visible)
        self.controls.setVisible(visible)
        self._apply_player_margins()
        if sys.platform == "darwin" and not self.isFullScreen():
            mac_window.set_traffic_lights_visible(self, visible or self.stack.currentIndex() != 1)
        if visible:
            self.surface.unsetCursor()
        else:
            self._chrome_hidden_at = time.monotonic()
            self._last_pointer_pos = QCursor.pos()
            self.surface.setCursor(Qt.CursorShape.BlankCursor)

    def _schedule_chrome_hide(self):
        active_playback = (
            self.stack.currentIndex() == 1
            and self.playable
            and not self.paused
            and not self.progress.isSliderDown()
            and not self._any_player_menu_open()
        )
        if active_playback:
            self.hud_timer.start()
        else:
            self.hud_timer.stop()
            self._set_chrome_visible(True)

    def _hide_fullscreen_chrome(self):
        if self._can_auto_hide_chrome():
            self._set_chrome_visible(False)

    def _reveal_fullscreen_chrome(self):
        if self.stack.currentIndex() == 1:
            self._set_chrome_visible(True)
            self._schedule_chrome_hide()

    def eventFilter(self, watched, event):
        etype = event.type()
        if watched is getattr(self, "player_page", None) and etype == QEvent.Type.Resize:
            self._layout_floating_hud()
        if self.stack.currentIndex() == 1:
            if etype == QEvent.Type.MouseButtonDblClick and watched in (self.surface, self.placeholder):
                self._toggle_fullscreen()
                return True
            if sys.platform == "darwin" and not self.isFullScreen() and watched in (self.player_bar, self.player_title):
                if etype == QEvent.Type.MouseButtonDblClick and event.button() == Qt.MouseButton.LeftButton:
                    mac_window.perform_window_zoom(self)
                    return True
                if etype == QEvent.Type.MouseButtonPress and event.button() == Qt.MouseButton.LeftButton:
                    mac_window.start_window_drag(self)
                    return True
            if etype == QEvent.Type.Leave and watched in (self, self.player_top_row, self.controls):
                self._schedule_chrome_hide()
            elif isinstance(watched, QWidget) and watched.window() is self:
                if etype in (QEvent.Type.MouseMove, QEvent.Type.HoverMove):
                    pos = QCursor.pos()
                    if self._last_pointer_pos is None or (pos - self._last_pointer_pos).manhattanLength() >= 4:
                        if self.hud_visible or (time.monotonic() - self._chrome_hidden_at) >= 0.20:
                            self._last_pointer_pos = pos
                            self._reveal_fullscreen_chrome()
                elif etype in (QEvent.Type.MouseButtonPress, QEvent.Type.KeyPress):
                    self._last_pointer_pos = QCursor.pos()
                    self._reveal_fullscreen_chrome()
        return super().eventFilter(watched, event)

    def _seek_failed(self, message):
        super()._seek_failed(message)
        self._update_buffer_switch_timer()

    def _should_switch_after_buffering(self) -> bool:
        return (
            MAC_AUTO_LINE and self.online_line is not None
            and self.auto_line_button.isChecked() and self.online_auto_switches < AUTO_LINE_LIMIT
            and self.playable and self.buffering and not self.paused and not self.seeking
            and self.seek_target is None and not self.progress.isSliderDown()
        )

    def _update_buffer_switch_timer(self):
        if self._should_switch_after_buffering() and any(
            line.id not in self.online_tried_lines for line, _ in self._backup_episodes()
        ):
            if not self.buffer_switch_timer.isActive():
                self.buffer_switch_timer.start()
        else:
            self.buffer_switch_timer.stop()

    def _buffer_switch_due(self):
        if self._should_switch_after_buffering() and any(
            line.id not in self.online_tried_lines for line, _ in self._backup_episodes()
        ):
            log.info("线路 %s 连续缓冲，正在尝试备用线路", self.online_line.name)
            self._failed("视频持续缓冲。", can_switch=True)

    def _remember_online_position(self):
        if self.checkpoint is not None:
            self.online_start_at = self.checkpoint
        if self.playable:
            self.online_paused = self.paused

    def _backup_episodes(self) -> list[tuple[OnlineLine, int]]:
        if not self.online_details or not self.online_line:
            return []
        current = self.online_line.episodes[self.online_index]
        label = normalized(current.episode)

        def matches(item: MediaItem) -> bool:
            if current.progress_key:
                return item.progress_key == current.progress_key
            return bool(label) and not item.progress_key and normalized(item.episode) == label

        single_episode = len(self.online_line.episodes) == 1
        exact_unique = sum(matches(item) for item in self.online_line.episodes) == 1
        if not (single_episode or exact_unique):
            return []
        choices = []
        for line in self.online_details.lines:
            if line.id == self.online_line.id:
                continue
            if exact_unique:
                indices = [index for index, item in enumerate(line.episodes) if matches(item)]
                if len(indices) == 1:
                    choices.append((line, indices[0]))
                    continue
            if single_episode and len(line.episodes) == 1:
                choices.append((line, 0))
        return choices

    def _failed(self, message: str, can_switch: bool = False):
        self.buffer_switch_timer.stop()
        if self.online_line:
            self._remember_online_position()
            choices = self._backup_episodes()
            if can_switch and self.auto_line_button.isChecked() and self.online_auto_switches < AUTO_LINE_LIMIT:
                untried = [choice for choice in choices if choice[0].id not in self.online_tried_lines]
                if untried:
                    ranked = self._select_probe_candidates(untried[0], untried[1:])
                    line, index = ranked[0]
                    self.online_auto_switches += 1
                    self.play_online_episode(line, index, same_episode=True,
                                             probe_backups=True,
                                             message=f"{self.online_line.name}播放失败，正在尝试 {line.name}…")
                    return
            if can_switch and choices:
                message += " 可在播放栏手动换线。"
        super()._failed(message, can_switch)

    @staticmethod
    def _auto_line_text(enabled: bool) -> str:
        label = "自动选线" if MAC_AUTO_LINE else "自动换线"
        return f"{label} · {'开' if enabled else '关'}"

    def _set_auto_line(self, enabled: bool):
        self.settings.setValue("online/auto_line", enabled)
        self.auto_line_button.setText(self._auto_line_text(enabled))
        if not enabled and self.online_probes:
            self.play_online_episode(self.online_line, self.online_index, same_episode=True)
        self._update_buffer_switch_timer()

    def _set_fastest_line(self, enabled: bool):
        self.settings.setValue("online/fastest_line", enabled)
        if not enabled and self.line_speed.pending:
            self.line_speed.cancel()
            self._open_requested_line()

    def _sync_skip_ads_button(self):
        if not hasattr(self, "skip_ads_button"):
            return
        action_kind, top_pct, _bottom_pct = marquee_shield.compute_shield_action(
            self.marquee_mode, self.marquee_detection
        )
        hls_on = self.online_line is not None and self.skip_ads_enabled
        mode_label, _kind, _val = marquee_shield.SHIELD_MODE_MAP[self.marquee_mode]
        if action_kind == "mask":
            text = "去广告 · 已遮罩 ▾"
        elif action_kind == "crop":
            text = "去广告 · 已裁黑边 ▾"
        elif hls_on or self.marquee_mode != "off":
            text = "去广告 · 开 ▾"
        else:
            text = "去广告 · 关 ▾"
        active = action_kind != "none" or hls_on or self.marquee_mode != "off"
        self.skip_ads_button.setText(text)
        self.skip_ads_button.setProperty("active", active)
        tip_lines = []
        if self.online_line is not None:
            tip_lines.append(f"插播广告过滤：{'开启' if self.skip_ads_enabled else '关闭'}")
        tip_lines.append(f"顶部跑马灯屏蔽：{mode_label}")
        if action_kind != "none" and top_pct > 0:
            tip_lines.append(f"当前已生效：顶部 {round(top_pct * 100)}%")
        self.skip_ads_button.setToolTip("\n".join(tip_lines))
        self.skip_ads_button.update()

    def _fill_skip_ads_menu(self):
        self.skip_ads_menu.clear()
        if self.online_line is not None:
            prefix = "✓ " if self.skip_ads_enabled else "    "
            act = self.skip_ads_menu.addAction(f"{prefix}过滤插播广告片段")
            act.triggered.connect(lambda: self._set_skip_ads(not self.skip_ads_enabled))
            self.skip_ads_menu.addSeparator()
        header = self.skip_ads_menu.addAction("顶部黑边跑马灯屏蔽（GPU 零开销）")
        header.setEnabled(False)
        for mode_id, label, _kind, _val in marquee_shield.SHIELD_MODES:
            selected = mode_id == self.marquee_mode
            suffix = ""
            if selected and mode_id in {"auto", "auto_crop"} and self.marquee_detection and self.marquee_detection.detected:
                suffix = f"（已检出 {round(self.marquee_detection.top_pct * 100)}%）"
            prefix = "✓ " if selected else "    "
            act = self.skip_ads_menu.addAction(f"{prefix}{label}{suffix}")
            act.triggered.connect(lambda checked=False, value=mode_id: self._set_marquee_mode(value))
        if sys.platform == "darwin" and self.playable and self.marquee_mode in {"auto", "auto_crop"}:
            self.skip_ads_menu.addSeparator()
            self.skip_ads_menu.addAction("立即重新检测当前画面", self._recheck_marquee_now)

    def _set_skip_ads(self, enabled: bool):
        self.skip_ads_enabled = bool(enabled)
        self.settings.setValue("online/skip_ads", self.skip_ads_enabled)
        self._sync_skip_ads_button()
        if (self.stack.currentIndex() == 1 and self.online_line is not None
                and self.online_source_url and 0 <= self.online_index < len(self.online_line.episodes)):
            self._remember_online_position()
            self._online_ready(
                self.online_line.episodes[self.online_index],
                self.online_source_url,
                forced_variant_url=self.current_variant_url if len(self.current_variants) > 1 else "",
            )

    def _set_marquee_mode(self, mode: str):
        self.marquee_mode = marquee_shield.normalize_mode(mode)
        self.settings.setValue("player/marquee_mode", self.marquee_mode)
        self.marquee_detect_timer.stop()
        if self.marquee_mode in {"auto", "auto_crop"}:
            self._apply_marquee_shield()
            if self.playable and not (self.marquee_detection and self.marquee_detection.detected):
                self._recheck_marquee_now()
        else:
            self._apply_marquee_shield()

    def _reset_marquee_state(self):
        self.marquee_detect_timer.stop()
        self.marquee_detection = None
        self.marquee_summary = ""
        self.marquee_sample_step = 0
        self.marquee_seek_checks = 0
        self.player.set_video_crop("")
        self.player.set_osd_overlay(marquee_shield.build_clear_mask_overlay())
        self._sync_skip_ads_button()

    def _apply_marquee_shield(self, *, update_status: bool = True):
        action_kind, top_pct, bottom_pct = marquee_shield.compute_shield_action(
            self.marquee_mode, self.marquee_detection
        )
        if action_kind == "crop":
            self.player.set_osd_overlay(marquee_shield.build_clear_mask_overlay())
            self.player.set_video_crop(marquee_shield.build_video_crop(top_pct, bottom_pct))
            self.marquee_summary = f"已裁去黑边（{round(top_pct * 100)}%）"
        elif action_kind == "mask":
            self.player.set_video_crop("")
            overlay = marquee_shield.build_top_mask_overlay(self.osd_dims, top_pct)
            if overlay is not None:
                self.player.set_osd_overlay(overlay)
            self.marquee_summary = f"已遮盖顶部跑马灯（{round(top_pct * 100)}%）"
        else:
            self.player.set_video_crop("")
            self.player.set_osd_overlay(marquee_shield.build_clear_mask_overlay())
            self.marquee_summary = ""
        self._sync_skip_ads_button()
        if update_status and self.playable and not self.seeking:
            self.status.setText(self._playback_status())

    def _schedule_marquee_detection(self, *, reset: bool = False):
        if sys.platform != "darwin" or not self.playable:
            return
        if self.marquee_mode not in {"auto", "auto_crop"}:
            return
        if self.marquee_detection and self.marquee_detection.detected:
            return
        if reset:
            self.marquee_sample_step = 0
            self.marquee_detect_timer.start(MARQUEE_SAMPLE_DELAYS_MS[0])
            return
        if self.marquee_sample_step < len(MARQUEE_SAMPLE_DELAYS_MS):
            prev_ms = MARQUEE_SAMPLE_DELAYS_MS[self.marquee_sample_step - 1] if self.marquee_sample_step > 0 else 0
            delta = max(600, MARQUEE_SAMPLE_DELAYS_MS[self.marquee_sample_step] - prev_ms)
            self.marquee_detect_timer.start(delta)

    def _recheck_marquee_now(self):
        if sys.platform != "darwin" or not self.playable:
            return
        self.marquee_detect_timer.stop()
        self.marquee_detection = None
        self.marquee_sample_step = 0
        self.marquee_summary = ""
        self.player.set_video_crop("")
        self.player.set_osd_overlay(marquee_shield.build_clear_mask_overlay())
        self._sync_skip_ads_button()
        self.marquee_detect_timer.start(160)

    def _run_marquee_sample(self):
        if (sys.platform != "darwin" or self.stack.currentIndex() != 1 or not self.playable
                or self.marquee_mode not in {"auto", "auto_crop"}
                or not hasattr(self.surface, "grabFramebuffer")
                or self.screen.currentWidget() is not self.surface):
            return
        if self.buffering or self.seeking or self.osd_dims is None:
            if self.marquee_sample_step < len(MARQUEE_SAMPLE_DELAYS_MS):
                self.marquee_detect_timer.start(1000)
            return
        frame = self.surface.grabFramebuffer()
        detection = marquee_shield.detect_top_marquee_qimage(frame, self.osd_dims)
        del frame
        if detection.detected:
            self.marquee_detection = detection
            self.marquee_detect_timer.stop()
            log.info(
                "自动检出顶部黑边跑马灯: top=%.1f%% bottom=%.1f%% (%s)",
                detection.top_pct * 100, detection.bottom_pct * 100, detection.reason,
            )
            self._apply_marquee_shield()
            return
        self.marquee_sample_step += 1
        self._schedule_marquee_detection()

    def _sync_quality_button(self):
        if not hasattr(self, "quality_button"):
            return
        if len(self.current_variants) <= 1:
            self.quality_button.hide()
            return
        active = next((v for v in self.current_variants if v.url == self.current_variant_url), self.current_variants[0])
        self.quality_button.setText(f"画质 · {active.label} ▾")
        self.quality_button.setProperty("active", active != self.current_variants[0])
        self.quality_button.show()
        self.quality_button.update()

    def _fill_quality_menu(self):
        self.quality_menu.clear()
        for variant in self.current_variants:
            prefix = "✓ " if variant.url == self.current_variant_url else ""
            res_hint = f" ({variant.width}×{variant.height})" if variant.width and variant.height else ""
            action = self.quality_menu.addAction(f"{prefix}{variant.label}{res_hint}")
            action.triggered.connect(lambda checked=False, url=variant.url: self._select_quality_variant(url))

    def _select_quality_variant(self, variant_url: str):
        if (not self.online_line or not self.online_source_url
                or not 0 <= self.online_index < len(self.online_line.episodes)):
            return
        if variant_url == self.current_variant_url:
            return
        self._remember_online_position()
        self.current_variant_url = variant_url
        self._sync_quality_button()
        self._online_ready(
            self.online_line.episodes[self.online_index],
            self.online_source_url,
            forced_variant_url=variant_url,
        )

    def _fill_line_menu(self):
        self.line_menu.clear()
        current_info = self.line_probe_history.get(self.online_line.id) if self.online_line else None
        current_note = f"（{stream_prober.format_probe_summary(current_info)}）" if current_info and current_info.playable else ""
        self.line_menu.addAction(f"重试当前线路{current_note}", self._retry_current_line)
        choices = self._backup_episodes()
        if choices:
            self.line_menu.addAction("测速并选择最快线路", self._race_current_episode)
        self.line_menu.addSeparator()
        if not choices:
            self.line_menu.addAction("本集暂无备用线路").setEnabled(False)
        for line, _ in choices:
            probed = self.line_probe_history.get(line.id)
            if probed is not None:
                if probed.playable:
                    note = stream_prober.format_probe_summary(probed)
                    label = f"{line.name} · {note}" if note else line.name
                else:
                    label = f"{line.name} · 不可用"
            else:
                label = line.name
            action = self.line_menu.addAction(label)
            action.triggered.connect(lambda checked=False, line_id=line.id: self._switch_line(line_id))

    def _retry_current_line(self):
        if self.online_line:
            self.play_online_episode(self.online_line, self.online_index, same_episode=True)

    def _race_current_episode(self):
        if self.online_line:
            self.fastest_line_button.setChecked(True)
            self.online_tried_lines.clear()
            self.online_auto_switches = 0
            self.play_online_episode(
                self.online_line, self.online_index, same_episode=True, choose_fastest=True,
            )

    def _switch_line(self, line_id: str):
        for line, index in self._backup_episodes():
            if line.id == line_id:
                self.play_online_episode(line, index, same_episode=True, message=f"正在切换到 {line.name}…")
                return

    def _show_player(self, label: str, has_previous: bool, has_next: bool):
        self.download_button.setEnabled(False)
        self.player_title.setText(label)
        self.player_title.setToolTip(label)
        self.prev_button.setEnabled(has_previous)
        self.next_button.setEnabled(has_next)
        self.line_button.setVisible(self.online_line is not None)
        self.auto_line_button.setVisible(self.online_line is not None)
        self.fastest_line_button.setVisible(self.online_line is not None)
        self.skip_ads_button.setVisible(True)
        self._sync_skip_ads_button()
        self.line_sep.setVisible(True)
        if self.online_line:
            probed = self.line_probe_history.get(self.online_line.id)
            q_badge = f" · {probed.quality_label}" if probed and probed.playable and probed.quality_label else ""
            self.line_button.setText(f"线路 · {self.online_line.name}{q_badge} ▾")
            tip_extra = f"（{stream_prober.format_probe_summary(probed)}）" if probed and probed.playable else ""
            self.line_button.setToolTip(f"当前线路 {self.online_line.name}{tip_extra}")
            self.auto_line_button.setEnabled(bool(self._backup_episodes()))
            self.fastest_line_button.setEnabled(self.auto_line_button.isEnabled())
        self._set_chrome_visible(True)
        self.stack.setCurrentIndex(1)
        self._layout_floating_hud()
        self._enable_player_shortcuts(True)
        self.setWindowTitle(f"{label} · {APP_NAME}")
        self._schedule_chrome_hide()

    def _play_sibling(self, which: str):
        if self.online_line:
            index = self.online_index + (1 if which == "next" else -1)
            if 0 <= index < len(self.online_line.episodes):
                self.play_online_episode(self.online_line, index)
        elif self.episode and self.episode.get(which):
            try:
                self.play_episode(self.episode[which])
            except ApiError as exc:
                self.status.setText(str(exc))

    def _play_next(self):
        if self.stack.currentIndex() == 1:
            self._play_sibling("next")

    def _nudge(self, seconds: float):
        if self.playable and self.seekable and self.duration > 0:
            target = min(max(0.0, self.position + seconds), max(0.0, self.duration - 0.5))
            self.seek_target = target
            self.seek_timer.start(10_000)
            self.player.seek(target)
            self._reveal_fullscreen_chrome()

    def _save_position(self):
        checkpoint, before = self.checkpoint, self.saved_checkpoint
        super()._save_position()
        if checkpoint is not None and checkpoint != before and self.saved_checkpoint == checkpoint:
            if self.episode:
                self._report(checkpoint, self.duration or None)
            elif self.online_details and self.online_line:
                self._report_online(checkpoint, self.duration or None)

    def _write_position(self, seconds: float, *, finished: bool = False):
        """Persist online playback in the desktop resume store as well as the library DB."""
        if (not self.online_details or not self.online_line
                or not 0 <= self.online_index < len(self.online_line.episodes)):
            super()._write_position(seconds)
            return
        title = self.online_details.title
        item = self.online_line.episodes[self.online_index]
        self.store.save_online(OnlineResume(
            title.id, title.name, title.poster, self.online_line.id,
            item.progress_key or item.address, item.episode or item.label, self.duration,
        ), seconds, finished=finished)

    def _report(self, seconds: float, duration: float | None):
        try:
            self.server.api("PUT", f"/api/episodes/{self.episode['id']}/progress",
                            {"seconds": max(0.0, seconds), "duration": duration})
        except ApiError as exc:
            log.warning("progress report failed: %s", exc)

    def _report_online(self, seconds: float, duration: float | None):
        if not self.online_details or not self.online_line:
            return
        if not 0 <= self.online_index < len(self.online_line.episodes):
            return
        title = self.online_details.title
        item = self.online_line.episodes[self.online_index]
        try:
            self.server.api("PUT", "/api/online/history", {
                "work_id": str(title.id),
                "name": title.name,
                "poster": title.poster,
                "line_id": self.online_line.id,
                "episode_label": item.episode or "正片",
                "progress_key": item.progress_key or item.address,
                "seconds": max(0.0, seconds),
                "duration": duration,
            })
        except ApiError as exc:
            log.warning("online history report failed: %s", exc)

    def _ended(self):
        self.buffer_switch_timer.stop()
        if not self.playable:
            return
        duration = self.duration
        if self.online_line and self.online_details:
            self.checkpoint = 0
            try:
                self._write_position(0, finished=True)
            except sqlite3.Error as exc:
                log.warning("online completion could not be saved: %s", exc)
            self.saved_checkpoint = 0
        super()._ended()
        if self.episode and duration:
            self._report(duration, duration)  # 标记看完，片库里会显示「已看完」并推荐下一集
        elif self.online_details and self.online_line and duration:
            self._report_online(duration, duration)
        self._schedule_chrome_hide()
        if self.next_button.isEnabled():
            self.status.setText("即将播放下一集…")
            self.placeholder.setText("即将播放下一集…")
            self.next_timer.start(NEXT_EPISODE_DELAY)

    @staticmethod
    def _dir_size(path: Path) -> int:
        if not path.is_dir():
            return 0
        total = 0
        for root, _dirs, files in os.walk(path):
            for name in files:
                try:
                    total += os.path.getsize(os.path.join(root, name))
                except OSError:
                    pass
        return total

    def _cleanup_playback_caches(self, *, clear_browser_cache_if_large: bool = False):
        """及时释放去广告清单、多路探测缓存与临时对象，控制实时内存与磁盘占用。"""
        if self.server is not None:
            self.server.clear_clean_playlists()
        clear_probe_cache()
        self.probe_results.clear()
        self.line_probe_history.clear()
        self.current_variants = ()
        self.current_variant_url = ""
        self.current_quality_summary = ""
        self._sync_quality_button()
        if (clear_browser_cache_if_large and getattr(self, "profile", None) is not None
                and self._dir_size(DATA / "webengine-cache") > WEBENGINE_CACHE_TRIM_BYTES):
            self.profile.clearHttpCache()
        gc.collect()

    def show_library(self):
        if self.view is None:
            try:
                self._open_library()
            except (OSError, sqlite3.Error):
                log.exception("library startup failed")
                QMessageBox.warning(self, APP_NAME, f"片库服务启动失败，详情见 {DATA / 'app.log'}。")
                return
        self.next_timer.stop()
        self.line_speed.cancel()
        self.hud_timer.stop()
        self._reset_marquee_state()
        self.osd_dims = None
        self._set_chrome_visible(True)
        self._cancel_online_probes()
        self.buffer_switch_timer.stop()
        self._save_position()
        if self.online_player is not None and self.online_player.item is not None:
            self.online_player.reset()
        self.player.release_idle()
        self.loading = False
        self._reset_timeline()
        self.placeholder.setText("")
        self.screen.setCurrentWidget(self.placeholder)
        self.status.setText("等待播放")
        selection = None
        if self.online_details and self.online_line:
            selection = {"title_id": self.online_details.title.id, "line_id": self.online_line.id}
        self.episode = None
        self.online_details = None
        self.online_line = None
        self.online_source_url = ""
        self.ad_filter_generation += 1
        self.ad_filter_summary = ""
        self._cleanup_playback_caches(clear_browser_cache_if_large=False)
        if self.isFullScreen():
            self.showNormal()
        self._enable_player_shortcuts(False)
        self.stack.setCurrentIndex(0)
        if sys.platform == "darwin" and not self.isFullScreen():
            mac_window.set_traffic_lights_visible(self, True)
        self.setWindowTitle(APP_NAME)
        self.view.setFocus()
        self.page.runJavaScript(f"window.desktopRefresh && desktopRefresh({json.dumps(selection)})")

    def _escape(self):
        if self.isFullScreen():
            self.showNormal()
        else:
            self.show_library()

    def _toggle_fullscreen(self):
        if self.isFullScreen():
            self.showNormal()
        else:
            if sys.platform == "darwin":
                mac_window.set_fullscreen_chrome(self, True)
            self.showFullScreen()

    def changeEvent(self, event):
        """窗口全屏状态变化后同步按钮文字、快捷键提示与自动隐藏状态。"""
        super().changeEvent(event)
        if event.type() == QEvent.Type.WindowStateChange and hasattr(self, "full_button"):
            label = "退出全屏" if self.isFullScreen() else "全屏"
            self.full_button.setText(label)
            self.full_button.setToolTip(f"{label} ({FULLSCREEN_HINT})")
            self._sync_mac_chrome()
            if sys.platform == "darwin":
                for delay in (120, 500):
                    QTimer.singleShot(delay, lambda: mac_window.set_fullscreen_chrome(self, self.isFullScreen()))
                    QTimer.singleShot(delay, self._layout_floating_hud)
            self._schedule_chrome_hide()

    def closeEvent(self, event):
        self.next_timer.stop()
        self.line_speed.cancel()
        self.hud_timer.stop()
        self.marquee_detect_timer.stop()
        self._cancel_online_probes()
        self.buffer_switch_timer.stop()
        self._cleanup_playback_caches(clear_browser_cache_if_large=True)
        if app := QCoreApplication.instance():
            app.removeEventFilter(self)
        if self.download_resolver is not None:
            self.download_resolver.close()
        if self.downloads is not None:
            self.downloads.shutdown()
        super().closeEvent(event)
        # 网页必须先于其 profile 销毁，否则 Qt WebEngine 会在退出时报错
        if self.view is not None:
            self.view.setPage(QWebEnginePage(self.view))
            shiboken6.delete(self.page)


def main(filename: str | None = None):
    application = create_application()
    if sys.platform == "win32":
        application.setFont(QFont("Microsoft YaHei UI", 10))
    application.setStyleSheet(DESKTOP_STYLE)
    try:
        store = ResumeStore(DATABASE)
        server = None if filename else EmbeddedServer()
    except (OSError, sqlite3.Error):
        log.exception("startup failed")
        QMessageBox.critical(None, APP_NAME, "无法初始化本地数据，请检查数据目录的写入权限。")
        return 1
    if server is not None:
        server.start()
    window = DesktopWindow(store, server)
    window.show()
    if filename:
        QTimer.singleShot(0, lambda: window.play_local_file(filename))
    result = application.exec()
    QCoreApplication.sendPostedEvents(None, QEvent.Type.DeferredDelete)
    if window.server is not None:
        window.server.stop()
    return result


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1] if len(sys.argv) > 1 else None))
