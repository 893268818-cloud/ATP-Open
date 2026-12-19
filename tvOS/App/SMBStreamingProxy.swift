import AMSMB2
import Foundation
import Libmpv
import Network
import OSLog

// MARK: - Pluggable Continuous Byte Stream Source (Real AMSMB2 + Deterministic Test Source)

protocol SMBByteStreamSource: AnyObject, Sendable {
    var displayName: String { get }
    var knownFileSize: Int64 { get }

    /// 从 `offset` 处单句柄连续流式推送数据块；`onChunk` 返回 `false` 时立即中止并释放底层句柄。
    func startStreaming(
        from offset: Int64,
        onChunk: @Sendable @escaping (_ chunkOffset: Int64, _ totalSize: Int64, _ data: Data) -> Bool,
        completion: @Sendable @escaping (_ error: Error?) -> Void
    )
}

/// 基于 AMSMB2 热连接池与单句柄连续读 (`contents(atPath:offset:fetchedData:)`) 的零重开流源：
/// - 优先从热连接池 0ms 借用已建连会话，免除 TCP/NTLM/TreeConnect/echo 往返
/// - 整个顺序播放期间只打开 1 次 `SMB2FileHandle` 并以服务端最大 `max_read_size`（1–8 MiB/PDU）全速拉流
/// - 池内连接若被 NAS 空闲断开，在未投递字节前自动换新连接静默重试一次
final class AMSMB2ByteStreamSource: SMBByteStreamSource, @unchecked Sendable {
    let config: NASShareConfig
    let password: String
    let rawSharePath: String
    let displayName: String
    let knownFileSize: Int64

    private let connectQueue = DispatchQueue(label: "app.atp.smb.stream.connect", qos: .userInitiated, attributes: .concurrent)

    init(config: NASShareConfig, password: String, entry: LocalFileEntry) {
        self.config = config
        self.password = password
        self.rawSharePath = entry.rawSharePath
        self.displayName = entry.fileName
        self.knownFileSize = entry.size
    }

    func startStreaming(
        from offset: Int64,
        onChunk: @Sendable @escaping (_ chunkOffset: Int64, _ totalSize: Int64, _ data: Data) -> Bool,
        completion: @Sendable @escaping (_ error: Error?) -> Void
    ) {
        if let pooled = SMBClient.shared.checkoutPooledClientImmediately(config: config) {
            runStream(client: pooled, fromPool: true, offset: offset, onChunk: onChunk, completion: completion)
            return
        }
        connectFreshAndStream(offset: offset, onChunk: onChunk, completion: completion)
    }

    private func connectFreshAndStream(
        offset: Int64,
        onChunk: @Sendable @escaping (_ chunkOffset: Int64, _ totalSize: Int64, _ data: Data) -> Bool,
        completion: @Sendable @escaping (_ error: Error?) -> Void
    ) {
        connectQueue.async {
            do {
                let client = try SMBClient.shared.makeClient(
                    host: self.config.host,
                    port: self.config.port,
                    username: self.config.username,
                    password: self.password
                )
                client.connectShare(name: self.config.shareName) { error in
                    if let error {
                        client.disconnectShare(gracefully: false, completionHandler: nil)
                        completion(error)
                        return
                    }
                    self.runStream(client: client, fromPool: false, offset: offset, onChunk: onChunk, completion: completion)
                }
            } catch {
                completion(error)
            }
        }
    }

    private final class StreamAttemptState: @unchecked Sendable {
        private let lock = NSLock()
        private var deliveredAnyByte = false
        private var abortedByConsumer = false

        func markDelivered() {
            lock.withLock { deliveredAnyByte = true }
        }

        func markAborted() {
            lock.withLock { abortedByConsumer = true }
        }

        func snapshot() -> (delivered: Bool, aborted: Bool) {
            lock.withLock { (deliveredAnyByte, abortedByConsumer) }
        }
    }

    private func runStream(
        client: SMB2Manager,
        fromPool: Bool,
        offset: Int64,
        onChunk: @Sendable @escaping (_ chunkOffset: Int64, _ totalSize: Int64, _ data: Data) -> Bool,
        completion: @Sendable @escaping (_ error: Error?) -> Void
    ) {
        let state = StreamAttemptState()

        SMBClient.shared.streamFile(
            client: client,
            rawSharePath: rawSharePath,
            offset: offset,
            onChunk: { chunkOffset, totalSize, data in
                state.markDelivered()
                let keepGoing = onChunk(chunkOffset, totalSize, data)
                if !keepGoing {
                    state.markAborted()
                }
                return keepGoing
            },
            completion: { error in
                let (didDeliver, didAbort) = state.snapshot()
                let healthy = (error == nil)
                SMBClient.shared.returnClient(client, config: self.config, healthy: healthy)

                if error != nil, fromPool, !didDeliver, !didAbort {
                    // 池中复用的旧会话被 NAS 空闲回收：立即建立新连接重连一次
                    self.connectFreshAndStream(offset: offset, onChunk: onChunk, completion: completion)
                    return
                }
                completion(didAbort ? nil : error)
            }
        )
    }
}

// MARK: - Direct libmpv Custom Stream Session (Header Pin Cache + 20 MiB Sliding Read-Ahead)

/// 供 `mpv_stream_cb_add_ro` (`atpsmb://`) 直接调用的零拷贝 SMB 预读会话：
/// - 保留前 4 MiB 文件头常驻缓存：MKV 跳到 18 GB 尾部读完 Cues 索引再跳回 Cluster 0 时 0.001ms 命中内存
/// - 20 MiB 有界滑动预读窗口 + 背压控制：80 GB 4K 蓝光原盘播放内存恒定平稳，绝不 OOM
/// - 跨大偏移跳转时旧流即时失效、新流并行借用第二条热连接立即开读，无等待延迟
final class SMBReadAheadSession: @unchecked Sendable {
    static let headerCacheLimit = 4 * 1024 * 1024
    static let maxBufferBytes = 20 * 1024 * 1024
    static let smallForwardSkipLimit: Int64 = 2 * 1024 * 1024

    private let source: SMBByteStreamSource
    private let logger = Logger(subsystem: "app.atp.player.tv", category: "SMBStream")
    private let cond = NSCondition()

    private var totalSize: Int64
    private var headerCache = Data()
    private var cursor: Int64 = 0
    /// `bufferStart` 始终对应 `chunks[headChunkIndex][headChunkByteOffset]` 的精确文件偏移。
    /// 使用不可变分块 FIFO 队列替代单个 `Data.removeFirst(...)`，避免 Swift `Data` 切片推进 `startIndex`
    /// 而不释放前端底层存储导致长片播放内存按视频体积线性暴涨并触发 tvOS Jetsam 闪退。
    private var bufferStart: Int64 = 0
    private var chunks: [Data] = []
    private var headChunkIndex: Int = 0
    private var headChunkByteOffset: Int = 0
    private var bufferedByteCount: Int = 0
    private var streamWritePos: Int64 = 0

    private var streamGeneration: UInt64 = 0
    private var activeProducerGen: UInt64 = 0
    private var streamEOFGen: UInt64 = 0
    private var streamError: Error?

    private var isCancelled = false
    private var isClosed = false

    private let openedAt = Date()
    private var loggedFirstByte = false
    private var totalProducerLaunches = 0
    private var totalHeaderCacheHits = 0

    var producerLaunchCountForTest: Int {
        cond.lock()
        defer { cond.unlock() }
        return totalProducerLaunches
    }

    var headerCacheHitCountForTest: Int {
        cond.lock()
        defer { cond.unlock() }
        return totalHeaderCacheHits
    }

    init(source: SMBByteStreamSource) {
        self.source = source
        self.totalSize = source.knownFileSize
        self.headerCache.reserveCapacity(min(Int(max(0, min(source.knownFileSize, Int64(Self.headerCacheLimit)))), Self.headerCacheLimit))
        // 打开即刻在后台预拉前段数据，减少首帧等待
        cond.lock()
        streamGeneration = 1
        launchProducerLocked(startOffset: 0, gen: 1)
        cond.unlock()
    }

    func size() -> Int64 {
        cond.lock()
        defer { cond.unlock() }
        return totalSize > 0 ? totalSize : Int64(MPV_ERROR_UNSUPPORTED.rawValue)
    }

    func seek(to offset: Int64) -> Int64 {
        cond.lock()
        defer { cond.unlock() }

        guard !isClosed, !isCancelled, offset >= 0 else {
            return Int64(MPV_ERROR_GENERIC.rawValue)
        }
        if totalSize > 0 && offset > totalSize {
            return Int64(MPV_ERROR_GENERIC.rawValue)
        }
        if offset == cursor {
            return offset
        }

        cursor = offset

        // 1) 目标落于前 4 MiB 文件头常驻缓存内：0ms 命中，无需重开 SMB 句柄
        if offset < Int64(headerCache.count) {
            let headerEnd = Int64(headerCache.count)
            let availEnd = bufferStart + Int64(bufferedByteCount)
            let alreadyPreloadingAfterHeader = (activeProducerGen == streamGeneration && bufferStart == headerEnd)
            let alreadyStreamingFromZero = (activeProducerGen == streamGeneration && bufferStart <= offset && offset <= availEnd)
            if !alreadyPreloadingAfterHeader && !alreadyStreamingFromZero {
                streamGeneration &+= 1
                clearBufferLocked(newStart: headerEnd)
                streamError = nil
                streamEOFGen = 0
                if totalSize <= 0 || headerEnd < totalSize {
                    streamWritePos = headerEnd
                    launchProducerLocked(startOffset: headerEnd, gen: streamGeneration)
                } else {
                    activeProducerGen = 0
                    bufferStart = offset
                    streamWritePos = offset
                }
                cond.broadcast()
            }
            return offset
        }

        // 2) 目标落于当前滑动预读缓冲区内：直接释放前置已跳过的分块并移动读指针，0 网络开销
        let availStart = bufferStart
        let availEnd = bufferStart + Int64(bufferedByteCount)
        if offset >= availStart && offset < availEnd {
            dropFrontBytesLocked(Int(offset - availStart))
            cond.broadcast()
            return offset
        }

        // 3) 目标位于当前活跃流前方 <= 2 MiB：复用同一条活跃 SMB 流直接快进跳过，不重开句柄
        if activeProducerGen == streamGeneration,
           offset >= availEnd,
           (offset - streamWritePos) <= Self.smallForwardSkipLimit {
            clearBufferLocked(newStart: streamWritePos)
            cond.broadcast()
            return offset
        }

        // 4) 大跨度跳转（如读片尾 Cues 索引或遥控器拖动进度）：旧流立即标记失效，新流借第二条热连接瞬间开读
        streamGeneration &+= 1
        clearBufferLocked(newStart: offset)
        streamWritePos = offset
        streamError = nil
        streamEOFGen = 0
        if totalSize <= 0 || offset < totalSize {
            launchProducerLocked(startOffset: offset, gen: streamGeneration)
        } else {
            activeProducerGen = 0
        }
        cond.broadcast()
        return offset
    }

    func read(into dst: UnsafeMutablePointer<CChar>, maxBytes: Int) -> Int64 {
        guard maxBytes > 0 else { return 0 }
        cond.lock()
        defer { cond.unlock() }

        while true {
            if isCancelled || isClosed {
                return -1
            }
            if totalSize > 0 && cursor >= totalSize {
                return 0
            }

            // 快路径 1：命中 4 MiB 文件头常驻缓存
            if cursor < Int64(headerCache.count) {
                let startIdx = Int(cursor)
                let count = min(maxBytes, headerCache.count - startIdx)
                headerCache.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        memcpy(dst, base.advanced(by: startIdx), count)
                    }
                }
                cursor += Int64(count)
                totalHeaderCacheHits += 1

                // 若后台尚未续拉 headerCache 之后的数据，提前拉起，跨过 4 MiB 边界 0 停顿
                let headerEnd = Int64(headerCache.count)
                if activeProducerGen != streamGeneration,
                   streamEOFGen != streamGeneration,
                   streamError == nil,
                   (totalSize <= 0 || headerEnd < totalSize) {
                    clearBufferLocked(newStart: headerEnd)
                    streamWritePos = headerEnd
                    launchProducerLocked(startOffset: headerEnd, gen: streamGeneration)
                }
                return Int64(count)
            }

            // 快路径 2：命中滑动预读分块队列（逐块消费并即时归还内存）
            let availStart = bufferStart
            let availEnd = bufferStart + Int64(bufferedByteCount)
            if cursor >= availStart && cursor < availEnd {
                if cursor > availStart {
                    dropFrontBytesLocked(Int(cursor - availStart))
                }
                let copied = copyAndConsumeFromFrontLocked(into: dst, maxBytes: maxBytes)
                cursor += Int64(copied)
                cond.broadcast()
                return Int64(copied)
            }

            // 小跨度前跳正在等待已开流抵达 cursor
            if activeProducerGen == streamGeneration && cursor >= availEnd {
                if bufferedByteCount > 0 {
                    clearBufferLocked(newStart: streamWritePos)
                    cond.broadcast()
                }
                cond.wait()
                continue
            }

            // 无活跃流：检查是否已到 EOF 或出错，否则立即拉起
            if activeProducerGen != streamGeneration {
                if streamEOFGen == streamGeneration {
                    return 0
                }
                if streamError != nil {
                    return -1
                }
                clearBufferLocked(newStart: cursor)
                streamWritePos = cursor
                launchProducerLocked(startOffset: cursor, gen: streamGeneration)
            }

            cond.wait()
        }
    }

    func cancel() {
        cond.lock()
        isCancelled = true
        streamGeneration &+= 1
        cond.broadcast()
        cond.unlock()
    }

    func close() {
        cond.lock()
        isClosed = true
        isCancelled = true
        streamGeneration &+= 1
        clearBufferLocked(newStart: 0)
        headerCache.removeAll(keepingCapacity: false)
        cond.broadcast()
        cond.unlock()
    }

    private func clearBufferLocked(newStart: Int64) {
        chunks.removeAll(keepingCapacity: false)
        headChunkIndex = 0
        headChunkByteOffset = 0
        bufferedByteCount = 0
        bufferStart = newStart
    }

    private func appendChunkLocked(_ chunk: Data, at chunkOffset: Int64) {
        guard !chunk.isEmpty else { return }
        if bufferedByteCount == 0 {
            chunks.removeAll(keepingCapacity: false)
            headChunkIndex = 0
            headChunkByteOffset = 0
            bufferStart = chunkOffset
        }
        // 防御性解切片：避免外部传入大 Data 的非零起始切片间接锚住旧内存
        let owned = chunk.startIndex == 0 ? chunk : Data(chunk)
        chunks.append(owned)
        bufferedByteCount += owned.count
    }

    private func dropFrontBytesLocked(_ countToDrop: Int) {
        var remaining = min(max(0, countToDrop), bufferedByteCount)
        guard remaining > 0 else { return }
        bufferStart += Int64(remaining)
        bufferedByteCount -= remaining

        while remaining > 0 && headChunkIndex < chunks.count {
            let availInHead = chunks[headChunkIndex].count - headChunkByteOffset
            if remaining < availInHead {
                headChunkByteOffset += remaining
                remaining = 0
            } else {
                remaining -= availInHead
                // 置空当前槽位，立即释放该 1–4 MiB 数据块回操作系统
                chunks[headChunkIndex] = Data()
                headChunkIndex += 1
                headChunkByteOffset = 0
            }
        }
        compactChunkArrayIfNeededLocked()
    }

    private func copyAndConsumeFromFrontLocked(into dst: UnsafeMutablePointer<CChar>, maxBytes: Int) -> Int {
        let toCopy = min(maxBytes, bufferedByteCount)
        var copied = 0
        while copied < toCopy && headChunkIndex < chunks.count {
            let chunk = chunks[headChunkIndex]
            let availInHead = chunk.count - headChunkByteOffset
            let take = min(toCopy - copied, availInHead)
            if take > 0 {
                chunk.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        memcpy(dst.advanced(by: copied), base.advanced(by: headChunkByteOffset), take)
                    }
                }
                copied += take
                bufferStart += Int64(take)
                bufferedByteCount -= take
                headChunkByteOffset += take
            }
            if headChunkByteOffset >= chunk.count {
                chunks[headChunkIndex] = Data()
                headChunkIndex += 1
                headChunkByteOffset = 0
            }
        }
        compactChunkArrayIfNeededLocked()
        return copied
    }

    private func compactChunkArrayIfNeededLocked() {
        if bufferedByteCount == 0 {
            chunks.removeAll(keepingCapacity: false)
            headChunkIndex = 0
            headChunkByteOffset = 0
        } else if headChunkIndex >= 32 {
            // 这里移除的是仅占 16 字节/元素的空 Data 槽位数组，绝不产生字节存储漂移
            chunks.removeFirst(headChunkIndex)
            headChunkIndex = 0
        }
    }

    private func launchProducerLocked(startOffset: Int64, gen: UInt64) {
        activeProducerGen = gen
        streamError = nil
        streamEOFGen = 0
        totalProducerLaunches += 1

        source.startStreaming(
            from: startOffset,
            onChunk: { [weak self] chunkOffset, reportedTotal, data in
                guard let self else { return false }
                return self.handleIncomingChunk(gen: gen, chunkOffset: chunkOffset, reportedTotal: reportedTotal, data: data)
            },
            completion: { [weak self] error in
                guard let self else { return }
                self.handleStreamFinished(gen: gen, error: error)
            }
        )
    }

    private func handleIncomingChunk(gen: UInt64, chunkOffset: Int64, reportedTotal: Int64, data: Data) -> Bool {
        cond.lock()
        defer { cond.unlock() }

        if reportedTotal > 0 && totalSize <= 0 {
            totalSize = reportedTotal
        }
        if isCancelled || isClosed || gen != streamGeneration {
            return false
        }
        if !loggedFirstByte {
            loggedFirstByte = true
            let ms = Int(Date().timeIntervalSince(openedAt) * 1000)
            logger.notice("SMB first chunk (\(data.count)B) for \(self.source.displayName, privacy: .public) in \(ms)ms")
        }

        // 顺带填充前 4 MiB 文件头常驻缓存
        let currentHeaderEnd = Int64(headerCache.count)
        if headerCache.count < Self.headerCacheLimit,
           chunkOffset <= currentHeaderEnd,
           chunkOffset + Int64(data.count) > currentHeaderEnd {
            let skip = Int(currentHeaderEnd - chunkOffset)
            let take = min(data.count - skip, Self.headerCacheLimit - headerCache.count)
            if take > 0 {
                headerCache.append(data.subdata(in: skip..<(skip + take)))
            }
        }

        // 背压：缓冲达 20 MiB 时暂停继续从 NAS 读取，防止 80 GB 原盘内存上涨
        while bufferedByteCount >= Self.maxBufferBytes && !isCancelled && !isClosed && gen == streamGeneration {
            cond.wait()
        }
        if isCancelled || isClosed || gen != streamGeneration {
            return false
        }

        let chunkEnd = chunkOffset + Int64(data.count)
        streamWritePos = max(streamWritePos, chunkEnd)

        if cursor >= chunkEnd && bufferedByteCount == 0 {
            // 小跨度前跳过程中丢弃未到 cursor 的数据
            bufferStart = chunkEnd
        } else if cursor > chunkOffset && bufferedByteCount == 0 {
            let skip = Int(cursor - chunkOffset)
            appendChunkLocked(data.subdata(in: skip..<data.count), at: cursor)
        } else {
            appendChunkLocked(data, at: chunkOffset)
        }

        cond.broadcast()
        return true
    }

    private func handleStreamFinished(gen: UInt64, error: Error?) {
        cond.lock()
        defer { cond.unlock() }

        guard gen == streamGeneration else { return }
        activeProducerGen = 0
        if let error, !isCancelled, !isClosed {
            logger.warning("SMB stream error for \(self.source.displayName, privacy: .public): \(error.localizedDescription, privacy: .public)")
            streamError = error
        } else {
            streamEOFGen = gen
        }
        cond.broadcast()
    }
}

// MARK: - Global Registry Bridging `atpsmb://` Protocol to `mpv_stream_cb_add_ro`

final class SMBMPVStreamRegistry: @unchecked Sendable {
    static let shared = SMBMPVStreamRegistry()
    static let scheme = "atpsmb"

    private let lock = NSLock()
    private var factories: [String: () -> SMBByteStreamSource] = [:]

    func register(config: NASShareConfig, password: String, entry: LocalFileEntry) -> (token: String, url: URL) {
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        // 提前预热两条热连接（主顺序通道 + 索引/拖动寻址通道），首帧与片尾 Cues 0ms 建连
        SMBClient.shared.prewarmConnection(config: config, password: password)
        SMBClient.shared.prewarmConnection(config: config, password: password)

        lock.lock()
        factories[token] = {
            AMSMB2ByteStreamSource(config: config, password: password, entry: entry)
        }
        lock.unlock()

        let safeExt = Self.sanitizedExtension(from: entry.fileName)
        let url = URL(string: "\(Self.scheme)://\(token)/media.\(safeExt)")
            ?? URL(string: "\(Self.scheme)://\(token)/media.mkv")!
        return (token, url)
    }

    func registerCustomSource(_ source: SMBByteStreamSource, fileExtension: String = "mkv") -> (token: String, url: URL) {
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        lock.lock()
        factories[token] = { source }
        lock.unlock()
        let safeExt = Self.sanitizedExtension(from: "media.\(fileExtension)")
        let url = URL(string: "\(Self.scheme)://\(token)/media.\(safeExt)")
            ?? URL(string: "\(Self.scheme)://\(token)/media.mkv")!
        return (token, url)
    }

    static func sanitizedExtension(from fileName: String) -> String {
        let raw = (fileName as NSString).pathExtension.lowercased()
        let cleaned = String(raw.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII })
        return cleaned.isEmpty ? "mkv" : String(cleaned.prefix(12))
    }

    func unregister(token: String) {
        lock.lock()
        factories.removeValue(forKey: token)
        lock.unlock()
    }

    func makeSession(forURI uri: String) -> SMBReadAheadSession? {
        guard let url = URL(string: uri),
              url.scheme?.lowercased() == Self.scheme,
              let token = url.host,
              !token.isEmpty else {
            return nil
        }
        lock.lock()
        let factory = factories[token]
        lock.unlock()
        guard let source = factory?() else { return nil }
        return SMBReadAheadSession(source: source)
    }

    /// 向指定的 `mpv_handle` 注册 `atpsmb://` 自定义只读流协议（需在 `mpv_initialize` 之后、`loadfile` 之前调用）。
    @discardableResult
    static func install(on mpvHandle: OpaquePointer) -> Int32 {
        mpv_stream_cb_add_ro(mpvHandle, Self.scheme, nil) { _, rawURI, infoPtr in
            guard let rawURI, let infoPtr else {
                return MPV_ERROR_LOADING_FAILED.rawValue
            }
            let uri = String(cString: rawURI)
            guard let session = SMBMPVStreamRegistry.shared.makeSession(forURI: uri) else {
                return MPV_ERROR_LOADING_FAILED.rawValue
            }
            let cookie = Unmanaged.passRetained(session).toOpaque()
            infoPtr.pointee.cookie = cookie
            infoPtr.pointee.read_fn = { rawCookie, buf, nbytes in
                guard let rawCookie, let buf else { return -1 }
                let s = Unmanaged<SMBReadAheadSession>.fromOpaque(rawCookie).takeUnretainedValue()
                let clamped = Int(min(nbytes, UInt64(Int.max)))
                return s.read(into: buf, maxBytes: clamped)
            }
            infoPtr.pointee.seek_fn = { rawCookie, offset in
                guard let rawCookie else { return Int64(MPV_ERROR_GENERIC.rawValue) }
                let s = Unmanaged<SMBReadAheadSession>.fromOpaque(rawCookie).takeUnretainedValue()
                return s.seek(to: offset)
            }
            infoPtr.pointee.size_fn = { rawCookie in
                guard let rawCookie else { return Int64(MPV_ERROR_UNSUPPORTED.rawValue) }
                let s = Unmanaged<SMBReadAheadSession>.fromOpaque(rawCookie).takeUnretainedValue()
                return s.size()
            }
            infoPtr.pointee.cancel_fn = { rawCookie in
                guard let rawCookie else { return }
                let s = Unmanaged<SMBReadAheadSession>.fromOpaque(rawCookie).takeUnretainedValue()
                s.cancel()
            }
            infoPtr.pointee.close_fn = { rawCookie in
                guard let rawCookie else { return }
                let s = Unmanaged<SMBReadAheadSession>.fromOpaque(rawCookie).takeRetainedValue()
                s.close()
            }
            return 0
        }
    }
}

// MARK: - Localhost HTTP/1.1 Range Proxy (Used by LocalStillExtractor & Fallback)

/// 应用内本地回环 HTTP/1.1 Range 流代理（仅监听 127.0.0.1 随机端口 + 会话级随机令牌）：
/// 供 `LocalStillExtractor`（AVFoundation / FFmpeg 抽帧）与外挂字幕缓存使用；
/// 底层同样复用 `SMBClient` 热连接池与单句柄连续流读，并在对端断开时即时中止 NAS 读取。
final class SMBStreamingProxy: @unchecked Sendable {
    static let shared = SMBStreamingProxy()

    private struct StreamTarget: Sendable {
        let config: NASShareConfig
        let password: String
        let entry: LocalFileEntry
        var cachedSize: Int64
    }

    private final class AtomicAbortFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var _aborted = false

        var isAborted: Bool {
            lock.lock()
            defer { lock.unlock() }
            return _aborted
        }

        func abort() {
            lock.lock()
            _aborted = true
            lock.unlock()
        }
    }

    private let logger = Logger(subsystem: "app.atp.player.tv", category: "SMBProxy")
    private let queue = DispatchQueue(label: "app.atp.smb.proxy", qos: .userInitiated)
    private let lock = NSLock()
    private var listener: NWListener?
    private var boundPort: UInt16 = 0
    private var targets: [String: StreamTarget] = [:]

    /// 注册一个待访问 SMB 文件，返回本机回环 HTTP 流地址。
    func registerStream(config: NASShareConfig, password: String, entry: LocalFileEntry) async throws -> (token: String, url: URL) {
        let port = try await ensureListening()
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        lock.withLock {
            targets[token] = StreamTarget(config: config, password: password, entry: entry, cachedSize: entry.size)
        }

        let safeExt = SMBMPVStreamRegistry.sanitizedExtension(from: entry.fileName)
        let url = URL(string: "http://127.0.0.1:\(port)/stream/\(token)/media.\(safeExt)")
            ?? URL(string: "http://127.0.0.1:\(port)/stream/\(token)/media.mkv")!
        return (token, url)
    }

    func unregisterStream(token: String) {
        lock.lock()
        targets.removeValue(forKey: token)
        lock.unlock()
    }

    /// 同步读取本机已缓存完毕的外挂字幕（自动将历史遗留的 UTF-16/GB18030 或带前导空格的 `.ass`/`.srt` 修复为标准 UTF-8）。
    func cachedExternalSubtitles(for subtitles: [LocalSubtitleFile]) -> [(subtitle: LocalSubtitleFile, localURL: URL)] {
        guard !subtitles.isEmpty else { return [] }
        let cacheBase = Self.subtitleCacheBaseDirectory
        var ready: [(LocalSubtitleFile, URL)] = []
        let hasIdx = subtitles.contains { $0.format == "idx" }
        for sub in subtitles {
            if sub.format == "sub" && hasIdx { continue }
            let localURL = Self.subtitleLocalURL(for: sub, allSubtitles: subtitles, cacheBase: cacheBase)
            if FileManager.default.fileExists(atPath: localURL.path) {
                let upgraded = Self.normalizeCachedTextSubtitleIfNeeded(sub: sub, at: localURL)
                ready.append((upgraded, localURL))
            }
        }
        return ready
    }

    /// 把与视频关联的外挂字幕从 SMB 预读至 Caches/LocalSubtitles/ 并转为标准 UTF-8，供 libmpv 直接挂载。
    func stageExternalSubtitles(
        config: NASShareConfig,
        password: String,
        subtitles: [LocalSubtitleFile]
    ) async -> [(subtitle: LocalSubtitleFile, localURL: URL)] {
        guard !subtitles.isEmpty else { return [] }
        let cacheBase = Self.subtitleCacheBaseDirectory
        try? FileManager.default.createDirectory(at: cacheBase, withIntermediateDirectories: true)

        var staged: [(LocalSubtitleFile, URL)] = []
        let hasIdx = subtitles.contains { $0.format == "idx" }

        // 对于 .idx/.sub VobSub 组合，先把 .sub 落盘到同目录，再仅把 .idx 作为挂载入口返回
        for sub in subtitles where sub.format == "sub" {
            let folder = cacheBase.appendingPathComponent(StableFileHash.shortKey(for: sub.normalizedRelativePath).prefix(8) + "_vob", isDirectory: true)
            let localURL = folder.appendingPathComponent(sub.fileName)
            if !FileManager.default.fileExists(atPath: localURL.path) {
                _ = try? await SMBClient.shared.downloadSmallFile(config: config, password: password, rawSharePath: sub.rawPath, to: localURL)
            }
        }

        for sub in subtitles {
            if Task.isCancelled { break }
            if sub.format == "sub" && hasIdx {
                continue
            }
            let localURL = Self.subtitleLocalURL(for: sub, allSubtitles: subtitles, cacheBase: cacheBase)
            do {
                if !FileManager.default.fileExists(atPath: localURL.path) {
                    try await SMBClient.shared.downloadSmallFile(
                        config: config,
                        password: password,
                        rawSharePath: sub.rawPath,
                        to: localURL
                    )
                }
                let upgraded = Self.normalizeCachedTextSubtitleIfNeeded(sub: sub, at: localURL)
                staged.append((upgraded, localURL))
            } catch {
                logger.warning("Failed staging subtitle \(sub.fileName, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return staged
    }

    private static let textSubtitleFormats: Set<String> = ["ass", "ssa", "srt", "vtt"]

    /// 修复字幕组常见的 UTF-16LE/BE、GB18030、Big5 编码以及 SrtEdit 在 `[Script Info]` 前多插空格导致 FFmpeg/libmpv 拒载的问题。
    static func normalizeTextSubtitleData(_ raw: Data, format: String) -> (data: Data, detectedLanguageLabel: String?, didRewrite: Bool) {
        let ext = format.lowercased()
        guard textSubtitleFormats.contains(ext), !raw.isEmpty else {
            return (raw, nil, false)
        }

        // 1) 多编码解码
        let decoded: String? = {
            if raw.count >= 2 && raw[0] == 0xFF && raw[1] == 0xFE {
                return String(data: raw, encoding: .utf16LittleEndian)
            }
            if raw.count >= 2 && raw[0] == 0xFE && raw[1] == 0xFF {
                return String(data: raw, encoding: .utf16BigEndian)
            }
            if raw.count >= 3 && raw[0] == 0xEF && raw[1] == 0xBB && raw[2] == 0xBF {
                return String(data: raw.dropFirst(3), encoding: .utf8)
            }
            // 无 BOM 时，若不存在 NUL 字节先试 UTF-8
            let hasNullByte = raw.prefix(512).contains(0)
            if !hasNullByte, let utf8 = String(data: raw, encoding: .utf8) {
                return utf8
            }
            let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
            if !hasNullByte, let gb = String(data: raw, encoding: gb18030) {
                return gb
            }
            let big5 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue)))
            if !hasNullByte, let b5 = String(data: raw, encoding: big5) {
                return b5
            }
            if !hasNullByte, let sjis = String(data: raw, encoding: .shiftJIS) {
                return sjis
            }
            if let u16 = String(data: raw, encoding: .utf16) {
                return u16
            }
            return String(data: raw, encoding: .isoLatin1)
        }()

        guard var text = decoded, !text.isEmpty else {
            return (raw, nil, false)
        }

        // 2) 统一换行符、剥离 BOM 与头部的空白/杂空格
        text = text.replacingOccurrences(of: "\u{FEFF}", with: "")
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
        text = text.replacingOccurrences(of: "\r", with: "\n")

        if ext == "ass" || ext == "ssa" {
            // 仅裁剪文件开头的空格/制表符/空行，让 `[Script Info]` 严格从第 0 字节起头
            let trimmedLead = text.drop(while: { $0 == " " || $0 == "\t" || $0 == "\n" })
            if trimmedLead.hasPrefix("[Script Info]") || trimmedLead.hasPrefix("[script info]") {
                text = String(trimmedLead)
            } else if let range = text.range(of: "[Script Info]", options: .caseInsensitive),
                      text.distance(from: text.startIndex, to: range.lowerBound) <= 256 {
                text = String(text[range.lowerBound...])
            }
        } else if ext == "srt" {
            text = String(text.drop(while: { $0 == " " || $0 == "\t" || $0 == "\n" }))
        }

        let detectedLabel = inferLanguageLabelFromDialogue(text: text, format: ext)
        let normalizedData = Data(text.utf8)
        let didRewrite = (normalizedData != raw)
        return (normalizedData, detectedLabel, didRewrite)
    }

    private static func normalizeCachedTextSubtitleIfNeeded(sub: LocalSubtitleFile, at localURL: URL) -> LocalSubtitleFile {
        guard textSubtitleFormats.contains(sub.format.lowercased()),
              let raw = try? Data(contentsOf: localURL) else {
            return sub
        }
        let (normalized, detectedLabel, didRewrite) = normalizeTextSubtitleData(raw, format: sub.format)
        if didRewrite {
            try? normalized.write(to: localURL, options: .atomic)
        }
        guard let detectedLabel, !detectedLabel.isEmpty, sub.languageLabel.hasPrefix("外挂") else {
            return sub
        }
        return LocalSubtitleFile(
            rawPath: sub.rawPath,
            normalizedRelativePath: sub.normalizedRelativePath,
            fileName: sub.fileName,
            format: sub.format,
            languageLabel: detectedLabel,
            size: sub.size
        )
    }

    /// 扫描前 48 KB 对白正文，自动识别无后缀外挂字幕是否含中文或中英双语。
    private static func inferLanguageLabelFromDialogue(text: String, format: String) -> String? {
        let scanRangeStart: String.Index
        if (format == "ass" || format == "ssa"),
           let ev = text.range(of: "[Events]", options: .caseInsensitive) {
            scanRangeStart = ev.upperBound
        } else {
            scanRangeStart = text.startIndex
        }
        let sampleEnd = text.index(scanRangeStart, offsetBy: min(48_000, text.distance(from: scanRangeStart, to: text.endIndex)))
        let sample = text[scanRangeStart..<sampleEnd]

        var cjkCount = 0
        var latinDialogueWords = 0
        for line in sample.split(separator: "\n").prefix(120) {
            var body: Substring = line
            if format == "ass" || format == "ssa" {
                guard line.hasPrefix("Dialogue:") else { continue }
                // 第 9 个逗号之后才是对白正文
                var commas = 0
                var idx = line.startIndex
                while idx < line.endIndex && commas < 9 {
                    if line[idx] == "," { commas += 1 }
                    idx = line.index(after: idx)
                }
                body = line[idx...]
            }
            // 剥离 {...} ASS 特效标签与 \N
            var inTag = false
            var latinRun = 0
            for scalar in body.unicodeScalars {
                if scalar == "{" { inTag = true; latinRun = 0; continue }
                if scalar == "}" { inTag = false; continue }
                if inTag { continue }
                let v = scalar.value
                if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                    cjkCount += 1
                    latinRun = 0
                } else if (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) {
                    latinRun += 1
                    if latinRun == 4 { latinDialogueWords += 1 }
                } else {
                    latinRun = 0
                }
            }
        }
        guard cjkCount >= 6 else { return nil }
        return latinDialogueWords >= 6 ? "中英双字" : "中文"
    }

    private static var subtitleCacheBaseDirectory: URL {
        (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("LocalSubtitles", isDirectory: true)
    }

    private static func subtitleLocalURL(
        for sub: LocalSubtitleFile,
        allSubtitles: [LocalSubtitleFile],
        cacheBase: URL
    ) -> URL {
        if sub.format == "idx",
           let matchingSub = allSubtitles.first(where: { $0.format == "sub" }) {
            let folder = cacheBase.appendingPathComponent(StableFileHash.shortKey(for: matchingSub.normalizedRelativePath).prefix(8) + "_vob", isDirectory: true)
            return folder.appendingPathComponent(sub.fileName)
        }
        let dirHash = StableFileHash.shortKey(for: (sub.normalizedRelativePath as NSString).deletingLastPathComponent)
        let targetDir = cacheBase.appendingPathComponent(String(dirHash.prefix(12)), isDirectory: true)
        return targetDir.appendingPathComponent(sub.fileName)
    }

    // MARK: - Localhost NWListener

    private func ensureListening() async throws -> UInt16 {
        if let existing = lock.withLock({ (listener != nil && boundPort > 0) ? boundPort : nil }) {
            return existing
        }

        return try await withCheckedThrowingContinuation { continuation in
            do {
                let params = NWParameters.tcp
                params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
                let newListener = try NWListener(using: params)
                var resumed = false

                newListener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        if let port = newListener.port?.rawValue {
                            self.lock.lock()
                            self.listener = newListener
                            self.boundPort = port
                            self.lock.unlock()
                            if !resumed {
                                resumed = true
                                continuation.resume(returning: port)
                            }
                        }
                    case .failed(let err):
                        self.lock.lock()
                        self.listener = nil
                        self.boundPort = 0
                        self.lock.unlock()
                        if !resumed {
                            resumed = true
                            continuation.resume(throwing: err)
                        }
                    default:
                        break
                    }
                }

                newListener.newConnectionHandler = { [weak self] conn in
                    self?.handleConnection(conn)
                }
                newListener.start(queue: self.queue)
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPRequest(connection: connection, buffer: Data())
    }

    private func receiveHTTPRequest(connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            if let error {
                self.logger.debug("Proxy recv error: \(error.localizedDescription, privacy: .public)")
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let data { accumulated.append(data) }

            let separator = Data("\r\n\r\n".utf8)
            if let headerEnd = accumulated.range(of: separator) {
                let headerData = accumulated[..<headerEnd.lowerBound]
                guard let headerText = String(data: headerData, encoding: .utf8) else {
                    self.sendSimpleError(connection: connection, status: "400 Bad Request")
                    return
                }
                Task.detached(priority: .userInitiated) {
                    await self.serveHTTPRequest(headerText: headerText, connection: connection)
                }
                return
            }
            if isComplete || accumulated.count > 64 * 1024 {
                connection.cancel()
                return
            }
            self.receiveHTTPRequest(connection: connection, buffer: accumulated)
        }
    }

    private func serveHTTPRequest(headerText: String, connection: NWConnection) async {
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendSimpleError(connection: connection, status: "400 Bad Request")
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendSimpleError(connection: connection, status: "400 Bad Request")
            return
        }
        let method = String(parts[0]).uppercased()
        let path = String(parts[1])
        guard method == "GET" || method == "HEAD" else {
            sendSimpleError(connection: connection, status: "405 Method Not Allowed")
            return
        }

        let pathParts = path.split(separator: "/").map(String.init)
        guard pathParts.count >= 2, pathParts[0] == "stream" else {
            sendSimpleError(connection: connection, status: "404 Not Found")
            return
        }
        let token = pathParts[1]
        let target = lock.withLock { targets[token] }
        guard let target else {
            sendSimpleError(connection: connection, status: "404 Not Found")
            return
        }

        var rangeHeader: String?
        for line in lines.dropFirst() {
            if line.lowercased().hasPrefix("range:") {
                rangeHeader = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                break
            }
        }

        // 实时监听对端 FIN/取消，一旦客户端切 Range 或断开立即中止 SMB 读取
        let abortFlag = AtomicAbortFlag()
        connection.stateUpdateHandler = { state in
            switch state {
            case .cancelled, .failed:
                abortFlag.abort()
            default:
                break
            }
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, isComplete, error in
            if isComplete || error != nil {
                abortFlag.abort()
            }
        }

        var headersSent = false
        do {
            var (client, fromPool) = try await SMBClient.shared.checkoutConnectedClient(
                config: target.config,
                password: target.password
            )
            var clientReturned = false
            defer {
                if !clientReturned {
                    SMBClient.shared.returnClient(client, config: target.config, healthy: false)
                }
            }

            var totalSize = target.cachedSize
            if totalSize <= 0 {
                do {
                    totalSize = try await SMBClient.shared.fileSize(client: client, rawSharePath: target.entry.rawSharePath)
                } catch {
                    if fromPool {
                        SMBClient.shared.returnClient(client, config: target.config, healthy: false)
                        client = try await SMBClient.shared.openConnectedClient(config: target.config, password: target.password)
                        fromPool = false
                        totalSize = try await SMBClient.shared.fileSize(client: client, rawSharePath: target.entry.rawSharePath)
                    } else {
                        throw error
                    }
                }
                if totalSize > 0 {
                    lock.withLock {
                        if var updated = targets[token] {
                            updated.cachedSize = totalSize
                            targets[token] = updated
                        }
                    }
                }
            }
            guard totalSize > 0 else {
                SMBClient.shared.returnClient(client, config: target.config, healthy: true)
                clientReturned = true
                sendSimpleError(connection: connection, status: "404 Not Found")
                return
            }

            let byteRange: ClosedRange<Int64>
            let isPartial: Bool
            if let rangeHeader, let parsed = Self.parseByteRange(header: rangeHeader, totalSize: totalSize) {
                byteRange = parsed
                isPartial = true
            } else if rangeHeader != nil {
                SMBClient.shared.returnClient(client, config: target.config, healthy: true)
                clientReturned = true
                let errHead = "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(totalSize)\r\nConnection: close\r\n\r\n"
                await sendChunk(Data(errHead.utf8), on: connection, isComplete: true)
                connection.cancel()
                return
            } else {
                byteRange = 0...(totalSize - 1)
                isPartial = false
            }

            let contentLength = byteRange.upperBound - byteRange.lowerBound + 1
            let contentType = Self.mimeType(for: target.entry.fileName)
            var header = isPartial ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n"
            header += "Content-Type: \(contentType)\r\n"
            header += "Accept-Ranges: bytes\r\n"
            header += "Content-Length: \(contentLength)\r\n"
            if isPartial {
                header += "Content-Range: bytes \(byteRange.lowerBound)-\(byteRange.upperBound)/\(totalSize)\r\n"
            }
            header += "Connection: close\r\n\r\n"

            headersSent = true
            guard await sendChunk(Data(header.utf8), on: connection, isComplete: method == "HEAD") else {
                SMBClient.shared.returnClient(client, config: target.config, healthy: true)
                clientReturned = true
                connection.cancel()
                return
            }
            if method == "HEAD" {
                SMBClient.shared.returnClient(client, config: target.config, healthy: true)
                clientReturned = true
                connection.cancel()
                return
            }

            // 单句柄连续流式读取并同步背压发送至回环 TCP，对端一断开立即返回 false 关闭 SMB 句柄
            let endExclusive = byteRange.upperBound + 1
            func runProxyStream(using activeClient: SMB2Manager) async -> (error: Error?, deliveredAnyByte: Bool) {
                await withCheckedContinuation { continuation in
                    var remaining = endExclusive - byteRange.lowerBound
                    var delivered = false
                    SMBClient.shared.streamFile(
                        client: activeClient,
                        rawSharePath: target.entry.rawSharePath,
                        offset: byteRange.lowerBound,
                        onChunk: { _, _, data in
                            if abortFlag.isAborted || remaining <= 0 {
                                return false
                            }
                            delivered = true
                            let take = Int(min(Int64(data.count), remaining))
                            let slice = take == data.count ? data : data.prefix(take)
                            remaining -= Int64(take)
                            let reachedEnd = remaining <= 0
                            let sentOK = Self.sendChunkBlocking(slice, on: connection, isComplete: reachedEnd)
                            if !sentOK {
                                abortFlag.abort()
                                return false
                            }
                            return !reachedEnd && !abortFlag.isAborted
                        },
                        completion: { error in
                            continuation.resume(returning: (error, delivered))
                        }
                    )
                }
            }

            var (streamError, deliveredAnyByte) = await runProxyStream(using: client)
            if streamError != nil, fromPool, !deliveredAnyByte, !abortFlag.isAborted {
                SMBClient.shared.returnClient(client, config: target.config, healthy: false)
                client = try await SMBClient.shared.openConnectedClient(config: target.config, password: target.password)
                fromPool = false
                (streamError, _) = await runProxyStream(using: client)
            }

            SMBClient.shared.returnClient(client, config: target.config, healthy: streamError == nil)
            clientReturned = true
            connection.cancel()
        } catch {
            logger.warning("Proxy stream error: \(error.localizedDescription, privacy: .public)")
            if !headersSent {
                sendSimpleError(connection: connection, status: "502 Bad Gateway")
            } else {
                connection.cancel()
            }
        }
    }

    private func sendChunk(_ data: Data, on connection: NWConnection, isComplete: Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            connection.send(
                content: data,
                contentContext: isComplete ? .finalMessage : .defaultMessage,
                isComplete: isComplete,
                completion: .contentProcessed { error in
                    continuation.resume(returning: error == nil)
                }
            )
        }
    }

    private static func sendChunkBlocking(_ data: Data, on connection: NWConnection, isComplete: Bool) -> Bool {
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        connection.send(
            content: data,
            contentContext: isComplete ? .finalMessage : .defaultMessage,
            isComplete: isComplete,
            completion: .contentProcessed { error in
                ok = (error == nil)
                sem.signal()
            }
        )
        sem.wait()
        return ok
    }

    private func sendSimpleError(connection: NWConnection, status: String) {
        let resp = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(resp.utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    static func parseByteRange(header: String, totalSize: Int64) -> ClosedRange<Int64>? {
        guard totalSize > 0 else { return nil }
        let cleaned = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = String(cleaned.dropFirst(6)).split(separator: ",").first.map(String.init) ?? ""
        let pieces = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard pieces.count == 2 else { return nil }

        if pieces[0].isEmpty, let suffixLen = Int64(pieces[1]), suffixLen > 0 {
            let start = max(0, totalSize - suffixLen)
            return start...(totalSize - 1)
        }
        guard let start = Int64(pieces[0]), start >= 0, start < totalSize else { return nil }
        if pieces[1].isEmpty {
            return start...(totalSize - 1)
        }
        guard let end = Int64(pieces[1]), end >= start else { return nil }
        return start...min(end, totalSize - 1)
    }

    private static func mimeType(for fileName: String) -> String {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "mp4", "m4v": return "video/mp4"
        case "mkv": return "video/x-matroska"
        case "mov": return "video/quicktime"
        case "ts", "m2ts": return "video/mp2t"
        case "webm": return "video/webm"
        default: return "application/octet-stream"
        }
    }
}
