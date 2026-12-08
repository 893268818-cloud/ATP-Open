import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Thread
from unittest.mock import patch

from PySide6.QtCore import QCoreApplication, QEvent, QEventLoop, QObject, QTimer, QUrl, Signal
from PySide6.QtNetwork import QNetworkAccessManager

from keke_online import OnlineLine
from line_speed import LineSpeedRace, MediaSample, playlist_target, public_https
from media_catalog import MediaItem


class Resolver(QObject):
    ready = Signal(object, str)
    failed = Signal(str, bool)

    def open(self, item):
        self.ready.emit(item, item.address)

    def close(self):
        pass


class Sample(QObject):
    done = Signal(bool)
    jobs = {}

    def __init__(self, _network, parent):
        super().__init__(parent)
        self.stopped = False

    def open(self, url):
        self.jobs[url.path()] = self

    def stop(self):
        self.stopped = True


def line(name):
    episode = MediaItem("影片", "第2集", f"https://cdn.example.com/{name}", "", "online-episode")
    return OnlineLine(name, name, (episode,))


class LineSpeedTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = QCoreApplication.instance() or QCoreApplication([])

    def test_playlist_targets_are_complete_and_correct(self):
        self.assertEqual(playlist_target(b"#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=200\n720/stream.m3u8\n", False),
                         (True, "720/stream.m3u8"))
        self.assertEqual(playlist_target(b"#EXTM3U\n#EXTINF:5,\npart.ts", True), (False, "part.ts"))
        self.assertIsNone(playlist_target(b"#EXTM3U\n#EXTINF:5,\npa", False))
        self.assertFalse(public_https(QUrl("https://127.0.0.1/segment")))
        self.assertFalse(public_https(QUrl("http://cdn.example.com/segment")))
        self.assertTrue(public_https(QUrl("https://cdn.example.com/segment")))

    @patch("line_speed.public_https", return_value=True)
    def test_hls_sample_reads_segment_after_playlist(self, _allowed):
        requests = []
        responses = {
            "/playlist": ("application/vnd.apple.mpegurl", b"#EXTM3U\n#EXTINF:5,\nvideo.ts\n"),
            "/video.ts": ("video/mp2t", b"G" * 1024),
        }

        class Fixture(BaseHTTPRequestHandler):
            def do_GET(self):
                requests.append((self.path, self.headers.get("Range")))
                content_type, data = responses[self.path]
                self.send_response(206)
                self.send_header("Content-Type", content_type)
                self.send_header("Content-Length", str(len(data)))
                self.send_header("Content-Range", f"bytes 0-{len(data) - 1}/{len(data)}")
                self.end_headers()
                self.wfile.write(data)

            def log_message(self, *_):
                pass

        with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
            thread = Thread(target=server.serve_forever)
            thread.start()
            try:
                network = QNetworkAccessManager()
                probe = MediaSample(network)
                loop = QEventLoop()
                result = []
                probe.done.connect(result.append)
                probe.done.connect(loop.quit)
                timer = QTimer(loop)
                timer.setSingleShot(True)
                timer.timeout.connect(loop.quit)
                timer.start(5000)
                probe.open(QUrl(f"http://127.0.0.1:{server.server_port}/playlist"))
                loop.exec()
                timer.stop()
                probe.stop()
                self.assertEqual(result, [True])
                self.assertEqual([path for path, _ in requests], ["/playlist", "/video.ts"])
                self.assertTrue(all(header and header.startswith("bytes=0-") for _, header in requests))
            finally:
                server.shutdown()
                thread.join()

    @patch("line_speed.OnlinePlayback", Resolver)
    @patch("line_speed.MediaSample", Sample)
    def test_fastest_success_wins_and_user_cancellation_stops_late_results(self):
        race = LineSpeedRace()
        successes = []
        failures = []
        race.selected.connect(lambda selected, index, url: successes.append((selected.id, index, url)))
        race.unavailable.connect(lambda: failures.append(True))
        race.start([(line("slow"), 0), (line("broken"), 0), (line("fast"), 0)])
        Sample.jobs["/broken"].done.emit(False)
        Sample.jobs["/fast"].done.emit(True)
        self.assertTrue(Sample.jobs["/slow"].stopped)
        self.assertEqual(successes, [("fast", 0, "https://cdn.example.com/fast")])
        self.assertFalse(failures)
        race.start([(line("slow"), 0)])
        race.cancel()
        Sample.jobs["/slow"].done.emit(True)
        self.assertEqual(len(successes), 1)
        self.assertFalse(failures)
        race.start([(line("broken"), 0)])
        Sample.jobs["/broken"].done.emit(False)
        self.assertEqual(failures, [True])
        QCoreApplication.sendPostedEvents(None, QEvent.Type.DeferredDelete)
        Sample.jobs.clear()
