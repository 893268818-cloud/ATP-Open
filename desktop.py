"""ATP 桌面程序入口。

一个窗口两页：
  片库页  Qt WebEngine 显示片库界面（server/static），后端在本进程内启动，只监听 127.0.0.1 随机端口，
          并用每次启动随机生成的令牌保护接口（本机其他程序无法调用）。
  播放页  复用 app.PlayerWindow 的 mpv 播放器，支持 MKV / HEVC 等全部格式，续播进度与片库共用。

片库页通过 Qt WebChannel 向窗口发送播放或添加片源的动作。
"""
import json
import logging
import os
import secrets
import socket
import sqlite3
import sys
import threading
import time
import urllib.request
from urllib.error import HTTPError, URLError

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
import uvicorn  # noqa: E402
from PySide6.QtCore import QCoreApplication, QEvent, QFile, QObject, QSettings, Qt, QTimer, QUrl, Signal, Slot  # noqa: E402
from PySide6.QtGui import QDesktopServices, QFont, QKeySequence, QShortcut  # noqa: E402
from PySide6.QtNetwork import QNetworkCookie  # noqa: E402
from PySide6.QtWebChannel import QWebChannel  # noqa: E402
from PySide6.QtWebEngineCore import QWebEnginePage, QWebEngineProfile, QWebEngineScript  # noqa: E402
from PySide6.QtWebEngineWidgets import QWebEngineView  # noqa: E402
from PySide6.QtWidgets import (  # noqa: E402
    QFileDialog, QHBoxLayout, QLabel, QMenu, QMessageBox, QPushButton,
    QSizePolicy, QStackedWidget, QWidget,
)

from app import DATABASE, STYLE, PlayerWindow  # noqa: E402
from downloads import DownloadsDialog, link_kind  # noqa: E402
from keke_online import OnlineDetails, OnlineLine  # noqa: E402
from media_catalog import MediaItem, normalized  # noqa: E402
from online_playback import OnlinePlayback  # noqa: E402
from resume_store import ResumeStore  # noqa: E402

log = logging.getLogger("hls.desktop")
NEXT_EPISODE_DELAY = 3000
AUTO_LINE_LIMIT = 3
MAC_AUTO_LINE = sys.platform == "darwin"
AUTO_PROBE_LIMIT = 3
BUFFER_SWITCH_DELAY = 10_000
PREVIOUS_KEY = QKeySequence("Ctrl+Left")
NEXT_KEY = QKeySequence("Ctrl+Right")

DESKTOP_STYLE = STYLE + """
QWidget#playerbar QPushButton { padding: 7px 14px; }
QLabel#playertitle { font-size: 17px; font-weight: 700; }
"""


class ApiError(Exception):
    pass


class EmbeddedServer:
    """在后台线程运行 uvicorn。先绑定端口 0 再把套接字交给 uvicorn，避免端口竞争。"""

    def __init__(self):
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

    @Slot(str, "QVariantMap")
    def send(self, action: str, params: dict):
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
    def __init__(self, store: ResumeStore, server: EmbeddedServer):
        super().__init__(store)
        self.server = server
        self.downloads = None
        self.download_resolver = None
        self.episode = None
        self.online_details: OnlineDetails | None = None
        self.online_line: OnlineLine | None = None
        self.online_index = 0
        self.online_start_at: float | None = None
        self.online_paused = False
        self.online_tried_lines: set[str] = set()
        self.online_auto_switches = 0
        self.online_probes: dict[OnlinePlayback, tuple[OnlineLine, int]] = {}
        self.online_probe_started = 0.0
        self.online_probe_failure: tuple[str, bool] | None = None
        self.buffer_switch_timer = QTimer(self)
        self.buffer_switch_timer.setSingleShot(True)
        self.buffer_switch_timer.setInterval(BUFFER_SWITCH_DELAY)
        self.buffer_switch_timer.timeout.connect(self._buffer_switch_due)
        self.progress.sliderPressed.connect(self._update_buffer_switch_timer)
        self.progress.sliderReleased.connect(self._update_buffer_switch_timer)
        self.settings = QSettings(str(DATA / "player.ini"), QSettings.Format.IniFormat)
        self.next_timer = QTimer(self)
        self.next_timer.setSingleShot(True)
        self.next_timer.timeout.connect(self._play_next)

        self.setWindowTitle(APP_NAME)
        self.resize(1360, 860)
        self.setMinimumSize(1000, 680)

        # 播放页：沿用 PlayerWindow 的界面，隐藏旧的搜索区和地址栏，加上返回栏
        player_page = self.takeCentralWidget()
        for widget in (self.heading, self.library, self.address_bar):
            widget.hide()
        player_page.layout().insertWidget(0, self._build_player_bar())

        # 片库页
        self.origin = QUrl(server.base)
        self.profile = QWebEngineProfile("library", self)
        self.profile.setPersistentStoragePath(str(DATA / "webengine"))
        self.profile.setCachePath(str(DATA / "webengine-cache"))
        self.profile.downloadRequested.connect(lambda request: request.cancel())
        cookie = QNetworkCookie(b"hls_token", TOKEN.encode())
        cookie.setHttpOnly(True)
        cookie.setPath("/")
        self.profile.cookieStore().setCookie(cookie, self.origin)
        self.page = LibraryPage(self.profile, self.origin, self)
        self.page.bridge.action.connect(self._handle_action, Qt.ConnectionType.QueuedConnection)
        self.view = QWebEngineView()
        self.view.setPage(self.page)
        self.view.setContextMenuPolicy(Qt.ContextMenuPolicy.NoContextMenu)
        self.view.setStyleSheet("background: #0e0f13;")
        self.page.setBackgroundColor(Qt.GlobalColor.black)

        self.stack = QStackedWidget()
        self.stack.addWidget(self.view)
        self.stack.addWidget(player_page)
        self.setCentralWidget(self.stack)
        self._build_shortcuts()
        self._wait_for_server()

    # ---------- 界面 ----------

    def _build_player_bar(self) -> QWidget:
        bar = QWidget()
        bar.setObjectName("playerbar")
        row = QHBoxLayout(bar)
        row.setContentsMargins(0, 0, 0, 0)
        row.setSpacing(10)
        back = QPushButton("← 返回片库")
        back.setToolTip("返回片库 (Esc)")
        back.clicked.connect(self.show_library)
        row.addWidget(back)
        self.player_title = QLabel()
        self.player_title.setTextFormat(Qt.TextFormat.PlainText)
        self.player_title.setObjectName("playertitle")
        self.player_title.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Preferred)
        row.addWidget(self.player_title, 1)
        self.line_button = QPushButton("线路")
        self.line_button.setMaximumWidth(170)
        self.line_menu = QMenu(self.line_button)
        self.line_menu.aboutToShow.connect(self._fill_line_menu)
        self.line_button.setMenu(self.line_menu)
        self.line_button.hide()
        row.addWidget(self.line_button)
        self.auto_line_button = QPushButton()
        self.auto_line_button.setCheckable(True)
        self.auto_line_button.setChecked(self.settings.value("online/auto_line", True, type=bool))
        self.auto_line_button.setText(self._auto_line_text(self.auto_line_button.isChecked()))
        self.auto_line_button.setToolTip(
            "起播时并行检测同集线路，播放失败或连续缓冲 10 秒时尝试换线。关闭后可固定手选的线路。"
            if MAC_AUTO_LINE else f"播放失败时，最多自动尝试 {AUTO_LINE_LIMIT} 条有本集的备用线路"
        )
        self.auto_line_button.toggled.connect(self._set_auto_line)
        self.auto_line_button.hide()
        row.addWidget(self.auto_line_button)
        self.prev_button = QPushButton("上一集")
        self.prev_button.setToolTip(f"上一集 ({PREVIOUS_KEY.toString(QKeySequence.SequenceFormat.NativeText)})")
        self.prev_button.clicked.connect(lambda: self._play_sibling("previous"))
        row.addWidget(self.prev_button)
        self.next_button = QPushButton("下一集")
        self.next_button.setToolTip(f"下一集 ({NEXT_KEY.toString(QKeySequence.SequenceFormat.NativeText)})")
        self.next_button.clicked.connect(lambda: self._play_sibling("next"))
        row.addWidget(self.next_button)
        self.download_button = QPushButton("下载")
        self.download_button.setEnabled(False)
        self.download_button.clicked.connect(self._download_current)
        row.addWidget(self.download_button)
        self.full_button = QPushButton("全屏")
        self.full_button.setFixedWidth(98)
        self.full_button.setToolTip("全屏 (F11)")
        self.full_button.clicked.connect(self._toggle_fullscreen)
        row.addWidget(self.full_button)
        return bar

    def _build_shortcuts(self):
        QShortcut(QKeySequence(Qt.Key.Key_F11), self, self._toggle_fullscreen)
        QShortcut(QKeySequence("Ctrl+J"), self, self._show_downloads)
        # 只在播放页生效，避免在片库搜索框里打空格、方向键时被截走
        self.player_shortcuts = [
            QShortcut(QKeySequence(Qt.Key.Key_Escape), self, self._escape),
            QShortcut(QKeySequence(Qt.Key.Key_Space), self, lambda: self.playable and self.player.set_paused(not self.paused)),
            QShortcut(QKeySequence(Qt.Key.Key_Right), self, lambda: self._nudge(10)),
            QShortcut(QKeySequence(Qt.Key.Key_Left), self, lambda: self._nudge(-10)),
            QShortcut(NEXT_KEY, self, lambda: self._play_sibling("next")),
            QShortcut(PREVIOUS_KEY, self, lambda: self._play_sibling("previous")),
        ]
        self._enable_player_shortcuts(False)

    def _enable_player_shortcuts(self, enabled: bool):
        for shortcut in self.player_shortcuts:
            shortcut.setEnabled(enabled)

    def _wait_for_server(self, attempts: int = 0):
        if self.server.ready:
            self.view.load(QUrl(self.server.base + "/"))
        elif attempts > 150 or not self.server.thread.is_alive():
            QMessageBox.critical(self, APP_NAME, f"片库服务启动失败，详情见 {DATA / 'app.log'}。")
        else:
            QTimer.singleShot(40, lambda: self._wait_for_server(attempts + 1))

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
                    self.online_details = details
                    self.play_online_episode(line, index)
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

    def _show_downloads(self, address="", title=""):
        """打开下载面板，并在有具体剧集时预填地址。"""
        if self.downloads is None:
            self.downloads = DownloadsDialog(self)
            self.downloads.finished.connect(self._dismiss_downloads)
        self.downloads.present(address, title)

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
        if link_kind(self.url):
            self._dismiss_downloads()
            self._show_downloads(self.url, self.player_title.text())

    def _play(self, url, *args, **kwargs):
        self.download_button.setEnabled(bool(link_kind(url)))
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

    def play_episode(self, episode_id: int):
        info = self.server.api("GET", f"/api/episodes/{episode_id}")
        self.next_timer.stop()
        self._cancel_online_probes()
        self.buffer_switch_timer.stop()
        self._save_position()  # 先给上一集记账，再切换 self.episode
        self.episode = info
        self.online_details = None
        self.online_line = None
        label = f"{info['name']} · {info['label']}" if info["label"] else info["name"]
        self._show_player(label, info["previous"] is not None, info["next"] is not None)
        self._play(info["address"], label, info["address"])
        self.setWindowTitle(f"{label} · {APP_NAME}")

    def play_online_episode(self, line: OnlineLine, index: int, *, same_episode: bool = False,
                            probe_backups: bool = False, message: str = ""):
        self.next_timer.stop()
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
        self.online_line = line
        self.online_index = index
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
                self._probe_online_lines([(line, index), *alternatives[:AUTO_PROBE_LIMIT - 1]])
                return
        self.online_tried_lines.add(line.id)
        self.open_library_item(item)
        if message and self.loading and self.online_line is line and self.online_index == index:
            self.status.setText(message)

    def _probe_online_lines(self, choices: list[tuple[OnlineLine, int]]):
        """同时检查几条同集线路，只把最先取得播放地址的线路交给 mpv。"""
        self.status.setText("正在检测播放线路…")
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
        """换集、手动换线或退出时取消未完成探测。"""
        probes, self.online_probes = self.online_probes, {}
        for resolver in probes:
            resolver.close()
            resolver.deleteLater()

    def _probe_ready(self, resolver: OnlinePlayback, item: MediaItem, address: str):
        choice = self.online_probes.get(resolver)
        if choice is None:
            return
        self._cancel_online_probes()
        self.online_line, self.online_index = choice
        self.online_tried_lines.add(self.online_line.id)
        log.info("自动选线 %s，通过探测耗时 %.2f 秒", self.online_line.name, time.monotonic() - self.online_probe_started)
        self._show_player(item.label, self.online_index > 0, self.online_index + 1 < len(self.online_line.episodes))
        self._online_ready(item, address)

    def _probe_failed(self, resolver: OnlinePlayback, message: str, can_switch: bool):
        choice = self.online_probes.pop(resolver, None)
        if choice is None:
            return
        resolver.close()
        resolver.deleteLater()
        self.online_tried_lines.add(choice[0].id)
        if self.online_probe_failure is None or can_switch and not self.online_probe_failure[1]:
            self.online_probe_failure = (message, can_switch)
        if not self.online_probes:
            self._online_failed(*self.online_probe_failure)

    def _online_ready(self, item: MediaItem, address: str):
        if not self.online_line or self.online_line.episodes[self.online_index] != item:
            return
        self._play(address, item.label, item.progress_key or item.address, item.previous_addresses,
                   start_at=self.online_start_at)
        self.setWindowTitle(f"{item.label} · {APP_NAME}")

    def _online_failed(self, message: str, can_switch: bool = False):
        if self.online_line:
            self._failed(message, can_switch)

    def _loaded(self):
        super()._loaded()
        if self.online_line and self.online_paused:
            self.player.set_paused(True)
        self._update_buffer_switch_timer()

    def _property_changed(self, name, value):
        was_locating = self.seek_target is not None
        super()._property_changed(name, value)
        if name in {"paused-for-cache", "pause", "seeking"} or (was_locating and self.seek_target is None):
            self._update_buffer_switch_timer()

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

        if sum(matches(item) for item in self.online_line.episodes) != 1:
            return []
        choices = []
        for line in self.online_details.lines:
            if line.id == self.online_line.id:
                continue
            indices = [index for index, item in enumerate(line.episodes) if matches(item)]
            if len(indices) == 1:
                choices.append((line, indices[0]))
        return choices

    def _failed(self, message: str, can_switch: bool = False):
        self.buffer_switch_timer.stop()
        if self.online_line:
            self._remember_online_position()
            choices = self._backup_episodes()
            if can_switch and self.auto_line_button.isChecked() and self.online_auto_switches < AUTO_LINE_LIMIT:
                next_choice = next((choice for choice in choices if choice[0].id not in self.online_tried_lines), None)
                if next_choice:
                    line, index = next_choice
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

    def _fill_line_menu(self):
        self.line_menu.clear()
        self.line_menu.addAction("重试当前线路", self._retry_current_line)
        choices = self._backup_episodes()
        self.line_menu.addSeparator()
        if not choices:
            self.line_menu.addAction("本集暂无备用线路").setEnabled(False)
        for line, _ in choices:
            action = self.line_menu.addAction(line.name)
            action.triggered.connect(lambda checked=False, line_id=line.id: self._switch_line(line_id))

    def _retry_current_line(self):
        if self.online_line:
            self.play_online_episode(self.online_line, self.online_index, same_episode=True)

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
        if self.online_line:
            self.line_button.setText(f"线路 · {self.online_line.name}")
            self.line_button.setToolTip(f"当前线路 {self.online_line.name}")
            self.auto_line_button.setEnabled(bool(self._backup_episodes()))
        self.stack.setCurrentIndex(1)
        self._enable_player_shortcuts(True)
        self.setWindowTitle(f"{label} · {APP_NAME}")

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

    def _save_position(self):
        checkpoint, before = self.checkpoint, self.saved_checkpoint
        super()._save_position()
        if self.episode and checkpoint is not None and checkpoint != before and self.saved_checkpoint == checkpoint:
            self._report(checkpoint, self.duration or None)

    def _report(self, seconds: float, duration: float | None):
        try:
            self.server.api("PUT", f"/api/episodes/{self.episode['id']}/progress",
                            {"seconds": max(0.0, seconds), "duration": duration})
        except ApiError as exc:
            log.warning("progress report failed: %s", exc)

    def _ended(self):
        self.buffer_switch_timer.stop()
        if not self.playable:
            return
        duration = self.duration
        super()._ended()
        if self.episode and duration:
            self._report(duration, duration)  # 标记看完，片库里会显示「已看完」并推荐下一集
        if self.next_button.isEnabled():
            self.status.setText("即将播放下一集…")
            self.placeholder.setText("即将播放下一集…")
            self.next_timer.start(NEXT_EPISODE_DELAY)

    def show_library(self):
        self.next_timer.stop()
        self._cancel_online_probes()
        self.buffer_switch_timer.stop()
        self._save_position()
        if self.online_player is not None and self.online_player.item is not None:
            self.online_player.reset()
        self.player.stop()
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
        if self.isFullScreen():
            self.showNormal()
        self._enable_player_shortcuts(False)
        self.stack.setCurrentIndex(0)
        self.setWindowTitle(APP_NAME)
        self.view.setFocus()
        self.page.runJavaScript(f"window.desktopRefresh && desktopRefresh({json.dumps(selection)})")

    def _escape(self):
        if self.isFullScreen():
            self.showNormal()
        else:
            self.show_library()

    def _toggle_fullscreen(self):
        self.showNormal() if self.isFullScreen() else self.showFullScreen()

    def changeEvent(self, event):
        """窗口全屏状态变化后同步按钮文字和快捷键提示。"""
        super().changeEvent(event)
        if event.type() == QEvent.Type.WindowStateChange and hasattr(self, "full_button"):
            label = "退出全屏" if self.isFullScreen() else "全屏"
            self.full_button.setText(label)
            self.full_button.setToolTip(f"{label} (F11)")

    def closeEvent(self, event):
        self.next_timer.stop()
        self._cancel_online_probes()
        self.buffer_switch_timer.stop()
        if self.download_resolver is not None:
            self.download_resolver.close()
        if self.downloads is not None:
            self.downloads.shutdown()
        super().closeEvent(event)
        # 网页必须先于其 profile 销毁，否则 Qt WebEngine 会在退出时报错
        self.view.setPage(QWebEnginePage(self.view))
        shiboken6.delete(self.page)


def main():
    application = create_application()
    if sys.platform == "win32":
        application.setFont(QFont("Microsoft YaHei UI", 10))
    application.setStyleSheet(DESKTOP_STYLE)
    try:
        store = ResumeStore(DATABASE)
        server = EmbeddedServer()
    except (OSError, sqlite3.Error):
        log.exception("startup failed")
        QMessageBox.critical(None, APP_NAME, "无法初始化本地数据，请检查数据目录的写入权限。")
        return 1
    server.start()
    window = DesktopWindow(store, server)
    window.show()
    result = application.exec()
    QCoreApplication.sendPostedEvents(None, QEvent.Type.DeferredDelete)
    server.stop()
    return result


if __name__ == "__main__":
    raise SystemExit(main())
