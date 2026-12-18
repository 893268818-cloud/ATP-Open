import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch
from urllib.parse import urlencode

import shiboken6
from PySide6.QtCore import QTimer
from PySide6.QtTest import QTest
import desktop
from atp_config import create_application
from keke_online import BASE_URL, OnlineDetails, OnlineLine, OnlineTitle, RecommendationShelf
from media_catalog import MediaItem
from online_playback import OnlinePlayback
from resume_store import ResumeStore
from tests.smoke_playback import local_hls, wait_for


def evaluate(window, script):
    results = []
    window.page.runJavaScript(script, results.append)
    wait_for(window, lambda: results, "Library page response")
    return results[0]


def click(window, selector):
    def click_when_ready():
        return evaluate(window,
            f"(() => {{ const button = document.querySelector({selector!r}); "
            "if (!button) return false; button.click(); return true; })()",
        )

    wait_for(window, click_when_ready, f"Library button {selector}")


def smoke(window, server, directory, address):
    videos = directory / "videos"
    videos.mkdir()
    local_video = videos / "本地样片.ts"
    shutil.copyfile(next(directory.glob("sample*.ts")), local_video)
    playlist = directory / "catalog.m3u"
    playlist.write_text(
        f"#EXTM3U\n#EXTINF:-1,Bridge Sample S01E01\n{address}\n"
        f"#EXTINF:-1,Bridge Sample S01E02\n{address}?episode=2\n",
        encoding="utf-8",
    )
    local_search = "/api/search?" + urlencode({"q": local_video.stem})
    hls_search = "/api/search?q=Bridge"

    click(window, '[data-nav="sources"]')
    with patch.object(desktop.QFileDialog, "getExistingDirectory", return_value=str(videos)):
        click(window, ".add-source .primary")
        wait_for(window, lambda: server.api("GET", local_search)["total"], "Folder indexed")
    with patch.object(desktop.QFileDialog, "getOpenFileName", return_value=(str(playlist), "")):
        click(window, ".add-source .ghost")
        wait_for(window, lambda: server.api("GET", hls_search)["total"], "M3U indexed")

    local_id = server.api("GET", local_search)["items"][0]["id"]
    window.page.runJavaScript(f"location.hash = '#/title/{local_id}'")
    click(window, ".cta .primary")
    wait_for(window, lambda: window.url == str(local_video) and window.playable and window.position > 0.25,
             "Local video playback from the library")
    print("Played a local video from the library.")
    window.show_library()

    title_id = server.api("GET", hls_search)["items"][0]["id"]
    window.page.runJavaScript(f"location.hash = '#/title/{title_id}'")
    click(window, ".ep-grid .ep")
    wait_for(window, lambda: window.url == address and window.playable and window.position > 0.25,
             "HLS playback from the library")
    print("Played an HLS episode from the library.")
    episode_id = window.episode["id"]
    window._seek(5000)
    wait_for(window, lambda: window.position > 10 and window.seek_target is None and not window.seeking,
             "HLS seek from the desktop player")
    window.pause_button.click()
    wait_for(window, lambda: window.paused, "Desktop pause")
    window.show_library()

    saved = server.api("GET", f"/api/episodes/{episode_id}")["resume"]
    assert 10 < saved < 18, saved
    click(window, ".cta .primary")
    wait_for(window, lambda: window.playable and window.position_known and abs(window.position - saved) < 2,
             "Resume from the library")
    window.next_button.click()
    wait_for(window, lambda: window.url == f"{address}?episode=2" and window.playable and window.position > 0.25,
             "Play the next episode")
    print(f"Desktop library imported and played local video and HLS, resumed at {saved:.2f}s, and switched episodes.")


def smoke_downloads(window, directory, address):
    """用真实本机 HTTP 链接验证 aria2、HLS 识别和文件保存。"""
    from atp_config import find_tool

    click(window, "#downloads:not([hidden])")
    wait_for(window, lambda: window.downloads and window.downloads.isVisible(), "Download panel")
    panel = window.downloads
    panel.directory = directory / "downloads"

    def download(url):
        panel.url.setText(url)
        panel.submit()
        job = panel.jobs[-1]
        wait_for(window, lambda: not job.working, "Download " + url)
        assert job.result, job.status.text()
        return job.result

    sample = next(directory.glob("sample*.ts"))
    direct = address.rsplit("/", 1)[0] + "/" + sample.name
    first = download(direct)
    second = download(direct)
    assert first != second and first.read_bytes() == second.read_bytes() == sample.read_bytes()
    extensionless = directory / "playlist"
    extensionless.write_bytes((directory / "sample.m3u8").read_bytes())
    video = download(address.rsplit("/", 1)[0] + "/playlist")
    probe = subprocess.check_output([
        find_tool("ffprobe"), "-v", "error", "-show_entries", "stream=codec_type:format=duration",
        "-of", "default=noprint_wrappers=1", str(video),
    ], text=True)
    assert "codec_type=video" in probe and "codec_type=audio" in probe and "duration=24." in probe, probe
    panel.close()
    print("aria2 downloaded identical HTTP bytes and preserved the first copy. Extensionless HLS produced a 24-second MKV with audio and video.")


def smoke_search_filters(window):
    titles = tuple(OnlineTitle(str(1000 + index), f"Filter fixture {index}",
                               category="动漫" if index < 25 else "电影") for index in range(27))
    with patch("server.main.search_titles", return_value=titles), \
         patch("server.main.online_details", return_value=OnlineDetails(titles[24], ())):
        window.page.runJavaScript("location.hash = '#/search?q=Filter'")
        wait_for(window, lambda: evaluate(window, """
            document.querySelector('.filter a[href$="kind=anime"] small')?.textContent === '25' &&
            document.querySelector('.filter a[href$="kind=movie"] small')?.textContent === '2'
        """), "Search categories count online results")
        click(window, '.filter a[href$="kind=anime"]')
        wait_for(window, lambda: evaluate(window, """
            document.querySelector('.filter a.on')?.textContent === '动漫25' &&
            document.querySelectorAll('.online-results .online-result').length === 12
        """), "Filter to the first page of anime")
        assert evaluate(window, r"""
            [...document.querySelectorAll('.search-pages a')].filter(a => /^\d+$/.test(a.textContent))
              .map(a => Number(a.textContent)).join(',') === '1,2,3'
        """)
        click(window, '.search-pages a[href$="page=3"]')
        wait_for(window, lambda: evaluate(window, """
            document.querySelector('.search-pages [aria-current="page"]')?.textContent === '3' &&
            document.querySelectorAll('.online-results .online-result').length === 1
        """), "Show the final page of the selected type")
        click(window, ".online-results .online-result")
        click(window, ".online-back")
        wait_for(window, lambda: evaluate(window, """
            document.querySelector('.search-pages [aria-current="page"]')?.textContent === '3' &&
            document.querySelector('.filter a.on')?.textContent === '动漫25'
        """), "Restore the search filter and page from online details")
        click(window, '.filter a[href$="kind=movie"]')
        wait_for(window, lambda: evaluate(window, """
            document.querySelector('.filter a.on')?.textContent === '电影2' &&
            document.querySelectorAll('.online-results .online-result').length === 2 &&
            !document.querySelector('.search-pages')
        """), "Switching type resets the page")
    with patch("server.main.search_titles", return_value=()):
        window.page.runJavaScript("location.hash = '#/search?" + urlencode({"q": "电影43"}) + "'")
        wait_for(window, lambda: evaluate(window, """
            document.querySelector('.results-head h1')?.textContent === '「电影43」的搜索结果' &&
            document.querySelector('.results-head .muted')?.textContent === '共 0 部' &&
            document.querySelector('#view .empty')?.textContent === '没有符合条件的影片'
        """), "Show the empty search result")
        assert evaluate(window, """
            [...document.querySelector('#view > div').childNodes]
              .every(node => node.nodeType !== Node.TEXT_NODE || !node.textContent.trim())
        """)
    print("Combined category counts, three numbered pages, and detail navigation verified.")


def smoke_online(window, address):
    window.show_library()
    title = "Bridge Archive"
    first = OnlineTitle("123", "Bridge Online")
    show = OnlineTitle("124", title, overview="A fixture synopsis.", tags=("2026",), director="Fixture Director")
    episodes = tuple(
        MediaItem(title, f"第{number}集", f"{BASE_URL}play/124-1-{number}.html", "", "online-episode",
                  f"online:124:episode:{number}")
        for number in (1, 2)
    )
    alternate = tuple(
        MediaItem(title, f"第{number}集", f"{BASE_URL}play/124-2-{number}.html", "Backup", "online-episode",
                  f"online:124:episode:{number}")
        for number in (1, 2)
    )
    partial = MediaItem(title, "第1集", f"{BASE_URL}play/124-3-1.html", "Partial", "online-episode", "online:124:episode:1")
    details = OnlineDetails(show, (OnlineLine("main", "Main", episodes), OnlineLine("backup", "Backup", alternate),
                                   OnlineLine("partial", "Partial", (partial,))))
    window.store.save(episodes[1].progress_key, 9.5)
    attempted = []
    fail_every_line = False

    def resolve_fixture(resolver, item):
        attempted.append(item.address)
        if fail_every_line or item.address == episodes[1].address:
            resolver.failed.emit("Fixture line failed.", True)
            return
        resolver.ready.emit(item, address + f"?episode={item.episode[1]}&line={item.source}")

    def type_keyword():
        window.page.runJavaScript("""
            search.input.focus(); search.input.value = 'Bridge';
            search.input.dispatchEvent(new Event('input', { bubbles: true }));
        """)
        wait_for(window, lambda: evaluate(window, """
            !document.querySelector('#suggest').hidden &&
            document.querySelectorAll('.suggest-item:not(.online-suggestion)').length === 1 &&
            document.querySelectorAll('.online-suggestion').length === 2
        """), "Combined local and online suggestions")

    with patch("server.main.search_titles", return_value=(first, show)) as search_online, \
         patch("server.main.online_details", return_value=details), \
         patch.object(OnlinePlayback, "open", resolve_fixture):
        type_keyword()
        assert evaluate(window, "document.querySelector('.online-suggestion mark').textContent") == "Bridge"
        window.page.runJavaScript("search.input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter' }));")
        wait_for(window, lambda: evaluate(window, """
            document.querySelectorAll('.online-results a').length === 2 && !!document.querySelector('#view .grid .card')
        """), "Enter opens combined results")
        type_keyword()
        window.page.runJavaScript("""
            for (let index = 0; index < 3; index++) {
              search.input.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown' }));
            }
        """)
        wait_for(window, lambda: evaluate(window, "!!document.querySelector('.online-preview')"), "Online search preview")
        assert "A fixture synopsis" in evaluate(window, "document.querySelector('.online-preview').innerText")
        window.page.runJavaScript("search.input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter' }));")
        wait_for(window, lambda: evaluate(window, "!!document.querySelector('.online-credits')"), "Online title details")
        assert evaluate(window, "location.hash.startsWith('#/online/124?')")
        assert "Fixture Director" in evaluate(window, "document.querySelector('.online-credits').innerText")
        assert "0:09" in evaluate(window, "document.querySelector('.online-title .ep:nth-child(2)').innerText")
        click(window, ".online-back")
        click(window, '.online-results a[href^="#/online/124?"]')
        wait_for(window, lambda: evaluate(window, "!!document.querySelector('.online-line-select')"), "Online lines offered")
        assert evaluate(window, "document.querySelector('.online-line-select').value === 'main'")
        evaluate(window, "document.querySelector('.online-download-picker select').value = '0'")
        click(window, ".online-download-picker button")
        wait_for(window, lambda: window.downloads and window.downloads.url.text().startswith(address),
                 "Selected online episode opens in the download window")
        assert attempted == [episodes[0].address]
        assert window.downloads.url.text() == address + "?episode=1&line="
        assert window.stack.currentIndex() == 0
        window.downloads.close()
        attempted.clear()
        click(window, ".online-title .ep:nth-child(2)")
        wait_for(window, lambda: window.url == address + "?episode=2&line=Backup" and window.playable and window.position > 8,
                 "Automatically switch after an online line failure and resume the same episode")
        assert attempted == [episodes[1].address, alternate[1].address], attempted
        window._seek(6500)
        wait_for(window, lambda: window.checkpoint is not None and window.checkpoint > 14,
                 "Advance the checkpoint before manually switching lines")
        window.pause_button.click()
        wait_for(window, lambda: window.paused, "Pause before switching lines")
        window.auto_line_button.setChecked(False)
        window.line_menu.aboutToShow.emit()
        assert not any(action.text() == "Partial" for action in window.line_menu.actions())
        main_action = next(action for action in window.line_menu.actions() if action.text() == "Main")
        main_action.trigger()
        wait_for(window, lambda: window.placeholder.text() == "播放未能开始", "Do not auto-switch when disabled")
        assert attempted[-1] == episodes[1].address and len(attempted) == 3
        window.line_menu.aboutToShow.emit()
        next(action for action in window.line_menu.actions() if action.text() == "Backup").trigger()
        wait_for(window, lambda: window.url == address + "?episode=2&line=Backup" and window.playable and window.paused
                 and window.position > 14, "Manually recover the same episode, checkpoint and pause state")
        window.prev_button.click()
        wait_for(window, lambda: window.url == address + "?episode=1&line=Backup" and window.playable and window.position > 0.25,
                 "Play previous online episode on the same line")
        window.show_library()
        wait_for(window, lambda: evaluate(window, "document.querySelector('.online-line-select')?.value === 'backup'"),
                 "Returning from playback retains the selected line")
        fail_every_line = True
        window.auto_line_button.setChecked(True)
        first_attempt = len(attempted)
        click(window, ".online-title .ep:nth-child(2)")
        wait_for(window, lambda: window.placeholder.text() == "播放未能开始", "Stop after trying each matching line")
        assert attempted[first_attempt:] == [alternate[1].address, episodes[1].address]
        search_online.assert_called_with("Bridge")
    print("Recovered a failed line automatically and manually, resumed the same episode, and kept the new line on episode change.")


def smoke_discovery(window):
    films = tuple(OnlineTitle(str(index), f"Movie {index}", overview="Movie synopsis") for index in range(1, 10))
    anime = OnlineTitle("10", "Anime fixture", overview="Anime synopsis")
    feeds = {
        "home": (RecommendationShelf("近期热门电影", "movies", films),),
        "anime": (RecommendationShelf("日本动漫", "anime", (anime,)),),
    }
    with patch("server.main.recommendations", side_effect=feeds.__getitem__), \
         patch("server.main.online_details", return_value=OnlineDetails(anime, ())):
        click(window, ".spotlight-pick:nth-child(2)")
        assert evaluate(window, "document.querySelector('.spotlight-copy h1').textContent") == "Movie 2"
        assert evaluate(window, "document.querySelectorAll('.recommendation-card').length") == 6
        click(window, '[data-nav="anime"]')
        click(window, ".browse-anime .recommendation-card")
        wait_for(window, lambda: evaluate(window, "!!document.querySelector('.online-detail-card')"), "Recommended title details")
        assert evaluate(window, "document.querySelector('.online-detail-card h1').textContent") == anime.name
        assert evaluate(window, "document.querySelector('.online-unavailable a').href") == f"{BASE_URL}detail/{anime.id}.html"
        assert evaluate(window, "!document.querySelector('.online-episodes')")
        click(window, ".online-back")
        wait_for(window, lambda: evaluate(window, "!!document.querySelector('.browse-anime .recommendation-card')"), "Back to anime recommendations")
    print("Switched homepage movie picks, opened an anime recommendation, and returned to its category.")


def smoke_mac_auto_line(window, address):
    """较快的线路先起播，持续缓冲后从同一位置换到备用线路。"""
    window.show_library()
    title = OnlineTitle("125", "Automatic Line Sample")
    lines = tuple(
        OnlineLine(name, name, (MediaItem(
            title.name, "第1集", f"{BASE_URL}play/{title.id}-{index}-1.html",
            name, "online-episode", f"online:{title.id}:episode:1",
        ),))
        for index, name in enumerate(("slow", "fast", "other", "fourth"), 1)
    )
    delays = {"slow": 180, "fast": 30, "other": 400, "fourth": 600}
    attempts = []

    def resolve(resolver, item):
        attempts.append(item.source)
        QTimer.singleShot(delays[item.source], resolver, lambda: resolver.ready.emit(item, address + "?" + item.source))

    window.online_details = OnlineDetails(title, lines)
    window.auto_line_button.setChecked(True)
    assert window.buffer_switch_timer.interval() == 10_000
    with patch.object(OnlinePlayback, "open", resolve):
        window.play_online_episode(lines[0], 0)
        wait_for(window, lambda: window.url == address + "?fast" and window.playable and window.position > 1,
                 "Play the fastest validated line without waiting for slower lines")
        assert attempts == ["slow", "fast", "other"], attempts
        assert not window.online_probes
        window.pause_button.click()
        wait_for(window, lambda: window.paused, "Pause before simulating buffering")
        window._property_changed("paused-for-cache", True)
        assert not window.buffer_switch_timer.isActive()
        window._property_changed("paused-for-cache", False)
        window.pause_button.click()
        wait_for(window, lambda: not window.paused, "Resume before triggering buffering")
        checkpoint = window.checkpoint
        assert checkpoint is not None and checkpoint > 0
        window.buffer_switch_timer.setInterval(100)
        try:
            window._property_changed("paused-for-cache", True)
            wait_for(window, lambda: window.url == address + "?slow" and window.playable
                     and window.position >= checkpoint, "Switch during buffering and resume at the checkpoint")
            assert attempts[3:] == ["slow", "other", "fourth"], attempts
        finally:
            window.buffer_switch_timer.setInterval(10_000)
            window.show_library()
    print("Mac automatic lines: fastest startup, no switch while paused, and same-episode recovery verified.")


def main():
    application = create_application()
    application.setQuitOnLastWindowClosed(False)
    with tempfile.TemporaryDirectory(dir=desktop.DATA) as scratch:
        directory = Path(scratch)
        with patch.object(desktop, "DATA", directory), patch.dict(os.environ, {"HLS_DATA_DIR": scratch}):
            with local_hls(directory) as address:
                server = desktop.EmbeddedServer()
                server.start()
                window = desktop.DesktopWindow(ResumeStore(directory / "progress.sqlite3"), server)
                window.show()
                try:
                    smoke_discovery(window)
                    with patch("server.main.recommendations", return_value=()):
                        smoke_search_filters(window)
                        smoke(window, server, directory, address)
                        smoke_online(window, address)
                        if sys.platform == "darwin":
                            smoke_mac_auto_line(window, address)
                            window.show_library()
                            smoke_downloads(window, directory, address)
                except RuntimeError:
                    results = []
                    window.page.runJavaScript(
                        "JSON.stringify([location.href, document.querySelector('#view')?.innerText])", results.append,
                    )
                    wait_for(window, lambda: results, "Library page error details")
                    print(f"Library page at failure: {results[0]!r}")
                    raise
                finally:
                    window.close()
                    shiboken6.delete(window)
                    server.stop()
                    QTest.qWait(100)


if __name__ == "__main__":
    main()
