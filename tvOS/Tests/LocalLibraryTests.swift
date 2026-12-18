import CoreText
import Libass
import Libmpv
import SwiftUI
import UIKit
import XCTest
@testable import ATPTV

final class LocalLibraryTests: XCTestCase {

    private func makeEntry(
        relPath: String,
        size: Int64 = 2_000_000_000,
        subtitles: [LocalSubtitleFile] = []
    ) -> LocalFileEntry {
        let name = (relPath as NSString).lastPathComponent
        return LocalFileEntry(
            rawSharePath: "Video/\(relPath)",
            normalizedRelativePath: relPath.precomposedStringWithCanonicalMapping,
            fileName: name.precomposedStringWithCanonicalMapping,
            size: size,
            modifiedAt: Date(timeIntervalSince1970: 1_760_000_000),
            sidecarSubtitles: subtitles
        )
    }

    // MARK: - 1. EVA Infuse 漏刮案例解析（含 macOS NFD 拆分假名）

    func testParsesBothInfuseMissedEVAFilesIntoDistinctRevivalParts() {
        let part1 = makeEntry(
            relPath: "acg/EVA/Old Film (3 sets 6 episode)_BDrip_1080P_x264_aac_dub jpn sub chs,eng/劇場版 REVIVAL OF EVANGELION 1 「Air」 (BD 1920x1080 x264 AAC).mp4"
        )
        // 故意保留 macOS NFD 分解字符：こ + \u{3099}
        let nfdName = "第26話 「まこ\u{3099}ころを、君に」 (BD 1920x1080 x264 AACx2).mp4"
        let part2 = makeEntry(
            relPath: "acg/EVA/Old Film (3 sets 6 episode)_BDrip_1080P_x264_aac_dub jpn sub chs,eng/\(nfdName)"
        )
        let full1997 = makeEntry(
            relPath: "acg/EVA/Old Film (3 sets 6 episode)_BDrip_1080P_x264_aac_dub jpn sub chs,eng/新世纪福音战士剧场版：Air／真心为你 (1997).mp4"
        )

        let cue1 = MediaNameParser.parse(entry: part1)
        let cue2 = MediaNameParser.parse(entry: part2)
        let cue1997 = MediaNameParser.parse(entry: full1997)

        XCTAssertEqual(cue1.kindHint, .movie)
        XCTAssertEqual(cue1.specialPart?.groupKey, "eva-revival-1998")
        XCTAssertEqual(cue1.specialPart?.partIndex, 1)
        XCTAssertEqual(cue1.specialPart?.tmdbMovieIDHint, 54270)

        XCTAssertEqual(cue2.kindHint, .movie)
        XCTAssertEqual(cue2.specialPart?.groupKey, "eva-revival-1998")
        XCTAssertEqual(cue2.specialPart?.partIndex, 2)
        XCTAssertEqual(cue2.specialPart?.tmdbMovieIDHint, 54270)
        XCTAssertEqual(cue2.specs.audioSummary, "AAC 双音轨")

        // 1997 完整版不能误归到 1998 Revival 分段
        XCTAssertNil(cue1997.specialPart)
        XCTAssertEqual(cue1997.kindHint, .movie)
        XCTAssertEqual(cue1997.year, 1997)
    }

    // MARK: - 2. 无片名剧集向上回溯目录、罗马数字电影防误判、特别篇识别

    func testParsesAncestorFolderAndRomanNumeralMoviesCorrectly() {
        let superWings = makeEntry(relPath: "acg/超级飞侠/Season 10/S10E04.mp4")
        let swCue = MediaNameParser.parse(entry: superWings)
        XCTAssertEqual(swCue.kindHint, .series)
        XCTAssertEqual(swCue.season, 10)
        XCTAssertEqual(swCue.episode, 4)
        XCTAssertTrue(swCue.queryCandidates.contains("超级飞侠"))

        let evaTV = makeEntry(relPath: "acg/EVA/Remake TV (26+4 episode)_BDrip_1080P_h264_flac_dub jpn sub chs,eng/S01E01 使徒、襲来 (H264 1440x1080 FLAC[5.1ch／2ch])[066A7AEB].mkv")
        let evaCue = MediaNameParser.parse(entry: evaTV)
        XCTAssertEqual(evaCue.kindHint, .series)
        XCTAssertEqual(evaCue.season, 1)
        XCTAssertEqual(evaCue.episode, 1)
        XCTAssertTrue(evaCue.queryCandidates.contains("新世纪福音战士"))
        XCTAssertEqual(evaCue.specs.audioSummary, "FLAC 5.1")

        let tatami = makeEntry(relPath: "acg/四叠半时光机/S01E01.JAPANESE.1080p.HD中字[66影视www.66Ys.Co].mp4")
        let tatamiCue = MediaNameParser.parse(entry: tatami)
        XCTAssertEqual(tatamiCue.kindHint, .series)
        XCTAssertTrue(tatamiCue.queryCandidates.contains("四叠半时光机布鲁斯"))

        // 电影罗马数字 Star Wars Episode IV 必须保持为电影而非剧集第 4 集
        let sw4 = makeEntry(relPath: "movie/星球大战/Star.Wars.Episode.IV.A.New.Hope.1977.2160p.UHD.BluRay.x265-DEPTH/Star.Wars.Episode.IV.A.New.Hope.1977.2160p.UHD.BluRay.x265-DEPTH.mkv")
        let sw4Cue = MediaNameParser.parse(entry: sw4)
        XCTAssertEqual(sw4Cue.kindHint, .movie)
        XCTAssertNil(sw4Cue.episode)
        XCTAssertEqual(sw4Cue.year, 1977)
        XCTAssertEqual(sw4Cue.specs.resolution, "4K")

        // 同目录下的欧比旺必须识别为剧集
        let obiWan = makeEntry(relPath: "movie/星球大战/欧比旺.第一季.2022.EP01-06/Obi-Wan Kenobi S01E01.HD1080P.X264.AAC.English.CHS-ENG.BDYS.mp4")
        let obiCue = MediaNameParser.parse(entry: obiWan)
        XCTAssertEqual(obiCue.kindHint, .series)
        XCTAssertEqual(obiCue.season, 1)
        XCTAssertEqual(obiCue.episode, 1)

        // OAD 归入特别篇（Season 0）
        let aotOAD = makeEntry(relPath: "acg/进击的巨人OAD/进击的巨人 S00E17[BeanSub][Shingeki_no_Kyojin][OAD][06][GB][480P][x264_AAC].mp4")
        let aotCue = MediaNameParser.parse(entry: aotOAD)
        XCTAssertEqual(aotCue.kindHint, .series)
        XCTAssertEqual(aotCue.season, 0)
        XCTAssertEqual(aotCue.episode, 17)
    }

    // MARK: - 3. 外挂字幕关联与花絮过滤

    func testMatchesExactAndFallbackSidecarSubtitles() {
        let sub1 = LocalSubtitleFile(
            rawPath: "Video/movie/谍影重重/谍影重重4/The.Bourne.Legacy.2012.2160p.BluRay.REMUX.HEVC.DTS-X.7.1-FGT.mkv.ass",
            normalizedRelativePath: "movie/谍影重重/谍影重重4/The.Bourne.Legacy.2012.2160p.BluRay.REMUX.HEVC.DTS-X.7.1-FGT.mkv.ass",
            fileName: "The.Bourne.Legacy.2012.2160p.BluRay.REMUX.HEVC.DTS-X.7.1-FGT.mkv.ass",
            format: "ass",
            languageLabel: "外挂 ASS",
            size: 200_000
        )
        let matchedBourne = SMBClient.matchSidecarSubtitles(
            videoFileName: "The.Bourne.Legacy.2012.2160p.BluRay.REMUX.HEVC.DTS-X.7.1-FGT.mkv",
            subtitlesInSameDir: [sub1],
            totalVideosInDir: 1
        )
        XCTAssertEqual(matchedBourne.count, 1)

        // 压制组名称略有不同的单视频目录字幕兜底（暗夜狼人实测案例）
        let werewolfSub = LocalSubtitleFile(
            rawPath: "Video/movie/暗夜狼人/Werewolf.By.Night.2022.1080p.WEBRip.x264.AAC5.1-[YTS.MX]ChsEng.ass",
            normalizedRelativePath: "movie/暗夜狼人/Werewolf.By.Night.2022.1080p.WEBRip.x264.AAC5.1-[YTS.MX]ChsEng.ass",
            fileName: "Werewolf.By.Night.2022.1080p.WEBRip.x264.AAC5.1-[YTS.MX]ChsEng.ass",
            format: "ass",
            languageLabel: "中英双字",
            size: 40_000
        )
        let matchedWerewolf = SMBClient.matchSidecarSubtitles(
            videoFileName: "Werewolf.By.Night.2022.DV.2160p.WEB.h265-KOGi.mkv",
            subtitlesInSameDir: [werewolfSub],
            totalVideosInDir: 1
        )
        XCTAssertEqual(matchedWerewolf.count, 1)
        XCTAssertEqual(werewolfSub.languageLabel, "中英双字")

        XCTAssertTrue(SMBClient.isIgnoredExtraVideo(fileName: "NCOP01.mkv", size: 80_000_000))
        XCTAssertTrue(SMBClient.isIgnoredExtraVideo(fileName: "BD_Menu_01.mkv", size: 25_000_000))
        XCTAssertFalse(SMBClient.isIgnoredExtraVideo(fileName: "Dune.2021.2160p.BluRay.REMUX.mkv", size: 88_000_000_000))
    }

    // MARK: - 4. HTTP Byte Range 解析与双层持久化预算

    func testByteRangeParserHandlesStandardAndSuffixRanges() {
        XCTAssertEqual(SMBStreamingProxy.parseByteRange(header: "bytes=0-1023", totalSize: 10_000), 0...1023)
        XCTAssertEqual(SMBStreamingProxy.parseByteRange(header: "bytes=4096-", totalSize: 10_000), 4096...9999)
        XCTAssertEqual(SMBStreamingProxy.parseByteRange(header: "bytes=-512", totalSize: 10_000), 9488...9999)
        XCTAssertNil(SMBStreamingProxy.parseByteRange(header: "bytes=20000-", totalSize: 10_000))
    }

    func testDualLayerPersistenceSurvivesCacheEvictionWithinUserDefaultsBudget() {
        let suiteName = "atp.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempCache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempCache) }

        let store = LocalLibraryStore(defaults: defaults, durableKey: "test.durable", cacheDirectory: tempCache)
        var durable = store.loadDurableState()
        durable.nasConfig = NASShareConfig(displayName: "LEXAR_M1_9B88", host: "192.168.3.5", shareName: "DISK0", rootPath: "Video", username: "admin")

        // 模拟写入 1,200 集观看进度，确认压缩后远低于 240 KB 预算
        for i in 0..<1200 {
            let key = String(format: "acg/超级飞侠/Season %d/S01E%02d.mp4", i / 100 + 1, i % 100 + 1)
            store.updateWatchState(
                LocalWatchState(positionSeconds: Double(i % 900), durationSeconds: 1400, isWatched: i % 3 == 0, updatedAt: Date()),
                for: key,
                in: &durable
            )
        }
        let encodedBytes = store.saveDurableState(durable)
        XCTAssertLessThan(encodedBytes, LocalLibraryStore.durableBudgetBytes)

        // 模拟系统清理 Caches 目录后重新实例化 Store，确认永久观看进度与 NAS 配置完好无损
        try? FileManager.default.removeItem(at: tempCache)
        let reopened = LocalLibraryStore(defaults: defaults, durableKey: "test.durable", cacheDirectory: tempCache)
        let loaded = reopened.loadDurableState()
        XCTAssertEqual(loaded.nasConfig?.host, "192.168.3.5")
        XCTAssertEqual(loaded.watchStates.count, 1200)
        let sample = reopened.watchState(for: "acg/超级飞侠/Season 1/S01E01.mp4", in: loaded)
        XCTAssertEqual(sample?.isWatched, true)
    }

    func testWatchedThresholdAndContinueWatching() {
        XCTAssertTrue(LocalWatchState.shouldMarkWatched(position: 2300, duration: 2500)) // 92%
        XCTAssertTrue(LocalWatchState.shouldMarkWatched(position: 5300, duration: 5400)) // 剩余 100s <= 120s
        XCTAssertFalse(LocalWatchState.shouldMarkWatched(position: 600, duration: 2500))
    }

    // MARK: - 5. 实网刮削端到端验证（内置 TMDB + Bangumi，含 EVA 两部漏刮与跨目录万神殿合并）

    func testLiveScrapingMatchesBothEVAFilesAndMergesCrossFolderPantheon() async {
        let key = MetadataScraper.resolvedTMDBKey()
        guard !key.isEmpty else {
            // CI 无本地 Secrets.xcconfig 时跳过实网 TMDB 用例
            return
        }

        let files: [LocalFileEntry] = [
            makeEntry(relPath: "acg/EVA/Old Film (3 sets 6 episode)_BDrip_1080P_x264_aac_dub jpn sub chs,eng/劇場版 REVIVAL OF EVANGELION 1 「Air」 (BD 1920x1080 x264 AAC).mp4"),
            makeEntry(relPath: "acg/EVA/Old Film (3 sets 6 episode)_BDrip_1080P_x264_aac_dub jpn sub chs,eng/第26話 「まこ\u{3099}ころを、君に」 (BD 1920x1080 x264 AACx2).mp4"),
            makeEntry(relPath: "acg/EVA/Old Film (3 sets 6 episode)_BDrip_1080P_x264_aac_dub jpn sub chs,eng/新世纪福音战士剧场版：Air／真心为你 (1997).mp4"),
            makeEntry(relPath: "acg/pantheon/pantheon.s01e01.1080p.web.h264-glhf.chs.eng.mp4"),
            makeEntry(relPath: "acg/万神殿 第二季/Pantheon.S02E01.The.Gods.Have.Not.Died.In.Vain.1080p.AMZN.WEB-DL.DD5.1.H.264-playWEB.mkv"),
            makeEntry(relPath: "movie/沙丘Dune.2021.2160p.BluRay/Dune.2021.2160p.BluRay.REMUX.HEVC.DTS-HD.MA.TrueHD.7.1.Atmos-FGT.mkv")
        ]

        let (items, unmatched) = await MetadataScraper.shared.scrapeLibrary(
            files: files,
            overrides: [:],
            tmdbKeyOverride: key
        ) { _, _, _ in }

        XCTAssertTrue(unmatched.isEmpty, "实测片库样例不应出现未匹配文件: \(unmatched.map(\.fileName))")

        // 1) 两部 EVA Revival 分段合并到 1998《复兴》并保留两段清晰标注
        let revival = items.first { $0.tmdbID == 54270 }
        XCTAssertNotNil(revival, "应命中 1998 REVIVAL OF EVANGELION (TMDB 54270)")
        XCTAssertEqual(revival?.allEpisodes.count, 2)
        XCTAssertEqual(revival?.allEpisodes.first?.partLabel, "第 1 段 · Air")
        XCTAssertEqual(revival?.allEpisodes.last?.partLabel, "第 2 段 · 真心为你")
        XCTAssertNotNil(revival?.posterURL)
        XCTAssertNotNil(revival?.backdropURL)

        // 2) 1997 完整版《Air/真心为你》独立存在不冲突
        let eoe1997 = items.first { $0.tmdbID == 18491 }
        XCTAssertNotNil(eoe1997, "1997 完整版应独立命中 TMDB 18491")

        // 3) 跨中英文文件夹的万神殿 S1 + S2 合并为同一张海报卡片
        let pantheon = items.first { $0.tmdbID == 195339 }
        XCTAssertNotNil(pantheon, "万神殿应命中 TMDB TV 195339")
        XCTAssertEqual(pantheon?.seasons.count, 2)
        XCTAssertEqual(pantheon?.seasons.map(\.seasonNumber), [1, 2])
        XCTAssertNotNil(pantheon?.seasons.first?.episodes.first?.stillURL, "万神殿第1集应有 16:9 剧照")
        XCTAssertFalse(pantheon?.cast.isEmpty ?? true, "万神殿应带演职员表")

        // 4) 沙丘 2021 命中电影分类
        let dune = items.first { $0.tmdbID == 438631 }
        XCTAssertNotNil(dune)
        XCTAssertEqual(dune?.section, .movies)
        XCTAssertEqual(dune?.primaryEpisode?.specs.resolution, "4K")
    }

    func testLiveScrapingHandlesCrossFolderMultiSeasonAndMixedStarWarsDirectories() async {
        let key = MetadataScraper.resolvedTMDBKey()
        guard !key.isEmpty else { return }

        let files: [LocalFileEntry] = [
            makeEntry(relPath: "acg/爱、死亡和机器人/Love.Death.and.Robots.S01E01.HD1080P.X264.AAC-DDP5.1.English.CHS-ENG.MovieShaw.mp4"),
            makeEntry(relPath: "acg/爱.死亡.机器人第二季/Love.Death.and.Robots.S02E01.HD1080P.中字.mp4"),
            makeEntry(relPath: "acg/鬼灭之刃/游郭篇/鬼灭之刃 S03E01.mp4"),
            makeEntry(relPath: "acg/鬼灭之刃/锻刀村篇/Kimetsu.no.Yaiba.Katanakaji.no.Sato.hen.2023.S04E01.2160p.B-Global.WEB-DL.H264.AAC-Huawei.mp4"),
            makeEntry(relPath: "acg/进击的巨人/第四季part1/进击的巨人 S04E01[Sakurato] Shingeki no Kyojin The Final Season [60][AVC-8bit 1080p AAC][CHS&JPN].mp4"),
            makeEntry(relPath: "acg/进击的巨人OAD/进击的巨人 S00E17[BeanSub][Shingeki_no_Kyojin][OAD][06][GB][480P][x264_AAC].mp4"),
            makeEntry(relPath: "movie/星球大战/Star.Wars.Episode.IV.A.New.Hope.1977.2160p.UHD.BluRay.x265-DEPTH/Star.Wars.Episode.IV.A.New.Hope.1977.2160p.UHD.BluRay.x265-DEPTH.mkv"),
            makeEntry(relPath: "movie/星球大战/欧比旺.第一季.2022.EP01-06/Obi-Wan Kenobi S01E01.HD1080P.X264.AAC.English.CHS-ENG.BDYS.mp4"),
            makeEntry(relPath: "hanju/请回答1988/Reply.1988.S01E01.2160p.WEB-DL.x265.10bit.AAC-AppleTor.mp4"),
            makeEntry(relPath: "acg/四叠半时光机/S01E01.JAPANESE.1080p.HD中字[66影视www.66Ys.Co].mp4"),
            makeEntry(relPath: "acg/EVA/Remake TV (26+4 episode)_BDrip_1080P_h264_flac_dub jpn sub chs,eng/S01E01 使徒、襲来 (H264 1440x1080 FLAC[5.1ch／2ch])[066A7AEB].mkv")
        ]

        let (items, unmatched) = await MetadataScraper.shared.scrapeLibrary(
            files: files,
            overrides: [:],
            tmdbKeyOverride: key
        ) { _, _, _ in }

        XCTAssertTrue(unmatched.isEmpty, "混合片库用例不应有未匹配项: \(unmatched.map(\.fileName))")

        // 爱死机 S1+S2 合并
        let ldr = items.first { $0.tmdbID == 86831 }
        XCTAssertNotNil(ldr, "爱、死亡和机器人应命中 TMDB 86831")
        XCTAssertEqual(ldr?.seasons.map(\.seasonNumber), [1, 2])

        // 鬼灭之刃跨子目录（中英混名）合并 S3+S4
        let kny = items.first { $0.tmdbID == 85937 }
        XCTAssertNotNil(kny, "鬼灭之刃应合并为同一 TMDB 85937")
        XCTAssertEqual(kny?.seasons.map(\.seasonNumber), [3, 4])

        // 进击的巨人正片 + OAD（特别篇 0 排在正片季之后）
        let aot = items.first { $0.tmdbID == 1429 }
        XCTAssertNotNil(aot, "进击的巨人应合并正片与 OAD 到 TMDB 1429")
        XCTAssertEqual(aot?.seasons.map(\.seasonNumber), [4, 0])

        // 星球大战混合目录：新希望归电影，欧比旺归剧集
        let sw4 = items.first { $0.tmdbID == 11 }
        XCTAssertEqual(sw4?.kind, .movie)
        XCTAssertEqual(sw4?.section, .movies)
        let obi = items.first { $0.tmdbID == 92830 }
        XCTAssertEqual(obi?.kind, .series)
        XCTAssertEqual(obi?.section, .series)

        // 请回答 1988 归剧集
        XCTAssertNotNil(items.first { $0.tmdbID == 64010 })

        // 无片名文件：四叠半时光机 + EVA TV
        XCTAssertTrue(items.contains { $0.title.contains("四叠半") })
        XCTAssertNotNil(items.first { $0.tmdbID == 890 })
    }

    // MARK: - 6. 在线影院增强解析与进度存储测试

    func testOnlineTitleAndEpisodeNumberParsing() {
        let parsed1 = OnlineMetadataEnricher.parseOnlineTitle("超级飞侠 第七季 英文版", tags: ["2020", "动漫"])
        XCTAssertEqual(parsed1.cleanTitle, "超级飞侠")
        XCTAssertEqual(parsed1.season, 7)
        XCTAssertEqual(parsed1.year, 2020)

        let parsed2 = OnlineMetadataEnricher.parseOnlineTitle("万神殿 第二季", tags: [])
        XCTAssertEqual(parsed2.cleanTitle, "万神殿")
        XCTAssertEqual(parsed2.season, 2)

        XCTAssertEqual(OnlineMetadataEnricher.extractEpisodeNumber(from: "第01集"), 1)
        XCTAssertEqual(OnlineMetadataEnricher.extractEpisodeNumber(from: "EP12"), 12)
        XCTAssertEqual(OnlineMetadataEnricher.extractEpisodeNumber(from: "08"), 8)
        XCTAssertNil(OnlineMetadataEnricher.extractEpisodeNumber(from: "第20261125期 加更"))
    }

    @MainActor
    func testOnlineWatchStoreRecordsProgressAndAutoMarksWatched() {
        let suiteName = "atp.online.watch.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = OnlineWatchStore(defaults: defaults, key: "test.online.watch")
        let ep = Episode(id: URL(string: "https://example.test/play/1-1-1.html")!, name: "第01集")

        store.recordProgress(titleID: 9001, episode: ep, position: 600, duration: 2400)
        let mid = store.state(titleID: 9001, episode: ep)
        XCTAssertEqual(mid?.isInProgress, true)
        XCTAssertEqual(mid?.isWatched, false)
        XCTAssertEqual(mid?.formattedResumeTime, "00:10:00")

        store.recordProgress(titleID: 9001, episode: ep, position: 2320, duration: 2400)
        let done = store.state(titleID: 9001, episode: ep)
        XCTAssertEqual(done?.isWatched, true)
    }

    func testLiveOnlineMetadataEnricherFetchesBackdropStillsAndCast() async {
        let key = MetadataScraper.resolvedTMDBKey()
        guard !key.isEmpty else { return }
        let sampleTitle = CatalogTitle(id: 999001, name: "万神殿 第一季", poster: nil, subtitle: "全8集", rating: 8.9)
        let meta = await OnlineMetadataEnricher.shared.enrich(title: sampleTitle, detail: nil, tmdbKeyOverride: key)
        XCTAssertNotNil(meta?.backdropURL)
        XCTAssertTrue(meta?.hasAnyEpisodeStill == true)
        XCTAssertFalse(meta?.cast.isEmpty ?? true)
    }

    func testIncrementalResumableScrapeReusesCachedItemsWithoutRefetch() async {
        let key = MetadataScraper.resolvedTMDBKey()
        guard !key.isEmpty else { return }

        let file1 = makeEntry(relPath: "movie/沙丘Dune.2021.2160p.BluRay/Dune.2021.2160p.BluRay.REMUX.HEVC.DTS-HD.MA.TrueHD.7.1.Atmos-FGT.mkv")
        let file2 = makeEntry(relPath: "hanju/请回答1988/Reply.1988.S01E01.2160p.WEB-DL.x265.10bit.AAC-AppleTor.mp4")

        // 第一轮仅刮 file1
        let first = await MetadataScraper.shared.scrapeLibrary(
            files: [file1],
            forceFullRescrape: true,
            overrides: [:],
            tmdbKeyOverride: key,
            onProgress: { _, _, _ in }
        )
        XCTAssertEqual(first.items.count, 1)
        let fps = first.items.flatMap { media in
            media.allEpisodes.map { ep in
                (ep.file.fileKey, ScannedFileFingerprint(
                    fileKey: ep.file.fileKey,
                    rawSharePath: ep.file.rawSharePath,
                    size: ep.file.size,
                    modifiedTimestamp: ep.file.modifiedAt.timeIntervalSince1970,
                    mediaID: media.id
                ))
            }
        }

        // 第二轮传入 file1 + file2，且 forceFullRescrape = false：应只刮 1 个新组（total == 1）并保留 file1
        var observedTotals: [Int] = []
        let second = await MetadataScraper.shared.scrapeLibrary(
            files: [file1, file2],
            existingItems: first.items,
            existingFingerprints: Dictionary(uniqueKeysWithValues: fps),
            forceFullRescrape: false,
            overrides: [:],
            tmdbKeyOverride: key,
            onProgress: { _, total, _ in observedTotals.append(total) }
        )
        XCTAssertEqual(second.items.count, 2)
        XCTAssertEqual(observedTotals, [1], "已刮好的沙丘应直接复用，只对新增的请回答1988发请求")
    }

    // MARK: - 7. TVMaze 编码修复、分集独立剧照、代理/反代配置与离线兜底回归测试

    func testTVMazeURLDoesNotDoubleEncodeSpacesAndFiltersLatinCandidates() {
        let url = MetadataScraper.tvmazeSingleSearchURL(query: "Modern Family")
        XCTAssertNotNil(url)
        let abs = url?.absoluteString ?? ""
        XCTAssertTrue(abs.contains("q=Modern%20Family"), "多词片名空格应单次编码为 %20: \(abs)")
        XCTAssertFalse(abs.contains("%2520"), "严禁把 %20 二次编码为 %2520: \(abs)")

        let candidates = MetadataScraper.extractTVMazeCandidates(from: ["摩登家庭", "The-Witcher", "怪奇物语", "Stranger Things", "The Witcher"])
        XCTAssertEqual(candidates, ["The Witcher", "Stranger Things"])

        let witcherCue = MediaNameParser.parse(entry: makeEntry(relPath: "episode/The-Witcher/猎魔人第2季/The-Witcher_S02E01.mp4"))
        XCTAssertTrue(witcherCue.queryCandidates.contains("The Witcher"))
    }

    func testScraperNetworkConfigMirrorRewritingAndProxyBuild() {
        var cfg = ScraperNetworkConfig()
        XCTAssertEqual(cfg.resolvedTMDBAPIBases, ["https://api.tmdb.org/3", "https://api.themoviedb.org/3"])
        XCTAssertEqual(cfg.resolvedTMDBImageBase, "https://image.tmdb.org/t/p")

        cfg.proxyMode = .http
        cfg.proxyHost = "192.168.3.45"
        cfg.proxyPort = 2023
        cfg.tmdbAPIBaseURL = "tmdb-proxy.example.com/"
        cfg.tmdbImageBaseURL = "https://img-proxy.example.com"
        cfg.bangumiAPIBaseURL = "https://bgm-proxy.example.com/"

        XCTAssertTrue(cfg.isProxyConfigured)
        XCTAssertEqual(cfg.resolvedTMDBAPIBases, ["https://tmdb-proxy.example.com/3"])
        XCTAssertEqual(cfg.resolvedTMDBImageBase, "https://img-proxy.example.com/t/p")
        XCTAssertEqual(cfg.resolvedBangumiAPIBase, "https://bgm-proxy.example.com")

        let sessionCfg = cfg.makeSessionConfiguration()
        XCTAssertEqual(sessionCfg.proxyConfigurations.count, 1)

        let origPoster = URL(string: "https://image.tmdb.org/t/p/w500/abc.jpg")!
        let rewritten = cfg.rewrittenArtworkURL(origPoster)
        XCTAssertEqual(rewritten?.absoluteString, "https://img-proxy.example.com/t/p/w500/abc.jpg")
    }

    func testTVMazeFallbackMatchesMultiWordShowsWithDistinctStillsAndLocalFallback() async {
        // 故意指向不可达的 TMDB/Bangumi 反代，模拟国内直连 Apple TV 仅 TVMaze 可达的场景
        let blockedNet = ScraperNetworkConfig(
            proxyMode: .none,
            proxyHost: "",
            proxyPort: 7890,
            tmdbAPIBaseURL: "http://127.0.0.1:1/3",
            tmdbImageBaseURL: "",
            bangumiAPIBaseURL: "http://127.0.0.1:1"
        )
        defer {
            Task { await MetadataScraper.shared.updateNetworkConfig(ScraperNetworkConfig()) }
        }

        let files: [LocalFileEntry] = [
            makeEntry(relPath: "episode/Godless.2017.无神/Godless (2017) S01E01 An Incident At Creede 2160p HDR.mkv"),
            makeEntry(relPath: "episode/Godless.2017.无神/Godless (2017) S01E02 The Ladies of La Belle 2160p HDR.mkv"),
            makeEntry(relPath: "episode/摩登家庭/Modern.Family.S01/modern.family.s01e01.1080p.mkv"),
            makeEntry(relPath: "episode/The-Witcher/猎魔人第2季/The-Witcher_S02E01.mp4"),
            makeEntry(relPath: "episode/怪奇物语/S01/怪奇物语.Stranger.Things.S01E01.1080p.mp4"),
            makeEntry(relPath: "movie/盗梦空间/Inception.2010.2160p.BluRay.mkv")
        ]

        let (items, unmatched) = await MetadataScraper.shared.scrapeLibrary(
            files: files,
            forceFullRescrape: true,
            overrides: [:],
            tmdbKeyOverride: "",
            networkConfig: blockedNet,
            includeLocalFallback: true,
            onProgress: { _, _, _ in }
        )

        // 1) Godless 必须匹配且每集剧照与标题互不相同，背景图应是横版 background 而非竖版海报
        let godless = items.first { $0.tvmazeID == 13634 }
        XCTAssertNotNil(godless, "Godless 应命中 TVMaze 13634")
        XCTAssertEqual(godless?.allEpisodes.count, 2)
        let ep1 = godless?.allEpisodes.first { $0.episodeNumber == 1 }
        let ep2 = godless?.allEpisodes.first { $0.episodeNumber == 2 }
        XCTAssertNotNil(ep1?.stillURL)
        XCTAssertNotNil(ep2?.stillURL)
        XCTAssertNotEqual(ep1?.stillURL, ep2?.stillURL, "第1集与第2集剧照不能重复同一张图")
        XCTAssertNotEqual(ep1?.title, ep2?.title, "第1集与第2集标题不能都叫 Godless")
        XCTAssertNotNil(godless?.backdropURL)
        XCTAssertNotEqual(godless?.backdropURL, godless?.posterURL, "背景图应取横版 background 而非竖版海报")

        // 2) 多词英文剧 & 连字符剧 & 中文目录英文剧全部通过 TVMaze 命中（不再只剩 3 部单词剧）
        XCTAssertNotNil(items.first { $0.tvmazeID == 80 }, "摩登家庭 Modern Family 应命中 TVMaze")
        XCTAssertNotNil(items.first { $0.tvmazeID == 28276 }, "猎魔人 The-Witcher 应命中 TVMaze")
        XCTAssertNotNil(items.first { $0.tvmazeID == 2993 }, "怪奇物语 Stranger Things 应命中 TVMaze")

        // 3) TMDB 不可达时的电影不会凭空消失：既保留在 unmatched 待补全列表，也以本地兜底卡片展示在电影区
        XCTAssertEqual(unmatched.count, 1)
        let localInception = items.first { !$0.isMatched && $0.section == .movies }
        XCTAssertNotNil(localInception, "离线电影应优雅保留为本地兜底卡片，不丢片")
        XCTAssertTrue(localInception?.needsTMDBUpgrade == true)
    }

    func testLiveScrapingMatchesAll22PreviouslyUnmatchedAnd6MismatchedRealNASFiles() async {
        let key = MetadataScraper.resolvedTMDBKey()
        guard !key.isEmpty else { return }

        let files: [LocalFileEntry] = [
            makeEntry(relPath: "acg/EVA/New Film (3 sets 3 episode)_BDrip_1080P_h264_flac_dub jpn,yue,eng sub chs,eng/福音战士新剧场版：终 (2021).mp4"),
            makeEntry(relPath: "acg/EVA/Evangelion.3.0+1.01.Thrice.Upon.a.Time.2021.中文字幕.WEBrip.AAC.1080p.x264-VINEnc.mp4"),
            makeEntry(relPath: "acg/EVA/New Film (3 sets 3 episode)_BDrip_1080P_h264_flac_dub jpn,yue,eng sub chs,eng/Evangelion 1.11 You Are (Not) Alone 2007.mkv"),
            makeEntry(relPath: "acg/EVA/New Film (3 sets 3 episode)_BDrip_1080P_h264_flac_dub jpn,yue,eng sub chs,eng/Evangelion 2.22 You Can (Not) Advance 2009.mkv"),
            makeEntry(relPath: "acg/EVA/New Film (3 sets 3 episode)_BDrip_1080P_h264_flac_dub jpn,yue,eng sub chs,eng/Evangelion 3.33 You Can (Not) Redo.mkv"),
            makeEntry(relPath: "acg/EVA/Old Film (3 sets 6 episode)_BDrip_1080P_x264_aac_dub jpn sub chs,eng/新世纪福音战士剧场版：Air／真心为你 (1997).mp4"),
            makeEntry(relPath: "acg/咒术回战S01/咒术回战S01E01.mkv"),
            makeEntry(relPath: "acg/咒术回战S01/咒术回战S01E02.mkv"),
            makeEntry(relPath: "movie/壮志凌云2/壮志凌云2-独行侠 Top.Gun.Maverick.2022.IMAX.2160p.BluRay.REMUX.HEVC.DTS-HD.MA.TrueHD.7.1.Atmos-FGT.chi&eng.mkv"),
            makeEntry(relPath: "movie/色戒Lust.Caution.2007.Blu-Ray.1080p.DTS-HD.MA.7.1.x264-beAst.mkv"),
            makeEntry(relPath: "acg/机动警察/Patlabor.The.Movie.1.1989.BluRay.1080p.DTS.x264-CHD.mkv"),
            makeEntry(relPath: "acg/机动警察/Patlabor.The.Movie.3.2002.BluRay.1080p.DTS.x264-CHD.mkv"),
            makeEntry(relPath: "acg/攻壳机动队/S.A.C.神山健治/03.Stand.Alone.Complex .SSS/攻壳机动队SSS 3D Ghost.in.the.Shell.S.A.C.Solid.State.Society.3D.2011.720p.BluRay.x264-WiKi.mkv"),
            makeEntry(relPath: "acg/薄暮 (2019) [Hakubo][Movie][BDRip][1080p][JPSC].mp4"),
            makeEntry(relPath: "acg/青春期猪头少年不做怀梦少女的梦.1080p.日粤双语.BD中字.mp4"),
            makeEntry(relPath: "acg/新海诚/追逐星星的孩子.2011.1080p.国粤日三语.BD中字.mp4"),
            makeEntry(relPath: "acg/攻壳机动队/Ghost.in.the.Shell.押井守/攻壳机动队/攻壳机动队 [1995版][2160P][BDRip][HEVC-10bit][日英双语][FLAC].mkv"),
            makeEntry(relPath: "movie/子弹列车.4K.BD中英双字.mp4"),
            makeEntry(relPath: "movie/青春变形记-2022_蓝光国粤英3语中字.mp4"),
            makeEntry(relPath: "acg/夏日幽灵 (2021).mp4"),
            makeEntry(relPath: "movie/007无暇赴死 2021.HD1080P.中英双字.mp4"),
            makeEntry(relPath: "movie/The.Godfather.1972.教父.双语字幕.HR-HDTV.AAC.1024X576.x264-人人影视制作.mkv"),
            makeEntry(relPath: "movie/The.Godfather.Part.II.1974.教父2.双语字幕.HR-HDTV.AAC.1024X576.x264-人人影视制作.mkv"),
            makeEntry(relPath: "movie/The.Godfather.Part.III.1990.教父3.双语字幕.HR-HDTV.AAC.1024X576.x264-人人影视制作.mkv"),
            makeEntry(relPath: "acg/A.Kite.1998.混剪完整版.BD1080P.日语中字.mp4"),
            makeEntry(relPath: "movie/13条命.2022.HDR.2160p.WEB.H265-NAISU/thirteen.lives.2022.hdr.2160p.web.h265-naisu.mkv"),
            makeEntry(relPath: "movie/星河战队/星河战队.1080p.国英双语.BD中英双字.mkv"),
            makeEntry(relPath: "movie/星河战队/星河战队2：联邦英雄.1080p.国英双语.BD中英双字.mkv"),
            makeEntry(relPath: "movie/星河战队/星河战队3：掠夺者.1080p.BD中英双字.mp4"),
            makeEntry(relPath: "acg/新海诚/她和她的猫.She.and.Her.Cat.Everything.Flows.2016.1080p.BluRay.x264-WiKi[PRiME].mkv"),
            makeEntry(relPath: "acg/空之境界/空之境界 未来福音 (2013).mp4"),
            makeEntry(relPath: "acg/空之境界/空之境界 未来福音 extra chorus (2013).mp4"),
            makeEntry(relPath: "acg/爱、死亡和机器人/Love.Death.and.Robots.S01E01.HD1080P.X264.AAC-DDP5.1.English.CHS-ENG.MovieShaw.mp4"),
            makeEntry(relPath: "acg/爱.死亡.机器人第二季/Love.Death.and.Robots.S02E01.HD1080P.中字.mp4")
        ]

        let (items, unmatched) = await MetadataScraper.shared.scrapeLibrary(
            files: files,
            forceFullRescrape: true,
            overrides: [:],
            tmdbKeyOverride: key,
            networkConfig: ScraperNetworkConfig(),
            includeLocalFallback: true,
            onProgress: { _, _, _ in }
        )

        let debugMap = items.map { "\($0.id)=\($0.title)(\($0.allEpisodes.count))" }.joined(separator: ", ")
        XCTAssertTrue(unmatched.isEmpty, "全部 34 个实测疑难文件应实现 0 未识别，当前剩余: \(unmatched.map(\.fileName)); items=[\(debugMap)]")
        XCTAssertTrue(items.allSatisfy(\.isMatched), "不应再有任何本地兜底卡片: \(items.filter { !$0.isMatched }.map(\.title))")

        let expectedIDs: [(String, String)] = [
            ("tmdb:movie:283566", "福音战士新剧场版：终 / 3.0+1.01"),
            ("tmdb:movie:15137", "Evangelion 1.11"),
            ("tmdb:movie:22843", "Evangelion 2.22"),
            ("tmdb:movie:75629", "Evangelion 3.33"),
            ("tmdb:movie:18491", "1997 Air/真心为你"),
            ("tmdb:tv:95479", "咒术回战"),
            ("tmdb:movie:361743", "壮志凌云2"),
            ("tmdb:movie:4588", "色戒"),
            ("tmdb:movie:14571", "机动警察 1"),
            ("tmdb:movie:16402", "机动警察 3"),
            ("tmdb:movie:18874", "攻壳机动队 SSS 3D"),
            ("tmdb:movie:589082", "薄暮"),
            ("tmdb:movie:572154", "青春猪头少年怀梦美少女"),
            ("tmdb:movie:79707", "追逐繁星的孩子"),
            ("tmdb:movie:9323", "攻壳机动队 1995"),
            ("tmdb:movie:718930", "子弹列车 / 杀手疾风号"),
            ("tmdb:movie:508947", "青春变形记"),
            ("tmdb:movie:798544", "夏日幽灵 / 夏日幻魂"),
            ("tmdb:movie:370172", "007 无暇赴死"),
            ("tmdb:movie:238", "教父 1"),
            ("tmdb:movie:240", "教父 2"),
            ("tmdb:movie:242", "教父 3"),
            ("tmdb:movie:18881", "A Kite (1998)"),
            ("tmdb:movie:698948", "13条命"),
            ("tmdb:movie:563", "星河战队 1"),
            ("tmdb:movie:10304", "星河战队 2"),
            ("tmdb:movie:11127", "星河战队 3"),
            ("tmdb:tv:67534", "她和她的猫 (2016)"),
            ("tmdb:movie:212156", "空之境界 未来福音"),
            ("tmdb:movie:253987", "空之境界 未来福音 extra chorus"),
            ("tmdb:tv:86831", "爱、死亡和机器人")
        ]
        for (expectedID, label) in expectedIDs {
            XCTAssertNotNil(items.first(where: { $0.id == expectedID }), "缺少正确匹配 \(label) (\(expectedID))；实际命中: \(debugMap)")
        }

        // 额外核对不串片：EVA 3.33 与 1997 各自独立，空之境界正片与 extra chorus 各自独立，爱死机 S1+S2 合并
        XCTAssertEqual(items.first(where: { $0.id == "tmdb:movie:18491" })?.allEpisodes.count, 1)
        XCTAssertEqual(items.first(where: { $0.id == "tmdb:movie:212156" })?.allEpisodes.count, 1)
        XCTAssertEqual(items.first(where: { $0.id == "tmdb:movie:253987" })?.allEpisodes.count, 1)
        XCTAssertEqual(items.first(where: { $0.id == "tmdb:movie:563" })?.allEpisodes.count, 1)
        XCTAssertEqual(items.first(where: { $0.id == "tmdb:tv:86831" })?.seasons.map(\.seasonNumber), [1, 2])
    }

    @MainActor
    func testScrollAndFocusPerformanceBenchmark() {
        let suiteName = "atp.perf.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let tempCache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempCache) }

        let store = LocalLibraryStore(defaults: defaults, durableKey: "perf.durable", cacheDirectory: tempCache)
        var durable = store.loadDurableState()
        durable.nasConfig = NASShareConfig(displayName: "Lexar", host: "192.168.3.5", shareName: "DISK0", rootPath: "Video", username: "admin")

        // 构造与真实片库同等规模的数据集：183 部作品、~1000 个视频文件（含 220 集长剧）
        var sampleItems: [LocalMediaItem] = []
        for idx in 0..<183 {
            let section: LocalLibrarySection = idx < 15 ? .series : (idx < 105 ? .movies : .anime)
            let epCount = idx == 0 ? 220 : (idx < 25 ? 24 : 1)
            let eps: [LocalEpisodeItem] = (1...epCount).map { e in
                let path = "\(section.rawValue)/item_\(idx)/S01E\(String(format: "%02d", e)).mkv"
                let entry = makeEntry(relPath: path)
                return LocalEpisodeItem(
                    id: entry.fileKey,
                    file: entry,
                    seasonNumber: 1,
                    episodeNumber: e,
                    partLabel: nil,
                    title: "第 \(e) 集",
                    overview: "",
                    airDate: "2024-01-01",
                    runtimeMinutes: 45,
                    stillURL: nil,
                    localStillFileName: nil,
                    specs: LocalTechSpecs(resolution: "4K", dynamicRange: "HDR", videoCodec: "HEVC", audioSummary: "Atmos", hasSubtitles: true)
                )
            }
            let item = LocalMediaItem(
                id: "tmdb:\(epCount > 1 ? "tv" : "movie"):\(1000 + idx)",
                kind: epCount > 1 ? .series : .movie,
                section: section,
                title: "测试影片 \(idx)",
                originalTitle: "Test Movie \(idx)",
                overview: "简介",
                year: "\(1990 + (idx % 35))",
                releaseDate: "2024-01-01",
                rating: 7.0 + Double(idx % 25) * 0.1,
                contentRating: "PG-13",
                runtimeMinutes: 120,
                genres: ["科幻"],
                posterURL: nil,
                backdropURL: nil,
                logoURL: nil,
                cast: [],
                seasons: [LocalSeasonGroup(seasonNumber: 1, title: "第 1 季", episodes: eps)],
                addedAt: Date(timeIntervalSince1970: 1_760_000_000 + Double(idx * 60)),
                tmdbID: 1000 + idx,
                bangumiID: nil,
                tvmazeID: nil,
                isMatched: true
            )
            sampleItems.append(item)
            if idx < 12, let firstEp = eps.first {
                store.updateWatchState(
                    LocalWatchState(positionSeconds: 900, durationSeconds: 2700, isWatched: false, updatedAt: Date()),
                    for: firstEp.file.fileKey,
                    in: &durable
                )
            }
        }
        _ = store.saveDurableState(durable)
        store.replaceLibrarySnapshot(items: sampleItems, unmatched: [], fingerprints: [])
        let coord = LocalLibraryCoordinator(store: store)

        let t0 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<100 {
            _ = coord.continueWatchingCards
            let recent = Array(coord.recentlyAdded.prefix(18))
            _ = Array(coord.items(in: .series).prefix(18))
            _ = Array(coord.items(in: .movies).prefix(18))
            _ = Array(coord.items(in: .anime).prefix(18))
            for item in recent {
                _ = coord.isItemUnwatched(item)
                _ = coord.itemProgressFraction(item)
            }
            for item in coord.items(in: .series).prefix(6) {
                _ = coord.isItemUnwatched(item)
                _ = coord.itemProgressFraction(item)
            }
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        print(String(format: "PERF_BENCHMARK home_100_focus_passes_ms=%.2f per_pass_ms=%.3f", elapsedMs, elapsedMs / 100.0))
        XCTAssertGreaterThanOrEqual(coord.items.count, 183)
        XCTAssertLessThan(elapsedMs, 25.0, "100 次首页聚焦计算必须远低于 25ms（优化前 265ms），防止滑屏主线程卡顿回归")
    }

    func testSeriesAwareTitleSortingOrdersKaraNoKyoukaiAndFranchisesNaturally() {
        func mockItem(
            id: String,
            title: String,
            originalTitle: String = "",
            year: String,
            relPath: String,
            kind: LocalMediaKind = .movie,
            section: LocalLibrarySection = .anime,
            tmdbID: Int? = nil
        ) -> LocalMediaItem {
            let entry = makeEntry(relPath: relPath)
            let ep = LocalEpisodeItem(
                id: entry.fileKey, file: entry, seasonNumber: 1, episodeNumber: 1, partLabel: nil,
                title: title, overview: "", airDate: year, runtimeMinutes: 90, stillURL: nil, localStillFileName: nil,
                specs: LocalTechSpecs(resolution: "1080p", dynamicRange: nil, videoCodec: "H.264", audioSummary: nil, hasSubtitles: false)
            )
            return LocalMediaItem(
                id: id, kind: kind, section: section, title: title, originalTitle: originalTitle, overview: "",
                year: year, releaseDate: "\(year)-01-01", rating: 8.0, contentRating: nil, runtimeMinutes: 90,
                genres: [], posterURL: nil, backdropURL: nil, logoURL: nil, cast: [],
                seasons: [LocalSeasonGroup(seasonNumber: 1, title: "第 1 季", episodes: [ep])],
                addedAt: Date(), tmdbID: tmdbID, bangumiID: nil, tvmazeID: nil, isMatched: true
            )
        }

        let shuffled: [LocalMediaItem] = [
            mockItem(id: "k2", title: "空之境界 第二章 杀人考察（前）", year: "2007", relPath: "acg/空之境界/2.mkv"),
            mockItem(id: "k7", title: "空之境界 第七章 杀人考察（后）", year: "2009", relPath: "acg/空之境界/7.mkv"),
            mockItem(id: "k9", title: "空之境界 未来福音 extra chorus", year: "2013", relPath: "acg/空之境界/9.mkv"),
            mockItem(id: "k1", title: "空之境界 第一章 俯瞰风景", year: "2007", relPath: "acg/空之境界/1.mkv"),
            mockItem(id: "k8", title: "空之境界 终章", year: "2010", relPath: "acg/空之境界/8.mkv"),
            mockItem(id: "k3", title: "空之境界 第三章 痛觉残留", year: "2008", relPath: "acg/空之境界/3.mkv"),
            mockItem(id: "k8b", title: "空之境界 未来福音", year: "2013", relPath: "acg/空之境界/8b.mkv"),
            mockItem(id: "eva4", title: "天鹰战士：最后的冲击", year: "2021", relPath: "acg/EVA/4.mp4"),
            mockItem(id: "eva1", title: "福音战士新剧场版：序", year: "2007", relPath: "acg/EVA/1.mkv"),
            mockItem(id: "eva0", title: "新世纪福音战士", year: "1995", relPath: "acg/EVA/Remake TV/S01E01.mkv", kind: .series),
            mockItem(id: "eva3", title: "福音战士新剧场版：Q", year: "2012", relPath: "acg/EVA/3.mkv"),
            mockItem(id: "eva2", title: "福音战士新剧场版：破", year: "2009", relPath: "acg/EVA/2.mkv"),
            mockItem(id: "st2", title: "星舰战将2：联邦英雄", year: "2004", relPath: "movie/星河战队/2.mkv", section: .movies),
            mockItem(id: "st1", title: "星河战队", year: "1997", relPath: "movie/星河战队/1.mkv", section: .movies),
            mockItem(id: "st3", title: "星舰战将3：掠夺者", year: "2008", relPath: "movie/星河战队/3.mp4", section: .movies),
            // 星球大战 11 部（含 1977/1980/1983 的 Episode IV/V/VI 与两部外传）
            mockItem(id: "sw4", title: "星球大战", originalTitle: "Star Wars", year: "1977", relPath: "movie/星球大战/Star.Wars.Episode.IV.A.New.Hope.1977.mkv", section: .movies, tmdbID: 11),
            mockItem(id: "sw9", title: "星球大战9：天行者崛起", originalTitle: "Star Wars: The Rise of Skywalker", year: "2019", relPath: "movie/星球大战/Star.Wars.Episode.IX.2019.mkv", section: .movies, tmdbID: 181812),
            mockItem(id: "swRogue", title: "侠盗一号：星球大战外传", originalTitle: "Rogue One: A Star Wars Story", year: "2016", relPath: "movie/星球大战/Rogue.One.2016.mkv", section: .movies, tmdbID: 330459),
            mockItem(id: "sw5", title: "星球大战2：帝国反击战", originalTitle: "The Empire Strikes Back", year: "1980", relPath: "movie/星球大战/Star.Wars.Episode.V.1980.mkv", section: .movies, tmdbID: 1891),
            mockItem(id: "sw1", title: "星球大战前传1：幽灵的威胁", originalTitle: "Star Wars: Episode I - The Phantom Menace", year: "1999", relPath: "movie/星球大战/Star.Wars.Episode.I.1999.mkv", section: .movies, tmdbID: 1893),
            mockItem(id: "sw8", title: "星球大战8：最后的绝地武士", originalTitle: "Star Wars: The Last Jedi", year: "2017", relPath: "movie/星球大战/Star.Wars.The.Last.Jedi.2017.mkv", section: .movies, tmdbID: 181808),
            mockItem(id: "swSolo", title: "游侠索罗：星球大战外传", originalTitle: "Solo: A Star Wars Story", year: "2018", relPath: "movie/星球大战/Solo.2018.mkv", section: .movies, tmdbID: 348350),
            mockItem(id: "sw3", title: "星球大战前传3：西斯的复仇", originalTitle: "Star Wars: Episode III - Revenge of the Sith", year: "2005", relPath: "movie/星球大战/Star.Wars.Episode.III.2005.mkv", section: .movies, tmdbID: 1895),
            mockItem(id: "sw6", title: "星球大战3：绝地归来", originalTitle: "Return of the Jedi", year: "1983", relPath: "movie/星球大战/Star.Wars.Episode.VI.1983.mkv", section: .movies, tmdbID: 1892),
            mockItem(id: "sw7", title: "星球大战7：原力觉醒", originalTitle: "Star Wars: The Force Awakens", year: "2015", relPath: "movie/星球大战/Star.Wars.Episode.VII.2015.mkv", section: .movies, tmdbID: 140607),
            mockItem(id: "sw2", title: "星球大战前传2：克隆人的进攻", originalTitle: "Star Wars: Episode II - Attack of the Clones", year: "2002", relPath: "movie/星球大战/Star.Wars.Episode.II.2002.mkv", section: .movies, tmdbID: 1894),
            // 攻壳机动队 3 条子系列（押井守 / SAC / ARISE）
            mockItem(id: "gitsA5", title: "攻壳机动队：崛起5", year: "2015", relPath: "acg/攻壳机动队/Arise/5.mkv"),
            mockItem(id: "gitsS2", title: "攻壳机动队SAC 2nd GIG：个别的十一人", year: "2006", relPath: "acg/攻壳机动队/S.A.C.神山健治/2.mkv"),
            mockItem(id: "gitsM2", title: "攻壳机动队2：无罪", year: "2004", relPath: "acg/攻壳机动队/Ghost.in.the.Shell.押井守/2.mkv"),
            mockItem(id: "gitsANew", title: "攻壳机动队：新剧场版", year: "2015", relPath: "acg/攻壳机动队/Arise续/new.mkv"),
            mockItem(id: "gitsA1", title: "攻壳机动队：崛起1", year: "2013", relPath: "acg/攻壳机动队/Arise/1.mkv"),
            mockItem(id: "gitsS1", title: "攻壳机动队SAC：笑面男", year: "2005", relPath: "acg/攻壳机动队/S.A.C.神山健治/1.mkv"),
            mockItem(id: "gitsM1", title: "攻壳机动队", year: "1995", relPath: "acg/攻壳机动队/Ghost.in.the.Shell.押井守/1.mkv"),
            mockItem(id: "gitsS3", title: "攻壳机动队：SSS", year: "2007", relPath: "acg/攻壳机动队/S.A.C.神山健治/3.mkv"),
            mockItem(id: "gitsM3", title: "攻壳机动队2.0", year: "2008", relPath: "acg/攻壳机动队/Ghost.in.the.Shell.押井守/2.0.mkv")
        ]

        let sortedIDs = LocalTitleSorter.sortByTitle(shuffled).map(\.id)
        let karaOrder = sortedIDs.filter { $0.hasPrefix("k") }
        XCTAssertEqual(karaOrder, ["k1", "k2", "k3", "k7", "k8", "k8b", "k9"], "空之境界必须按 第一章→第二章→第三章→第七章→终章→未来福音→extra chorus 排列，实际: \(karaOrder)")

        let evaOrder = sortedIDs.filter { $0.hasPrefix("eva") }
        XCTAssertEqual(evaOrder, ["eva0", "eva1", "eva2", "eva3", "eva4"], "EVA 系列（含天鹰战士译名）必须聚在一起并按 TV→序→破→Q→终 排列，实际: \(evaOrder)")

        let stOrder = sortedIDs.filter { $0.hasPrefix("st") }
        XCTAssertEqual(stOrder, ["st1", "st2", "st3"], "星河战队与星舰战将2/3必须聚在一起按 1→2→3 排列，实际: \(stOrder)")

        let swOrder = sortedIDs.filter { $0.hasPrefix("sw") }
        XCTAssertEqual(swOrder, ["sw1", "sw2", "sw3", "sw4", "sw5", "sw6", "sw7", "sw8", "sw9", "swRogue", "swSolo"], "星球大战必须按正传 1→9（含 4/5/6）紧排后再排两部外传，实际: \(swOrder)")

        let gitsOrder = sortedIDs.filter { $0.hasPrefix("gits") }
        XCTAssertEqual(gitsOrder, ["gitsM1", "gitsM2", "gitsM3", "gitsS1", "gitsS2", "gitsS3", "gitsA1", "gitsA5", "gitsANew"], "攻壳机动队必须按押井守→SAC→ARISE三线顺序紧排，实际: \(gitsOrder)")

        // 确认同一系列没有被其他系列拆散（索引连续）
        for (name, group) in [("EVA", evaOrder), ("星河战队", stOrder), ("星球大战", swOrder), ("攻壳机动队", gitsOrder)] {
            let indices = group.compactMap { sortedIDs.firstIndex(of: $0) }
            XCTAssertEqual(indices.last! - indices.first! + 1, group.count, "\(name) 系列必须连续相邻，不被拆散: \(sortedIDs)")
        }
    }

    func testPerSeasonCastDiffersAcrossWitcherSeasonsAndDemonSlayerRemainsSeries() async {
        let key = MetadataScraper.resolvedTMDBKey()
        guard !key.isEmpty else { return }

        // 1) 猎魔人第 2 季应为亨利·卡维尔，第 4 季换角为利亚姆·海姆斯沃斯
        let witcherS2 = await MetadataScraper.shared.fetchSeasonCast(tvID: 71912, seasonNumber: 2, tmdbKeyOverride: key)
        let witcherS4 = await MetadataScraper.shared.fetchSeasonCast(tvID: 71912, seasonNumber: 4, tmdbKeyOverride: key)
        XCTAssertTrue(witcherS2.contains { $0.name.contains("亨利") || $0.name.localizedCaseInsensitiveContains("Cavill") }, "猎魔人第2季演职员应含亨利·卡维尔，实际: \(witcherS2.map(\.name))")
        XCTAssertFalse(witcherS2.contains { $0.name.contains("利亚姆") || $0.name.localizedCaseInsensitiveContains("Hemsworth") }, "猎魔人第2季不应出现第4季换角演员")
        XCTAssertTrue(witcherS4.contains { $0.name.contains("利亚姆") || $0.name.localizedCaseInsensitiveContains("Hemsworth") }, "猎魔人第4季演职员应含利亚姆·海姆斯沃斯，实际: \(witcherS4.map(\.name))")

        // 2) 鬼灭之刃多季（即使 S04 带 2023 年份排在最前）必须识别为剧集 TV 85937，绝不能误判成 2023 总集篇电影 1067282
        let knyFiles: [LocalFileEntry] = [
            makeEntry(relPath: "acg/鬼灭之刃/锻刀村篇/Kimetsu.no.Yaiba.Katanakaji.no.Sato.hen.2023.S04E01.2160p.B-Global.WEB-DL.H264.AAC-Huawei.mkv"),
            makeEntry(relPath: "acg/鬼灭之刃/无限列车篇/鬼灭之刃 S02E01[CoolComic404][Kimetsu no Yaiba - Mugen Ressha-Hen][01][1080P][WebRip][CHS_JPN][HEVC-10bit AAC].mkv"),
            makeEntry(relPath: "acg/鬼灭之刃/游郭篇/鬼灭之刃 S03E01.mp4"),
            makeEntry(relPath: "acg/鬼灭之刃/柱训练篇/鬼灭之刃 S05E01.mkv")
        ]
        let (items, unmatched) = await MetadataScraper.shared.scrapeLibrary(
            files: knyFiles,
            forceFullRescrape: true,
            overrides: [:],
            tmdbKeyOverride: key,
            networkConfig: ScraperNetworkConfig(),
            includeLocalFallback: true,
            onProgress: { _, _, _ in }
        )
        XCTAssertTrue(unmatched.isEmpty)
        let kny = items.first { $0.id == "tmdb:tv:85937" }
        XCTAssertNotNil(kny, "鬼灭之刃多季必须命中 TMDB TV 85937，实际: \(items.map(\.id))")
        XCTAssertEqual(kny?.kind, .series)
        XCTAssertEqual(kny?.seasons.map(\.seasonNumber), [2, 3, 4, 5])
    }

    @MainActor
    func testDetailScreenHasFocusableCastMembersAndRendersCleanly() async {
        let key = MetadataScraper.resolvedTMDBKey()
        guard !key.isEmpty else { return }

        let files: [LocalFileEntry] = (1...5).map { ep in
            makeEntry(relPath: String(format: "episode/Godless.2017.无神/Godless (2017) S01E%02d 2160p HDR DD+ 5.1.mkv", ep))
        }
        let (items, _) = await MetadataScraper.shared.scrapeLibrary(
            files: files,
            forceFullRescrape: true,
            overrides: [:],
            tmdbKeyOverride: key,
            networkConfig: ScraperNetworkConfig(),
            onProgress: { _, _, _ in }
        )
        guard let godless = items.first else {
            XCTFail("未能刮削到 Godless 样本数据")
            return
        }
        XCTAssertFalse(godless.cast.isEmpty, "Godless 应带演职员列表")
        XCTAssertEqual(Set(godless.allEpisodes.compactMap(\.stillURL)).count, 5, "5 集应有 5 张各不相同的 16:9 单集剧照")

        let suiteName = "atp.ui.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let tempCache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempCache) }

        let store = LocalLibraryStore(defaults: defaults, durableKey: "ui.test", cacheDirectory: tempCache)
        let coord = LocalLibraryCoordinator(store: store)
        coord.updateWatchStateForTest(episode: godless.allEpisodes[0], position: 1320, duration: 4260)

        guard let windowScene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let keyWindow = windowScene.windows.first else {
            XCTFail("测试宿主未就绪")
            return
        }
        let originalRoot = keyWindow.rootViewController
        defer { keyWindow.rootViewController = originalRoot }

        // 预热图片进内存缓存，保证首帧清晰呈现
        if let bd = godless.backdropURL { _ = await TVArtworkCache.shared.loadImage(for: bd, maxPixelSize: 1600) }
        if let lg = godless.logoURL { _ = await TVArtworkCache.shared.loadImage(for: lg, maxPixelSize: 800) }
        for ep in godless.allEpisodes {
            if let s = ep.stillURL { _ = await TVArtworkCache.shared.loadImage(for: s, maxPixelSize: 820) }
        }
        for c in godless.cast.prefix(12) {
            if let p = c.profileURL { _ = await TVArtworkCache.shared.loadImage(for: p, maxPixelSize: 340) }
        }

        let host = UIHostingController(rootView: LocalDetailScreen(item: godless, coordinator: coord).preferredColorScheme(.dark))
        keyWindow.rootViewController = host
        keyWindow.makeKeyAndVisible()
        try? await Task.sleep(for: .milliseconds(700))
        host.view.layoutIfNeeded()

        // 递归收集 tvOS 焦点树内所有可聚焦控件（含 SwiftUI Button 生成的 UIFocusItem）
        func collectFocusItems(in container: UIFocusItemContainer, rect: CGRect, depth: Int = 0) -> [UIFocusItem] {
            guard depth < 14 else { return [] }
            var found: [UIFocusItem] = []
            for item in container.focusItems(in: rect) {
                if item.canBecomeFocused {
                    found.append(item)
                }
                if let sub = item.focusItemContainer {
                    found.append(contentsOf: collectFocusItems(in: sub, rect: CGRect(x: -4000, y: -4000, width: 12000, height: 12000), depth: depth + 1))
                }
            }
            return found
        }
        func findVerticalScrollView(in view: UIView) -> UIScrollView? {
            if let sv = view as? UIScrollView, sv.contentSize.height > sv.bounds.height + 20 {
                return sv
            }
            for sub in view.subviews {
                if let hit = findVerticalScrollView(in: sub) { return hit }
            }
            return nil
        }

        let topFocusCount = collectFocusItems(in: host.view, rect: CGRect(x: 0, y: 0, width: 4000, height: 4000)).count
        XCTAssertGreaterThanOrEqual(topFocusCount, 6, "详情页操作区与单集剧照必须可聚焦（当前 \(topFocusCount)）")

        let outDir = ProcessInfo.processInfo.environment["ATP_UI_SNAPSHOT_DIR"]
        if let outDir, !outDir.isEmpty {
            let dirURL = URL(fileURLWithPath: outDir, isDirectory: true)
            try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            let renderer = UIGraphicsImageRenderer(bounds: keyWindow.bounds)
            let topImg = renderer.image { _ in keyWindow.drawHierarchy(in: keyWindow.bounds, afterScreenUpdates: true) }
            try? topImg.pngData()?.write(to: dirURL.appendingPathComponent("detail_top.png"))
        }

        // 向下滚动到底部演职员区，验证演职员卡片进入焦点树且完整显示不裁边
        if let vScroll = findVerticalScrollView(in: host.view) {
            let maxY = max(0, vScroll.contentSize.height - vScroll.bounds.height)
            vScroll.setContentOffset(CGPoint(x: 0, y: maxY), animated: false)
            try? await Task.sleep(for: .milliseconds(450))
            let bottomFocusItems = collectFocusItems(in: host.view, rect: CGRect(x: 0, y: 0, width: 4000, height: 4000))
            // 检查底部下半屏确实存在可聚焦的演职员圆形头像卡片（宽约 158pt）
            let castFocusHits = bottomFocusItems.filter { item in
                let f = item.frame
                return f.width >= 120 && f.width <= 200 && f.height >= 150 && f.height <= 260
            }
            XCTAssertGreaterThanOrEqual(castFocusHits.count, 3, "演职员列表必须有可聚焦的演职员卡片（当前命中 \(castFocusHits.count)）")

            if let outDir, !outDir.isEmpty {
                let dirURL = URL(fileURLWithPath: outDir, isDirectory: true)
                let renderer = UIGraphicsImageRenderer(bounds: keyWindow.bounds)
                let castImg = renderer.image { _ in keyWindow.drawHierarchy(in: keyWindow.bounds, afterScreenUpdates: true) }
                try? castImg.pngData()?.write(to: dirURL.appendingPathComponent("detail_cast.png"))
            }
        } else {
            XCTFail("详情页应包含纵向 ScrollView 以完整展示演职员行")
        }

        if let outDir, !outDir.isEmpty {
            let dirURL = URL(fileURLWithPath: outDir, isDirectory: true)
            let nasHost = UIHostingController(rootView: LocalNASManagerSheet(coordinator: coord).preferredColorScheme(.dark))
            keyWindow.rootViewController = nasHost
            try? await Task.sleep(for: .milliseconds(500))
            _ = await coord.checkScraperConnectivity()
            try? await Task.sleep(for: .milliseconds(400))
            let renderer = UIGraphicsImageRenderer(bounds: keyWindow.bounds)
            let nasImg = renderer.image { _ in keyWindow.drawHierarchy(in: keyWindow.bounds, afterScreenUpdates: true) }
            try? nasImg.pngData()?.write(to: dirURL.appendingPathComponent("nas_manager.png"))

            // 同步渲染原生 UIKit 首页与 7 列分类网格截屏，验收整卡对齐、零截半与底行聚焦完整不裁断
            var sampleHomeItems: [LocalMediaItem] = [godless]
            for idx in 1...21 {
                let sampleEntry = makeEntry(relPath: "movie/sample_\(idx)/sample_\(idx).mkv")
                let sampleEp = LocalEpisodeItem(
                    id: sampleEntry.fileKey, file: sampleEntry, seasonNumber: 1, episodeNumber: 1, partLabel: nil,
                    title: "电影样本 \(idx)", overview: "", airDate: "2024-01-01", runtimeMinutes: 120,
                    stillURL: godless.backdropURL, localStillFileName: nil,
                    specs: LocalTechSpecs(resolution: "4K", dynamicRange: "HDR", videoCodec: "HEVC", audioSummary: "Atmos", hasSubtitles: true)
                )
                let copy = LocalMediaItem(
                    id: "tmdb:movie:\(9000 + idx)", kind: .movie, section: .movies,
                    title: idx >= 15 ? "最终幻想：灵魂深处 \(idx)" : "电影样本 \(idx)", originalTitle: "", overview: "", year: "\(2010 + idx % 14)",
                    releaseDate: "2024-01-01", rating: 7.5 + Double(idx % 15) * 0.1, contentRating: "PG-13",
                    runtimeMinutes: 120, genres: ["科幻"], posterURL: godless.posterURL, backdropURL: godless.backdropURL,
                    logoURL: nil, cast: [], seasons: [LocalSeasonGroup(seasonNumber: 1, title: "第 1 季", episodes: [sampleEp])],
                    addedAt: Date().addingTimeInterval(Double(-idx * 60)),
                    tmdbID: 9000 + idx, bangumiID: nil, tvmazeID: nil, isMatched: true
                )
                sampleHomeItems.append(copy)
            }
            var durable2 = store.loadDurableState()
            durable2.nasConfig = NASShareConfig(displayName: "Lexar", host: "192.168.3.5", shareName: "DISK0", rootPath: "Video", username: "admin")
            _ = store.saveDurableState(durable2)
            store.replaceLibrarySnapshot(items: sampleHomeItems, unmatched: [], fingerprints: [])
            let homeCoord = LocalLibraryCoordinator(store: store)
            if let poster = godless.posterURL { _ = await TVArtworkCache.shared.loadImage(for: poster, maxPixelSize: 440) }

            let homeHost = UIHostingController(rootView:
                VStack(spacing: 0) {
                    Color.clear.frame(height: 84)
                    LocalHomeScreen(coordinator: homeCoord, openNASManager: {}, onSelectItem: { _ in }, onRematch: { _ in })
                }
                .ignoresSafeArea(edges: .bottom)
                .background(TVTheme.background.ignoresSafeArea())
                .preferredColorScheme(.dark)
            )
            keyWindow.rootViewController = homeHost
            try? await Task.sleep(for: .milliseconds(450))
            let homeImg = renderer.image { _ in keyWindow.drawHierarchy(in: keyWindow.bounds, afterScreenUpdates: true) }
            try? homeImg.pngData()?.write(to: dirURL.appendingPathComponent("home_native.png"))

            let catHost = UIHostingController(rootView:
                VStack(spacing: 0) {
                    Color.clear.frame(height: 84)
                    LocalCategoryScreen(section: .movies, coordinator: homeCoord, openNASManager: {}, onSelectItem: { _ in }, onRematch: { _ in })
                }
                .ignoresSafeArea(edges: .bottom)
                .background(TVTheme.background.ignoresSafeArea())
                .preferredColorScheme(.dark)
            )
            keyWindow.rootViewController = catHost
            try? await Task.sleep(for: .milliseconds(450))
            catHost.view.layoutIfNeeded()
            let catImg = renderer.image { _ in keyWindow.drawHierarchy(in: keyWindow.bounds, afterScreenUpdates: true) }
            try? catImg.pngData()?.write(to: dirURL.appendingPathComponent("category_native.png"))

            // 滚动到最后一行并模拟 1.06× 聚焦放大，严格断言底行片名与评分 0 像素裁切、第 3 行 0 像素探头
            func findCollectionView(in view: UIView) -> UICollectionView? {
                if let cv = view as? UICollectionView { return cv }
                for sub in view.subviews {
                    if let hit = findCollectionView(in: sub) { return hit }
                }
                return nil
            }
            if let gridCV = findCollectionView(in: catHost.view) {
                XCTAssertEqual(gridCV.bounds.height, TVNativeMetrics.twoRowGridViewportHeight, accuracy: 1.0,
                               "分类双行网格高度应精确锁定为 \(TVNativeMetrics.twoRowGridViewportHeight)pt")
                let maxY = max(-gridCV.contentInset.top, gridCV.contentSize.height + gridCV.contentInset.bottom - gridCV.bounds.height)
                gridCV.setContentOffset(CGPoint(x: 0, y: maxY), animated: false)
                gridCV.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(250))
                let lastRowIndexPath = IndexPath(item: 16, section: 0)
                if let bottomCell = gridCV.cellForItem(at: lastRowIndexPath) {
                    bottomCell.transform = CGAffineTransform(scaleX: 1.06, y: 1.06)
                    let cellRectInCV = bottomCell.frame
                    let visibleBottomY = gridCV.contentOffset.y + gridCV.bounds.height
                    XCTAssertLessThanOrEqual(cellRectInCV.maxY, visibleBottomY,
                                             "最底行聚焦放大 1.06× 后底部(\(cellRectInCV.maxY))必须完全落在视口(\(visibleBottomY))内，不得截断片名或评分")
                }
                let bottomImg = renderer.image { _ in keyWindow.drawHierarchy(in: keyWindow.bounds, afterScreenUpdates: true) }
                try? bottomImg.pngData()?.write(to: dirURL.appendingPathComponent("category_bottom_focused.png"))
            } else {
                XCTFail("分类页应包含原生 UICollectionView")
            }

            // 回归检查：点击演职员头像打开 LocalActorWorksSheet 后，真实 2:3 竖图氛围底光不得撑爆布局把前景顶出屏外黑屏
            if let firstCast = godless.cast.first {
                let actorSheetView = LocalActorWorksSheet(
                    member: firstCast,
                    works: [godless],
                    currentItemID: godless.id,
                    coordinator: homeCoord
                )
                .preferredColorScheme(.dark)
                let actorHost = UIHostingController(rootView: actorSheetView)
                keyWindow.rootViewController = actorHost
                try? await Task.sleep(for: .milliseconds(900))
                actorHost.view.layoutIfNeeded()
                let visibleControls = collectFocusItems(in: actorHost.view, rect: CGRect(x: 0, y: 0, width: 1920, height: 1080))
                    .filter { item in
                        guard let coordSpace = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace else { return true }
                        let rect = keyWindow.convert(item.frame, from: coordSpace)
                        return rect.minY >= 0 && rect.maxY <= 1080 && rect.width > 40 && rect.height > 40
                    }
                XCTAssertGreaterThanOrEqual(visibleControls.count, 1, "演员作品页必须有清晰落于 1080p 可视区内的作品海报（当前命中 \(visibleControls.count)）")
                let actorImg = renderer.image { _ in keyWindow.drawHierarchy(in: keyWindow.bounds, afterScreenUpdates: true) }
                try? actorImg.pngData()?.write(to: dirURL.appendingPathComponent("actor_sheet.png"))
            }
        }
    }

    func testMultiScopeDeletePlanAndPruningHandlesEpisodeSeasonAndSeries() {
        func makeEp(season: Int, ep: Int, size: Int64, subs: Int) -> LocalEpisodeItem {
            let subFiles = (0..<subs).map { idx in
                LocalSubtitleFile(
                    rawPath: "Video/Witcher/S0\(season)E0\(ep).\(idx).ass",
                    normalizedRelativePath: "episode/Witcher/S0\(season)E0\(ep).\(idx).ass",
                    fileName: "Witcher_S0\(season)E0\(ep).\(idx).ass",
                    format: "ass",
                    languageLabel: "中文",
                    size: 120_000
                )
            }
            let file = LocalFileEntry(
                rawSharePath: "Video/Witcher/Witcher_S0\(season)E0\(ep).mp4",
                normalizedRelativePath: "episode/Witcher/Witcher_S0\(season)E0\(ep).mp4",
                fileName: "Witcher_S0\(season)E0\(ep).mp4",
                size: size,
                modifiedAt: Date(),
                sidecarSubtitles: subFiles
            )
            return LocalEpisodeItem(
                id: file.fileKey, file: file, seasonNumber: season, episodeNumber: ep, partLabel: nil,
                title: "第 \(ep) 集", overview: "", airDate: "2021-12-17", runtimeMinutes: 60,
                stillURL: nil, localStillFileName: nil,
                specs: LocalTechSpecs(resolution: "1080p", dynamicRange: nil, videoCodec: "H.264", audioSummary: nil, hasSubtitles: subs > 0)
            )
        }

        let s2Eps = (1...3).map { makeEp(season: 2, ep: $0, size: 1_500_000_000, subs: 1) }
        let s3Eps = (1...2).map { makeEp(season: 3, ep: $0, size: 2_000_000_000, subs: 2) }
        let s2 = LocalSeasonGroup(seasonNumber: 2, title: "第 2 季", episodes: s2Eps)
        let s3 = LocalSeasonGroup(seasonNumber: 3, title: "第 3 季", episodes: s3Eps)
        let witcher = LocalMediaItem(
            id: "tmdb:tv:71912", kind: .series, section: .series, title: "猎魔人", originalTitle: "The Witcher",
            overview: "", year: "2019", releaseDate: "2019-12-20", rating: 8.0, contentRating: "TV-MA",
            runtimeMinutes: 60, genres: [], posterURL: nil, backdropURL: nil, logoURL: nil, cast: [],
            seasons: [s2, s3], addedAt: Date(), tmdbID: 71912, bangumiID: nil, tvmazeID: nil, isMatched: true
        )
        let otherMovie = LocalMediaItem(
            id: "tmdb:movie:11", kind: .movie, section: .movies, title: "星球大战", originalTitle: "Star Wars",
            overview: "", year: "1977", releaseDate: "1977-05-25", rating: 8.2, contentRating: nil,
            runtimeMinutes: 121, genres: [], posterURL: nil, backdropURL: nil, logoURL: nil, cast: [],
            seasons: [LocalSeasonGroup(seasonNumber: 1, title: "正片", episodes: [makeEp(season: 1, ep: 1, size: 10_000_000_000, subs: 0)])],
            addedAt: Date(), tmdbID: 11, bangumiID: nil, tvmazeID: nil, isMatched: true
        )

        // 1) 删除计划体积、字幕计数与提示文案准确性
        let singlePlan = LocalDeletePlan.singleEpisode(s2Eps[0], itemTitle: witcher.title)
        XCTAssertEqual(singlePlan.episodes.count, 1)
        XCTAssertEqual(singlePlan.totalBytes, 1_500_000_000)
        XCTAssertEqual(singlePlan.sidecarSubtitleCount, 1)
        XCTAssertTrue(singlePlan.confirmMessage.contains("Witcher_S02E01.mp4"))

        let seasonPlan = LocalDeletePlan.season(s2, itemTitle: witcher.title)
        XCTAssertEqual(seasonPlan.episodes.count, 3)
        XCTAssertEqual(seasonPlan.totalBytes, 4_500_000_000)
        XCTAssertEqual(seasonPlan.sidecarSubtitleCount, 3)
        XCTAssertTrue(seasonPlan.confirmTitle.contains("第 2 季"))

        let allPlan = LocalDeletePlan.entireItem(witcher)
        XCTAssertEqual(allPlan.episodes.count, 5)
        XCTAssertEqual(allPlan.totalBytes, 8_500_000_000)
        XCTAssertEqual(allPlan.sidecarSubtitleCount, 7)
        XCTAssertTrue(allPlan.confirmMessage.contains("全部 5 个视频文件"))

        // 2) 删单集：第 2 季剩 2 集，第 3 季与无关电影不受影响
        let afterSingle = LocalLibraryCoordinator.pruningDeletedEpisodes(
            episodeIDs: Set([s2Eps[0].id]), itemID: witcher.id, from: [witcher, otherMovie]
        )
        XCTAssertEqual(afterSingle.count, 2)
        XCTAssertEqual(afterSingle[0].seasons.map(\.seasonNumber), [2, 3])
        XCTAssertEqual(afterSingle[0].seasons[0].episodes.count, 2)
        XCTAssertEqual(afterSingle[0].seasons[1].episodes.count, 2)

        // 3) 删整季：第 2 季被移除，仅保留第 3 季
        let afterSeason = LocalLibraryCoordinator.pruningDeletedEpisodes(
            episodeIDs: Set(s2Eps.map(\.id)), itemID: witcher.id, from: [witcher, otherMovie]
        )
        XCTAssertEqual(afterSeason.count, 2)
        XCTAssertEqual(afterSeason[0].seasons.map(\.seasonNumber), [3])
        XCTAssertEqual(afterSeason[0].allEpisodes.count, 2)

        // 4) 删整部剧：整张卡片从片库移除，无关电影完好保留
        let afterAll = LocalLibraryCoordinator.pruningDeletedEpisodes(
            episodeIDs: Set(witcher.allEpisodes.map(\.id)), itemID: witcher.id, from: [witcher, otherMovie]
        )
        XCTAssertEqual(afterAll.map(\.id), [otherMovie.id])

        // 5) 多版本电影（同片 WEBrip + BDrip）与真正蓝光分段（Air + 真心为你）准确区分
        let evaWeb = LocalEpisodeItem(
            id: "eva-web",
            file: LocalFileEntry(
                rawSharePath: "Video/acg/EVA/Evangelion.3.0+1.01.Thrice.Upon.a.Time.2021.WEBrip.AAC.1080p.mp4",
                normalizedRelativePath: "acg/EVA/Evangelion.3.0+1.01.Thrice.Upon.a.Time.2021.WEBrip.AAC.1080p.mp4",
                fileName: "Evangelion.3.0+1.01.Thrice.Upon.a.Time.2021.WEBrip.AAC.1080p.mp4",
                size: 5_960_000_000, modifiedAt: Date(), sidecarSubtitles: []
            ),
            seasonNumber: 1, episodeNumber: 1, partLabel: nil, title: "天鹰战士：最后的冲击",
            overview: "", airDate: "2021-03-08", runtimeMinutes: 154, stillURL: nil, localStillFileName: nil,
            specs: LocalTechSpecs(resolution: "1080p", dynamicRange: nil, videoCodec: "H.264", audioSummary: "AAC 2.0", hasSubtitles: false)
        )
        let evaBD = LocalEpisodeItem(
            id: "eva-bd",
            file: LocalFileEntry(
                rawSharePath: "Video/acg/EVA/New Film_BDrip_1080P_h264_flac/福音战士新剧场版：终 (2021).mp4",
                normalizedRelativePath: "acg/EVA/New Film_BDrip_1080P_h264_flac/福音战士新剧场版：终 (2021).mp4",
                fileName: "福音战士新剧场版：终 (2021).mp4",
                size: 6_150_000_000, modifiedAt: Date(), sidecarSubtitles: []
            ),
            seasonNumber: 1, episodeNumber: 1, partLabel: nil, title: "天鹰战士：最后的冲击",
            overview: "", airDate: "2021-03-08", runtimeMinutes: 154, stillURL: nil, localStillFileName: nil,
            specs: LocalTechSpecs(resolution: "1080p", dynamicRange: nil, videoCodec: "H.264", audioSummary: "FLAC", hasSubtitles: true)
        )
        let multiVersionEVA = LocalMediaItem(
            id: "tmdb:movie:283566", kind: .movie, section: .anime, title: "天鹰战士：最后的冲击", originalTitle: "",
            overview: "", year: "2021", releaseDate: "2021-03-08", rating: 8.2, contentRating: nil,
            runtimeMinutes: 154, genres: [], posterURL: nil, backdropURL: nil, logoURL: nil, cast: [],
            seasons: [LocalSeasonGroup(seasonNumber: 1, title: "蓝光分段", episodes: [evaWeb, evaBD])],
            addedAt: Date(), tmdbID: 283566, bangumiID: nil, tvmazeID: nil, isMatched: true
        )
        XCTAssertTrue(multiVersionEVA.isMultiVersionMovie)
        XCTAssertEqual(multiVersionEVA.posterCornerBadge, "2 版本")
        XCTAssertEqual(evaWeb.versionDisplayCaption(index: 1), "版本 1 · WEBrip · AAC 2.0")
        XCTAssertEqual(evaBD.versionDisplayCaption(index: 2), "版本 2 · BDrip · FLAC · 字幕")
        XCTAssertNotEqual(evaWeb.versionDisplayCaption(index: 1), evaBD.versionDisplayCaption(index: 2))
    }

    @MainActor
    func testMarqueeLabelActivatesOnlyWhenFocusedAndOverflowing() {
        let label = TVMarqueeLabel(frame: CGRect(x: 0, y: 0, width: 214, height: 30))
        label.font = .systemFont(ofSize: 23, weight: .semibold)
        label.textColor = .white
        label.layoutIfNeeded()

        // 1) 超长片名在未聚焦时不得启动跑马灯动画（零后台开销）
        label.text = "新世纪福音战士剧场版：Air／真心为你"
        XCTAssertFalse(label.isMarqueeAnimating, "未聚焦时不应运行跑马灯动画")

        // 2) 聚焦超长片名时自动启动 CoreAnimation GPU 跑马灯
        label.isMarqueeActive = true
        XCTAssertTrue(label.isMarqueeAnimating, "聚焦超长片名时应自动启动平滑滚屏动画")

        // 3) 失焦后立刻停止动画并复位，防止复用单元格残留滚动
        label.isMarqueeActive = false
        XCTAssertFalse(label.isMarqueeAnimating, "失焦后应立即停止跑马灯动画")

        // 4) 短片名即使聚焦也不应无谓滚动
        label.text = "无神"
        label.isMarqueeActive = true
        XCTAssertFalse(label.isMarqueeAnimating, "未超宽的短片名不应启动滚动")
    }

    // MARK: - 14. 直连 SMB 预读流：4 MiB 文件头常驻缓存 + 远距 Cues 跳转 + 小跨度复用 + 瞬时取消

    func testSMBReadAheadSessionHeaderCacheSeekAndCancel() {
        final class MemoryChunkSource: SMBByteStreamSource, @unchecked Sendable {
            let displayName = "Yellowstone.Synthetic.mkv"
            let data: Data
            let chunkSize: Int
            let queue = DispatchQueue(label: "test.mem.smb.source", attributes: .concurrent)

            var knownFileSize: Int64 { Int64(data.count) }

            init(data: Data, chunkSize: Int = 512 * 1024) {
                self.data = data
                self.chunkSize = chunkSize
            }

            func startStreaming(
                from offset: Int64,
                onChunk: @Sendable @escaping (_ chunkOffset: Int64, _ totalSize: Int64, _ data: Data) -> Bool,
                completion: @Sendable @escaping (_ error: Error?) -> Void
            ) {
                queue.async {
                    var pos = Int(max(0, offset))
                    let total = self.data.count
                    while pos < total {
                        let end = min(pos + self.chunkSize, total)
                        let slice = self.data.subdata(in: pos..<end)
                        let keepGoing = onChunk(Int64(pos), Int64(total), slice)
                        if !keepGoing {
                            completion(nil)
                            return
                        }
                        pos = end
                    }
                    completion(nil)
                }
            }
        }

        // 构造 8 MiB 可逐字节校验的伪随机文件（模拟 MKV 头 + Cluster + 尾部 Cues）
        let totalLen = 8 * 1024 * 1024
        var raw = Data(count: totalLen)
        raw.withUnsafeMutableBytes { ptr in
            let bytes = ptr.bindMemory(to: UInt8.self)
            for i in 0..<totalLen {
                bytes[i] = UInt8((i &* 131 &+ (i >> 8) &* 17) & 0xFF)
            }
        }

        let source = MemoryChunkSource(data: raw, chunkSize: 512 * 1024)
        let session = SMBReadAheadSession(source: source)
        defer { session.close() }

        XCTAssertEqual(session.size(), Int64(totalLen))
        XCTAssertEqual(session.seek(to: 0), 0)

        func readExact(_ count: Int) -> Data {
            var out = Data()
            out.reserveCapacity(count)
            var tmp = [CChar](repeating: 0, count: min(count, 256 * 1024))
            while out.count < count {
                let want = min(tmp.count, count - out.count)
                let got = tmp.withUnsafeMutableBufferPointer { buf in
                    session.read(into: buf.baseAddress!, maxBytes: want)
                }
                if got <= 0 { break }
                tmp.withUnsafeBytes { bytes in
                    out.append(contentsOf: bytes.prefix(Int(got)))
                }
            }
            return out
        }

        // 1) 读前 64 KB EBML 头
        let head = readExact(64 * 1024)
        XCTAssertEqual(head, raw.subdata(in: 0..<(64 * 1024)))

        // 2) 跳至文件末尾读 16 KB Matroska Cues
        let cuesOffset = Int64(totalLen - 16 * 1024)
        XCTAssertEqual(session.seek(to: cuesOffset), cuesOffset)
        let cues = readExact(16 * 1024)
        XCTAssertEqual(cues, raw.subdata(in: Int(cuesOffset)..<totalLen))

        // 3) 跳回 Cluster 0（50 KB），必须命中 4 MiB 文件头常驻缓存，且跨越 4 MiB 边界到 5.5 MiB 零错误
        let clusterStart: Int64 = 50 * 1024
        let clusterLen = (5 * 1024 * 1024 + 512 * 1024) - Int(clusterStart)
        XCTAssertEqual(session.seek(to: clusterStart), clusterStart)
        let clusterData = readExact(clusterLen)
        XCTAssertEqual(clusterData.count, clusterLen)
        XCTAssertEqual(clusterData, raw.subdata(in: Int(clusterStart)..<(Int(clusterStart) + clusterLen)))
        XCTAssertGreaterThan(session.headerCacheHitCountForTest, 0, "跳回片头必须命中 4 MiB 内存常驻缓存")

        // 4) 小跨度前跳（+512 KB <= 2 MiB）应复用当前活跃流而不重新打开句柄
        let launchesBeforeSmallSkip = session.producerLaunchCountForTest
        let skipTarget = Int64(Int(clusterStart) + clusterLen + 512 * 1024)
        XCTAssertEqual(session.seek(to: skipTarget), skipTarget)
        let afterSkip = readExact(64 * 1024)
        XCTAssertEqual(afterSkip, raw.subdata(in: Int(skipTarget)..<(Int(skipTarget) + 64 * 1024)))
        XCTAssertEqual(session.producerLaunchCountForTest, launchesBeforeSmallSkip, "2 MiB 内的小跨度前跳不得重开 SMB 流")

        // 5) 取消后立即返回 -1，绝不阻塞
        session.cancel()
        var oneByte: CChar = 0
        XCTAssertEqual(session.read(into: &oneByte, maxBytes: 1), -1)
    }

    // MARK: - 15. `atpsmb://` 直连 libmpv 秒开播放（含 1080p TrueHD 5.1 MKV 与后台轨道读取无死锁验证）

    @MainActor
    func testDirectATPSMBPlaybackStartsFastWithoutMainThreadDeadlock() async throws {
        final class DataByteStreamSource: SMBByteStreamSource, @unchecked Sendable {
            let displayName: String
            let data: Data
            let queue = DispatchQueue(label: "test.atpsmb.data", attributes: .concurrent)

            var knownFileSize: Int64 { Int64(data.count) }

            init(name: String, data: Data) {
                self.displayName = name
                self.data = data
            }

            func startStreaming(
                from offset: Int64,
                onChunk: @Sendable @escaping (_ chunkOffset: Int64, _ totalSize: Int64, _ data: Data) -> Bool,
                completion: @Sendable @escaping (_ error: Error?) -> Void
            ) {
                queue.async {
                    var pos = Int(max(0, offset))
                    let total = self.data.count
                    let chunk = 512 * 1024
                    while pos < total {
                        let end = min(pos + chunk, total)
                        if !onChunk(Int64(pos), Int64(total), self.data.subdata(in: pos..<end)) {
                            completion(nil)
                            return
                        }
                        pos = end
                    }
                    completion(nil)
                }
            }
        }

        // 优先使用本机生成的 1080p H.264 + TrueHD 5.1 MKV，若在干净 CI 环境缺失则自动构造标准 44.1kHz PCM WAV
        let truehdPath = "/Users/xtt/.gemini/antigravity/brain/b07b9bfd-ddc0-4974-8ba3-da16e835f754/scratch/test_truehd51.mkv"
        let mediaData: Data
        let ext: String
        if let mkv = try? Data(contentsOf: URL(fileURLWithPath: truehdPath)), !mkv.isEmpty {
            mediaData = mkv
            ext = "mkv"
        } else {
            // 自包含 3 秒 44.1kHz 16-bit 立体声 WAV（零外部文件依赖）
            let sampleRate: UInt32 = 44_100
            let sampleCount = Int(sampleRate) * 3
            let pcmBytes = sampleCount * 4
            var wav = Data()
            func appendLE<T: FixedWidthInteger>(_ v: T) {
                var le = v.littleEndian
                withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
            }
            wav.append(contentsOf: "RIFF".utf8)
            appendLE(UInt32(36 + pcmBytes))
            wav.append(contentsOf: "WAVEfmt ".utf8)
            appendLE(UInt32(16))
            appendLE(UInt16(1))
            appendLE(UInt16(2))
            appendLE(sampleRate)
            appendLE(sampleRate * 4)
            appendLE(UInt16(4))
            appendLE(UInt16(16))
            wav.append(contentsOf: "data".utf8)
            appendLE(UInt32(pcmBytes))
            wav.append(Data(count: pcmBytes))
            mediaData = wav
            ext = "wav"
        }

        let source = DataByteStreamSource(name: "sample.\(ext)", data: mediaData)
        let (token, streamURL) = SMBMPVStreamRegistry.shared.registerCustomSource(source, fileExtension: ext)
        defer { SMBMPVStreamRegistry.shared.unregister(token: token) }

        let keyWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        keyWindow.makeKeyAndVisible()

        struct CoverHost: View {
            let url: URL
            let controller: LocalMPVPlayerController
            @State private var presented = true

            var body: some View {
                Color.black
                    .fullScreenCover(isPresented: $presented) {
                        LocalMPVVideoSurface(
                            controller: controller,
                            streamURL: url,
                            startPosition: 0,
                            externalSubtitles: [],
                            preference: LocalTrackPreference()
                        )
                        .ignoresSafeArea()
                    }
            }
        }

        let player = LocalMPVPlayerController()
        let host = UIHostingController(rootView: CoverHost(url: streamURL, controller: player))
        keyWindow.rootViewController = host

        let t0 = Date()
        var started = false
        for _ in 0..<25 {
            try? await Task.sleep(for: .milliseconds(150))
            if player.isReady && !player.isBuffering && player.currentTime > 0.1 {
                started = true
                break
            }
            if player.errorMessage != nil { break }
        }
        let elapsedMs = Int(Date().timeIntervalSince(t0) * 1000)
        print("ATPSMB_PLAYBACK_START_MS: \(elapsedMs)ms ext=\(ext) ready=\(player.isReady) buf=\(player.isBuffering) pos=\(String(format: "%.2f", player.currentTime)) dur=\(String(format: "%.2f", player.duration)) audioTracks=\(player.audioTracks.count)")

        XCTAssertNil(player.errorMessage, "atpsmb:// 直连播放不应报错：\(player.errorMessage ?? "")")
        XCTAssertTrue(started, "atpsmb:// 直连流必须在 3.5s 内起播且退出缓冲状态（耗时 \(elapsedMs)ms）")
        XCTAssertGreaterThan(player.duration, 2.0, "应正确解析视频时长")
        XCTAssertGreaterThanOrEqual(player.audioTracks.count, 1, "后台 mpvQueue 轨道扫描应成功返回至少 1 条音轨")
        XCTAssertLessThan(elapsedMs, 3500, "本地直连起播应秒开（实际 \(elapsedMs)ms）")

        player.shutdown()
        try? await Task.sleep(for: .milliseconds(250))
    }

    // MARK: - 16. 亮灰背景聚焦阴影 0 裁切 + 现代化左右边缘渐隐与方向提示验收

    @MainActor
    func testFocusedEpisodeShadowAndEdgeScrollAffordance() async throws {
        let dummyEpModels = (1...6).map { idx in
            TVEpisodeCellModel(
                episode: LocalEpisodeItem(
                    id: "ep-\(idx)",
                    file: makeEntry(relPath: "episode/Yellowstone/S01E0\(idx).mkv"),
                    seasonNumber: 1,
                    episodeNumber: idx,
                    partLabel: nil,
                    title: idx == 4 ? "长黑列车" : (idx == 5 ? "回家" : "剧集 \(idx)"),
                    overview: "",
                    airDate: "2018-07-01",
                    runtimeMinutes: 51,
                    stillURL: nil,
                    localStillFileName: nil,
                    specs: LocalTechSpecs(resolution: "1080p", dynamicRange: nil, videoCodec: "H.264", audioSummary: "TrueHD 5.1", hasSubtitles: true)
                ),
                watchState: nil
            )
        }
        let bgColor = Color(red: 0.56, green: 0.58, blue: 0.61)
        let stripView = ZStack {
            bgColor.ignoresSafeArea()
            VStack(spacing: 40) {
                TVNativeEpisodeStripView(
                    episodes: dummyEpModels,
                    seasonToken: 1,
                    onFocusEpisode: { _ in },
                    onSelectEpisode: { _ in },
                    onToggleWatched: { _ in },
                    onDeleteEpisode: { _ in },
                    requestLocalStill: { _ in nil }
                )
                .frame(height: TVNativeMetrics.episodeSize.height + TVNativeMetrics.stripFocusPadY * 2)
                .ignoresSafeArea(.container, edges: .horizontal)
            }
        }

        let keyWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        keyWindow.makeKeyAndVisible()

        let stripHost = UIHostingController(rootView: stripView)
        keyWindow.rootViewController = stripHost
        try? await Task.sleep(for: .milliseconds(350))
        stripHost.view.layoutIfNeeded()

        func findCV(in v: UIView) -> UICollectionView? {
            if let cv = v as? UICollectionView { return cv }
            for sub in v.subviews { if let hit = findCV(in: sub) { return hit } }
            return nil
        }
        func findView(in v: UIView, id: String) -> UIView? {
            if v.accessibilityIdentifier == id { return v }
            for sub in v.subviews { if let hit = findView(in: sub, id: id) { return hit } }
            return nil
        }

        let cv = try XCTUnwrap(findCV(in: stripHost.view))
        let fadeContainer = try XCTUnwrap(findView(in: stripHost.view, id: "shelf.fade.container"))

        // 1) 在起始位置（显示第 1~4 集，右侧还有第 5~6 集）：仅右侧启用 7 阶 Smoothstep 渐隐，无箭头图标
        XCTAssertNil(findView(in: stripHost.view, id: "shelf.edge.left"), "不应渲染左侧箭头图标")
        XCTAssertNil(findView(in: stripHost.view, id: "shelf.edge.right"), "不应渲染右侧箭头图标")
        XCTAssertEqual(fadeContainer.accessibilityValue, "0,1", "起点状态应仅右侧渐隐")
        XCTAssertNotNil(fadeContainer.layer.mask, "有隐藏内容时应启用 GPU 渐隐遮罩")

        // 2) 模拟第 4 张卡片聚焦态，核验顶部阴影无裁切断层
        let cvFrameInWindow = cv.convert(cv.bounds, to: keyWindow)
        if let cell4 = cv.cellForItem(at: IndexPath(item: 3, section: 0)) {
            XCTAssertFalse(cell4.clipsToBounds)
            XCTAssertFalse(cell4.contentView.clipsToBounds)
            cell4.transform = CGAffineTransform(scaleX: 1.045, y: 1.045)
            cell4.layer.zPosition = 10
            for sub in cell4.contentView.subviews {
                if sub.layer.shadowRadius > 0 { sub.layer.shadowOpacity = 0.62 }
                if sub.layer.borderWidth > 0 {
                    sub.layer.borderWidth = 2.5
                    sub.layer.borderColor = UIColor.white.withAlphaComponent(0.95).cgColor
                }
            }
        }

        let renderer = UIGraphicsImageRenderer(bounds: keyWindow.bounds)
        let imgStart = renderer.image { _ in keyWindow.drawHierarchy(in: keyWindow.bounds, afterScreenUpdates: true) }
        try? imgStart.pngData()?.write(to: URL(fileURLWithPath: "/Users/xtt/.gemini/antigravity/brain/b07b9bfd-ddc0-4974-8ba3-da16e835f754/scratch/diag_edge_start_v2.png"))

        // 校验顶部阴影边界无阶跃裁切
        if let cgImage = imgStart.cgImage {
            let width = cgImage.width
            let height = cgImage.height
            let scale = CGFloat(width) / keyWindow.bounds.width
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let ctx = CGContext(
                data: &pixels, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            ctx?.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            func lumaAt(ptX: CGFloat, ptY: CGFloat) -> Int {
                let px = min(max(0, Int((ptX * scale).rounded())), width - 1)
                let py = min(max(0, Int((ptY * scale).rounded())), height - 1)
                let off = (py * width + px) * 4
                return (Int(pixels[off]) * 299 + Int(pixels[off + 1]) * 587 + Int(pixels[off + 2]) * 114) / 1000
            }
            let sideInset = TVNativeMetrics.horizontalSideInset(forContainerWidth: cv.bounds.width)
            let card4MidX = cvFrameInWindow.maxX - sideInset - TVNativeMetrics.episodeSize.width * 0.5
            let topEdgeY = cvFrameInWindow.minY
            let topJump = abs(lumaAt(ptX: card4MidX, ptY: topEdgeY + 2) - lumaAt(ptX: card4MidX, ptY: topEdgeY - 2))
            print("SHADOW_CLIP_CHECK: topJump=\(topJump) fade=\(fadeContainer.accessibilityValue ?? "")")
            XCTAssertLessThanOrEqual(topJump, 4, "顶部裁切线不得出现可见阴影断层")
        }

        // 3) 滚动至中间（左右均有隐藏内容）：两侧同时渐隐
        let sideInset = TVNativeMetrics.horizontalSideInset(forContainerWidth: cv.bounds.width)
        let pitch = TVNativeMetrics.episodeSize.width + TVNativeMetrics.episodeGapX
        cv.setContentOffset(CGPoint(x: -sideInset + pitch, y: -TVNativeMetrics.stripFocusPadY), animated: false)
        cv.delegate?.scrollViewDidScroll?(cv)
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(fadeContainer.accessibilityValue, "1,1", "中段应左右两侧同时渐隐")
        let imgMid = renderer.image { _ in keyWindow.drawHierarchy(in: keyWindow.bounds, afterScreenUpdates: true) }
        try? imgMid.pngData()?.write(to: URL(fileURLWithPath: "/Users/xtt/.gemini/antigravity/brain/b07b9bfd-ddc0-4974-8ba3-da16e835f754/scratch/diag_edge_mid_v2.png"))

        // 4) 滚动至最右端：仅左侧渐隐，右侧完全清晰
        let maxOffsetX = cv.collectionViewLayout.collectionViewContentSize.width + sideInset - cv.bounds.width
        cv.setContentOffset(CGPoint(x: maxOffsetX, y: -TVNativeMetrics.stripFocusPadY), animated: false)
        cv.delegate?.scrollViewDidScroll?(cv)
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(fadeContainer.accessibilityValue, "1,0", "滚至末尾时应仅左侧渐隐")
    }

    // MARK: - 17. 蓝光冗长音轨/字幕标签精简测试

    func testPlayerMediaTrackCompactDisplayLabels() {
        let trueHD = PlayerMediaTrack(
            id: 1,
            kind: "audio",
            title: "Dolby TrueHD Audio / 5.1 / 48 kHz / 1244 kbps / 16-bit",
            lang: "eng",
            codec: "truehd",
            channels: 6,
            isExternal: false,
            isSelected: true
        )
        XCTAssertEqual(trueHD.displayLabel, "英语 · TrueHD 5.1")

        let compat = PlayerMediaTrack(
            id: 2,
            kind: "audio",
            title: "Compatibility Track / Dolby Digital Audio / 5.1 / 48 kHz / 640 kbps",
            lang: "eng",
            codec: "ac3",
            channels: 6,
            isExternal: false,
            isSelected: false
        )
        XCTAssertEqual(compat.displayLabel, "英语 · 兼容轨 · DD 5.1")

        let extSub = PlayerMediaTrack(
            id: 3,
            kind: "sub",
            title: "中英双字",
            lang: "zh",
            codec: "ass",
            channels: 0,
            isExternal: true,
            isSelected: true
        )
        XCTAssertEqual(extSub.displayLabel, "中英双字 · 外挂")
    }

    // MARK: - 18. 播放页控制栏焦点树与 1080p 视觉核验

    @MainActor
    func testPlaybackScreenFocusTreeContainsFocusableCatcherAndHUDControls() async throws {
        let epEntry = makeEntry(relPath: "episode/Yellowstone/Yellowstone.S01E01.1080p.BluRay.REMUX.TrueHD.5.1.mkv")
        let ep = LocalEpisodeItem(
            id: epEntry.fileKey,
            file: epEntry,
            seasonNumber: 1,
            episodeNumber: 1,
            partLabel: nil,
            title: "拂晓",
            overview: "",
            airDate: "2018-06-20",
            runtimeMinutes: 92,
            stillURL: nil,
            localStillFileName: nil,
            specs: LocalTechSpecs(resolution: "1080p", dynamicRange: nil, videoCodec: "H.264", audioSummary: "TrueHD 5.1", hasSubtitles: true)
        )
        let show = LocalMediaItem(
            id: "tmdb:tv:73586",
            kind: .series,
            section: .series,
            title: "黄石",
            originalTitle: "Yellowstone",
            overview: "",
            year: "2018",
            releaseDate: "2018-06-20",
            rating: 8.3,
            contentRating: "TV-MA",
            runtimeMinutes: 92,
            genres: ["西部", "剧情"],
            posterURL: nil,
            backdropURL: nil,
            logoURL: nil,
            cast: [],
            seasons: [LocalSeasonGroup(seasonNumber: 1, title: "第 1 季", episodes: [ep])],
            addedAt: Date(),
            tmdbID: 73586,
            bangumiID: nil,
            tvmazeID: nil,
            isMatched: true
        )

        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("atp-pb-hud-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }
        let suiteName = "atp.pb.hud.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = LocalLibraryStore(defaults: defaults, durableKey: "pb.hud", cacheDirectory: tmpRoot)
        let coord = LocalLibraryCoordinator(store: store)

        let keyWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        keyWindow.makeKeyAndVisible()

        // 以初始展开 HUD 状态挂载，核验进度条与操作按钮全部进入原生 tvOS UIFocusSystem
        let screen = LocalPlaybackScreen(
            item: show,
            currentEpisode: ep,
            coordinator: coord,
            initialHUDVisibleForPreview: true
        )
        .preferredColorScheme(.dark)

        let host = UIHostingController(rootView: screen)
        keyWindow.rootViewController = host
        try? await Task.sleep(for: .milliseconds(450))
        host.view.layoutIfNeeded()

        func collectFocusItems(in env: UIFocusEnvironment, seen: inout Set<ObjectIdentifier>, out: inout [UIFocusItem]) {
            let id = ObjectIdentifier(env)
            guard !seen.contains(id) else { return }
            seen.insert(id)
            if let item = env as? UIFocusItem, item.canBecomeFocused {
                out.append(item)
            }
            if let container = env.focusItemContainer {
                for child in container.focusItems(in: CGRect(x: -500, y: -500, width: 3000, height: 2200)) {
                    if child.canBecomeFocused {
                        let cid = ObjectIdentifier(child)
                        if !seen.contains(cid) {
                            seen.insert(cid)
                            out.append(child)
                        }
                    }
                    collectFocusItems(in: child, seen: &seen, out: &out)
                }
            }
            if let view = env as? UIView {
                for sub in view.subviews {
                    collectFocusItems(in: sub, seen: &seen, out: &out)
                }
            }
        }

        var seen: Set<ObjectIdentifier> = []
        var focusables: [UIFocusItem] = []
        collectFocusItems(in: host.view, seen: &seen, out: &focusables)
        print("PLAYBACK_HUD_FOCUSABLES: count=\(focusables.count) sizes=\(focusables.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" })")
        // 至少包含：全宽可聚焦进度条 + 暂停 + -15s + +15s + 字幕（共 ≥ 5 个可聚焦控件）
        XCTAssertGreaterThanOrEqual(focusables.count, 5, "播放控制栏必须包含可聚焦进度条与全部操作按钮（实际 \(focusables.count)）")
        XCTAssertTrue(focusables.contains(where: { $0.frame.width >= 1000 }), "进度条必须作为全宽独立可聚焦项进入焦点树")

        // 校验顶部与底部渐变遮罩严格全宽铺满至 x=4 与 x=1916（不得在电视左右安全区留出 80pt 未遮罩亮条）
        let brightScreen = LocalPlaybackScreen(
            item: show,
            currentEpisode: ep,
            coordinator: coord,
            initialHUDVisibleForPreview: true,
            previewCanvasColor: Color(red: 0.78, green: 0.80, blue: 0.84)
        )
        .preferredColorScheme(.dark)
        let brightHost = UIHostingController(rootView: brightScreen)
        keyWindow.rootViewController = brightHost
        try? await Task.sleep(for: .milliseconds(350))
        brightHost.view.layoutIfNeeded()

        let renderer = UIGraphicsImageRenderer(bounds: keyWindow.bounds)
        let img = renderer.image { _ in keyWindow.drawHierarchy(in: keyWindow.bounds, afterScreenUpdates: true) }
        try? img.pngData()?.write(to: URL(fileURLWithPath: "/Users/xtt/.gemini/antigravity/brain/b07b9bfd-ddc0-4974-8ba3-da16e835f754/scratch/playback_hud_verify.png"))

        if let cgImage = img.cgImage {
            let width = cgImage.width
            let height = cgImage.height
            let scale = CGFloat(width) / keyWindow.bounds.width
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let ctx = CGContext(
                data: &pixels, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            ctx?.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            func lumaAt(ptX: CGFloat, ptY: CGFloat) -> Int {
                let px = min(max(0, Int((ptX * scale).rounded())), width - 1)
                let py = min(max(0, Int((ptY * scale).rounded())), height - 1)
                let off = (py * width + px) * 4
                return (Int(pixels[off]) * 299 + Int(pixels[off + 1]) * 587 + Int(pixels[off + 2]) * 114) / 1000
            }
            // 画面开阔亮灰区（y=360 避开中央缓冲胶囊）亮度约 204；顶部（y=20）与底部（y=1060）的最左（x=8）、中（x=960）、最右（x=1912）必须同样被暗色遮罩覆盖
            let midBright = lumaAt(ptX: 960, ptY: 360)
            let topLeft = lumaAt(ptX: 8, ptY: 20)
            let topMid = lumaAt(ptX: 960, ptY: 20)
            let topRight = lumaAt(ptX: 1912, ptY: 20)
            let botLeft = lumaAt(ptX: 8, ptY: 1060)
            let botMid = lumaAt(ptX: 960, ptY: 1060)
            let botRight = lumaAt(ptX: 1912, ptY: 1060)
            print("PLAYBACK_HUD_SCRIM: midBright=\(midBright) top=(\(topLeft),\(topMid),\(topRight)) bot=(\(botLeft),\(botMid),\(botRight))")
            XCTAssertGreaterThan(midBright, 150, "对照亮底采样区应为亮灰背景")
            XCTAssertLessThan(topLeft, midBright / 2, "顶部遮罩左侧必须铺满屏幕边缘（实测 \(topLeft) vs 亮底 \(midBright)）")
            XCTAssertLessThan(topRight, midBright / 2, "顶部遮罩右侧必须铺满屏幕边缘（实测 \(topRight) vs 亮底 \(midBright)）")
            XCTAssertLessThan(botLeft, midBright / 3, "底部遮罩左侧必须铺满屏幕边缘（实测 \(botLeft) vs 亮底 \(midBright)）")
            XCTAssertLessThan(botRight, midBright / 3, "底部遮罩右侧必须铺满屏幕边缘（实测 \(botRight) vs 亮底 \(midBright)）")
            XCTAssertLessThanOrEqual(abs(topLeft - topMid), 12, "顶部遮罩左边缘与中段应均匀一致")
            XCTAssertLessThanOrEqual(abs(botRight - botMid), 12, "底部遮罩右边缘与中段应均匀一致")
        }
    }

    // MARK: - 19. 外挂 UTF-16LE/前导空格 ASS 字幕自动修复 + 全片库默认中文字幕优先级 + libmpv 实际加载验收

    @MainActor
    func testSubtitleNormalizerAndChineseDefaultSelectionWithLibmpv() async throws {
        // 1) 构造与真实《黄石》完全一致的 SrtEdit UTF-16LE BOM + 前导空格 ASS
        let sampleASS = """
         [Script Info]
        ScriptType: v4.00+
        PlayResX: 384
        PlayResY: 288

        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Default,Microsoft YaHei,20,&H00FFFFFF,&H00000000,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,1,1,2,5,5,5,134

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:00.50,0:00:05.00,Default,NTP,0,0,0,,放松  放松\\N{\\fn微软雅黑}{\\fs12}Yeah, easy. Easy.
        Dialogue: 0,0:00:05.10,0:00:09.00,Default,NTP,0,0,0,,这辈子命运不公\\N{\\fn微软雅黑}{\\fs12}It's not fair, this life.
        Dialogue: 0,0:00:09.10,0:00:12.00,Default,NTP,0,0,0,,你值得拥有更好的结局\\N{\\fn微软雅黑}{\\fs12}I know you deserve better.
        """.replacingOccurrences(of: "\n", with: "\r\n")

        var utf16Data = Data([0xFF, 0xFE])
        utf16Data.append(sampleASS.data(using: .utf16LittleEndian)!)

        let (normData, detectedLabel, didRewrite) = SMBStreamingProxy.normalizeTextSubtitleData(utf16Data, format: "ass")
        XCTAssertTrue(didRewrite, "UTF-16LE + 前导空格 ASS 必须被规范化重写")
        XCTAssertEqual(detectedLabel, "中英双字", "应自动识别对白为中英双字")
        let normStr = try XCTUnwrap(String(data: normData, encoding: .utf8))
        XCTAssertTrue(normStr.hasPrefix("[Script Info]\n"), "规范化后必须严格以 [Script Info] 开头且为纯 UTF-8")

        // 2) 若本机存在从 Apple TV 导出的真实《黄石》字幕，顺带验证真实文件转换
        let realYellowstonePath = "/Users/xtt/.gemini/antigravity/brain/b07b9bfd-ddc0-4974-8ba3-da16e835f754/scratch/yellowstone_e1.ass"
        let subDataToLoad: Data
        if let realRaw = try? Data(contentsOf: URL(fileURLWithPath: realYellowstonePath)), !realRaw.isEmpty {
            let (realNorm, realLabel, _) = SMBStreamingProxy.normalizeTextSubtitleData(realRaw, format: "ass")
            XCTAssertEqual(realLabel, "中英双字")
            let realHead = String(data: realNorm.prefix(32), encoding: .utf8) ?? ""
            XCTAssertTrue(realHead.hasPrefix("[Script Info]"), "真实《黄石》字幕规范化后应以 [Script Info] 开头")
            subDataToLoad = realNorm
        } else {
            subDataToLoad = normData
        }

        // 3) 中文默认字幕打分逻辑测试
        let engPGS = PlayerMediaTrack(id: 1, kind: "sub", title: "", lang: "eng", codec: "hdmv_pgs_subtitle", channels: 0, isExternal: false, isSelected: true)
        let zhEmbedTrad = PlayerMediaTrack(id: 2, kind: "sub", title: "繁体中文", lang: "chi", codec: "subrip", channels: 0, isExternal: false, isSelected: false)
        let zhEmbedSimp = PlayerMediaTrack(id: 3, kind: "sub", title: "简体中文", lang: "chi", codec: "subrip", channels: 0, isExternal: false, isSelected: false)
        let zhExtBilingual = PlayerMediaTrack(id: 4, kind: "sub", title: "中英双字", lang: "zh", codec: "ass", channels: 0, isExternal: true, isSelected: false)

        XCTAssertEqual(LocalMPVPlayerController.preferredChineseSubtitleTrackID(from: [engPGS, zhEmbedTrad, zhEmbedSimp, zhExtBilingual]), 4, "应优先选中外挂中英双字")
        XCTAssertEqual(LocalMPVPlayerController.preferredChineseSubtitleTrackID(from: [engPGS, zhEmbedTrad, zhEmbedSimp]), 3, "无外挂时应优先选中内嵌简体中文")
        XCTAssertNil(LocalMPVPlayerController.preferredChineseSubtitleTrackID(from: [engPGS]), "仅有英文字幕时不应自动强选英文字幕")

        // 4) 端到端实测 libmpv 加载规范化后的《黄石》外挂 ASS 并自动选中
        let tmpSubURL = FileManager.default.temporaryDirectory.appendingPathComponent("yellowstone_norm_\(UUID().uuidString).ass")
        defer { try? FileManager.default.removeItem(at: tmpSubURL) }
        try subDataToLoad.write(to: tmpSubURL, options: .atomic)

        let truehdPath = "/Users/xtt/.gemini/antigravity/brain/b07b9bfd-ddc0-4974-8ba3-da16e835f754/scratch/test_truehd51.mkv"
        if let mkv = try? Data(contentsOf: URL(fileURLWithPath: truehdPath)), !mkv.isEmpty {
            final class LocalMemSource: SMBByteStreamSource, @unchecked Sendable {
                let displayName = "Yellowstone.S01E01.mkv"
                let data: Data
                let q = DispatchQueue(label: "test.sub.load", attributes: .concurrent)
                var knownFileSize: Int64 { Int64(data.count) }
                init(_ data: Data) { self.data = data }
                func startStreaming(from offset: Int64, onChunk: @escaping @Sendable (Int64, Int64, Data) -> Bool, completion: @escaping @Sendable (Error?) -> Void) {
                    q.async {
                        var pos = Int(max(0, offset))
                        while pos < self.data.count {
                            let end = min(pos + 512 * 1024, self.data.count)
                            if !onChunk(Int64(pos), Int64(self.data.count), self.data.subdata(in: pos..<end)) { completion(nil); return }
                            pos = end
                        }
                        completion(nil)
                    }
                }
            }
            let (token, streamURL) = SMBMPVStreamRegistry.shared.registerCustomSource(LocalMemSource(mkv), fileExtension: "mkv")
            defer { SMBMPVStreamRegistry.shared.unregister(token: token) }

            let subModel = LocalSubtitleFile(
                rawPath: "Video/Yellowstone.ass",
                normalizedRelativePath: "Yellowstone.ass",
                fileName: "Yellowstone.ass",
                format: "ass",
                languageLabel: "中英双字",
                size: Int64(subDataToLoad.count)
            )
            let keyWindow = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
            keyWindow.makeKeyAndVisible()

            let player = LocalMPVPlayerController()
            let host = LocalMPVHostViewController()
            host.controller = player
            host.streamURL = streamURL
            host.startPosition = 0
            host.externalSubtitles = [(subModel, tmpSubURL)]
            host.preference = LocalTrackPreference()
            keyWindow.rootViewController = host

            for _ in 0..<25 {
                try? await Task.sleep(for: .milliseconds(150))
                if player.isReady && !player.subtitleTracks.isEmpty && player.selectedSubtitleID != nil {
                    break
                }
            }
            print("YELLOWSTONE_SUB_CHECK: count=\(player.subtitleTracks.count) selected=\(String(describing: player.selectedSubtitleID)) labels=\(player.subtitleTracks.map(\.displayLabel))")
            XCTAssertGreaterThanOrEqual(player.subtitleTracks.count, 1, "规范化后的《黄石》外挂 ASS 必须成功加载进 libmpv")
            XCTAssertNotNil(player.selectedSubtitleID, "外挂中文字幕加载后必须默认选中")
            XCTAssertTrue(player.subtitleTracks.contains(where: { $0.id == player.selectedSubtitleID && $0.displayLabel.contains("中英双字") }),
                          "当前选中字幕应为中英双字外挂轨（实际 \(player.subtitleTracks.map(\.displayLabel))）")
            player.shutdown()
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    // MARK: - 20. 中文字幕渲染无方块、无字体报错、零卡顿回归验收（真实 libmpv + libass 渲染截帧）

    @MainActor
    func testChineseSubtitleRendersWithoutTofuOrFontErrorsAndZeroFrameStutter() async throws {
        // 1) 验证内嵌 NotoSansSC-Medium.otf 字体资源与 subfont.ttf 映射目录准备就绪
        let fontPaths = try XCTUnwrap(
            LocalMPVPlayerController.prepareSubtitleFontConfigDirectory(),
            "ATPTV.app 必须内嵌 NotoSansSC-Medium.otf 并成功生成 MPVSubtitleConfig"
        )
        let subfontPath = (fontPaths.configDir as NSString).appendingPathComponent("subfont.ttf")
        XCTAssertTrue(FileManager.default.isReadableFile(atPath: subfontPath), "subfont.ttf 必须可读")

        // 2) 构造覆盖真实《黄石》全部字体的 ASS（Microsoft YaHei / 微软雅黑 / 方正兰亭粗黑_GBK / Arial / PingFang SC）与纯文本 SRT
        let assText = """
        [Script Info]
        ScriptType: v4.00+
        PlayResX: 384
        PlayResY: 288

        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Default,Microsoft YaHei,20,&H00FFFFFF,&H00000000,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,1,1,2,5,5,5,134

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:00.00,0:00:05.00,Default,NTP,0,0,0,,这辈子命运不公 放松 放松\\N{\\fn微软雅黑}{\\fs12}{\\b0}{\\c&HFFFFFF&}{\\3c&H2F2F2F&}{\\4c&H000000&}It's not fair, this life.
        Dialogue: 0,0:00:00.00,0:00:05.00,Default,NTP,0,0,0,,{\\an8\\fn方正兰亭粗黑_GBK\\fs20\\b1}黄石 第一季 第一集
        Dialogue: 0,0:00:00.00,0:00:05.00,Default,NTP,0,0,0,,{\\an7\\fnArial\\fs14}简体繁體測試 · PingFang兼容
        """
        let subURL = FileManager.default.temporaryDirectory.appendingPathComponent("verify_zh_\(UUID().uuidString).ass")
        defer { try? FileManager.default.removeItem(at: subURL) }
        try assText.write(to: subURL, atomically: true, encoding: .utf8)

        let srtText = """
        1
        00:00:00,000 --> 00:00:05,000
        简体中文与繁體臺灣電視字幕渲染测试
        """
        let srtURL = FileManager.default.temporaryDirectory.appendingPathComponent("verify_zh_\(UUID().uuidString).srt")
        defer { try? FileManager.default.removeItem(at: srtURL) }
        try srtText.write(to: srtURL, atomically: true, encoding: .utf8)

        let mkvPath = "/Users/xtt/.gemini/antigravity/brain/b07b9bfd-ddc0-4974-8ba3-da16e835f754/scratch/test_truehd51.mkv"
        guard FileManager.default.fileExists(atPath: mkvPath) else { return }

        // Pass A: 真实 vo=gpu-next + MetalLayer 播放管线（不阻塞主线程），断言零字体打开错误、零缺字方块、零掉帧
        let keyWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        keyWindow.makeKeyAndVisible()
        let vc = UIViewController()
        vc.view.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        vc.view.backgroundColor = .black
        let metalLayer = MPVMetalLayer()
        metalLayer.frame = vc.view.bounds
        metalLayer.contentsScale = 1
        vc.view.layer.addSublayer(metalLayer)
        keyWindow.rootViewController = vc

        let rawLayerPtr = UInt(bitPattern: Unmanaged.passRetained(metalLayer).toOpaque())
        struct SubRunStats: Sendable {
            var errOpen = 0
            var failedFallback = 0
            var usedPingFangUI = false
            var usedBundledNoto = false
            var maxTimePos: Double = 0
            var frameDrops: Int64 = 0
            var voDelayed: Int64 = 0
        }

        func runGPUPass(subtitlePath: String?, trackLabel: String) async -> SubRunStats {
            await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async {
                    var stats = SubRunStats()
                    guard let h = mpv_create() else {
                        cont.resume(returning: stats)
                        return
                    }
                    defer { mpv_terminate_destroy(h) }
                    var wid = Int64(Int(bitPattern: UnsafeMutableRawPointer(bitPattern: rawLayerPtr)))
                    mpv_set_option(h, "wid", MPV_FORMAT_INT64, &wid)
                    mpv_request_log_messages(h, "v")
                    mpv_set_option_string(h, "vo", "gpu-next")
                    mpv_set_option_string(h, "gpu-api", "vulkan")
                    mpv_set_option_string(h, "gpu-context", "moltenvk")
                    mpv_set_option_string(h, "hwdec", "videotoolbox")
                    mpv_set_option_string(h, "ao", "null")
                    mpv_set_option_string(h, "sub-codepage", "auto")
                    LocalMPVPlayerController.applySubtitleFontOptions(to: h)
                    mpv_set_option_string(h, "sub-auto", "no")
                    if let subtitlePath {
                        mpv_set_option_string(h, "sub-files", subtitlePath)
                    }
                    guard mpv_initialize(h) == 0 else {
                        cont.resume(returning: stats)
                        return
                    }

                    func runCmd(_ args: [String]) {
                        var cStrings = args.map { strdup($0) }
                        cStrings.append(nil)
                        defer { cStrings.forEach { if let p = $0 { free(p) } } }
                        cStrings.withUnsafeMutableBufferPointer { buf in
                            let ptrs = buf.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buf.count) { $0 }
                            _ = mpv_command(h, ptrs)
                        }
                    }

                    runCmd(["loadfile", mkvPath, "replace"])

                    let deadline = Date().addingTimeInterval(1.6)
                    while Date() < deadline {
                        guard let ev = mpv_wait_event(h, 0.04) else { continue }
                        if ev.pointee.event_id == MPV_EVENT_LOG_MESSAGE,
                           let msg = ev.pointee.data?.assumingMemoryBound(to: mpv_event_log_message.self).pointee {
                            let prefix = String(cString: msg.prefix)
                            let text = String(cString: msg.text).trimmingCharacters(in: .whitespacesAndNewlines)
                            if text.contains("Error opening font") { stats.errOpen += 1 }
                            if text.contains("failed to find any fallback with glyph") { stats.failedFallback += 1 }
                            if text.contains("PingFangUI.ttc") { stats.usedPingFangUI = true }
                            if text.contains("subfont.ttf") || text.contains("NotoSansSC") || text.contains("Noto Sans SC") {
                                stats.usedBundledNoto = true
                            }
                            if prefix.contains("ass") && (text.contains("fontselect") || text.contains("Loading font") || text.contains("Error opening")) {
                                print("SUB_FIX_LOG[\(trackLabel)/\(prefix)]: \(text)")
                            }
                        }
                        var t: Double = 0
                        mpv_get_property(h, "time-pos", MPV_FORMAT_DOUBLE, &t)
                        if t > stats.maxTimePos { stats.maxTimePos = t }
                        if t >= 1.1 { break }
                    }
                    mpv_get_property(h, "frame-drop-count", MPV_FORMAT_INT64, &stats.frameDrops)
                    mpv_get_property(h, "vo-delayed-frame-count", MPV_FORMAT_INT64, &stats.voDelayed)
                    cont.resume(returning: stats)
                }
            }
        }

        defer {
            if let ptr = UnsafeMutableRawPointer(bitPattern: rawLayerPtr) {
                Unmanaged<MPVMetalLayer>.fromOpaque(ptr).release()
            }
        }

        let baseStats = await runGPUPass(subtitlePath: nil, trackLabel: "NO_SUB")
        let assStats = await runGPUPass(subtitlePath: subURL.path, trackLabel: "ASS")
        let srtStats = await runGPUPass(subtitlePath: srtURL.path, trackLabel: "SRT")

        print("SUB_FIX_BENCH: NO_SUB(t=\(String(format: "%.2f", baseStats.maxTimePos)) drops=\(baseStats.frameDrops) delayed=\(baseStats.voDelayed)) ASS(t=\(String(format: "%.2f", assStats.maxTimePos)) drops=\(assStats.frameDrops) delayed=\(assStats.voDelayed) err=\(assStats.errOpen) fb=\(assStats.failedFallback)) SRT(t=\(String(format: "%.2f", srtStats.maxTimePos)) drops=\(srtStats.frameDrops) delayed=\(srtStats.voDelayed) err=\(srtStats.errOpen) fb=\(srtStats.failedFallback))")

        XCTAssertEqual(assStats.errOpen, 0, "ASS 不得出现任何 Error opening font（曾导致播放卡顿）")
        XCTAssertEqual(assStats.failedFallback, 0, "ASS 不得出现任何缺字回退失败（曾导致中文字幕变方块）")
        XCTAssertFalse(assStats.usedPingFangUI, "ASS 不得触碰 tvOS 损坏的 hvgl PingFangUI.ttc")
        XCTAssertTrue(assStats.usedBundledNoto, "ASS 必须命中内嵌的 Noto Sans SC / subfont.ttf")
        XCTAssertEqual(srtStats.errOpen, 0, "SRT 不得出现任何 Error opening font")
        XCTAssertEqual(srtStats.failedFallback, 0, "SRT 不得出现任何缺字回退失败")
        XCTAssertFalse(srtStats.usedPingFangUI, "SRT 不得触碰 PingFangUI.ttc")
        XCTAssertTrue(srtStats.usedBundledNoto, "SRT 必须命中内嵌的 Noto Sans SC / subfont.ttf")
        // 模拟器软渲染本身存在固定掉帧基线，验证开启 ASS/SRT 中文字幕后不会比无字幕基线显著增加掉帧
        XCTAssertLessThanOrEqual(assStats.frameDrops, baseStats.frameDrops + 8, "开启 ASS 中文字幕不应造成额外掉帧卡顿（ASS=\(assStats.frameDrops) vs 无字幕基线=\(baseStats.frameDrops)）")
        XCTAssertLessThanOrEqual(srtStats.frameDrops, baseStats.frameDrops + 8, "开启 SRT 中文字幕不应造成额外掉帧卡顿（SRT=\(srtStats.frameDrops) vs 无字幕基线=\(baseStats.frameDrops)）")

        // Pass B: 用同款 Libass + 内嵌 NotoSansSC-Medium.otf 直接光栅化 1920×1080 字幕帧并输出 PNG，供目视核对每个汉字无方块且锐利美观
        let scratchDir = URL(fileURLWithPath: "/Users/xtt/.gemini/antigravity/brain/b07b9bfd-ddc0-4974-8ba3-da16e835f754/scratch", isDirectory: true)
        let lib = try XCTUnwrap(ass_library_init())
        defer { ass_library_done(lib) }
        let fontData = try Data(contentsOf: URL(fileURLWithPath: subfontPath))
        fontData.withUnsafeBytes { raw in
            if let base = raw.baseAddress?.assumingMemoryBound(to: CChar.self) {
                ass_add_font(lib, "NotoSansSC-Medium.otf", base, Int32(raw.count))
            }
        }
        let assRenderer = try XCTUnwrap(ass_renderer_init(lib))
        defer { ass_renderer_done(assRenderer) }
        ass_set_frame_size(assRenderer, 1920, 1080)
        ass_set_storage_size(assRenderer, 1920, 1080)
        ass_set_fonts(assRenderer, subfontPath, "Noto Sans SC Medium", Int32(ASS_FONTPROVIDER_NONE.rawValue), nil, 0)

        let assBytes = Array(assText.utf8)
        let track = try XCTUnwrap(assBytes.withUnsafeBufferPointer { buf -> UnsafeMutablePointer<ASS_Track>? in
            buf.baseAddress?.withMemoryRebound(to: CChar.self, capacity: buf.count) { ptr in
                ass_read_memory(lib, UnsafeMutablePointer(mutating: ptr), buf.count, nil)
            }
        })
        defer { ass_free_track(track) }

        let renderStart = Date()
        var detectChange: Int32 = 0
        var headImg = ass_render_frame(assRenderer, track, 500, &detectChange)
        let renderMs = Date().timeIntervalSince(renderStart) * 1000.0
        var bitmapCount = 0
        var totalOpaquePixels = 0

        let width = 1920
        let height = 1080
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        // 填充中灰暗电影底色 (#2A3038) 以便同时检视白字与黑描边
        for idx in stride(from: 0, to: rgba.count, by: 4) {
            rgba[idx] = 42
            rgba[idx + 1] = 48
            rgba[idx + 2] = 56
            rgba[idx + 3] = 255
        }
        while let imgPtr = headImg {
            let img = imgPtr.pointee
            bitmapCount += 1
            let color = img.color
            let srcR = UInt32((color >> 24) & 0xFF)
            let srcG = UInt32((color >> 16) & 0xFF)
            let srcB = UInt32((color >> 8) & 0xFF)
            let srcA = UInt32(255 - (color & 0xFF))
            if let bmp = img.bitmap, img.w > 0, img.h > 0 {
                let w = Int(img.w)
                let h = Int(img.h)
                let strideBytes = Int(img.stride)
                let dstX0 = Int(img.dst_x)
                let dstY0 = Int(img.dst_y)
                for y in 0..<h {
                    let dy = dstY0 + y
                    guard dy >= 0 && dy < height else { continue }
                    for x in 0..<w {
                        let dx = dstX0 + x
                        guard dx >= 0 && dx < width else { continue }
                        let cov = UInt32(bmp[y * strideBytes + x])
                        let alpha = (cov * srcA) / 255
                        guard alpha > 0 else { continue }
                        if alpha > 128 { totalOpaquePixels += 1 }
                        let dstIdx = (dy * width + dx) * 4
                        let invA = 255 - alpha
                        rgba[dstIdx] = UInt8((srcR * alpha + UInt32(rgba[dstIdx]) * invA) / 255)
                        rgba[dstIdx + 1] = UInt8((srcG * alpha + UInt32(rgba[dstIdx + 1]) * invA) / 255)
                        rgba[dstIdx + 2] = UInt8((srcB * alpha + UInt32(rgba[dstIdx + 2]) * invA) / 255)
                    }
                }
            }
            headImg = img.next
        }
        print("SUB_FIX_LIBASS_RASTER: bitmaps=\(bitmapCount) opaquePx=\(totalOpaquePixels) renderMs=\(String(format: "%.1f", renderMs))")
        XCTAssertGreaterThanOrEqual(bitmapCount, 4, "Libass 必须完整光栅化顶部标题与底部双语字幕图层")
        XCTAssertGreaterThan(totalOpaquePixels, 15_000, "光栅化后的中文字幕应有充足非空字形像素")

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let dataRef = Data(rgba) as CFData
        if let provider = CGDataProvider(data: dataRef),
           let cgImg = CGImage(
               width: width,
               height: height,
               bitsPerComponent: 8,
               bitsPerPixel: 32,
               bytesPerRow: width * 4,
               space: colorSpace,
               bitmapInfo: bitmapInfo,
               provider: provider,
               decode: nil,
               shouldInterpolate: false,
               intent: .defaultIntent
           ),
           let pngData = UIImage(cgImage: cgImg).pngData() {
            try? pngData.write(to: scratchDir.appendingPathComponent("sub_render_after_ass.png"))
        }
    }

    // MARK: - 21. NavigationStack 真实导航下《黄石》演职员条严格单行展示回归（杜绝 2×4 折行裁切只剩 2 人）

    @MainActor
    func testYellowstoneDetailCastNeverWrapsIntoTwoColumnsInsideNavigationStack() async throws {
        let dbPath = "/Users/xtt/.gemini/antigravity/brain/b07b9bfd-ddc0-4974-8ba3-da16e835f754/scratch/tv_library.sqlite3"
        let ys: LocalMediaItem
        let coord: LocalLibraryCoordinator
        let tempCache = FileManager.default.temporaryDirectory.appendingPathComponent("ys_nav_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempCache, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempCache) }
        let suiteName = "atp.ys.nav.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        if FileManager.default.fileExists(atPath: dbPath) {
            try FileManager.default.copyItem(atPath: dbPath, toPath: tempCache.appendingPathComponent("atp_local_library.sqlite3").path)
            let store = LocalLibraryStore(defaults: defaults, durableKey: "ys.nav", cacheDirectory: tempCache)
            coord = LocalLibraryCoordinator(store: store)
            ys = try XCTUnwrap(coord.items.first(where: { $0.id == "tmdb:tv:73586" }))
        } else {
            let store = LocalLibraryStore(defaults: defaults, durableKey: "ys.nav", cacheDirectory: tempCache)
            coord = LocalLibraryCoordinator(store: store)
            let cast8 = (1...8).map { i in
                LocalCastMember(id: "p-\(i)", name: "演员 \(i)", role: "Role \(i)", profileURL: nil)
            }
            let eps = (1...5).map { i in
                let f = makeEntry(relPath: "episode/Yellowstone/S01E0\(i).mkv")
                return LocalEpisodeItem(id: f.fileKey, file: f, seasonNumber: 1, episodeNumber: i, partLabel: nil, title: "第 \(i) 集", overview: "", airDate: "2018-06-20", runtimeMinutes: 50, stillURL: nil, localStillFileName: nil, specs: LocalTechSpecs(resolution: "1080p", dynamicRange: nil, videoCodec: "H.264", audioSummary: "TrueHD 5.1", hasSubtitles: true))
            }
            ys = LocalMediaItem(id: "tmdb:tv:73586", kind: .series, section: .series, title: "黄石", originalTitle: "Yellowstone", overview: "", year: "2018", releaseDate: "2018-06-20", rating: 8.3, contentRating: "TV-MA", runtimeMinutes: 93, genres: ["西部", "剧情"], posterURL: nil, backdropURL: nil, logoURL: nil, cast: cast8, seasons: [LocalSeasonGroup(seasonNumber: 1, title: "第 1 季", episodes: eps, cast: cast8)], addedAt: Date(), tmdbID: 73586, bangumiID: nil, tvmazeID: nil, isMatched: true)
        }

        guard let windowScene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let keyWindow = windowScene.windows.first else { return }
        let originalRoot = keyWindow.rootViewController
        defer { keyWindow.rootViewController = originalRoot }

        let host = UIHostingController(rootView:
            NavigationStack {
                LocalDetailScreen(item: ys, coordinator: coord)
            }
            .preferredColorScheme(.dark)
        )
        keyWindow.rootViewController = host
        keyWindow.makeKeyAndVisible()
        try? await Task.sleep(for: .milliseconds(700))
        host.view.layoutIfNeeded()

        func findCollectionViews(in view: UIView) -> [UICollectionView] {
            var res: [UICollectionView] = []
            if let cv = view as? UICollectionView { res.append(cv) }
            for sub in view.subviews { res.append(contentsOf: findCollectionViews(in: sub)) }
            return res
        }
        func findVerticalScrollView(in view: UIView) -> UIScrollView? {
            if let sv = view as? UIScrollView, !(sv is UICollectionView), sv.contentSize.height > sv.bounds.height + 20 {
                return sv
            }
            for sub in view.subviews {
                if let hit = findVerticalScrollView(in: sub) { return hit }
            }
            return nil
        }

        if let vScroll = findVerticalScrollView(in: host.view) {
            vScroll.setContentOffset(CGPoint(x: 0, y: max(0, vScroll.contentSize.height - vScroll.bounds.height)), animated: false)
            try? await Task.sleep(for: .milliseconds(450))
        }

        let cvs = findCollectionViews(in: host.view)
        let castCV = try XCTUnwrap(cvs.first(where: { $0.numberOfItems(inSection: 0) == 8 }), "应找到包含 8 位演职员的 UICollectionView")
        print("YS_CAST_FIXED: items=\(castCV.numberOfItems(inSection: 0)) visible=\(castCV.visibleCells.count) contentSize=\(castCV.contentSize) offset=\(castCV.contentOffset)")
        XCTAssertEqual(castCV.visibleCells.count, 8, "NavigationStack 下演职员列表必须完整横向展示全部 8 人，不得折行裁成 2 人")
        XCTAssertLessThanOrEqual(castCV.contentSize.height, TVNativeMetrics.castSize.height + 2, "演职员条必须严格单行排列，不得纵向折行")
        XCTAssertGreaterThanOrEqual(castCV.contentSize.width, 1600, "8 位演职员单行宽度应铺满安全区")

        let renderer = UIGraphicsImageRenderer(bounds: keyWindow.bounds)
        let botImg = renderer.image { _ in keyWindow.drawHierarchy(in: keyWindow.bounds, afterScreenUpdates: true) }
        try? botImg.pngData()?.write(to: URL(fileURLWithPath: "/Users/xtt/.gemini/antigravity/brain/b07b9bfd-ddc0-4974-8ba3-da16e835f754/scratch/ys_fixed_bot.png"))
    }

    // MARK: - 22. 外挂双语字幕实时自动对齐引擎（真实《黄石》片头 -5.0s / 片尾 -12.0s 漂移 + libmpv 隐藏副轨端到端验收）

    @MainActor
    func testExternalSubtitleAutoSyncLocksYellowstoneOpeningDriftAndLiveLibmpv() async throws {
        // 1) 算法端到端核验：加载真实《黄石》S01E01 规范化 ASS，喂入真实蓝光 MKV 内嵌英文 SRT 的片头与片尾时间戳
        let ysNormPath = "/Users/xtt/.gemini/antigravity/brain/b07b9bfd-ddc0-4974-8ba3-da16e835f754/scratch/yellowstone_e1_tv_norm.ass"
        if FileManager.default.fileExists(atPath: ysNormPath) {
            let engine = try XCTUnwrap(ExternalSubtitleAutoSyncEngine(fileURL: URL(fileURLWithPath: ysNormPath)))
            XCTAssertTrue(engine.hasEnglishReferenceCues)
            XCTAssertGreaterThan(engine.cueCount, 900)

            // 真实《黄石》S01E01 MKV 内嵌英文轨开场对白（原盘时间轴 vs 外挂慢 5.0s）
            XCTAssertNil(engine.ingestReferenceCue(text: "Shh.", startTime: 10.720))
            XCTAssertNil(engine.ingestReferenceCue(text: "Shh. Yeah.", startTime: 14.807))
            let firstProvisional = engine.ingestReferenceCue(text: "Easy. Easy.", startTime: 19.770)
            let openingLock = engine.ingestReferenceCue(text: "It's not fair, this life.", startTime: 29.155)
            print("YS_AUTOSYNC_OPEN: provisional=\(String(describing: firstProvisional)) locked=\(String(describing: openingLock))")
            let lockedOpen = try XCTUnwrap(openingLock, "片头首句完整台词必须立即锁定 -5.0s")
            XCTAssertEqual(lockedOpen, -5.0, accuracy: 0.15, "片头自动对齐偏移应精准落在 -5.0s（实测 \(lockedOpen)）")

            // 后续同段台词不应抖动误跳
            XCTAssertNil(engine.ingestReferenceCue(text: "I know you deserve better.", startTime: 36.871))
            XCTAssertNil(engine.ingestReferenceCue(text: "Best I can offer you is peace.", startTime: 43.878))

            // 模拟用户跳至片尾（原盘与外挂因广告位剪辑差漂移至 -12.0s），验证自动重新锁准
            engine.onUserSeek()
            _ = engine.ingestReferenceCue(text: "What happened?", startTime: 5393.639)
            let tailLock = engine.ingestReferenceCue(text: "Baby, why won't you talk to me?", startTime: 5398.269)
            print("YS_AUTOSYNC_TAIL: locked=\(String(describing: tailLock))")
            let lockedTail = try XCTUnwrap(tailLock, "片尾跨段漂移后必须自动重新锁定 -12.0s")
            XCTAssertEqual(lockedTail, -12.0, accuracy: 0.25, "片尾自动对齐偏移应精准落在 -12.0s（实测 \(lockedTail)）")
        }

        // 2) 真实 libmpv 端到端联调：带内嵌英文 SRT 的 MKV + 偏慢 5.0 秒的外挂双语中文 ASS，验证隐藏副轨静默触发并自动锁准 sub-delay=-5.0s
        let mkvWithRefPath = "/Users/xtt/.gemini/antigravity/brain/b07b9bfd-ddc0-4974-8ba3-da16e835f754/scratch/test_with_eng_srt.mkv"
        guard FileManager.default.fileExists(atPath: mkvWithRefPath),
              let mkvData = try? Data(contentsOf: URL(fileURLWithPath: mkvWithRefPath)) else { return }

        let lateASS = """
        [Script Info]
        ScriptType: v4.00+
        PlayResX: 384
        PlayResY: 288

        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Default,Microsoft YaHei,20,&H00FFFFFF,&H00000000,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,1,1,2,5,5,5,134

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:05.40,0:00:07.60,Default,NTP,0,0,0,,这辈子命运不公\\N{\\fn微软雅黑}{\\fs12}It's not fair, this life.
        Dialogue: 0,0:00:08.00,0:00:10.20,Default,NTP,0,0,0,,你值得拥有更好的结局\\N{\\fn微软雅黑}{\\fs12}I know you deserve better.
        Dialogue: 0,0:00:10.80,0:00:13.50,Default,NTP,0,0,0,,我只能给你个了断\\N{\\fn微软雅黑}{\\fs12}Best I can offer you is peace.
        Dialogue: 0,0:00:15.00,0:00:17.20,Default,NTP,0,0,0,,为了喂饱你们失去了这么多\\N{\\fn微软雅黑}{\\fs12}The things we lose to keep you fed.
        Dialogue: 0,0:00:18.00,0:00:20.00,Default,NTP,0,0,0,,天呐 那是约翰·达顿\\N{\\fn微软雅黑}{\\fs12}Jesus, that's John Dutton.
        """
        let tmpASS = FileManager.default.temporaryDirectory.appendingPathComponent("late_bilingual_\(UUID().uuidString).ass")
        defer { try? FileManager.default.removeItem(at: tmpASS) }
        try lateASS.write(to: tmpASS, atomically: true, encoding: .utf8)

        final class SyncMemSource: SMBByteStreamSource, @unchecked Sendable {
            let displayName = "Yellowstone.SyncTest.mkv"
            let data: Data
            let q = DispatchQueue(label: "test.autosync.src", attributes: .concurrent)
            var knownFileSize: Int64 { Int64(data.count) }
            init(_ data: Data) { self.data = data }
            func startStreaming(from offset: Int64, onChunk: @escaping @Sendable (Int64, Int64, Data) -> Bool, completion: @escaping @Sendable (Error?) -> Void) {
                q.async {
                    var pos = Int(max(0, offset))
                    while pos < self.data.count {
                        let end = min(pos + 512 * 1024, self.data.count)
                        if !onChunk(Int64(pos), Int64(self.data.count), self.data.subdata(in: pos..<end)) { completion(nil); return }
                        pos = end
                    }
                    completion(nil)
                }
            }
        }
        let (token, streamURL) = SMBMPVStreamRegistry.shared.registerCustomSource(SyncMemSource(mkvData), fileExtension: "mkv")
        defer { SMBMPVStreamRegistry.shared.unregister(token: token) }

        let subModel = LocalSubtitleFile(
            rawPath: "Video/Yellowstone.ass",
            normalizedRelativePath: "Yellowstone.ass",
            fileName: "Yellowstone.ass",
            format: "ass",
            languageLabel: "中英双字",
            size: Int64(lateASS.utf8.count)
        )
        let keyWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        keyWindow.makeKeyAndVisible()

        let player = LocalMPVPlayerController()
        let host = LocalMPVHostViewController()
        host.controller = player
        host.streamURL = streamURL
        host.startPosition = 0
        host.externalSubtitles = [(subModel, tmpASS)]
        host.preference = LocalTrackPreference()
        keyWindow.rootViewController = host

        for _ in 0..<45 {
            try? await Task.sleep(for: .milliseconds(120))
            if player.isSubtitleAutoSynced && abs(player.subtitleDelay + 5.0) <= 0.3 {
                break
            }
        }
        print("LIVE_AUTOSYNC_MPV: hasRef=\(player.hasSubtitleAutoSyncReference) synced=\(player.isSubtitleAutoSynced) delay=\(player.subtitleDelay) t=\(String(format: "%.2f", player.currentTime)) subs=\(player.subtitleTracks.map { "\($0.id):\($0.codec):ext=\($0.isExternal):sel=\($0.isSelected)" })")
        XCTAssertTrue(player.hasSubtitleAutoSyncReference, "应识别到 MKV 内嵌英文参考轨")
        XCTAssertTrue(player.isSubtitleAutoSynced, "播放中应自动触发外挂中文字幕同步锁定")
        XCTAssertEqual(player.subtitleDelay, -5.0, accuracy: 0.3, "偏慢 5.0s 的外挂字幕应被 libmpv 自动校准为 -5.0s（实测 \(player.subtitleDelay)）")

        player.shutdown()
        try? await Task.sleep(for: .milliseconds(200))
    }

    // MARK: - 23. 演职员「饰/配音」角色格式化 + TMDB 演员生卒年纪与简介按需拉取及 1080p 渲染验收

    @MainActor
    func testCastRoleFormattingAndTMDBPersonLifeSpanProfileAndSheetRendering() async throws {
        // 1) 角色格式化规则检查（饰演 / 配音 / 本人出演 / 幂等 / 空值）
        XCTAssertEqual(LocalCastMember(id: "tmdb-p-1269", name: "凯文·科斯特纳", role: "John Dutton", profileURL: nil).formattedRoleDisplay, "饰 John Dutton")
        XCTAssertEqual(LocalCastMember(id: "tmdb-p-1", name: "绪方惠美", role: "Shinji Ikari (voice)", profileURL: nil).formattedRoleDisplay, "配音 Shinji Ikari")
        XCTAssertEqual(LocalCastMember(id: "tmdb-p-2", name: "山新", role: "Luo Xiaohei / Nezha (voice)", profileURL: nil).formattedRoleDisplay, "配音 Luo Xiaohei / Nezha")
        XCTAssertEqual(LocalCastMember(id: "tmdb-p-3", name: "某导演", role: "Self", profileURL: nil).formattedRoleDisplay, "本人出演")
        XCTAssertEqual(LocalCastMember(id: "tmdb-p-4", name: "测试", role: "饰 已有前缀", profileURL: nil).formattedRoleDisplay, "饰 已有前缀")
        XCTAssertEqual(LocalCastMember(id: "tmdb-p-5", name: "无角色", role: "   ", profileURL: nil).formattedRoleDisplay, "")
        XCTAssertEqual(LocalCastMember(id: "tmdb-p-1269", name: "凯文·科斯特纳", role: "John Dutton", profileURL: nil).tmdbPersonID, 1269)
        XCTAssertEqual(LocalCastMember(id: "online-cast-73968", name: "亨利·卡维尔", role: "Geralt of Rivia", profileURL: nil).tmdbPersonID, 73968)

        // 2) 生卒日期与年纪精确计算（在世 & 已故）+ 长简介段落保留与截断判定
        var refComps = DateComponents()
        refComps.calendar = Calendar(identifier: .gregorian)
        refComps.timeZone = TimeZone(secondsFromGMT: 0)
        refComps.year = 2026
        refComps.month = 12
        refComps.day = 16
        let refDate = try XCTUnwrap(refComps.date)

        let living = ActorPersonProfile(id: 1269, name: "凯文·科斯特纳", birthday: "1955-01-18", deathday: nil, placeOfBirth: "Lynwood, California, USA", biography: "第一段简介。\n\n  第二段简介。  ", knownForDepartment: "Acting")
        XCTAssertEqual(living.lifeSpanSummary(referenceDate: refDate), "1955-01-18 生 · 71 岁")
        XCTAssertEqual(living.formattedBiographyParagraphs, "第一段简介。\n\n第二段简介。")

        let deceased = ActorPersonProfile(id: 738, name: "肖恩·康纳利", birthday: "1930-08-25", deathday: "2020-10-31", placeOfBirth: "Edinburgh, Scotland", biography: nil, knownForDepartment: "Acting")
        XCTAssertEqual(deceased.lifeSpanSummary(referenceDate: refDate), "1930-08-25 — 2020-10-31 · 享年 90 岁")

        let shortBio = String(repeating: "演员代表作品包括《黄石》《与狼共舞》。", count: 4)
        let longBio = String(repeating: "亨利·威廉·达格利什·卡维尔出生于英属泽西岛，凭借《超人：钢铁之躯》《碟中谍6：全面瓦解》以及剧集《猎魔人》中的杰洛特一角广受观众喜爱。", count: 8)
        XCTAssertFalse(
            ActorBiographyLayout.exceedsPreviewLines(text: shortBio, width: 1500, fontSize: 20, lineSpacing: 5, maxLines: 4),
            "短简介在 1500pt 宽度的 4 行内应完整显示，不触发折叠按钮"
        )
        XCTAssertTrue(
            ActorBiographyLayout.exceedsPreviewLines(text: longBio, width: 1500, fontSize: 20, lineSpacing: 5, maxLines: 4),
            "长简介超过 4 行时必须触发「展开完整简介」入口"
        )

        // 3) 实网并发竞速拉取 TMDB 演员资料 + 0ms 二次缓存命中 + 黑洞节点快速超时保护（绝不卡死 54s）
        let costner = LocalCastMember(
            id: "tmdb-p-1269",
            name: "凯文·科斯特纳",
            role: "John Dutton",
            profileURL: URL(string: "https://image.tmdb.org/t/p/w342/bykmxJHLfbFM3NT05RZXhx8YTzF.jpg")
        )
        let t0 = Date()
        let fetched = await MetadataScraper.shared.fetchPersonProfile(for: costner)
        let firstElapsed = Date().timeIntervalSince(t0)
        let t1 = Date()
        let cachedHit = await MetadataScraper.shared.fetchPersonProfile(for: costner)
        let cachedElapsed = Date().timeIntervalSince(t1)
        print("ACTOR_PROFILE_LIVE: name=\(fetched?.name ?? "nil") first=\(String(format: "%.3fs", firstElapsed)) cached=\(String(format: "%.4fs", cachedElapsed)) lifeSpan=\(fetched?.lifeSpanSummary(referenceDate: refDate) ?? "nil") bioLen=\(fetched?.cleanedBiography?.count ?? 0)")
        if let fetched {
            XCTAssertEqual(fetched.birthday, "1955-01-18")
            XCTAssertNil(fetched.deathday)
            XCTAssertTrue(fetched.lifeSpanSummary(referenceDate: refDate)?.contains("岁") == true)
            XCTAssertEqual(cachedHit, fetched)
            XCTAssertLessThan(cachedElapsed, 0.05, "二次打开同一演员页必须命中内存/磁盘缓存秒出")
        }

        // 验证极端黑洞节点（不可达 IP）时快速结束，不出现半分钟以上的死等
        var blackholeCfg = ScraperNetworkConfig()
        blackholeCfg.tmdbAPIBaseURL = "https://192.0.2.1/3"
        let fakeUnreachableMember = LocalCastMember(id: "tmdb-p-999999991", name: "测试不可达演员", role: "Test", profileURL: nil)
        let tBlackhole = Date()
        let blackholeProfile = await MetadataScraper.shared.fetchPersonProfile(for: fakeUnreachableMember, networkConfig: blackholeCfg)
        let blackholeElapsed = Date().timeIntervalSince(tBlackhole)
        await MetadataScraper.shared.updateNetworkConfig(ScraperNetworkConfig())
        print("ACTOR_BLACKHOLE_GUARD: elapsed=\(String(format: "%.2fs", blackholeElapsed)) result=\(blackholeProfile == nil ? "nil" : "non-nil")")
        XCTAssertNil(blackholeProfile)
        XCTAssertLessThan(blackholeElapsed, 8.0, "极端黑洞节点下必须快速结束并展示降级提示，严禁卡死半分钟（实测 \(blackholeElapsed)s）")

        // 4) 拉取亨利·卡维尔（长简介 362 字），渲染 1080p 演员个人页（含展开全文按钮）+ 全屏简介阅读页截屏验收
        let cavill = LocalCastMember(
            id: "tmdb-p-73968",
            name: "亨利·卡维尔",
            role: "Geralt of Rivia",
            profileURL: URL(string: "https://image.tmdb.org/t/p/w342/iWdKjMry5Pt7vmxU7bmOQs3yB4h.jpg")
        )
        let cavillProfile = await MetadataScraper.shared.fetchPersonProfile(for: cavill)

        let tempCache = FileManager.default.temporaryDirectory.appendingPathComponent("actor_ui_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempCache, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempCache) }
        let dbPath = "/Users/xtt/.gemini/antigravity/brain/b07b9bfd-ddc0-4974-8ba3-da16e835f754/scratch/tv_library.sqlite3"
        if FileManager.default.fileExists(atPath: dbPath) {
            try? FileManager.default.copyItem(atPath: dbPath, toPath: tempCache.appendingPathComponent("atp_local_library.sqlite3").path)
        }
        let suiteName = "atp.actor.ui.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = LocalLibraryStore(defaults: defaults, durableKey: "actor.ui", cacheDirectory: tempCache)
        let coord = LocalLibraryCoordinator(store: store)
        let works = coord.items(featuringActor: cavill.name)

        if let pURL = cavill.profileURL {
            _ = await TVArtworkCache.shared.loadImage(for: pURL, maxPixelSize: 320)
        }
        for w in works.prefix(6) {
            if let poster = w.posterURL { _ = await TVArtworkCache.shared.loadImage(for: poster, maxPixelSize: 420) }
        }

        guard let windowScene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let keyWindow = windowScene.windows.first else { return }
        let originalRoot = keyWindow.rootViewController
        defer { keyWindow.rootViewController = originalRoot }

        let host = UIHostingController(rootView:
            LocalActorWorksSheet(member: cavill, works: works, currentItemID: "", coordinator: coord)
                .preferredColorScheme(.dark)
        )
        keyWindow.rootViewController = host
        keyWindow.makeKeyAndVisible()
        try? await Task.sleep(for: .milliseconds(900))
        host.view.layoutIfNeeded()

        let renderer = UIGraphicsImageRenderer(bounds: keyWindow.bounds)
        let shot = renderer.image { _ in keyWindow.drawHierarchy(in: keyWindow.bounds, afterScreenUpdates: true) }
        try? shot.pngData()?.write(to: URL(fileURLWithPath: "/Users/xtt/.gemini/antigravity/brain/b07b9bfd-ddc0-4974-8ba3-da16e835f754/scratch/actor_sheet_166.png"))

        // 验证全屏简介阅读页渲染与长文本可滚动视图
        let readerProfile = cavillProfile ?? ActorPersonProfile(
            id: 73968,
            name: "亨利·卡维尔",
            birthday: "1983-05-05",
            deathday: nil,
            placeOfBirth: "St. Helier, Jersey, Channel Islands",
            biography: longBio,
            knownForDepartment: "Acting"
        )
        let readerHost = UIHostingController(rootView:
            ActorBiographyReaderSheet(member: cavill, profile: readerProfile)
                .preferredColorScheme(.dark)
        )
        keyWindow.rootViewController = readerHost
        try? await Task.sleep(for: .milliseconds(450))
        readerHost.view.layoutIfNeeded()
        let readerShot = renderer.image { _ in keyWindow.drawHierarchy(in: keyWindow.bounds, afterScreenUpdates: true) }
        try? readerShot.pngData()?.write(to: URL(fileURLWithPath: "/Users/xtt/.gemini/antigravity/brain/b07b9bfd-ddc0-4974-8ba3-da16e835f754/scratch/actor_bio_reader_166.png"))
    }

    // MARK: - 24. SMBReadAheadSession 长时间连续播放大体积原盘（320 MiB）零内存泄漏回归测试

    func testSMBReadAheadSessionMemoryStaysBoundedOverLargeContinuousStream() {
        func physFootprintMB() -> Double {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info>.size) / 4
            let kr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            return kr == KERN_SUCCESS ? Double(info.phys_footprint) / (1024.0 * 1024.0) : -1
        }

        // 模拟 320 MiB 不可压缩蓝光原盘流（1 MiB/块），使 20 MiB 预读窗持续满载不清空，精准复现 tvOS 实机 Jetsam 泄漏路径
        let totalChunks = 320
        let chunkSize = 1024 * 1024
        let totalBytes = Int64(totalChunks * chunkSize)

        final class HighBitrateStreamingSource: SMBByteStreamSource, @unchecked Sendable {
            let displayName = "Yellowstone.S01E01.REMUX.mkv"
            let knownFileSize: Int64
            let chunkSize: Int
            let templateChunk: Data
            let q = DispatchQueue(label: "test.smb.mem.producer", attributes: .concurrent)

            init(totalBytes: Int64, chunkSize: Int) {
                self.knownFileSize = totalBytes
                self.chunkSize = chunkSize
                var raw = [UInt8](repeating: 0, count: chunkSize)
                var state: UInt64 = 0x9E37_79B9_7F4A_7C15
                for i in 0..<chunkSize {
                    state &+= 0x9E37_79B9_7F4A_7C15
                    raw[i] = UInt8(truncatingIfNeeded: (state ^ (state >> 30)) >> 8)
                }
                self.templateChunk = Data(raw)
            }

            func startStreaming(
                from offset: Int64,
                onChunk: @escaping @Sendable (Int64, Int64, Data) -> Bool,
                completion: @escaping @Sendable (Error?) -> Void
            ) {
                q.async {
                    var pos = max(Int64(0), offset)
                    while pos < self.knownFileSize {
                        let chunkIndex = Int(pos / Int64(self.chunkSize))
                        let rem = Int(min(Int64(self.chunkSize), self.knownFileSize - pos))
                        var payload = Data(self.templateChunk.prefix(rem))
                        // 在每块首字节写入块序号标记，供消费端校验零错位
                        payload[0] = UInt8(truncatingIfNeeded: chunkIndex)
                        if !onChunk(pos, self.knownFileSize, payload) {
                            completion(nil)
                            return
                        }
                        pos += Int64(rem)
                    }
                    completion(nil)
                }
            }
        }

        let source = HighBitrateStreamingSource(totalBytes: totalBytes, chunkSize: chunkSize)
        let baselineMB = physFootprintMB()
        let session = SMBReadAheadSession(source: source)
        defer { session.close() }

        // 先等生产者把 20 MiB 预读窗填满，确保后续每次 64 KiB 读取都处于真实稳态滑动窗口（buffer 永不清空）
        Thread.sleep(forTimeInterval: 0.15)

        let readBufSize = 64 * 1024
        let readBuf = UnsafeMutablePointer<CChar>.allocate(capacity: readBufSize)
        defer { readBuf.deallocate() }

        var totalRead: Int64 = 0
        var peakMB = baselineMB
        while totalRead < totalBytes {
            let n = session.read(into: readBuf, maxBytes: readBufSize)
            XCTAssertGreaterThan(n, 0, "顺序读取 320 MiB 过程中不应提前 EOF 或出错（已读 \(totalRead)）")
            if totalRead % Int64(chunkSize) == 0 {
                let expectedMarker = UInt8(truncatingIfNeeded: Int(totalRead / Int64(chunkSize)))
                let actualMarker = UInt8(bitPattern: readBuf[0])
                XCTAssertEqual(actualMarker, expectedMarker, "块 \(totalRead / Int64(chunkSize)) 首字节校验失败")
            }
            totalRead += n
            if totalRead % (64 * 1024 * 1024) == 0 {
                let cur = physFootprintMB()
                peakMB = max(peakMB, cur)
            }
        }

        // 再验证读取完 320 MiB 后回跳至文件头 0 仍命中 4 MiB 常驻头缓存且校验正确
        XCTAssertEqual(session.seek(to: 0), 0)
        let headN = session.read(into: readBuf, maxBytes: 16)
        XCTAssertEqual(headN, 16)
        XCTAssertEqual(UInt8(bitPattern: readBuf[0]), 0)
        XCTAssertGreaterThan(session.headerCacheHitCountForTest, 0)

        let endMB = physFootprintMB()
        peakMB = max(peakMB, endMB)
        let peakGrowthMB = peakMB - baselineMB
        let endGrowthMB = endMB - baselineMB
        print(String(format: "SMB_MEM_STRESS: baseline=%.1fMB peak=%.1fMB end=%.1fMB peakGrowth=%.1fMB endGrowth=%.1fMB", baselineMB, peakMB, endMB, peakGrowthMB, endGrowthMB))

        XCTAssertLessThan(peakGrowthMB, 48.0, "连续流式播放 320 MiB 时常驻内存增量必须严格控制在 20 MiB 滑动窗附近（实测峰值暴涨 \(peakGrowthMB) MB，存在缓冲泄漏！）")
    }

    // MARK: - 25. SIGPIPE 静默退出防护、后台连接池清空与异常后缀 URL 安全化回归测试

    func testSIGPIPEIgnoredAndBrokenPipeReturnsEPIPEWithoutKillingProcess() {
        // 访问 SMBClient.shared / ProcessSignalProtection 后，进程 SIGPIPE 必须为 SIG_IGN
        _ = SMBClient.shared
        XCTAssertTrue(ProcessSignalProtection.isSIGPIPEIgnored, "SIGPIPE 必须保持 SIG_IGN，防止 libsmb2/libmpv 写入已断开套接字时被 Darwin 静默杀死")

        // 实测向已关闭读端的真实 POSIX pipe 写入：返回 -1 且 errno == EPIPE，进程绝不闪退
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&fds), 0)
        close(fds[0])
        defer { close(fds[1]) }

        var byte: UInt8 = 0x5A
        let written = Darwin.write(fds[1], &byte, 1)
        XCTAssertEqual(written, -1)
        XCTAssertEqual(errno, EPIPE)
    }

    func testSMBClientDrainsIdlePoolAndSanitizesWeirdExtensions() throws {
        let cfg = NASShareConfig(displayName: "Lexar", host: "192.168.3.5", port: 445, shareName: "DISK0", rootPath: "Video", username: "test")
        let client = try SMBClient.shared.makeClient(host: cfg.host, port: cfg.port, username: cfg.username, password: "pw")
        SMBClient.shared.returnClient(client, config: cfg, healthy: true)
        XCTAssertGreaterThanOrEqual(SMBClient.shared.idlePoolCountForTest, 1)

        SMBClient.shared.drainIdlePool()
        XCTAssertEqual(SMBClient.shared.idlePoolCountForTest, 0)

        XCTAssertEqual(SMBMPVStreamRegistry.sanitizedExtension(from: "S01E01.mp4"), "mp4")
        XCTAssertEqual(SMBMPVStreamRegistry.sanitizedExtension(from: "超级飞侠.奇怪 扩展"), "mkv")
        XCTAssertEqual(SMBMPVStreamRegistry.sanitizedExtension(from: "noext"), "mkv")
    }
}

private extension LocalLibraryCoordinator {
    func updateWatchStateForTest(episode: LocalEpisodeItem, position: Double, duration: Double) {
        recordProgress(episode: episode, position: position, duration: duration)
    }
}
