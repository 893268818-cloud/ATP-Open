import ATPCore
import Foundation
import XCTest

final class ATPCoreTests: XCTestCase {
    func testDetectLinkKind() {
        XCTAssertEqual(detectLinkKind("https://cdn.example.com/a/index.m3u8?token=1"), .hls)
        XCTAssertEqual(detectLinkKind("https://cdn.example.com/movie.mp4"), .file)
        XCTAssertEqual(detectLinkKind("magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567"), .magnet)
        XCTAssertEqual(detectLinkKind("magnet:?xt=urn:btih:invalid"), .invalid)
        XCTAssertEqual(detectLinkKind("https://cdn.example.com/bad url.m3u8"), .invalid)
        XCTAssertEqual(detectLinkKind("javascript:alert(1)"), .invalid)
    }

    func testSafeFilenameAndClock() {
        XCTAssertEqual(safeFilename("猎魔人: 第01集/4K?"), "猎魔人_ 第01集_4K_")
        XCTAssertEqual(safeFilename("   ...  "), "视频")
        XCTAssertEqual(formatClock(0), "00:00")
        XCTAssertEqual(formatClock(75), "01:15")
        XCTAssertEqual(formatClock(3665), "01:01:05")
    }

    func testValidOnlineEpisodeURLAndProbeScoreComparison() {
        XCTAssertTrue(isValidOnlineEpisodeURL("https://www.kkys20.com/play/12345-1-2.html"))
        XCTAssertFalse(isValidOnlineEpisodeURL("http://www.kkys20.com/play/12345-1-2.html"))
        XCTAssertFalse(isValidOnlineEpisodeURL("https://evil.example/play/12345-1-2.html"))
        XCTAssertFalse(isValidOnlineEpisodeURL("https://www.kkys20.com/detail/12345.html"))

        XCTAssertEqual(compareProbeScores([1, 4, 800, -300, 0], [1, 4, 500, -200, 1]), .orderedDescending)
        XCTAssertEqual(compareProbeScores([1, 2, 1000, -100, 0], [1, 4, 200, -400, 0]), .orderedAscending)
    }

    func testLegacyIniMigration() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("atp-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let iniURL = tmpDir.appendingPathComponent("player.ini")
        let iniText = """
        [online]
        auto_line=false
        skip_ads=true

        [player]
        volume=78
        muted=true
        marquee_mode=auto_crop
        """
        try iniText.write(to: iniURL, atomically: true, encoding: .utf8)

        let suiteName = "app.atp.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = PlayerSettings(defaults: defaults, prefix: "test.", legacyIniURL: iniURL)
        XCTAssertEqual(settings.volume, 78)
        XCTAssertTrue(settings.muted)
        XCTAssertFalse(settings.autoLine)
        XCTAssertTrue(settings.skipAds)
        XCTAssertEqual(settings.marqueeMode, "auto_crop")
    }

    func testHUDAutoHideRulesAndJitterGuard() {
        let playing = HUDAutoHideState(
            inPlayer: true, playable: true, paused: false,
            sliderDragging: false, menuOpen: false, pointerOverHUD: false
        )
        XCTAssertTrue(playing.shouldScheduleTimer)
        XCTAssertTrue(playing.canHideNow)

        var hovering = playing
        hovering.pointerOverHUD = true
        XCTAssertTrue(hovering.shouldScheduleTimer)
        XCTAssertFalse(hovering.canHideNow)

        var paused = playing
        paused.paused = true
        XCTAssertFalse(paused.shouldScheduleTimer)
        XCTAssertFalse(paused.canHideNow)

        XCTAssertFalse(shouldRevealHUDOnPointerMove(
            previousX: 100, previousY: 100, currentX: 101, currentY: 101,
            hudVisible: false, secondsSinceHidden: 1.0
        ))
        XCTAssertFalse(shouldRevealHUDOnPointerMove(
            previousX: 100, previousY: 100, currentX: 120, currentY: 100,
            hudVisible: false, secondsSinceHidden: 0.05
        ))
        XCTAssertTrue(shouldRevealHUDOnPointerMove(
            previousX: 100, previousY: 100, currentX: 120, currentY: 100,
            hudVisible: false, secondsSinceHidden: 0.30
        ))
    }

    func testDecodeOnlineDetailsWithoutExplicitLabelField() throws {
        let json = """
        {
          "title": {"id": "99", "name": "测试电影", "poster": ""},
          "lines": [{
            "id": "l1",
            "name": "4K线路",
            "quality_hint": 4,
            "episodes": [{
              "title": "测试电影",
              "episode": "1080P",
              "address": "https://www.kkys20.com/play/99-1-1.html",
              "source": "在线",
              "kind": "online-episode",
              "progress_key": "keke:99:1",
              "previous_addresses": []
            }]
          }]
        }
        """
        let details = try JSONDecoder().decode(OnlineDetailsPayload.self, from: Data(json.utf8))
        XCTAssertEqual(details.lines.first?.episodes.first?.label, "测试电影 · 1080P")
    }

    func testMatchBackupEpisodesForSingleEpisodeMovie() throws {
        let json = """
        {
          "title": {"id": "431957", "name": "以他人之名", "poster": ""},
          "lines": [
            {"id": "l1", "name": "4K", "quality_hint": 4, "episodes": [{"title": "以他人之名", "episode": "1080P", "address": "https://www.kkys20.com/play/431957-35-1.html", "source": "在线", "kind": "online-episode", "progress_key": "", "previous_addresses": []}]},
            {"id": "l2", "name": "大陆专用", "quality_hint": 1, "episodes": [{"title": "以他人之名", "episode": "HD中字", "address": "https://www.kkys20.com/play/431957-43-1.html", "source": "在线", "kind": "online-episode", "progress_key": "", "previous_addresses": []}]},
            {"id": "l3", "name": "SLL线路", "quality_hint": 1, "episodes": [{"title": "以他人之名", "episode": "正片", "address": "https://www.kkys20.com/play/431957-42-1.html", "source": "在线", "kind": "online-episode", "progress_key": "", "previous_addresses": []}]}
          ]
        }
        """
        let details = try JSONDecoder().decode(OnlineDetailsPayload.self, from: Data(json.utf8))
        let backups = matchBackupEpisodes(details: details, currentLine: details.lines[0], currentIndex: 0)
        XCTAssertEqual(backups.map { $0.line.id }, ["l2", "l3"])
    }
}
