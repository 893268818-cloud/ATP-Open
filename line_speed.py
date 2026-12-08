"""Compare the startup time of matching online episode streams."""

from ipaddress import ip_address

from PySide6.QtCore import QObject, QTimer, Qt, QUrl, Signal
from PySide6.QtNetwork import QNetworkAccessManager, QNetworkReply, QNetworkRequest

from online_playback import OnlinePlayback


LINE_LIMIT = 4
STARTUP_TIMEOUT_MS = 6500
SAMPLE_BYTES = 16 * 1024
PLAYLIST_BYTES = 32 * 1024


def public_https(url: QUrl) -> bool:
    host = url.host().rstrip(".").lower()
    if (not url.isValid() or url.scheme() != "https" or not host or url.userInfo()
            or host == "localhost" or host.endswith((".localhost", ".local"))):
        return False
    try:
        return ip_address(host).is_global
    except ValueError:
        return "." in host


def playlist_target(body: bytes, complete: bool) -> tuple[bool, str] | None:
    """Return whether the first listed URI is another playlist, and its URI."""
    lines = body.decode("utf-8-sig", errors="replace").splitlines()
    if not complete and not body.endswith((b"\n", b"\r")):
        lines = lines[:-1]
    variant = False
    for line in lines[1:]:
        line = line.strip()
        if line.startswith("#EXT-X-STREAM-INF:"):
            variant = True
        elif line and not line.startswith("#"):
            return variant, line
    return None


class MediaSample(QObject):
    done = Signal(bool)

    def __init__(self, network: QNetworkAccessManager, parent=None):
        super().__init__(parent)
        self.network = network
        self.reply = None
        self.body = bytearray()
        self.redirects = 0
        self.depth = 0
        self.is_segment = False

    def open(self, url: QUrl):
        if not public_https(url):
            self._finish(False)
            return
        self.body.clear()
        request = QNetworkRequest(url)
        request.setAttribute(QNetworkRequest.Attribute.RedirectPolicyAttribute,
                             QNetworkRequest.RedirectPolicy.ManualRedirectPolicy)
        request.setRawHeader(b"Range", f"bytes=0-{PLAYLIST_BYTES - 1}".encode("ascii"))
        reply = self.network.get(request)
        reply.setReadBufferSize(PLAYLIST_BYTES)
        self.reply = reply
        reply.readyRead.connect(lambda: self._read(reply, False), Qt.ConnectionType.QueuedConnection)
        reply.finished.connect(lambda: self._read(reply, True), Qt.ConnectionType.QueuedConnection)

    def stop(self):
        if self.reply is not None:
            reply, self.reply = self.reply, None
            reply.abort()
            reply.deleteLater()

    def _finish(self, success: bool):
        self.stop()
        self.done.emit(success)

    def _read(self, reply: QNetworkReply, complete: bool):
        if self.reply is not reply:
            return
        redirect = reply.attribute(QNetworkRequest.Attribute.RedirectionTargetAttribute)
        if redirect is not None:
            if not complete:
                return
            self.redirects += 1
            if self.redirects > 3:
                self._finish(False)
                return
            url = reply.url().resolved(redirect)
            self.stop()
            self.open(url)
            return
        status = reply.attribute(QNetworkRequest.Attribute.HttpStatusCodeAttribute)
        if reply.error() != QNetworkReply.NetworkError.NoError or status not in {200, 206}:
            if complete:
                self._finish(False)
            return
        self.body.extend(reply.read(PLAYLIST_BYTES - len(self.body)))
        prefix = bytes(self.body).lstrip(b"\xef\xbb\xbf \r\n\t")
        content_type = bytes(reply.rawHeader("Content-Type")).lower().split(b";", 1)[0]
        if content_type in {b"text/html", b"application/json"} or prefix.startswith(b"<"):
            self._finish(False)
        elif not self.is_segment and prefix.startswith(b"#EXTM3U"):
            target = playlist_target(prefix, complete)
            if target and self.depth < 2:
                variant, path = target
                url = reply.url().resolved(QUrl(path))
                self.depth += 1
                self.is_segment = not variant
                self.stop()
                self.open(url)
            elif complete or len(self.body) >= PLAYLIST_BYTES:
                self._finish(False)
        elif len(prefix) >= SAMPLE_BYTES or complete:
            path = reply.url().path().lower()
            media = (self.is_segment or content_type.startswith((b"video/", b"audio/"))
                     or path.endswith((".mp4", ".webm", ".mkv", ".ts", ".mov", ".m4v", ".mp3"))
                     or prefix[4:8] == b"ftyp" or prefix.startswith(b"\x1a\x45\xdf\xa3"))
            self._finish(bool(media and prefix))


class LineSpeedRace(QObject):
    selected = Signal(object, int, str)
    unavailable = Signal()

    def __init__(self, parent=None):
        super().__init__(parent)
        self.network = QNetworkAccessManager(self)
        self.timer = QTimer(self)
        self.timer.setSingleShot(True)
        self.timer.timeout.connect(self._unavailable)
        self.pending = {}

    def start(self, choices):
        self.cancel()
        self.timer.start(STARTUP_TIMEOUT_MS)
        entries = []
        for line, index in choices[:LINE_LIMIT]:
            resolver = OnlinePlayback(self)
            self.pending[resolver] = None
            resolver.ready.connect(lambda _item, url, job=resolver, option=(line, index):
                                   self._measure(job, option, url))
            resolver.failed.connect(lambda _message, _retry, job=resolver: self._discard(job))
            entries.append((resolver, line.episodes[index]))
        for resolver, item in entries:
            if resolver in self.pending:
                resolver.open(item)

    def cancel(self):
        self.timer.stop()
        running, self.pending = self.pending, {}
        for resolver, probe in running.items():
            self._close(resolver, probe)

    @staticmethod
    def _close(resolver, probe):
        if probe is not None:
            probe.stop()
            probe.deleteLater()
        resolver.close()
        resolver.deleteLater()

    def _measure(self, resolver, option, address):
        if resolver not in self.pending:
            return
        probe = MediaSample(self.network, self)
        self.pending[resolver] = probe
        probe.done.connect(lambda success: self._result(resolver, option, address, success))
        probe.open(QUrl(address))

    def _result(self, resolver, option, address, success):
        if resolver not in self.pending:
            return
        if success:
            self.cancel()
            self.selected.emit(*option, address)
        else:
            self._discard(resolver)

    def _discard(self, resolver):
        if resolver in self.pending:
            self._close(resolver, self.pending.pop(resolver))
            if not self.pending:
                self._unavailable()

    def _unavailable(self):
        self.cancel()
        self.unavailable.emit()
