import Foundation
import OSLog
import Security
import SQLite3

/// Keychain 凭据存储（专存 SMB 密码，不落盘明文）。
enum NASKeychainStore {
    private static let service = "app.atp.player.tv.smb"

    static func accountKey(host: String, username: String) -> String {
        "\(username.lowercased())@\(host.lowercased())"
    }

    static func savePassword(_ password: String, host: String, username: String) {
        let account = accountKey(host: host, username: username)
        let data = Data(password.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(attrs as CFDictionary, nil)
    }

    static func loadPassword(host: String, username: String) -> String? {
        let account = accountKey(host: host, username: username)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func deletePassword(host: String, username: String) {
        let account = accountKey(host: host, username: username)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// 压缩后的观看状态，用于控制 tvOS 永久 UserDefaults 体积（预算 ≤ 250 KB）。
struct CompactWatchEntry: Codable, Hashable, Sendable {
    var p: Int       // positionSeconds
    var d: Int       // durationSeconds
    var w: Bool      // isWatched
    var t: Int       // updatedAt unix timestamp

    init(from state: LocalWatchState) {
        self.p = max(0, Int(state.positionSeconds.rounded()))
        self.d = max(0, Int(state.durationSeconds.rounded()))
        self.w = state.isWatched
        self.t = Int(state.updatedAt.timeIntervalSince1970)
    }

    var expanded: LocalWatchState {
        LocalWatchState(
            positionSeconds: Double(p),
            durationSeconds: Double(d),
            isWatched: w,
            updatedAt: Date(timeIntervalSince1970: Double(t))
        )
    }
}

/// 存在 tvOS 永久 UserDefaults 中的核心不可丢用户状态。
struct LocalDurableState: Codable, Hashable, Sendable {
    /// 刮削解析/评分规则版本号；递增后旧版本缓存会在首次扫描时自动全量重匹配一次（保留全部观看进度/手工覆盖/NAS配置）。
    static let currentScraperSchemaVersion = 2

    var nasConfig: NASShareConfig?
    var tmdbKeyOverride: String?
    var scraperNetwork: ScraperNetworkConfig = ScraperNetworkConfig()
    var scraperSchemaVersion: Int = 1
    /// key 为 StableFileHash.shortKey(for: fileKey)
    var watchStates: [String: CompactWatchEntry] = [:]
    /// key 为 mediaItem.id
    var trackPrefs: [String: LocalTrackPreference] = [:]
    /// key 为 StableFileHash.shortKey(for: fileKey)
    var overrides: [String: LocalManualOverride] = [:]
    var lastScanDate: Date?

    init() {
        scraperSchemaVersion = Self.currentScraperSchemaVersion
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nasConfig = try c.decodeIfPresent(NASShareConfig.self, forKey: .nasConfig)
        tmdbKeyOverride = try c.decodeIfPresent(String.self, forKey: .tmdbKeyOverride)
        scraperNetwork = try c.decodeIfPresent(ScraperNetworkConfig.self, forKey: .scraperNetwork) ?? ScraperNetworkConfig()
        scraperSchemaVersion = try c.decodeIfPresent(Int.self, forKey: .scraperSchemaVersion) ?? 1
        watchStates = try c.decodeIfPresent([String: CompactWatchEntry].self, forKey: .watchStates) ?? [:]
        trackPrefs = try c.decodeIfPresent([String: LocalTrackPreference].self, forKey: .trackPrefs) ?? [:]
        overrides = try c.decodeIfPresent([String: LocalManualOverride].self, forKey: .overrides) ?? [:]
        lastScanDate = try c.decodeIfPresent(Date.self, forKey: .lastScanDate)
    }
}

/// 文件指纹，供增量扫描判断哪些文件新增、改动或删除。
struct ScannedFileFingerprint: Codable, Hashable, Sendable {
    let fileKey: String
    let rawSharePath: String
    let size: Int64
    let modifiedTimestamp: Double
    let mediaID: String
}

/// 双层纯本机持久化仓库：
/// 1) 可重建层：Caches/atp_local_library.sqlite3（保存完整片库索引与刮削元数据，系统清缓存后可重扫恢复）
/// 2) 永久保底层：UserDefaults 压缩镜像（≤ 250 KB 预算，保存已看/进度/偏好/手改映射/NAS配置，不碰云端不写 NAS）
final class LocalLibraryStore: @unchecked Sendable {
    static let shared = LocalLibraryStore()

    /// 永久状态严格预算（给线上播放记录留足 500 KB 总上限中的余量）。
    static let durableBudgetBytes = 240 * 1024

    private let logger = Logger(subsystem: "app.atp.player.tv", category: "LocalStore")
    private let defaults: UserDefaults
    private let durableKey: String
    private let dbURL: URL
    private let queue = DispatchQueue(label: "app.atp.local.store", qos: .userInitiated)
    private var db: OpaquePointer?

    init(
        defaults: UserDefaults = .standard,
        durableKey: String = "atp.tv.local.durableState.v1",
        cacheDirectory: URL? = nil
    ) {
        self.defaults = defaults
        self.durableKey = durableKey
        let baseDir = cacheDirectory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        self.dbURL = baseDir.appendingPathComponent("atp_local_library.sqlite3")
        openDatabaseIfNeeded()
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    // MARK: - Durable UserDefaults Layer

    func loadDurableState() -> LocalDurableState {
        guard let data = defaults.data(forKey: durableKey),
              let decoded = try? JSONDecoder().decode(LocalDurableState.self, from: data) else {
            return LocalDurableState()
        }
        return decoded
    }

    @discardableResult
    func saveDurableState(_ state: LocalDurableState) -> Int {
        var mutable = state
        let encoder = JSONEncoder()
        var data = (try? encoder.encode(mutable)) ?? Data()

        // 超出预算时优先淘汰最老且已看完的极旧记录，确保永远不撞 tvOS 500 KB 红线
        if data.count > Self.durableBudgetBytes {
            let sortedOldest = mutable.watchStates.sorted { lhs, rhs in
                if lhs.value.w != rhs.value.w { return lhs.value.w && !rhs.value.w }
                return lhs.value.t < rhs.value.t
            }
            for (key, _) in sortedOldest {
                mutable.watchStates.removeValue(forKey: key)
                data = (try? encoder.encode(mutable)) ?? Data()
                if data.count <= Self.durableBudgetBytes { break }
            }
        }
        defaults.set(data, forKey: durableKey)
        return data.count
    }

    func watchState(for fileKey: String, in durable: LocalDurableState) -> LocalWatchState? {
        let hashed = StableFileHash.shortKey(for: fileKey)
        return durable.watchStates[hashed]?.expanded
    }

    func updateWatchState(_ state: LocalWatchState, for fileKey: String, in durable: inout LocalDurableState) {
        let hashed = StableFileHash.shortKey(for: fileKey)
        durable.watchStates[hashed] = CompactWatchEntry(from: state)
        _ = saveDurableState(durable)
    }

    func manualOverride(for fileKey: String, in durable: LocalDurableState) -> LocalManualOverride? {
        let hashed = StableFileHash.shortKey(for: fileKey)
        return durable.overrides[hashed]
    }

    func saveManualOverride(_ override: LocalManualOverride?, for fileKey: String, in durable: inout LocalDurableState) {
        let hashed = StableFileHash.shortKey(for: fileKey)
        if let override {
            durable.overrides[hashed] = override
        } else {
            durable.overrides.removeValue(forKey: hashed)
        }
        _ = saveDurableState(durable)
    }

    // MARK: - Rebuildable SQLite Layer (Caches)

    private func openDatabaseIfNeeded() {
        queue.sync {
            guard db == nil else { return }
            let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
            guard sqlite3_open_v2(dbURL.path, &db, flags, nil) == SQLITE_OK else {
                logger.error("Failed opening local SQLite cache at \(self.dbURL.path, privacy: .public)")
                if let db { sqlite3_close(db); self.db = nil }
                return
            }
            let schema = """
            PRAGMA journal_mode = WAL;
            CREATE TABLE IF NOT EXISTS media_items (
                id TEXT PRIMARY KEY,
                payload BLOB NOT NULL,
                updated_at REAL NOT NULL
            );
            CREATE TABLE IF NOT EXISTS unmatched_files (
                file_key TEXT PRIMARY KEY,
                payload BLOB NOT NULL
            );
            CREATE TABLE IF NOT EXISTS file_fingerprints (
                file_key TEXT PRIMARY KEY,
                raw_path TEXT NOT NULL,
                size INTEGER NOT NULL,
                mtime REAL NOT NULL,
                media_id TEXT NOT NULL
            );
            """
            sqlite3_exec(db, schema, nil, nil, nil)
        }
    }

    func loadMediaItems() -> [LocalMediaItem] {
        queue.sync {
            guard let db else { return [] }
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, "SELECT payload FROM media_items ORDER BY updated_at DESC", -1, &stmt, nil) == SQLITE_OK else {
                return []
            }
            let decoder = JSONDecoder()
            var items: [LocalMediaItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let bytes = sqlite3_column_blob(stmt, 0) {
                    let count = Int(sqlite3_column_bytes(stmt, 0))
                    let data = Data(bytes: bytes, count: count)
                    if let item = try? decoder.decode(LocalMediaItem.self, from: data) {
                        items.append(item)
                    }
                }
            }
            return items
        }
    }

    func loadUnmatchedFiles() -> [LocalFileEntry] {
        queue.sync {
            guard let db else { return [] }
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, "SELECT payload FROM unmatched_files", -1, &stmt, nil) == SQLITE_OK else {
                return []
            }
            let decoder = JSONDecoder()
            var files: [LocalFileEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let bytes = sqlite3_column_blob(stmt, 0) {
                    let count = Int(sqlite3_column_bytes(stmt, 0))
                    let data = Data(bytes: bytes, count: count)
                    if let file = try? decoder.decode(LocalFileEntry.self, from: data) {
                        files.append(file)
                    }
                }
            }
            return files.sorted { $0.normalizedRelativePath.localizedStandardCompare($1.normalizedRelativePath) == .orderedAscending }
        }
    }

    func loadFingerprints() -> [String: ScannedFileFingerprint] {
        queue.sync {
            guard let db else { return [:] }
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, "SELECT file_key, raw_path, size, mtime, media_id FROM file_fingerprints", -1, &stmt, nil) == SQLITE_OK else {
                return [:]
            }
            var result: [String: ScannedFileFingerprint] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let keyC = sqlite3_column_text(stmt, 0),
                      let rawC = sqlite3_column_text(stmt, 1),
                      let midC = sqlite3_column_text(stmt, 4) else { continue }
                let fp = ScannedFileFingerprint(
                    fileKey: String(cString: keyC),
                    rawSharePath: String(cString: rawC),
                    size: sqlite3_column_int64(stmt, 2),
                    modifiedTimestamp: sqlite3_column_double(stmt, 3),
                    mediaID: String(cString: midC)
                )
                result[fp.fileKey] = fp
            }
            return result
        }
    }

    func replaceLibrarySnapshot(
        items: [LocalMediaItem],
        unmatched: [LocalFileEntry],
        fingerprints: [ScannedFileFingerprint]
    ) {
        queue.sync {
            guard let db else { return }
            let encoder = JSONEncoder()
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_exec(db, "BEGIN IMMEDIATE TRANSACTION", nil, nil, nil)
            sqlite3_exec(db, "DELETE FROM media_items; DELETE FROM unmatched_files; DELETE FROM file_fingerprints;", nil, nil, nil)

            var itemStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO media_items (id, payload, updated_at) VALUES (?, ?, ?)", -1, &itemStmt, nil) == SQLITE_OK {
                for item in items {
                    guard let data = try? encoder.encode(item) else { continue }
                    sqlite3_reset(itemStmt)
                    sqlite3_clear_bindings(itemStmt)
                    sqlite3_bind_text(itemStmt, 1, item.id, -1, transient)
                    data.withUnsafeBytes { raw in
                        _ = sqlite3_bind_blob(itemStmt, 2, raw.baseAddress, Int32(data.count), transient)
                    }
                    sqlite3_bind_double(itemStmt, 3, item.addedAt.timeIntervalSince1970)
                    sqlite3_step(itemStmt)
                }
            }
            sqlite3_finalize(itemStmt)

            var unStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO unmatched_files (file_key, payload) VALUES (?, ?)", -1, &unStmt, nil) == SQLITE_OK {
                for file in unmatched {
                    guard let data = try? encoder.encode(file) else { continue }
                    sqlite3_reset(unStmt)
                    sqlite3_clear_bindings(unStmt)
                    sqlite3_bind_text(unStmt, 1, file.fileKey, -1, transient)
                    data.withUnsafeBytes { raw in
                        _ = sqlite3_bind_blob(unStmt, 2, raw.baseAddress, Int32(data.count), transient)
                    }
                    sqlite3_step(unStmt)
                }
            }
            sqlite3_finalize(unStmt)

            var fpStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO file_fingerprints (file_key, raw_path, size, mtime, media_id) VALUES (?, ?, ?, ?, ?)", -1, &fpStmt, nil) == SQLITE_OK {
                for fp in fingerprints {
                    sqlite3_reset(fpStmt)
                    sqlite3_clear_bindings(fpStmt)
                    sqlite3_bind_text(fpStmt, 1, fp.fileKey, -1, transient)
                    sqlite3_bind_text(fpStmt, 2, fp.rawSharePath, -1, transient)
                    sqlite3_bind_int64(fpStmt, 3, fp.size)
                    sqlite3_bind_double(fpStmt, 4, fp.modifiedTimestamp)
                    sqlite3_bind_text(fpStmt, 5, fp.mediaID, -1, transient)
                    sqlite3_step(fpStmt)
                }
            }
            sqlite3_finalize(fpStmt)
            sqlite3_exec(db, "COMMIT", nil, nil, nil)
        }
    }

    func clearCacheIndex() {
        queue.sync {
            guard let db else { return }
            sqlite3_exec(db, "DELETE FROM media_items; DELETE FROM unmatched_files; DELETE FROM file_fingerprints;", nil, nil, nil)
        }
    }

    /// 本地单集抽帧缩略图目录（Caches/LocalStills/）。
    static var localStillsDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("LocalStills", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
