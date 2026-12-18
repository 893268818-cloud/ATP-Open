import AMSMB2
import Foundation
import OSLog
import UIKit

/// 目录浏览条目（用于 NAS 目录选择器）。
struct SMBDirectoryNode: Identifiable, Hashable, Sendable {
    let name: String
    let rawSharePath: String
    let isDirectory: Bool
    let size: Int64

    var id: String { rawSharePath }
}

enum SMBClientError: LocalizedError {
    case invalidAddress
    case missingPassword
    case connectionFailed(String)
    case readFailed(String)
    case deleteFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidAddress: "SMB 服务器地址格式无效"
        case .missingPassword: "未找到时光机的登录密码，请重新输入账号密码"
        case .connectionFailed(let msg): "无法连接时光机：\(msg)"
        case .readFailed(let msg): "读取时光机文件失败：\(msg)"
        case .deleteFailed(let msg): "删除文件失败：\(msg)"
        }
    }
}

/// 封装 AMSMB2（libsmb2），提供共享列举、目录浏览、只读递归扫描、外挂字幕关联、单句柄连续流读与安全删除。
final class SMBClient: @unchecked Sendable {
    static let shared = SMBClient()
    private let logger = Logger(subsystem: "app.atp.player.tv", category: "SMB")

    private struct PooledClient {
        let manager: SMB2Manager
        let returnedAt: Date
    }

    private let poolLock = NSLock()
    private var idlePool: [String: [PooledClient]] = [:]
    private let maxIdlePerKey = 3
    private let idleTTL: TimeInterval = 45

    private init() {
        ProcessSignalProtection.ignoreSIGPIPE()
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.drainIdlePool()
        }
    }

    /// 主动清空并断开全部空闲 SMB 连接（例如 Apple TV 进入后台/休眠前），避免唤醒后复用已失效的内核套接字。
    func drainIdlePool() {
        var toClose: [SMB2Manager] = []
        poolLock.lock()
        for bucket in idlePool.values {
            toClose.append(contentsOf: bucket.map(\.manager))
        }
        idlePool.removeAll()
        poolLock.unlock()

        for old in toClose {
            old.disconnectShare(gracefully: false, completionHandler: nil)
        }
    }

    var idlePoolCountForTest: Int {
        poolLock.lock()
        defer { poolLock.unlock() }
        return idlePool.values.reduce(0) { $0 + $1.count }
    }

    private static func poolKey(for config: NASShareConfig) -> String {
        "\(config.host.lowercased()):\(config.port)/\(config.shareName)/\(config.username)"
    }

    static let videoExtensions: Set<String> = [
        "mp4", "mkv", "mov", "m4v", "ts", "m2ts", "avi", "wmv", "flv", "webm", "rmvb"
    ]
    static let subtitleExtensions: Set<String> = [
        "ass", "ssa", "srt", "sup", "idx", "sub", "vtt"
    ]
    static let ignoredDirectoryNames: Set<String> = [
        "cds", "scans", "ost", "soundtrack", "bdmv", "certificate", "extras", "extra", "bonus",
        "menu", "menus", "ncop", "nced", "pv", "cm", "sample", "samples", "trailer", "trailers",
        "@eadir", "#recycle", "$recycle.bin", "system volume information"
    ]

    func makeClient(host: String, port: Int, username: String, password: String) throws -> SMB2Manager {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlString = port == 445 ? "smb://\(cleanHost)" : "smb://\(cleanHost):\(port)"
        guard let url = URL(string: urlString) else {
            throw SMBClientError.invalidAddress
        }
        let credential = URLCredential(user: username, password: password, persistence: .forSession)
        guard let client = SMB2Manager(url: url, credential: credential) else {
            throw SMBClientError.invalidAddress
        }
        client.timeout = 18
        return client
    }

    func listShares(host: String, port: Int = 445, username: String, password: String) async throws -> [String] {
        let client = try makeClient(host: host, port: port, username: username, password: password)
        do {
            let shares = try await client.listShares()
            return shares
                .map(\.name)
                .filter { name in
                    let upper = name.uppercased()
                    return !upper.hasSuffix("$") && upper != "IPC" && !name.isEmpty
                }
                .sorted { lhs, rhs in
                    if lhs.lowercased() == "disk0" { return true }
                    if rhs.lowercased() == "disk0" { return false }
                    return lhs.localizedStandardCompare(rhs) == .orderedAscending
                }
        } catch {
            throw SMBClientError.connectionFailed(error.localizedDescription)
        }
    }

    func listDirectory(
        host: String,
        port: Int = 445,
        shareName: String,
        username: String,
        password: String,
        path: String
    ) async throws -> [SMBDirectoryNode] {
        let client = try makeClient(host: host, port: port, username: username, password: password)
        do {
            try await client.connectShare(name: shareName)
            let entries = try await client.contentsOfDirectory(atPath: path)
            return entries.compactMap { entry in
                guard let name = entry[.nameKey] as? String,
                      !name.isEmpty,
                      name != ".",
                      name != "..",
                      !name.hasPrefix("."),
                      !name.hasPrefix("._") else { return nil }
                let type = entry[.fileResourceTypeKey] as? URLFileResourceType
                let isDir = (type == .directory)
                let size = (entry[.fileSizeKey] as? NSNumber)?.int64Value ?? 0
                let rawPath = Self.joinPath(path, name)
                return SMBDirectoryNode(name: name, rawSharePath: rawPath, isDirectory: isDir, size: size)
            }
            .sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        } catch {
            throw SMBClientError.connectionFailed(error.localizedDescription)
        }
    }

    /// 递归只读扫描指定片源根目录（如 `Video`），返回全部视频文件及其关联外挂字幕。
    func scanVideoTree(
        config: NASShareConfig,
        password: String,
        onProgress: @Sendable (Int, String) -> Void
    ) async throws -> [LocalFileEntry] {
        let client = try makeClient(host: config.host, port: config.port, username: config.username, password: password)
        do {
            try await client.connectShare(name: config.shareName)
        } catch {
            throw SMBClientError.connectionFailed(error.localizedDescription)
        }

        let rootNormalized = Self.cleanSharePath(config.rootPath)
        var collected: [LocalFileEntry] = []
        var queue: [String] = [rootNormalized]

        while !queue.isEmpty {
            try Task.checkCancellation()
            let currentDir = queue.removeFirst()
            let entries: [[URLResourceKey: Any]]
            do {
                entries = try await client.contentsOfDirectory(atPath: currentDir)
            } catch {
                logger.warning("Skipping unreadable directory \(currentDir, privacy: .public): \(error.localizedDescription, privacy: .public)")
                continue
            }

            var videosInDir: [(name: String, rawSharePath: String, relNormalized: String, size: Int64, mtime: Date)] = []
            var subtitlesInDir: [LocalSubtitleFile] = []

            for entry in entries {
                guard let name = entry[.nameKey] as? String,
                      !name.isEmpty,
                      name != ".",
                      name != "..",
                      !name.hasPrefix("."),
                      !name.hasPrefix("._") else { continue }

                let type = entry[.fileResourceTypeKey] as? URLFileResourceType
                let rawSharePath = Self.joinPath(currentDir, name)
                let nfcName = name.precomposedStringWithCanonicalMapping

                if type == .directory {
                    let lowerDir = nfcName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                    if Self.ignoredDirectoryNames.contains(lowerDir) {
                        continue
                    }
                    queue.append(rawSharePath)
                    continue
                }

                let ext = (nfcName as NSString).pathExtension.lowercased()
                let size = (entry[.fileSizeKey] as? NSNumber)?.int64Value ?? 0
                let mtime = (entry[.contentModificationDateKey] as? Date) ?? Date()
                let relPath = Self.relativePath(fromSharePath: rawSharePath, root: rootNormalized)
                    .precomposedStringWithCanonicalMapping

                if Self.videoExtensions.contains(ext) {
                    if Self.isIgnoredExtraVideo(fileName: nfcName, size: size) {
                        continue
                    }
                    videosInDir.append((nfcName, rawSharePath, relPath, size, mtime))
                } else if Self.subtitleExtensions.contains(ext) {
                    subtitlesInDir.append(LocalSubtitleFile(
                        rawPath: rawSharePath,
                        normalizedRelativePath: relPath,
                        fileName: nfcName,
                        format: ext,
                        languageLabel: Self.inferSubtitleLanguage(fileName: nfcName),
                        size: size
                    ))
                }
            }

            for video in videosInDir {
                let matchedSubs = Self.matchSidecarSubtitles(
                    videoFileName: video.name,
                    subtitlesInSameDir: subtitlesInDir,
                    totalVideosInDir: videosInDir.count
                )
                collected.append(LocalFileEntry(
                    rawSharePath: video.rawSharePath,
                    normalizedRelativePath: video.relNormalized,
                    fileName: video.name,
                    size: video.size,
                    modifiedAt: video.mtime,
                    sidecarSubtitles: matchedSubs
                ))
            }
            if !videosInDir.isEmpty {
                let displayDir = Self.relativePath(fromSharePath: currentDir, root: rootNormalized)
                onProgress(collected.count, displayDir.isEmpty ? config.rootPath : displayDir)
            }
        }

        return collected.sorted {
            $0.normalizedRelativePath.localizedStandardCompare($1.normalizedRelativePath) == .orderedAscending
        }
    }

    /// 优先从热连接池借出已连通的 SMB2Manager（0ms 复用，无重复 TCP/NTLM/echo 往返）；池空时新建连接。
    func checkoutConnectedClient(config: NASShareConfig, password: String) async throws -> (client: SMB2Manager, fromPool: Bool) {
        if let reused = checkoutPooledClientImmediately(config: config) {
            return (reused, true)
        }
        let fresh = try await openConnectedClient(config: config, password: password)
        return (fresh, false)
    }

    /// 同步借出热连接（用于 libmpv 后台读线程，不依赖 Swift 并发协作线程池）。
    func checkoutPooledClientImmediately(config: NASShareConfig) -> SMB2Manager? {
        let key = Self.poolKey(for: config)
        let now = Date()
        var staleToClose: [SMB2Manager] = []
        var reused: SMB2Manager?

        poolLock.lock()
        if var bucket = idlePool[key], !bucket.isEmpty {
            while let candidate = bucket.popLast() {
                if now.timeIntervalSince(candidate.returnedAt) <= idleTTL {
                    reused = candidate.manager
                    break
                } else {
                    staleToClose.append(candidate.manager)
                }
            }
            if bucket.isEmpty {
                idlePool.removeValue(forKey: key)
            } else {
                idlePool[key] = bucket
            }
        }
        poolLock.unlock()

        for old in staleToClose {
            old.disconnectShare(gracefully: false, completionHandler: nil)
        }
        return reused
    }

    /// 归还连接至热连接池；若连接出错或超出上限则立即关闭释放。
    func returnClient(_ client: SMB2Manager, config: NASShareConfig, healthy: Bool) {
        guard healthy else {
            client.disconnectShare(gracefully: false, completionHandler: nil)
            return
        }
        let key = Self.poolKey(for: config)
        var overflow: SMB2Manager?
        poolLock.lock()
        var bucket = idlePool[key] ?? []
        if bucket.count >= maxIdlePerKey {
            overflow = bucket.removeFirst().manager
        }
        bucket.append(PooledClient(manager: client, returnedAt: Date()))
        idlePool[key] = bucket
        poolLock.unlock()
        overflow?.disconnectShare(gracefully: false, completionHandler: nil)
    }

    /// 预热一条后台热连接（例如在起播前提前建立第二条寻址通道，消除首次跳转读片尾索引的建连延迟）。
    func prewarmConnection(config: NASShareConfig, password: String) {
        let key = Self.poolKey(for: config)
        poolLock.lock()
        let count = idlePool[key]?.count ?? 0
        poolLock.unlock()
        guard count < 2 else { return }

        guard let client = try? makeClient(host: config.host, port: config.port, username: config.username, password: password) else {
            return
        }
        client.connectShare(name: config.shareName) { [weak self] error in
            guard let self else {
                client.disconnectShare(gracefully: false, completionHandler: nil)
                return
            }
            self.returnClient(client, config: config, healthy: error == nil)
        }
    }

    /// 供流代理按任意偏移量随机读取文件数据。
    func openConnectedClient(config: NASShareConfig, password: String) async throws -> SMB2Manager {
        let client = try makeClient(host: config.host, port: config.port, username: config.username, password: password)
        try await client.connectShare(name: config.shareName)
        return client
    }

    func fileSize(client: SMB2Manager, rawSharePath: String) async throws -> Int64 {
        let attrs = try await client.attributesOfItem(atPath: rawSharePath)
        return (attrs[.fileSizeKey] as? NSNumber)?.int64Value ?? 0
    }

    /// 单句柄连续流式读取（仅执行一次 SMB2_CREATE + lseek，以服务端最大 max_read_size 连续读取；onChunk 返回 false 立即中止并关闭句柄）。
    func streamFile(
        client: SMB2Manager,
        rawSharePath: String,
        offset: Int64,
        onChunk: @Sendable @escaping (_ offset: Int64, _ totalSize: Int64, _ data: Data) -> Bool,
        completion: @Sendable @escaping (_ error: Error?) -> Void
    ) {
        client.contents(
            atPath: rawSharePath,
            offset: offset,
            fetchedData: onChunk,
            completionHandler: completion
        )
    }

    /// 按字节范围读取文件片段（兼容小片段随机读）。
    func readRange(client: SMB2Manager, rawSharePath: String, range: Range<Int64>) async throws -> Data {
        try await client.contents(atPath: rawSharePath, range: range)
    }

    /// 下载外挂字幕等小文件到本机临时缓存，供 libmpv 加载（复用热连接池，失败时自动换新连接重试一次）。
    func downloadSmallFile(config: NASShareConfig, password: String, rawSharePath: String, to localURL: URL) async throws {
        let (client, fromPool) = try await checkoutConnectedClient(config: config, password: password)
        let fullRange: Range<Int64>? = nil
        let data: Data
        do {
            data = try await client.contents(atPath: rawSharePath, range: fullRange)
            returnClient(client, config: config, healthy: true)
        } catch {
            returnClient(client, config: config, healthy: false)
            guard fromPool else { throw error }
            let fresh = try await openConnectedClient(config: config, password: password)
            do {
                data = try await fresh.contents(atPath: rawSharePath, range: fullRange)
                returnClient(fresh, config: config, healthy: true)
            } catch {
                returnClient(fresh, config: config, healthy: false)
                throw error
            }
        }
        try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: localURL, options: .atomic)
    }

    /// 经用户二次确认后永久删除时光机上的单个视频文件及同前缀外挂字幕。
    func deleteMediaFile(config: NASShareConfig, password: String, entry: LocalFileEntry) async throws {
        let (_, failedError) = try await deleteMediaFiles(config: config, password: password, entries: [entry])
        if let failedError {
            throw failedError
        }
    }

    /// 复用单条 SMB 连接批量删除多个视频文件及其同名外挂字幕（绝不递归删目录），返回已成功删除的 `fileKey` 集合。
    func deleteMediaFiles(
        config: NASShareConfig,
        password: String,
        entries: [LocalFileEntry]
    ) async throws -> (deletedKeys: Set<String>, failedError: Error?) {
        guard !entries.isEmpty else { return ([], nil) }
        let client = try await openConnectedClient(config: config, password: password)
        var deletedKeys: Set<String> = []
        var firstError: Error?

        for entry in entries {
            do {
                try await client.removeItem(atPath: entry.rawSharePath)
                deletedKeys.insert(entry.fileKey)
            } catch {
                if firstError == nil {
                    firstError = SMBClientError.deleteFailed("\(entry.fileName)：\(error.localizedDescription)")
                }
                continue
            }
            // 同步清理同主名前缀的外挂字幕（忽略个别清理失败，不删除其他视频或父目录）
            let videoStem = Self.stem(of: entry.fileName).lowercased()
            for sub in entry.sidecarSubtitles {
                let subLower = sub.fileName.lowercased()
                if subLower.hasPrefix(videoStem) {
                    try? await client.removeItem(atPath: sub.rawPath)
                }
            }
        }
        return (deletedKeys, firstError)
    }

    // MARK: - Helpers (Static & Testable)

    static func cleanSharePath(_ path: String) -> String {
        path.trimmingCharacters(in: CharacterSet(charactersIn: "/\\ "))
    }

    static func joinPath(_ base: String, _ child: String) -> String {
        let cleaned = cleanSharePath(base)
        return cleaned.isEmpty ? child : "\(cleaned)/\(child)"
    }

    static func relativePath(fromSharePath sharePath: String, root: String) -> String {
        let cleanedShare = cleanSharePath(sharePath)
        let cleanedRoot = cleanSharePath(root)
        if cleanedRoot.isEmpty { return cleanedShare }
        if cleanedShare.lowercased().hasPrefix(cleanedRoot.lowercased() + "/") {
            return String(cleanedShare.dropFirst(cleanedRoot.count + 1))
        }
        if cleanedShare.lowercased() == cleanedRoot.lowercased() {
            return ""
        }
        return cleanedShare
    }

    static func stem(of fileName: String) -> String {
        (fileName as NSString).deletingPathExtension
    }

    /// 过滤常见蓝光菜单/无字幕OPED/预告片/样片等非正片附件。
    static func isIgnoredExtraVideo(fileName: String, size: Int64) -> Bool {
        let stemLower = stem(of: fileName).lowercased()
        // 匹配完整词边界的 NCOP / NCED / Menu / PV / CM / Sample / Trailer
        let extraPattern = #"(?:^|[\s._\-\[\(])(?:ncop\d*|nced\d*|creditless[\s._-]*(?:op|ed)\d*|menu\d*|bd[\s._-]*menu|pv\d*|cm\d*|sample|trailer\d*|teaser\d*)(?:$|[\s._\-\]\)])"#
        if stemLower.range(of: extraPattern, options: .regularExpression) != nil {
            // 小于 400 MB 才按花絮过滤，避免误杀片名里偶然含关键词的正片
            return size < 400 * 1024 * 1024
        }
        return false
    }

    /// 同目录外挂字幕关联：
    /// 1) 精确同主名（含 `.mkv.ass`、`.chs.ass`、`.chs.eng.srt` 等）
    /// 2) 当目录下仅有 1 个正片视频时，兜底关联该目录下全部外挂字幕（覆盖 Werewolf.By.Night 1080p 字幕配 2160p MKV）
    static func matchSidecarSubtitles(
        videoFileName: String,
        subtitlesInSameDir: [LocalSubtitleFile],
        totalVideosInDir: Int
    ) -> [LocalSubtitleFile] {
        guard !subtitlesInSameDir.isEmpty else { return [] }
        let videoNFC = videoFileName.precomposedStringWithCanonicalMapping
        let videoStemLower = stem(of: videoNFC).lowercased()
        let videoFullLower = videoNFC.lowercased()

        let exact = subtitlesInSameDir.filter { sub in
            let subLower = sub.fileName.precomposedStringWithCanonicalMapping.lowercased()
            let subStemLower = stem(of: subLower)
            if subStemLower == videoStemLower { return true }
            if subStemLower == videoFullLower { return true } // e.g. Movie.mkv.ass
            if subStemLower.hasPrefix(videoStemLower + ".") || subStemLower.hasPrefix(videoStemLower + "_") || subStemLower.hasPrefix(videoStemLower + "-") {
                return true
            }
            return false
        }
        if !exact.isEmpty {
            return exact.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
        }
        if totalVideosInDir == 1 {
            return subtitlesInSameDir.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
        }
        return []
    }

    static func inferSubtitleLanguage(fileName: String) -> String {
        let lower = fileName.lowercased()
        if lower.contains("chs-eng") || lower.contains("chs.eng") || lower.contains("chseng") || lower.contains("sc-en") || lower.contains("中英") || lower.contains("双语") || lower.contains("双字") {
            return "中英双字"
        }
        if lower.contains(".chs") || lower.contains(".sc") || lower.contains(".zh-cn") || lower.contains("简体") || lower.contains("简中") {
            return "简体中文"
        }
        if lower.contains(".cht") || lower.contains(".tc") || lower.contains(".zh-tw") || lower.contains("繁体") || lower.contains("繁中") {
            return "繁体中文"
        }
        if lower.contains(".jpn") || lower.contains(".ja") || lower.contains("日语") {
            return "日语"
        }
        if lower.contains(".eng") || lower.contains(".en.") {
            return "英文"
        }
        let ext = (lower as NSString).pathExtension.uppercased()
        return ext.isEmpty ? "外挂字幕" : "外挂 \(ext)"
    }
}
