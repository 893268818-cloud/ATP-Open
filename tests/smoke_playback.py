import subprocess
import sys
import tempfile
import threading
import time
from contextlib import contextmanager
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from PySide6.QtCore import QCoreApplication, QEvent, QPoint, Qt
from PySide6.QtTest import QTest
from app import DEFAULT_MPV, ROOT, PlayerWindow
from atp_config import create_application
from resume_store import ResumeStore


class FixtureHandler(SimpleHTTPRequestHandler):
    def log_message(self, *_):
        pass


@contextmanager
def local_hls(directory):
    if sys.platform == "darwin":
        from atp_config import find_tool

        ffmpeg = find_tool("ffmpeg")
        if not ffmpeg:
            raise RuntimeError("本地 HLS 播放测试需要 FFmpeg。")
        command = [
            ffmpeg, "-nostdin", "-v", "error",
            "-f", "lavfi", "-i", "testsrc2=size=160x90:rate=12:duration=24",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=24",
            "-c:v", "libx264", "-preset", "ultrafast", "-g", "12", "-c:a", "aac", "-f", "hls",
            "-hls_time", "4", "-hls_list_size", "0", "-hls_playlist_type", "vod",
            str(directory / "sample.m3u8"),
        ]
    else:
        command = [
            str(DEFAULT_MPV.with_suffix(".com")), "--no-config", "--really-quiet",
            "--of=hls", "--ofopts=hls_time=4,hls_list_size=0,hls_playlist_type=vod",
            "--ovc=libx264", "--ovcopts=preset=ultrafast,g=12", "--oac=aac",
            f"--o={directory / 'sample.m3u8'}",
            "av://lavfi:testsrc2=size=160x90:rate=12:duration=24[out0];"
            "sine=frequency=440:sample_rate=48000:duration=24[out1]",
        ]
    subprocess.run(command, check=True, timeout=45)
    handler = partial(FixtureHandler, directory=str(directory))
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        try:
            yield f"http://127.0.0.1:{server.server_port}/sample.m3u8"
        finally:
            server.shutdown()
            thread.join()


def wait_for(window, predicate, action, *, timeout=25):
    deadline = time.monotonic() + timeout
    while not predicate():
        if time.monotonic() >= deadline:
            raise RuntimeError(
                f"{action} timed out: {window.status.text()} "
                f"(position {window.position:.2f}, duration {window.duration:.2f})"
            )
        QTest.qWait(50)


@contextmanager
def player_window(database):
    window = PlayerWindow(ResumeStore(database))
    window.show()
    try:
        yield window
    finally:
        window.close()
        QCoreApplication.sendPostedEvents(None, QEvent.Type.DeferredDelete)


def check_mpv_properties(window, **expected):
    properties = {}

    def record(name, value):
        if name in expected:
            properties[name] = value

    window.player.property_changed.connect(record)
    try:
        for name in expected:
            window.player._send(["get_property", name], f"property:{name}")
        wait_for(window, lambda: properties == expected, f"mpv properties {expected}")
    finally:
        window.player.property_changed.disconnect(record)


def smoke(directory):
    database = directory / "test.sqlite3"
    with local_hls(directory) as address:
        playlist = directory / "catalog.m3u"
        playlist.write_text(
            f"#EXTM3U\n#EXTINF:-1,测试剧 第1集\n{address}\n"
            f"#EXTINF:-1,测试剧 第2集\n{address}?episode=2\n",
            encoding="utf-8",
        )

        with player_window(database) as window:
            window.catalog.add_playlist(str(playlist))
            window.library.query.setText("测试剧")
            window.library.query.returnPressed.emit()
            wait_for(window, lambda: window.library.results.count() == 2, "Title search")
            window.library.results.setCurrentRow(0)
            window.library.play_button.click()
            wait_for(window, lambda: window.url == address and window.playable and window.progress.isEnabled()
                     and window.position > 0.25, "HLS playback")

            window.volume_slider.setValue(23)
            check_mpv_properties(window, volume=23, mute=False, speed=1.0)
            window.mute_button.click()
            check_mpv_properties(window, volume=23, mute=True)
            window.volume_slider.setValue(34)
            check_mpv_properties(window, volume=34, mute=False)
            window.mute_button.click()

            speed = next(action for action in window.speed_button.menu().actions() if action.data() == 1.75)
            speed.trigger()
            assert speed.isChecked() and window.speed_button.text() == "倍速 1.75×"
            check_mpv_properties(window, speed=1.75)

            slider = window.progress
            left = Qt.MouseButton.LeftButton
            center = slider.height() // 2
            QTest.mousePress(slider, left, pos=QPoint(8, center))
            halfway = QPoint(slider.width() // 2, center)
            QTest.mouseMove(slider, halfway)
            QTest.mouseRelease(slider, left, pos=halfway)
            wait_for(window, lambda: window.position > 10 and window.seek_target is None
                     and not window.seeking, "HLS slider seek")
            window.pause_button.click()
            wait_for(window, lambda: window.paused, "HLS pause")

        saved = ResumeStore(database).position(address)
        if not 10 <= saved < 18:
            raise RuntimeError(f"Unexpected saved position: {saved:.2f}")

        with player_window(database) as window:
            window.address.setText(address)
            window.open_button.click()
            wait_for(window, lambda: window.playable and window.position_known
                     and abs(window.position - saved) < 2, "Resume via pasted address")
            assert window.volume_slider.value() == 34 and window.mute_button.isChecked()
            assert window.speed_button.text() == "倍速 1.75×"
            check_mpv_properties(window, volume=34, mute=True, speed=1.75)
            resumed = window.position
        print(f"HLS playback, audio controls, speed, seek, pause and resume passed ({saved:.2f}s -> {resumed:.2f}s).")


def main():
    application = create_application()
    application.setQuitOnLastWindowClosed(False)
    data = ROOT / "data"
    data.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=data) as scratch:
        smoke(Path(scratch))


if __name__ == "__main__":
    main()
