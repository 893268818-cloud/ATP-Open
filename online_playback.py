import json
import time
from urllib.parse import urlsplit

from PySide6.QtCore import QCoreApplication, QObject, QTimer, QUrl, Signal
from PySide6.QtNetwork import QNetworkAccessManager, QNetworkReply, QNetworkRequest
from PySide6.QtWebEngineCore import QWebEnginePage, QWebEngineProfile, QWebEngineSettings

from keke_online import EPISODE_PATH, HOST, PAGE_LIMIT, OnlineCatalogError, exposed_media
from media_catalog import MediaItem


_probe_profile: QWebEngineProfile | None = None


def _shared_probe_profile() -> QWebEngineProfile:
    """所有并发探测复用同一个轻量无痕 Profile，避免每路探测各自拉起独立 Chromium 缓存与进程。"""
    global _probe_profile
    if _probe_profile is None:
        app = QCoreApplication.instance()
        profile = QWebEngineProfile(app)
        profile.setHttpCacheType(QWebEngineProfile.HttpCacheType.MemoryHttpCache)
        profile.setHttpCacheMaximumSize(4 * 1024 * 1024)
        profile.setPersistentCookiesPolicy(QWebEngineProfile.PersistentCookiesPolicy.NoPersistentCookies)
        profile.downloadRequested.connect(lambda request: request.cancel())
        _probe_profile = profile
    return _probe_profile


def clear_probe_cache():
    """探测结束、退回片库或退出程序时立即清理无痕探测缓存与 Cookie，及时归还内存。"""
    if _probe_profile is not None:
        _probe_profile.clearHttpCache()
        _probe_profile.clearAllVisitedLinks()
        _probe_profile.cookieStore().deleteAllCookies()


class OnlinePlayback(QObject):
    ready = Signal(object, str)
    failed = Signal(str, bool)

    def __init__(self, parent=None):
        super().__init__(parent)
        self.network = QNetworkAccessManager(self)
        self.reply = None
        self.profile = _shared_probe_profile()
        self.page = QWebEnginePage(self.profile, self)
        settings = self.page.settings()
        settings.setAttribute(QWebEngineSettings.WebAttribute.PlaybackRequiresUserGesture, True)
        # 探测页只需等待播放器脚本就绪，不下载页面海报与图片，大幅降低探测内存与带宽占用
        settings.setAttribute(QWebEngineSettings.WebAttribute.AutoLoadImages, False)
        settings.setAttribute(QWebEngineSettings.WebAttribute.PluginsEnabled, False)
        settings.setAttribute(QWebEngineSettings.WebAttribute.WebGLEnabled, False)
        settings.setAttribute(QWebEngineSettings.WebAttribute.Accelerated2dCanvasEnabled, False)
        self.page.renderProcessTerminated.connect(self._terminated)
        self.timer = QTimer(self)
        self.timer.setInterval(300)
        self.timer.timeout.connect(self._check_player)
        self.item = None
        self.deadline = 0
        self.generation = 0
        self.checking = False

    def open(self, item: MediaItem):
        uri = urlsplit(item.address)
        if uri.scheme != "https" or uri.netloc != HOST or not EPISODE_PATH.fullmatch(uri.path):
            self.failed.emit("在线剧集页面地址无效。", False)
            return
        self.reset()
        self.item = item
        self.deadline = time.monotonic() + 17
        self.page.setUrl(QUrl(item.address))
        self.timer.start()

    def reset(self):
        self.generation += 1
        self.timer.stop()
        self.item = None
        self.checking = False
        if self.reply is not None:
            reply, self.reply = self.reply, None
            reply.abort()
        self.page.setUrl(QUrl("about:blank"))

    def close(self):
        self.reset()
        self.page.deleteLater()

    def _check_player(self):
        if self.item is None:
            return
        if time.monotonic() > self.deadline:
            self._fail("在线剧集加载超时，请重试。部分剧集可能需要在来源网页完成验证。")
            return
        if self.checking or self.reply is not None or self.page.url().host() != HOST:
            return
        self.checking = True
        generation = self.generation
        target = self.item.address
        self.page.runJavaScript(
            """
            JSON.stringify({
                address: location.href,
                playerReady: !!document.querySelector("#my-video video"),
                restricted: /暂不支持.{0,24}(地区|区域)|仅支持中国大陆/.test(document.body?.innerText || "")
            })
            """,
            lambda result: self._player_checked(generation, target, result),
        )

    def _player_checked(self, generation: int, target: str, result):
        if generation != self.generation or self.item is None:
            return
        self.checking = False
        try:
            state = json.loads(result)
        except (TypeError, ValueError):
            return
        if state.get("address") != target:
            return
        if state.get("restricted"):
            self._fail("来源网页提示当前地区需要使用其客户端播放。", can_switch=False)
            return
        if not state.get("playerReady"):
            return
        self.deadline = time.monotonic() + 8
        request = QNetworkRequest(QUrl(target))
        request.setTransferTimeout(8000)
        reply = self.network.get(request)
        self.reply = reply
        reply.finished.connect(lambda: self._read_media(generation, reply))
        reply.downloadProgress.connect(lambda received, _total: self._limit_page(generation, received))

    def _limit_page(self, generation: int, received: int):
        if generation == self.generation and received > PAGE_LIMIT:
            self._fail("在线片源返回的页面超出了读取范围。")

    def _read_media(self, generation: int, reply: QNetworkReply):
        reply.deleteLater()
        if generation != self.generation or self.item is None:
            return
        self.reply = None
        if reply.error() != QNetworkReply.NetworkError.NoError or reply.url().toString() != self.item.address:
            self._fail("无法读取通过检查的剧集页面，请重试。")
            return
        body = bytes(reply.read(PAGE_LIMIT + 1))
        if len(body) > PAGE_LIMIT:
            self._fail("在线片源返回的页面超出了读取范围。")
            return
        html = body.decode("utf-8", errors="replace")
        try:
            address = exposed_media(html)
        except OnlineCatalogError as exc:
            self._fail(str(exc))
            return
        item = self.item
        self.reset()
        self.ready.emit(item, address)

    def _terminated(self, *_):
        if self.item is not None:
            self._fail("网页播放器意外退出，请重试。", can_switch=False)

    def _fail(self, message: str, *, can_switch: bool = True):
        self.reset()
        self.failed.emit(message, can_switch)

