import json
import os
import sys
import tempfile
import time
import uuid
from pathlib import Path

from PySide6.QtCore import QObject, QProcess, QProcessEnvironment, QTimer, Signal
from PySide6.QtNetwork import QLocalSocket


DEFAULT_VOLUME = 50


class MpvPlayer(QObject):
    property_changed = Signal(str, object)
    loaded = Signal()
    ended = Signal()
    failed = Signal(str, bool)
    seek_failed = Signal(str)

    observed_properties = (
        "time-pos", "duration", "seekable", "seeking", "pause", "paused-for-cache",
        "volume", "mute", "speed", "track-list", "aid", "sid", "osd-dimensions",
    )

    def __init__(self, executable: Path, parent=None):
        super().__init__(parent)
        self.executable = executable
        self.volume = DEFAULT_VOLUME
        self.muted = False
        self.speed = 1.0
        self.pipe_name = f"hls-player-{uuid.uuid4().hex}"
        self.surface = None
        self.socket_directory = None
        if sys.platform == "darwin":
            self.socket_directory = tempfile.TemporaryDirectory(prefix="atp-", dir="/tmp")
            self.pipe_name = str(Path(self.socket_directory.name) / "mpv.sock")
        self.pending_load = None
        self.deadline = 0.0
        self.request_id = 0
        self.load_number = 0
        self.selected_entry = None
        self.started_entry = None
        self.loaded_entry = None
        self.requests = {}
        self.buffer = bytearray()
        self.closing = False

        self.process = QProcess(self)
        self.process.setStandardOutputFile(QProcess.nullDevice())
        self.process.setStandardErrorFile(QProcess.nullDevice())
        self.process.finished.connect(self._process_finished)
        self.process.errorOccurred.connect(self._process_error)
        self.socket = QLocalSocket(self)
        self.socket.connected.connect(self._connected)
        self.socket.readyRead.connect(self._read_messages)
        self.retry = QTimer(self)
        self.retry.setInterval(100)
        self.retry.timeout.connect(self._connect)
        self.load_timer = QTimer(self)
        self.load_timer.setSingleShot(True)
        self.load_timer.timeout.connect(self._load_timed_out)

    def load(self, url: str, start: float, parent_window: int):
        self.load_number += 1
        self.selected_entry = None
        self.load_timer.stop()
        self.pending_load = (url, start)
        if self.socket.state() == QLocalSocket.LocalSocketState.ConnectedState:
            self._send_load()
            return

        if self.surface is None and not self.executable.is_file():
            self._fail("找不到 mpv 播放组件。")
            return

        if self.surface is not None:
            try:
                self.surface.start(self.pipe_name)
            except (OSError, RuntimeError) as exc:
                self._fail(str(exc))
                return
        elif self.process.state() == QProcess.ProcessState.NotRunning:
            self.buffer.clear()
            self.requests.clear()
            self.started_entry = None
            self.loaded_entry = None
            env = QProcessEnvironment.systemEnvironment()
            env.insert("MPV_HOME", os.fspath(self.executable.parent))
            self.process.setProcessEnvironment(env)
            self.process.setProgram(os.fspath(self.executable))
            self.process.setWorkingDirectory(os.fspath(self.executable.parent))
            self.process.setArguments([
                "--no-config", "--idle=yes", "--no-terminal", "--no-osc",
                "--no-input-default-bindings", "--no-input-cursor",
                "--no-input-media-keys", "--no-stop-screensaver",
                "--no-save-position-on-quit", "--hwdec=auto-safe",
                "--vd-lavc-threads=4",
                "--cache=yes", "--cache-on-disk=no",
                "--demuxer-max-bytes=24MiB", "--demuxer-max-back-bytes=4MiB",
                "--demuxer-readahead-secs=15", "--demuxer-donate-buffer=no",
                "--ytdl=no", "--tls-verify=yes", "--network-timeout=12",
                f"--volume={self.volume}", f"--mute={'yes' if self.muted else 'no'}",
                f"--wid={parent_window & 0xffffffff}",
                f"--input-ipc-server={self.pipe_name}",
            ])
            self.process.start()

        self.deadline = time.monotonic() + 5
        self.retry.start()
        self._connect()

    def set_paused(self, paused: bool):
        self._send(["set_property", "pause", paused])

    def set_volume(self, volume: float):
        value = max(0.0, min(150.0, float(volume)))
        self.volume = int(value) if value.is_integer() else value
        self._send(["set_property", "volume", self.volume])

    def set_mute(self, muted: bool):
        self.muted = bool(muted)
        self._send(["set_property", "mute", self.muted])

    def set_muted(self, muted: bool):
        """Compatibility alias used by the PlayerWindow audio controls."""
        self.set_mute(muted)

    def set_speed(self, speed: float):
        self.speed = max(0.25, min(4.0, float(speed)))
        self._send(["set_property", "speed", self.speed])

    def set_audio_track(self, track_id):
        self._send(["set_property", "aid", track_id])

    def set_subtitle_track(self, track_id):
        self._send(["set_property", "sid", track_id])

    def set_video_crop(self, crop: str):
        self._send(["set_property", "video-crop", crop or ""])

    def set_osd_overlay(self, payload: dict):
        self._send(payload)

    def seek(self, position: float):
        self._send(["seek", position, "absolute+exact"], "seek")

    def stop(self):
        """停止当前视频并清理播放列表与解复用缓存，保留 mpv 进程以加快同会话换线/切集。"""
        self.load_number += 1
        self.retry.stop()
        self.load_timer.stop()
        self.pending_load = None
        self.selected_entry = None
        self._send(["stop"])
        self._send(["playlist-clear"])

    def release_idle(self):
        """退回片库后彻底释放 libmpv 渲染上下文与硬解缓冲，回收闲置显存与物理内存。"""
        self.stop()
        if self.surface is None:
            return
        self.socket.blockSignals(True)
        self.socket.disconnectFromServer()
        if self.socket.state() != QLocalSocket.LocalSocketState.UnconnectedState:
            self.socket.waitForDisconnected(300)
        self.socket.abort()
        self.socket.blockSignals(False)
        self.buffer.clear()
        self.requests.clear()
        self.started_entry = None
        self.loaded_entry = None
        self.surface.shutdown()
        try:
            Path(self.pipe_name).unlink(missing_ok=True)
        except OSError:
            pass

    def close(self):
        self.closing = True
        self.retry.stop()
        self.load_timer.stop()
        self.pending_load = None
        if self.surface is None and self.socket.state() == QLocalSocket.LocalSocketState.ConnectedState:
            self._send(["quit"])
            self.socket.flush()
            if self.socket.bytesToWrite():
                self.socket.waitForBytesWritten(300)
        self.socket.blockSignals(True)
        self.socket.disconnectFromServer()
        if self.socket.state() != QLocalSocket.LocalSocketState.UnconnectedState:
            self.socket.waitForDisconnected(300)
        if self.process.state() != QProcess.ProcessState.NotRunning:
            if not self.process.waitForFinished(1000):
                self.process.kill()
                self.process.waitForFinished(1000)
        if self.surface is not None:
            self.surface.shutdown()
            self.socket_directory.cleanup()

    def _connect(self):
        if time.monotonic() >= self.deadline:
            self._fail("播放器连接超时，请重试。")
        elif self.socket.state() == QLocalSocket.LocalSocketState.UnconnectedState:
            self.socket.connectToServer(self.pipe_name)

    def _connected(self):
        self.retry.stop()
        self.set_volume(self.volume)
        self.set_muted(self.muted)
        self.set_speed(self.speed)
        for index, property_name in enumerate(self.observed_properties, 1):
            self._send(["observe_property", index, property_name])
        self._send_load()

    def _send_load(self):
        if self.pending_load is None:
            return
        url, start = self.pending_load
        self.pending_load = None
        options = {"start": f"{start:.3f}"} if start > 0 else {}
        self._send(["set_property", "pause", False])
        self._send(["loadfile", url, "replace", -1, options], "load")
        self.load_timer.start(20_000)

    def _send(self, command: list | dict, action: str | None = None):
        if self.socket.state() != QLocalSocket.LocalSocketState.ConnectedState:
            return
        self.request_id += 1
        if action:
            self.requests[self.request_id] = (action, self.load_number)
        message = json.dumps({"command": command, "request_id": self.request_id})
        self.socket.write((message + "\n").encode("utf-8"))

    def _read_messages(self):
        self.buffer.extend(self.socket.readAll().data())
        while (newline := self.buffer.find(b"\n")) >= 0:
            line = bytes(self.buffer[:newline])
            del self.buffer[:newline + 1]
            try:
                message = json.loads(line)
            except (ValueError, UnicodeError):
                continue
            if isinstance(message, dict) and not self.closing:
                self._message(message)

    def _message(self, message: dict):
        event = message.get("event")
        if event == "start-file":
            self.started_entry = message.get("playlist_entry_id")
            self.loaded_entry = None
        elif event == "file-loaded":
            self.loaded_entry = self.started_entry
            self._notify_loaded()
        elif event == "property-change" and self.selected_entry is not None:
            if self.started_entry == self.selected_entry and "name" in message:
                self.property_changed.emit(message["name"], message.get("data"))
        elif event == "end-file":
            self._file_ended(message)
        elif "request_id" in message:
            self._command_reply(message)

    def _notify_loaded(self):
        if self.selected_entry is None or self.loaded_entry != self.selected_entry:
            return
        self.load_timer.stop()
        for property_name in self.observed_properties:
            self._send(["get_property", property_name], f"property:{property_name}")
        self.loaded.emit()

    def _file_ended(self, message: dict):
        entry = message.get("playlist_entry_id")
        if entry == self.started_entry:
            self.started_entry = None
            self.loaded_entry = None
        if entry is None or entry != self.selected_entry:
            return
        self.selected_entry = None
        self.load_timer.stop()
        reason = message.get("reason")
        if reason == "eof":
            self.ended.emit()
        elif reason == "error":
            self._fail("无法播放这个地址。请检查链接是否有效，或换一个地址重试。", can_switch=True)

    def _command_reply(self, message: dict):
        request = self.requests.pop(message["request_id"], None)
        if request is None:
            return
        action, generation = request
        if generation != self.load_number:
            return
        success = message.get("error") == "success"
        if action == "load":
            data = message.get("data")
            entry = data.get("playlist_entry_id") if isinstance(data, dict) else None
            if success and isinstance(entry, int):
                self.selected_entry = entry
                self._notify_loaded()
            else:
                self._fail("播放器未能打开这个地址，请重试。", can_switch=True)
        elif action == "seek" and not success:
            self.seek_failed.emit("此次定位未成功，播放器仍可继续播放。")
        elif action.startswith("property:") and success and self.selected_entry is not None:
            if self.started_entry == self.selected_entry:
                self.property_changed.emit(action.removeprefix("property:"), message.get("data"))

    def _load_timed_out(self):
        self._send(["stop"])
        self._fail("视频加载超时，请重试或换一个地址。", can_switch=True)

    def _process_error(self, error):
        if error == QProcess.ProcessError.FailedToStart:
            self._fail("mpv 无法启动，请检查播放组件。")

    def _process_finished(self, *_):
        if not self.closing:
            self.socket.abort()
            self._fail("播放器已退出，点击播放可重新启动。")

    def _fail(self, message: str, *, can_switch: bool = False):
        self.retry.stop()
        self.load_timer.stop()
        self.load_number += 1
        self.selected_entry = None
        self.pending_load = None
        if not self.closing:
            self.failed.emit(message, can_switch)
