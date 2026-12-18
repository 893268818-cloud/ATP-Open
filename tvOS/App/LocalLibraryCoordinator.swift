import Foundation
import SwiftUI

/// 本地片库状态中心：驱动首页、分类、详情页、搜索与 NAS 管理页，
/// 协调双层存储（Caches SQLite + 永久 UserDefaults + Keychain）、SMB 扫描、刮削与安全删除。
@MainActor
final class LocalLibraryCoordinator: ObservableObject {
    static let shared = LocalLibraryCoordinator()

    @Published private(set) var items: [LocalMediaItem] = []
    @Published private(set) var unmatchedFiles: [LocalFileEntry] = []
    @Published private(set) var durable: LocalDurableState
    @Published private(set) var isScanning = false
    @Published private(set) var scanStatusText: String = ""
    @Published private(set) var scanProgress: Double = 0
    @Published private(set) var connectivityReport: ScraperConnectivityReport?
    @Published private(set) var isCheckingConnectivity = false
    @Published var completionNotice: String?
    @Published var scanError: String?

    private struct ItemWatchSummary {
        let isUnwatched: Bool
        let progressFraction: Double?
    }

    private let store: LocalLibraryStore
    private var scanTask: Task<Void, Never>?
    private var noticeDismissTask: Task<Void, Never>?

    /// 预计算缓存：把所有排序、分类、SHA256 观看进度汇总前移到数据变更时一次性计算，滑屏与遥控器聚焦全程 O(1) 零抖动。
    private(set) var libraryRevision: Int = 0
    private(set) var recentlyAdded: [LocalMediaItem] = []
    private(set) var continueWatchingCards: [LocalContinueWatchingCard] = []
    private(set) var upgradeableItemCount: Int = 0
    private var cachedSectionItems: [LocalLibrarySection: [LocalMediaItem]] = [:]
    private var cachedItemsByID: [String: LocalMediaItem] = [:]
    private var cachedEpisodeWatchStates: [String: LocalWatchState] = [:]
    private var cachedItemWatchSummaries: [String: ItemWatchSummary] = [:]

    init(store: LocalLibraryStore = .shared) {
        self.store = store
        self.durable = store.loadDurableState()
        self.items = store.loadMediaItems()
        self.unmatchedFiles = store.loadUnmatchedFiles()
        syncNetworkConfigToEngines(self.durable.scraperNetwork)
        rebuildDerivedCaches(prefetchArtworks: true)
    }

    var nasConfig: NASShareConfig? { durable.nasConfig }
    var isConfigured: Bool { durable.nasConfig != nil }
    var scraperNetwork: ScraperNetworkConfig { durable.scraperNetwork }

    func item(withID id: String) -> LocalMediaItem? {
        cachedItemsByID[id]
    }

    var hasTMDBKey: Bool {
        !MetadataScraper.resolvedTMDBKey(override: durable.tmdbKeyOverride).isEmpty
    }

    private func syncNetworkConfigToEngines(_ config: ScraperNetworkConfig) {
        TVArtworkCache.shared.updateNetworkConfig(config)
        Task {
            await MetadataScraper.shared.updateNetworkConfig(config)
            await OnlineMetadataEnricher.shared.updateNetworkConfig(config)
        }
    }

    func updateScraperNetwork(_ config: ScraperNetworkConfig) {
        durable.scraperNetwork = config
        _ = store.saveDurableState(durable)
        syncNetworkConfigToEngines(config)
    }

    func checkScraperConnectivity() async -> ScraperConnectivityReport {
        isCheckingConnectivity = true
        let report = await MetadataScraper.shared.diagnoseConnectivity(
            tmdbKeyOverride: durable.tmdbKeyOverride,
            networkConfig: durable.scraperNetwork
        )
        connectivityReport = report
        isCheckingConnectivity = false
        return report
    }

    var needsScraperSchemaUpgrade: Bool {
        isConfigured && durable.scraperSchemaVersion < LocalDurableState.currentScraperSchemaVersion
    }

    var hasMisclassifiedMultiEpisodeMovie: Bool {
        items.contains { $0.kind == .movie && $0.allEpisodes.count > 2 }
    }

    /// 首次进入本地模式时，若已配好时光机但 Caches SQLite 被系统回收导致为空、匹配引擎升级、或发现多集剧被误判为电影，自动触发后台整理扫描。
    func restoreIfCacheEvicted() {
        guard isConfigured, !isScanning else { return }
        if items.isEmpty && unmatchedFiles.isEmpty {
            startScan(forceFullRescrape: false)
        } else if needsScraperSchemaUpgrade {
            startScan(forceFullRescrape: true)
        } else if hasMisclassifiedMultiEpisodeMovie {
            startScan(forceFullRescrape: false)
        }
    }

    // MARK: - NAS Configuration

    func saveNASConfig(_ config: NASShareConfig, password: String) {
        NASKeychainStore.savePassword(password, host: config.host, username: config.username)
        let sameSource = durable.nasConfig?.host == config.host
            && durable.nasConfig?.shareName == config.shareName
            && durable.nasConfig?.rootPath == config.rootPath
        durable.nasConfig = config
        _ = store.saveDurableState(durable)
        // 若指向同一共享目录，保留已落盘进度做增量续刮；更换目录再全量重刮
        startScan(forceFullRescrape: !sameSource)
    }

    func updateTMDBKeyOverride(_ key: String?) {
        let cleaned = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        durable.tmdbKeyOverride = (cleaned?.isEmpty == false) ? cleaned : nil
        _ = store.saveDurableState(durable)
    }

    func disconnectNAS() {
        scanTask?.cancel()
        if let cfg = durable.nasConfig {
            NASKeychainStore.deletePassword(host: cfg.host, username: cfg.username)
        }
        durable.nasConfig = nil
        durable.lastScanDate = nil
        _ = store.saveDurableState(durable)
        store.clearCacheIndex()
        items = []
        unmatchedFiles = []
        scanError = nil
        rebuildDerivedCaches(prefetchArtworks: false)
    }

    func loadPassword() -> String? {
        guard let cfg = durable.nasConfig else { return nil }
        return NASKeychainStore.loadPassword(host: cfg.host, username: cfg.username)
    }

    // MARK: - Scan & Scrape

    func startScan(forceFullRescrape: Bool = false) {
        guard let config = durable.nasConfig else { return }
        guard let password = NASKeychainStore.loadPassword(host: config.host, username: config.username) else {
            scanError = SMBClientError.missingPassword.localizedDescription
            return
        }

        scanTask?.cancel()
        isScanning = true
        scanError = nil
        scanProgress = 0.04
        scanStatusText = "正在连接 \(config.shortBadgeName)…"

        let overrides = durable.overrides
        let keyOverride = durable.tmdbKeyOverride
        let netConfig = durable.scraperNetwork
        syncNetworkConfigToEngines(netConfig)

        scanTask = Task {
            do {
                let scannedFiles = try await SMBClient.shared.scanVideoTree(config: config, password: password) { count, folder in
                    Task { @MainActor [weak self] in
                        self?.scanStatusText = "已发现 \(count) 个视频 · \(folder)"
                        self?.scanProgress = min(0.32, 0.05 + Double(count) / 2500.0 * 0.27)
                    }
                }
                try Task.checkCancellation()

                let existingItemsSnapshot = items
                let oldFPs = store.loadFingerprints()
                let effectiveForceFull = forceFullRescrape || needsScraperSchemaUpgrade
                // 若非强制重刮、文件指纹全一致、且不存在待补全/待升级条目，才直接跳过刮削
                let hasPendingUpgrades = existingItemsSnapshot.contains(where: \.needsTMDBUpgrade)
                    || existingItemsSnapshot.contains(where: { $0.id.hasPrefix("tvmaze:") && $0.tvmazeID == nil })
                    || existingItemsSnapshot.contains(where: { $0.kind == .movie && $0.allEpisodes.count > 2 })
                    || !unmatchedFiles.isEmpty
                if !effectiveForceFull && !hasPendingUpgrades {
                    let oldKeys = Set(oldFPs.keys)
                    let newKeys = Set(scannedFiles.map(\.fileKey))
                    if !existingItemsSnapshot.isEmpty && oldKeys == newKeys {
                        let unchanged = scannedFiles.allSatisfy { file in
                            guard let fp = oldFPs[file.fileKey] else { return false }
                            return fp.size == file.size && abs(fp.modifiedTimestamp - file.modifiedAt.timeIntervalSince1970) < 2
                        }
                        if unchanged {
                            durable.lastScanDate = Date()
                            _ = store.saveDurableState(durable)
                            scanStatusText = "片库已是最新（共 \(scannedFiles.count) 个视频）"
                            scanProgress = 1.0
                            isScanning = false
                            showCompletionNotice("本地片库已是最新 · 共 \(existingItemsSnapshot.count) 部作品")
                            return
                        }
                    }
                }

                scanStatusText = "正在检测刮削源连通性并整理 \(scannedFiles.count) 个视频…"
                let scraped = await MetadataScraper.shared.scrapeLibrary(
                    files: scannedFiles,
                    existingItems: existingItemsSnapshot,
                    existingFingerprints: oldFPs,
                    forceFullRescrape: effectiveForceFull,
                    overrides: overrides,
                    tmdbKeyOverride: keyOverride,
                    networkConfig: netConfig,
                    includeLocalFallback: true,
                    onConnectivity: { report in
                        Task { @MainActor [weak self] in
                            self?.connectivityReport = report
                            if !report.isTMDBAvailable {
                                self?.scanStatusText = "TMDB 当前无法直连，正用 TVMaze 剧照与本地整理（可随时在「Lexar」配置代理/反代补全中文）…"
                            }
                        }
                    },
                    onProgress: { done, total, currentTitle in
                        Task { @MainActor [weak self] in
                            let ratio = total > 0 ? Double(done) / Double(total) : 1.0
                            self?.scanProgress = 0.35 + ratio * 0.62
                            self?.scanStatusText = "后台整理 (\(done)/\(total)) · \(currentTitle)"
                        }
                    },
                    onBatchSnapshot: { batchItems, batchUnmatched in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.persistSnapshot(items: batchItems, unmatched: batchUnmatched)
                        }
                    }
                )
                try Task.checkCancellation()

                persistSnapshot(items: scraped.items, unmatched: scraped.unmatched)
                durable.lastScanDate = Date()
                if connectivityReport?.isTMDBAvailable != false {
                    durable.scraperSchemaVersion = LocalDurableState.currentScraperSchemaVersion
                }
                _ = store.saveDurableState(durable)
                scanProgress = 1.0
                let matchedCount = scraped.items.filter(\.isMatched).count
                let fallbackCount = scraped.items.count - matchedCount
                let summary: String
                if fallbackCount > 0 && connectivityReport?.isTMDBAvailable == false {
                    summary = "已整理 \(scraped.items.count) 部作品（\(matchedCount) 部在线海报，\(fallbackCount) 部本地整理；配置代理/反代可补全全部中文海报）"
                } else {
                    summary = "本地片库整理完成：共 \(scraped.items.count) 部作品" + (fallbackCount > 0 ? "（\(fallbackCount) 部待校对）" : "")
                }
                scanStatusText = summary
                isScanning = false
                showCompletionNotice(summary)
            } catch is CancellationError {
                isScanning = false
            } catch {
                scanError = error.localizedDescription
                scanStatusText = ""
                isScanning = false
            }
        }
    }

    private func persistSnapshot(items newItems: [LocalMediaItem], unmatched newUnmatched: [LocalFileEntry]) {
        let fingerprints: [ScannedFileFingerprint] = newItems.flatMap { media in
            media.allEpisodes.map { ep in
                ScannedFileFingerprint(
                    fileKey: ep.file.fileKey,
                    rawSharePath: ep.file.rawSharePath,
                    size: ep.file.size,
                    modifiedTimestamp: ep.file.modifiedAt.timeIntervalSince1970,
                    mediaID: media.id
                )
            }
        }
        store.replaceLibrarySnapshot(items: newItems, unmatched: newUnmatched, fingerprints: fingerprints)
        items = newItems
        unmatchedFiles = newUnmatched
        rebuildDerivedCaches(prefetchArtworks: !isScanning)
    }

    private func rebuildDerivedCaches(prefetchArtworks: Bool) {
        libraryRevision &+= 1
        recentlyAdded = items.sorted { $0.addedAt > $1.addedAt }
        var bySection: [LocalLibrarySection: [LocalMediaItem]] = [:]
        var byID: [String: LocalMediaItem] = Dictionary(minimumCapacity: items.count)
        var upgradeable = 0
        for item in recentlyAdded {
            bySection[item.section, default: []].append(item)
            byID[item.id] = item
            if item.needsTMDBUpgrade {
                upgradeable += 1
            }
        }
        cachedSectionItems = bySection
        cachedItemsByID = byID
        upgradeableItemCount = upgradeable
        rebuildWatchCaches()

        if prefetchArtworks {
            var urls: [URL] = []
            var seen: Set<URL> = []
            for item in recentlyAdded.prefix(24) {
                if let u = item.posterURL, seen.insert(u).inserted { urls.append(u) }
            }
            for section in [LocalLibrarySection.series, .movies, .anime] {
                for item in (bySection[section] ?? []).prefix(12) {
                    if let u = item.posterURL, seen.insert(u).inserted { urls.append(u) }
                }
            }
            TVArtworkCache.shared.prefetch(urls: urls, maxPixelSize: 440, maxCount: 48)
        }
    }

    private func rebuildWatchCaches() {
        cachedEpisodeWatchStates.removeAll(keepingCapacity: true)
        cachedItemWatchSummaries.removeAll(keepingCapacity: true)

        guard !durable.watchStates.isEmpty else {
            continueWatchingCards = []
            return
        }

        var cards: [LocalContinueWatchingCard] = []
        for item in items {
            let eps = item.allEpisodes
            guard !eps.isEmpty else { continue }

            var allUnwatched = true
            var progressSum = 0.0
            var anyTouched = false
            var latestTouched: (index: Int, state: LocalWatchState)?

            for (idx, ep) in eps.enumerated() {
                guard let st = store.watchState(for: ep.file.fileKey, in: durable) else { continue }
                cachedEpisodeWatchStates[ep.file.fileKey] = st
                if st.isWatched || st.isInProgress {
                    allUnwatched = false
                }
                if st.isWatched {
                    progressSum += 1.0
                    anyTouched = true
                } else if st.isInProgress {
                    progressSum += st.progressFraction
                    anyTouched = true
                }
                if latestTouched == nil || st.updatedAt > latestTouched!.state.updatedAt {
                    latestTouched = (idx, st)
                }
            }

            let progress: Double?
            if eps.count == 1, let st = cachedEpisodeWatchStates[eps[0].file.fileKey] {
                if st.isWatched { progress = 1.0 }
                else { progress = st.isInProgress ? st.progressFraction : nil }
            } else if anyTouched {
                progress = min(max(progressSum / Double(eps.count), 0.02), 1.0)
            } else {
                progress = nil
            }
            cachedItemWatchSummaries[item.id] = ItemWatchSummary(isUnwatched: allUnwatched, progressFraction: progress)

            if let touched = latestTouched {
                if touched.state.isInProgress {
                    cards.append(LocalContinueWatchingCard(
                        item: item,
                        episode: eps[touched.index],
                        watchState: touched.state,
                        updatedAt: touched.state.updatedAt
                    ))
                } else if touched.state.isWatched, touched.index + 1 < eps.count {
                    let nextEp = eps[touched.index + 1]
                    let nextState = cachedEpisodeWatchStates[nextEp.file.fileKey]
                    if nextState?.isWatched != true {
                        cards.append(LocalContinueWatchingCard(
                            item: item,
                            episode: nextEp,
                            watchState: nextState,
                            updatedAt: touched.state.updatedAt
                        ))
                    }
                }
            }
        }
        continueWatchingCards = cards.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func showCompletionNotice(_ text: String) {
        noticeDismissTask?.cancel()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            completionNotice = text
        }
        noticeDismissTask = Task {
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) {
                completionNotice = nil
            }
        }
    }

    // MARK: - Watch Progress & Watched State

    func watchState(for episode: LocalEpisodeItem) -> LocalWatchState? {
        guard !durable.watchStates.isEmpty else { return nil }
        if let cached = cachedEpisodeWatchStates[episode.file.fileKey] {
            return cached
        }
        return store.watchState(for: episode.file.fileKey, in: durable)
    }

    func recordProgress(episode: LocalEpisodeItem, position: Double, duration: Double) {
        let existing = watchState(for: episode)
        let reachedEnd = LocalWatchState.shouldMarkWatched(position: position, duration: duration)
        let isWatched = reachedEnd || (existing?.isWatched == true && position < 5)
        let updated = LocalWatchState(
            positionSeconds: reachedEnd ? 0 : position,
            durationSeconds: max(duration, existing?.durationSeconds ?? 0),
            isWatched: isWatched,
            updatedAt: Date()
        )
        store.updateWatchState(updated, for: episode.file.fileKey, in: &durable)
        libraryRevision &+= 1
        rebuildWatchCaches()
    }

    func toggleWatched(for episode: LocalEpisodeItem) {
        let current = watchState(for: episode)
        let nextWatched = !(current?.isWatched ?? false)
        let updated = LocalWatchState(
            positionSeconds: 0,
            durationSeconds: current?.durationSeconds ?? 0,
            isWatched: nextWatched,
            updatedAt: Date()
        )
        store.updateWatchState(updated, for: episode.file.fileKey, in: &durable)
        libraryRevision &+= 1
        rebuildWatchCaches()
    }

    func isItemUnwatched(_ item: LocalMediaItem) -> Bool {
        guard !durable.watchStates.isEmpty else { return true }
        return cachedItemWatchSummaries[item.id]?.isUnwatched ?? true
    }

    /// 海报底部整体进度（单部电影看自身进度；多集剧集看已看+当前进度占比）。
    func itemProgressFraction(_ item: LocalMediaItem) -> Double? {
        guard !durable.watchStates.isEmpty else { return nil }
        return cachedItemWatchSummaries[item.id]?.progressFraction
    }

    /// 为指定作品挑选进入详情时默认聚焦/播放的目标集。
    func preferredEpisode(for item: LocalMediaItem) -> LocalEpisodeItem? {
        if let card = continueWatchingCards.first(where: { $0.item.id == item.id }) {
            return card.episode
        }
        return item.allEpisodes.first(where: { watchState(for: $0)?.isWatched != true }) ?? item.primaryEpisode
    }

    func nextEpisode(after current: LocalEpisodeItem, in item: LocalMediaItem) -> LocalEpisodeItem? {
        let eps = item.allEpisodes
        guard let idx = eps.firstIndex(where: { $0.id == current.id }), idx + 1 < eps.count else { return nil }
        return eps[idx + 1]
    }

    // MARK: - Track Preference

    func trackPreference(for itemID: String) -> LocalTrackPreference {
        durable.trackPrefs[itemID] ?? LocalTrackPreference()
    }

    func saveTrackPreference(_ pref: LocalTrackPreference, for itemID: String) {
        durable.trackPrefs[itemID] = pref
        _ = store.saveDurableState(durable)
    }

    // MARK: - Manual Rematch & Ignore

    func applyManualMatch(files: [LocalFileEntry], candidate: MetadataSearchCandidate) {
        for file in files {
            let ov = LocalManualOverride(
                fileKey: file.fileKey,
                ignored: false,
                tmdbKind: candidate.tmdbID != nil ? candidate.kind : nil,
                tmdbID: candidate.tmdbID,
                bangumiID: candidate.bangumiID,
                customSeason: nil,
                customEpisode: nil
            )
            store.saveManualOverride(ov, for: file.fileKey, in: &durable)
        }
        startScan(forceFullRescrape: true)
    }

    func ignoreUnmatchedFile(_ file: LocalFileEntry) {
        let ov = LocalManualOverride(fileKey: file.fileKey, ignored: true)
        store.saveManualOverride(ov, for: file.fileKey, in: &durable)
        unmatchedFiles.removeAll { $0.fileKey == file.fileKey }
        let fingerprints = store.loadFingerprints().values.filter { $0.fileKey != file.fileKey }
        store.replaceLibrarySnapshot(items: items, unmatched: unmatchedFiles, fingerprints: Array(fingerprints))
    }

    // MARK: - Confirmed Deletion on NAS

    func deleteEpisode(_ episode: LocalEpisodeItem, from item: LocalMediaItem) async throws {
        try await deleteEpisodes([episode], from: item)
    }

    /// 批量删除单集 / 整季 / 整部作品对应的 NAS 文件，并同步更新本地片库快照、指纹与观看记录。
    func deleteEpisodes(_ episodes: [LocalEpisodeItem], from item: LocalMediaItem) async throws {
        guard !episodes.isEmpty else { return }
        guard let config = durable.nasConfig,
              let password = NASKeychainStore.loadPassword(host: config.host, username: config.username) else {
            throw SMBClientError.missingPassword
        }
        let entries = episodes.map(\.file)
        let (deletedKeys, failedError) = try await SMBClient.shared.deleteMediaFiles(
            config: config,
            password: password,
            entries: entries
        )

        if !deletedKeys.isEmpty {
            let deletedEpisodeIDs = Set(episodes.filter { deletedKeys.contains($0.file.fileKey) }.map(\.id))
            items = Self.pruningDeletedEpisodes(episodeIDs: deletedEpisodeIDs, itemID: item.id, from: items)
            for key in deletedKeys {
                let hashed = StableFileHash.shortKey(for: key)
                durable.watchStates.removeValue(forKey: hashed)
            }
            _ = store.saveDurableState(durable)
            rebuildDerivedCaches(prefetchArtworks: false)

            let fingerprints = store.loadFingerprints().values.filter { !deletedKeys.contains($0.fileKey) }
            store.replaceLibrarySnapshot(items: items, unmatched: unmatchedFiles, fingerprints: Array(fingerprints))
        }

        if let failedError {
            throw failedError
        }
    }

    /// 纯函数：从片库列表中剔除已删单集；整季清空时移除该季，整部作品清空时移除整张卡片。
    nonisolated static func pruningDeletedEpisodes(
        episodeIDs: Set<String>,
        itemID: String,
        from source: [LocalMediaItem]
    ) -> [LocalMediaItem] {
        var nextItems: [LocalMediaItem] = []
        nextItems.reserveCapacity(source.count)
        for existing in source {
            if existing.id != itemID {
                nextItems.append(existing)
                continue
            }
            let updatedSeasons: [LocalSeasonGroup] = existing.seasons.compactMap { season in
                let remaining = season.episodes.filter { !episodeIDs.contains($0.id) }
                guard !remaining.isEmpty else { return nil }
                return LocalSeasonGroup(seasonNumber: season.seasonNumber, title: season.title, episodes: remaining, cast: season.cast)
            }
            if !updatedSeasons.isEmpty {
                nextItems.append(LocalMediaItem(
                    id: existing.id,
                    kind: existing.kind,
                    section: existing.section,
                    title: existing.title,
                    originalTitle: existing.originalTitle,
                    overview: existing.overview,
                    year: existing.year,
                    releaseDate: existing.releaseDate,
                    rating: existing.rating,
                    contentRating: existing.contentRating,
                    runtimeMinutes: existing.runtimeMinutes,
                    genres: existing.genres,
                    posterURL: existing.posterURL,
                    backdropURL: existing.backdropURL,
                    logoURL: existing.logoURL,
                    cast: existing.cast,
                    seasons: updatedSeasons,
                    addedAt: existing.addedAt,
                    tmdbID: existing.tmdbID,
                    bangumiID: existing.bangumiID,
                    tvmazeID: existing.tvmazeID,
                    isMatched: existing.isMatched
                ))
            }
        }
        return nextItems
    }

    /// 按需从时光机视频文件抽取 16:9 本地剧照并写回当前作品缓存。
    func ensureLocalStill(for episode: LocalEpisodeItem, in itemID: String) async -> String? {
        if let existing = episode.localStillFileName ?? LocalStillExtractor.existingStillFileName(for: episode.file.fileKey) {
            return existing
        }
        guard let config = durable.nasConfig,
              let password = NASKeychainStore.loadPassword(host: config.host, username: config.username) else {
            return nil
        }
        guard let fileName = await LocalStillExtractor.shared.ensureStill(for: episode.file, config: config, password: password) else {
            return nil
        }
        attachLocalStill(fileName: fileName, for: episode.id, in: itemID)
        return fileName
    }

    private func attachLocalStill(fileName: String, for episodeID: String, in itemID: String) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        let old = items[idx]
        var changed = false
        let updatedSeasons: [LocalSeasonGroup] = old.seasons.map { season in
            let updatedEps: [LocalEpisodeItem] = season.episodes.map { ep in
                guard ep.id == episodeID, ep.localStillFileName != fileName else { return ep }
                changed = true
                var copy = ep
                copy.localStillFileName = fileName
                return copy
            }
            return LocalSeasonGroup(seasonNumber: season.seasonNumber, title: season.title, episodes: updatedEps, cast: season.cast)
        }
        guard changed else { return }
        items[idx] = LocalMediaItem(
            id: old.id,
            kind: old.kind,
            section: old.section,
            title: old.title,
            originalTitle: old.originalTitle,
            overview: old.overview,
            year: old.year,
            releaseDate: old.releaseDate,
            rating: old.rating,
            contentRating: old.contentRating,
            runtimeMinutes: old.runtimeMinutes,
            genres: old.genres,
            posterURL: old.posterURL,
            backdropURL: old.backdropURL,
            logoURL: old.logoURL,
            cast: old.cast,
            seasons: updatedSeasons,
            addedAt: old.addedAt,
            tmdbID: old.tmdbID,
            bangumiID: old.bangumiID,
            tvmazeID: old.tvmazeID,
            isMatched: old.isMatched
        )
        rebuildDerivedCaches(prefetchArtworks: false)
    }

    /// 按需为指定剧集的单季补拉并持久化该季独立演职员表（首次进详情页自动补全，后续秒出）。
    func ensureSeasonCast(for item: LocalMediaItem, seasonNumber: Int) async -> [LocalCastMember] {
        if let existing = item.seasons.first(where: { $0.seasonNumber == seasonNumber }), !existing.cast.isEmpty {
            return existing.cast
        }
        guard item.kind == .series, let tvID = item.tmdbID else {
            return item.cast
        }
        let fetched = await MetadataScraper.shared.fetchSeasonCast(
            tvID: tvID,
            seasonNumber: seasonNumber,
            tmdbKeyOverride: durable.tmdbKeyOverride,
            networkConfig: durable.scraperNetwork
        )
        guard !fetched.isEmpty else { return item.cast }
        attachSeasonCast(fetched, forSeason: seasonNumber, in: item.id)
        return fetched
    }

    /// 按需拉取单个演员的生卒日期、年龄、出生地与简介（点开演员头像时瞬时加载并缓存）。
    func fetchPersonProfile(for member: LocalCastMember) async -> ActorPersonProfile? {
        await MetadataScraper.shared.fetchPersonProfile(
            for: member,
            tmdbKeyOverride: durable.tmdbKeyOverride,
            networkConfig: durable.scraperNetwork
        )
    }

    private func attachSeasonCast(_ cast: [LocalCastMember], forSeason seasonNumber: Int, in itemID: String) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        let old = items[idx]
        var changed = false
        let updatedSeasons: [LocalSeasonGroup] = old.seasons.map { season in
            guard season.seasonNumber == seasonNumber, season.cast != cast else { return season }
            changed = true
            return LocalSeasonGroup(seasonNumber: season.seasonNumber, title: season.title, episodes: season.episodes, cast: cast)
        }
        guard changed else { return }
        items[idx] = LocalMediaItem(
            id: old.id,
            kind: old.kind,
            section: old.section,
            title: old.title,
            originalTitle: old.originalTitle,
            overview: old.overview,
            year: old.year,
            releaseDate: old.releaseDate,
            rating: old.rating,
            contentRating: old.contentRating,
            runtimeMinutes: old.runtimeMinutes,
            genres: old.genres,
            posterURL: old.posterURL,
            backdropURL: old.backdropURL,
            logoURL: old.logoURL,
            cast: old.cast,
            seasons: updatedSeasons,
            addedAt: old.addedAt,
            tmdbID: old.tmdbID,
            bangumiID: old.bangumiID,
            tvmazeID: old.tvmazeID,
            isMatched: old.isMatched
        )
        rebuildDerivedCaches(prefetchArtworks: false)
        let fingerprints = store.loadFingerprints()
        store.replaceLibrarySnapshot(items: items, unmatched: unmatchedFiles, fingerprints: Array(fingerprints.values))
    }

    /// 查找本地片库中某位演职员参演的全部作品（同时匹配剧集总表与分季演职员表）。
    func items(featuringActor name: String) -> [LocalMediaItem] {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return items.filter { media in
            media.cast.contains { $0.name.localizedCaseInsensitiveContains(trimmed) }
                || media.seasons.contains { s in s.cast.contains { $0.name.localizedCaseInsensitiveContains(trimmed) } }
        }
    }

    // MARK: - Section & Search Queries

    func items(in section: LocalLibrarySection) -> [LocalMediaItem] {
        cachedSectionItems[section] ?? []
    }

    func searchLocal(query: String) -> [LocalMediaItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let compact = SearchTitleKey.compact(trimmed)
        let romanized = TitleSearchIndex.isRomanized(trimmed)

        let scored = items.compactMap { item -> (item: LocalMediaItem, score: Int)? in
            let titleScore = SearchTitleKey(item.title).score(compact, romanized: romanized)
            let origScore = item.originalTitle.isEmpty ? 0 : SearchTitleKey(item.originalTitle).score(compact, romanized: romanized)
            let castHit = item.cast.contains { $0.name.localizedCaseInsensitiveContains(trimmed) } ? 55 : 0
            let best = max(titleScore, origScore, castHit)
            return best > 0 ? (item, best) : nil
        }
        return SearchResultSorter.sortLocalMatches(scored, query: trimmed)
    }
}
