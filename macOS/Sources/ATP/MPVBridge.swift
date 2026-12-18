import ATPCore
import CMPVHeaders
import Darwin
import Foundation

enum MPVError: LocalizedError {
    case libraryNotFound
    case symbolMissing(String)
    case initFailed(String)

    var errorDescription: String? {
        switch self {
        case .libraryNotFound:
            return "找不到内置 libmpv 播放内核，请重新安装 ATP。"
        case .symbolMissing(let name):
            return "libmpv 缺少必要接口（\(name)）。"
        case .initFailed(let msg):
            return "libmpv 初始化失败（\(msg)）。"
        }
    }
}

/// 通过 dlopen 动态加载内置 libmpv.2.dylib（零 Homebrew 编译期硬链接）。
final class MPVLibrary {
    static let sharedResult: Result<MPVLibrary, Error> = {
        do {
            return .success(try MPVLibrary())
        } catch {
            return .failure(error)
        }
    }()

    typealias FnCreate = @convention(c) () -> OpaquePointer?
    typealias FnSetOptionString = @convention(c) (OpaquePointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> CInt
    typealias FnInitialize = @convention(c) (OpaquePointer?) -> CInt
    typealias FnTerminateDestroy = @convention(c) (OpaquePointer?) -> Void
    typealias FnErrorString = @convention(c) (CInt) -> UnsafePointer<CChar>?
    typealias FnObserveProperty = @convention(c) (OpaquePointer?, UInt64, UnsafePointer<CChar>?, mpv_format) -> CInt
    typealias FnSetProperty = @convention(c) (OpaquePointer?, UnsafePointer<CChar>?, mpv_format, UnsafeMutableRawPointer?) -> CInt
    typealias FnSetPropertyString = @convention(c) (OpaquePointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> CInt
    typealias FnGetPropertyAsync = @convention(c) (OpaquePointer?, UInt64, UnsafePointer<CChar>?, mpv_format) -> CInt
    typealias FnCommandNodeAsync = @convention(c) (OpaquePointer?, UInt64, UnsafeMutablePointer<mpv_node>?) -> CInt
    typealias FnWaitEvent = @convention(c) (OpaquePointer?, Double) -> UnsafeMutablePointer<mpv_event>?
    typealias FnWakeup = @convention(c) (OpaquePointer?) -> Void
    typealias FnFreeNodeContents = @convention(c) (UnsafeMutablePointer<mpv_node>?) -> Void
    typealias FnRenderContextCreate = @convention(c) (UnsafeMutablePointer<OpaquePointer?>?, OpaquePointer?, UnsafeMutablePointer<mpv_render_param>?) -> CInt
    typealias FnRenderContextSetUpdateCallback = @convention(c) (OpaquePointer?, mpv_render_update_fn?, UnsafeMutableRawPointer?) -> Void
    typealias FnRenderContextRender = @convention(c) (OpaquePointer?, UnsafeMutablePointer<mpv_render_param>?) -> CInt
    typealias FnRenderContextReportSwap = @convention(c) (OpaquePointer?) -> Void
    typealias FnRenderContextFree = @convention(c) (OpaquePointer?) -> Void

    private let handle: UnsafeMutableRawPointer
    let loadedPath: String

    let mpv_create: FnCreate
    let mpv_set_option_string: FnSetOptionString
    let mpv_initialize: FnInitialize
    let mpv_terminate_destroy: FnTerminateDestroy
    let mpv_error_string: FnErrorString
    let mpv_observe_property: FnObserveProperty
    let mpv_set_property: FnSetProperty
    let mpv_set_property_string: FnSetPropertyString
    let mpv_get_property_async: FnGetPropertyAsync
    let mpv_command_node_async: FnCommandNodeAsync
    let mpv_wait_event: FnWaitEvent
    let mpv_wakeup: FnWakeup
    let mpv_free_node_contents: FnFreeNodeContents
    let mpv_render_context_create: FnRenderContextCreate
    let mpv_render_context_set_update_callback: FnRenderContextSetUpdateCallback
    let mpv_render_context_render: FnRenderContextRender
    let mpv_render_context_report_swap: FnRenderContextReportSwap
    let mpv_render_context_free: FnRenderContextFree

    private init() throws {
        var candidates: [String] = []
        if let override = ProcessInfo.processInfo.environment["ATP_LIBMPV"], !override.isEmpty {
            candidates.append(override)
        }
        if let fw = Bundle.main.privateFrameworksURL {
            candidates.append(fw.appendingPathComponent("mpv/libmpv.2.dylib").path)
            candidates.append(fw.appendingPathComponent("libmpv.2.dylib").path)
        }
        if let exeDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            candidates.append(exeDir.appendingPathComponent("../Frameworks/mpv/libmpv.2.dylib").standardizedFileURL.path)
        }
        candidates.append(contentsOf: [
            "/opt/homebrew/opt/mpv/lib/libmpv.2.dylib",
            "/usr/local/opt/mpv/lib/libmpv.2.dylib",
            "/opt/local/lib/libmpv.2.dylib",
        ])

        var opened: UnsafeMutableRawPointer?
        var chosen = ""
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            if let ptr = dlopen(path, RTLD_NOW | RTLD_LOCAL) {
                opened = ptr
                chosen = path
                break
            }
        }
        guard let lib = opened else {
            throw MPVError.libraryNotFound
        }
        self.handle = lib
        self.loadedPath = chosen

        func sym<T>(_ name: String) throws -> T {
            guard let ptr = dlsym(lib, name) else {
                throw MPVError.symbolMissing(name)
            }
            return unsafeBitCast(ptr, to: T.self)
        }

        self.mpv_create = try sym("mpv_create")
        self.mpv_set_option_string = try sym("mpv_set_option_string")
        self.mpv_initialize = try sym("mpv_initialize")
        self.mpv_terminate_destroy = try sym("mpv_terminate_destroy")
        self.mpv_error_string = try sym("mpv_error_string")
        self.mpv_observe_property = try sym("mpv_observe_property")
        self.mpv_set_property = try sym("mpv_set_property")
        self.mpv_set_property_string = try sym("mpv_set_property_string")
        self.mpv_get_property_async = try sym("mpv_get_property_async")
        self.mpv_command_node_async = try sym("mpv_command_node_async")
        self.mpv_wait_event = try sym("mpv_wait_event")
        self.mpv_wakeup = try sym("mpv_wakeup")
        self.mpv_free_node_contents = try sym("mpv_free_node_contents")
        self.mpv_render_context_create = try sym("mpv_render_context_create")
        self.mpv_render_context_set_update_callback = try sym("mpv_render_context_set_update_callback")
        self.mpv_render_context_render = try sym("mpv_render_context_render")
        self.mpv_render_context_report_swap = try sym("mpv_render_context_report_swap")
        self.mpv_render_context_free = try sym("mpv_render_context_free")
    }

    func errorMessage(_ code: CInt) -> String {
        if let cstr = mpv_error_string(code) {
            return String(cString: cstr)
        }
        return "code \(code)"
    }
}

// MARK: - mpv_node 与 Swift 值双向转换

enum MPVValue {
    case none
    case string(String)
    case flag(Bool)
    case int64(Int64)
    case double(Double)
    case array([MPVValue])
    case map([String: MPVValue])

    var doubleValue: Double? {
        switch self {
        case .double(let d): return d
        case .int64(let i): return Double(i)
        default: return nil
        }
    }

    var boolValue: Bool? {
        switch self {
        case .flag(let b): return b
        case .int64(let i): return i != 0
        default: return nil
        }
    }

    var intValue: Int? {
        switch self {
        case .int64(let i): return Int(i)
        case .double(let d): return Int(d)
        default: return nil
        }
    }

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }
}

private func readMPVNode(_ node: mpv_node) -> MPVValue {
    switch node.format {
    case MPV_FORMAT_STRING, MPV_FORMAT_OSD_STRING:
        guard let ptr = node.u.string else { return .none }
        return .string(String(cString: ptr))
    case MPV_FORMAT_FLAG:
        return .flag(node.u.flag != 0)
    case MPV_FORMAT_INT64:
        return .int64(node.u.int64)
    case MPV_FORMAT_DOUBLE:
        return .double(node.u.double_)
    case MPV_FORMAT_NODE_ARRAY:
        guard let list = node.u.list?.pointee, list.num > 0, let values = list.values else {
            return .array([])
        }
        var items: [MPVValue] = []
        items.reserveCapacity(Int(list.num))
        for i in 0..<Int(list.num) {
            items.append(readMPVNode(values[i]))
        }
        return .array(items)
    case MPV_FORMAT_NODE_MAP:
        guard let list = node.u.list?.pointee, list.num > 0,
              let values = list.values, let keys = list.keys else {
            return .map([:])
        }
        var dict: [String: MPVValue] = [:]
        dict.reserveCapacity(Int(list.num))
        for i in 0..<Int(list.num) {
            if let k = keys[i] {
                dict[String(cString: k)] = readMPVNode(values[i])
            }
        }
        return .map(dict)
    default:
        return .none
    }
}

/// 临时构建 mpv_node 树并在调用完成后统一释放内存。
private final class MPVNodeArena {
    private var cStrings: [UnsafeMutablePointer<CChar>] = []
    private var nodeArrays: [UnsafeMutablePointer<mpv_node>] = []
    private var keyArrays: [UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>] = []
    private var nodeLists: [UnsafeMutablePointer<mpv_node_list>] = []

    deinit {
        cStrings.forEach { free($0) }
        nodeArrays.forEach { $0.deallocate() }
        keyArrays.forEach { $0.deallocate() }
        nodeLists.forEach { $0.deallocate() }
    }

    func makeString(_ s: String) -> UnsafeMutablePointer<CChar> {
        let dup = strdup(s)!
        cStrings.append(dup)
        return dup
    }

    func build(_ value: MPVValue) -> mpv_node {
        var node = mpv_node()
        switch value {
        case .none:
            node.format = MPV_FORMAT_NONE
        case .string(let s):
            node.format = MPV_FORMAT_STRING
            node.u.string = makeString(s)
        case .flag(let b):
            node.format = MPV_FORMAT_FLAG
            node.u.flag = b ? 1 : 0
        case .int64(let i):
            node.format = MPV_FORMAT_INT64
            node.u.int64 = i
        case .double(let d):
            node.format = MPV_FORMAT_DOUBLE
            node.u.double_ = d
        case .array(let items):
            let listPtr = UnsafeMutablePointer<mpv_node_list>.allocate(capacity: 1)
            nodeLists.append(listPtr)
            var list = mpv_node_list()
            list.num = CInt(items.count)
            if !items.isEmpty {
                let vals = UnsafeMutablePointer<mpv_node>.allocate(capacity: items.count)
                nodeArrays.append(vals)
                for (idx, item) in items.enumerated() {
                    vals[idx] = build(item)
                }
                list.values = vals
            }
            list.keys = nil
            listPtr.pointee = list
            node.format = MPV_FORMAT_NODE_ARRAY
            node.u.list = listPtr
        case .map(let dict):
            let pairs = Array(dict)
            let listPtr = UnsafeMutablePointer<mpv_node_list>.allocate(capacity: 1)
            nodeLists.append(listPtr)
            var list = mpv_node_list()
            list.num = CInt(pairs.count)
            if !pairs.isEmpty {
                let vals = UnsafeMutablePointer<mpv_node>.allocate(capacity: pairs.count)
                let keys = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: pairs.count)
                nodeArrays.append(vals)
                keyArrays.append(keys)
                for (idx, pair) in pairs.enumerated() {
                    keys[idx] = makeString(pair.key)
                    vals[idx] = build(pair.value)
                }
                list.values = vals
                list.keys = keys
            }
            listPtr.pointee = list
            node.format = MPV_FORMAT_NODE_MAP
            node.u.list = listPtr
        }
        return node
    }
}

// MARK: - 播放器引擎（直连 libmpv C API，零 Socket 往返）

protocol MPVPlayerDelegate: AnyObject {
    func mpvPropertyChanged(_ name: String, value: MPVValue)
    func mpvLoaded()
    func mpvEnded()
    func mpvFailed(_ message: String, canSwitch: Bool)
    func mpvSeekFailed(_ message: String)
}

final class MPVPlayerEngine {
    static let observedProperties: [String] = [
        "time-pos", "duration", "seekable", "seeking", "pause", "paused-for-cache",
        "volume", "mute", "speed", "track-list", "aid", "sid", "osd-dimensions",
    ]

    weak var delegate: MPVPlayerDelegate?
    weak var videoView: MPVVideoView?

    private var lib: MPVLibrary?
    private(set) var handle: OpaquePointer?
    private var eventQueue: DispatchQueue?
    private var stoppingEventLoop = false
    private var loadNumber: UInt64 = 0
    private var requestSeq: UInt64 = 100
    private var pendingRequests: [UInt64: (action: String, generation: UInt64)] = [:]
    private var selectedEntry: Int64?
    private var startedEntry: Int64?
    private var loadedEntry: Int64?
    private var loadTimer: Timer?
    private var closing = false

    func ensureStarted() throws {
        if handle != nil { return }
        let library: MPVLibrary
        switch MPVLibrary.sharedResult {
        case .success(let l): library = l
        case .failure(let e): throw e
        }
        guard let mpv = library.mpv_create() else {
            throw MPVError.initFailed("mpv_create 返回空句柄")
        }
        let options: [(String, String)] = [
            ("vo", "libmpv"),
            ("config", "no"),
            ("terminal", "no"),
            ("idle", "yes"),
            ("hwdec", "auto-safe"),
            ("vd-lavc-threads", "2"),
            ("fbo-format", "rgba8"),
            ("swapchain-depth", "2"),
            ("gpu-shader-cache", "no"),
            ("icc-profile-auto", "no"),
            ("cache", "yes"),
            ("cache-on-disk", "no"),
            ("demuxer-max-bytes", "16MiB"),
            ("demuxer-max-back-bytes", "2MiB"),
            ("demuxer-readahead-secs", "10"),
            ("demuxer-donate-buffer", "no"),
            ("ytdl", "no"),
            ("tls-verify", "yes"),
            ("network-timeout", "12"),
            ("volume", "50"),
        ]
        for (k, v) in options {
            let status = k.withCString { kc in v.withCString { vc in library.mpv_set_option_string(mpv, kc, vc) } }
            if status < 0 {
                library.mpv_terminate_destroy(mpv)
                throw MPVError.initFailed("\(k)=\(v): \(library.errorMessage(status))")
            }
        }
        let initStatus = library.mpv_initialize(mpv)
        if initStatus < 0 {
            library.mpv_terminate_destroy(mpv)
            throw MPVError.initFailed(library.errorMessage(initStatus))
        }

        self.lib = library
        self.handle = mpv
        self.stoppingEventLoop = false
        self.closing = false

        for (index, prop) in Self.observedProperties.enumerated() {
            prop.withCString { cName in
                _ = library.mpv_observe_property(mpv, UInt64(index + 1), cName, MPV_FORMAT_NODE)
            }
        }

        do {
            try videoView?.attachMPV(library: library, handle: mpv)
        } catch {
            shutdownInternal()
            throw error
        }

        startEventLoop(library: library, mpv: mpv)
    }

    func load(url: String, start: Double) {
        loadNumber += 1
        selectedEntry = nil
        loadTimer?.invalidate()
        loadTimer = nil

        do {
            try ensureStarted()
        } catch {
            fail(error.localizedDescription, canSwitch: false)
            return
        }

        setPaused(false)
        var opts: [String: MPVValue] = [:]
        if start > 0 && start.isFinite {
            opts["start"] = .string(String(format: "%.3f", start))
        }
        sendCommand(.array([
            .string("loadfile"),
            .string(url),
            .string("replace"),
            .int64(-1),
            .map(opts),
        ]), action: "load")

        let gen = loadNumber
        loadTimer = Timer.scheduledTimer(withTimeInterval: 20.0, repeats: false) { [weak self] _ in
            guard let self, self.loadNumber == gen else { return }
            self.sendCommand(.array([.string("stop")]))
            self.fail("视频加载超时，请重试或换一个地址。", canSwitch: true)
        }
    }

    func setPaused(_ paused: Bool) {
        setFlagProperty("pause", paused)
    }

    func setVolume(_ volume: Double) {
        let clamped = max(0.0, min(150.0, volume))
        setDoubleProperty("volume", clamped)
    }

    func setMute(_ muted: Bool) {
        setFlagProperty("mute", muted)
    }

    func setSpeed(_ speed: Double) {
        let clamped = max(0.25, min(4.0, speed))
        setDoubleProperty("speed", clamped)
    }

    func setAudioTrack(_ trackID: Int) {
        setIntProperty("aid", Int64(trackID))
    }

    func setSubtitleTrack(_ trackID: Int?) {
        if let tid = trackID {
            setIntProperty("sid", Int64(tid))
        } else {
            setStringProperty("sid", "no")
        }
    }

    func setVideoCrop(_ crop: String) {
        setStringProperty("video-crop", crop)
    }

    func setOSDOverlay(_ payload: MarqueeOverlayPayload) {
        var dict: [String: MPVValue] = [
            "name": .string(payload.name),
            "id": .int64(Int64(payload.id)),
            "format": .string(payload.format),
            "data": .string(payload.data),
        ]
        if let rx = payload.resX, let ry = payload.resY {
            dict["res_x"] = .int64(Int64(rx))
            dict["res_y"] = .int64(Int64(ry))
        }
        sendCommand(.map(dict))
    }

    func seek(to seconds: Double) {
        sendCommand(.array([
            .string("seek"),
            .double(seconds),
            .string("absolute+exact"),
        ]), action: "seek")
    }

    func stop() {
        loadNumber += 1
        loadTimer?.invalidate()
        loadTimer = nil
        selectedEntry = nil
        sendCommand(.array([.string("stop")]))
        sendCommand(.array([.string("playlist-clear")]))
    }

    /// 退回片库后彻底销毁 libmpv 渲染与硬解实例，归还闲置显存与物理内存。
    func releaseIdle() {
        stop()
        shutdownInternal()
    }

    func close() {
        closing = true
        stop()
        shutdownInternal()
    }

    // MARK: - 内部实现

    private func shutdownInternal() {
        loadTimer?.invalidate()
        loadTimer = nil
        pendingRequests.removeAll()
        selectedEntry = nil
        startedEntry = nil
        loadedEntry = nil
        stoppingEventLoop = true

        videoView?.detachMPV()
        if let mpv = handle, let library = lib {
            handle = nil
            library.mpv_wakeup(mpv)
            if let q = eventQueue {
                q.sync {}
            }
            eventQueue = nil
            library.mpv_terminate_destroy(mpv)
        }
    }

    private func setFlagProperty(_ name: String, _ value: Bool) {
        guard let mpv = handle, let lib else { return }
        var flag: CInt = value ? 1 : 0
        name.withCString { cName in
            _ = lib.mpv_set_property(mpv, cName, MPV_FORMAT_FLAG, &flag)
        }
    }

    private func setDoubleProperty(_ name: String, _ value: Double) {
        guard let mpv = handle, let lib else { return }
        var v = value
        name.withCString { cName in
            _ = lib.mpv_set_property(mpv, cName, MPV_FORMAT_DOUBLE, &v)
        }
    }

    private func setIntProperty(_ name: String, _ value: Int64) {
        guard let mpv = handle, let lib else { return }
        var v = value
        name.withCString { cName in
            _ = lib.mpv_set_property(mpv, cName, MPV_FORMAT_INT64, &v)
        }
    }

    private func setStringProperty(_ name: String, _ value: String) {
        guard let mpv = handle, let lib else { return }
        name.withCString { cName in
            value.withCString { cVal in
                _ = lib.mpv_set_property_string(mpv, cName, cVal)
            }
        }
    }

    private func sendCommand(_ value: MPVValue, action: String? = nil) {
        guard let mpv = handle, let lib else { return }
        requestSeq += 1
        let reqID = requestSeq
        if let action {
            pendingRequests[reqID] = (action, loadNumber)
        }
        let arena = MPVNodeArena()
        var node = arena.build(value)
        let status = lib.mpv_command_node_async(mpv, reqID, &node)
        if status < 0, let action {
            pendingRequests.removeValue(forKey: reqID)
            if action == "load" {
                fail("播放器未能打开这个地址，请重试。", canSwitch: true)
            } else if action == "seek" {
                delegate?.mpvSeekFailed("此次定位未成功，播放器仍可继续播放。")
            }
        }
    }

    private func startEventLoop(library: MPVLibrary, mpv: OpaquePointer) {
        let queue = DispatchQueue(label: "app.atp.mpv.events", qos: .userInitiated)
        self.eventQueue = queue
        queue.async { [weak self] in
            while let self, !self.stoppingEventLoop {
                guard let evPtr = library.mpv_wait_event(mpv, 0.25) else { continue }
                let ev = evPtr.pointee
                let eventID = ev.event_id
                if eventID == MPV_EVENT_NONE { continue }
                if eventID == MPV_EVENT_SHUTDOWN { break }

                let replyUserData = ev.reply_userdata
                let errorCode = ev.error

                switch eventID {
                case MPV_EVENT_START_FILE:
                    let entryID: Int64? = ev.data.map { $0.assumingMemoryBound(to: mpv_event_start_file.self).pointee.playlist_entry_id }
                    DispatchQueue.main.async { [weak self] in
                        self?.handleStartFile(entryID: entryID)
                    }
                case MPV_EVENT_FILE_LOADED:
                    DispatchQueue.main.async { [weak self] in
                        self?.handleFileLoaded()
                    }
                case MPV_EVENT_END_FILE:
                    let info = ev.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                    let entryID = info?.playlist_entry_id
                    let reason = info?.reason
                    DispatchQueue.main.async { [weak self] in
                        self?.handleEndFile(entryID: entryID, reason: reason)
                    }
                case MPV_EVENT_PROPERTY_CHANGE:
                    if let propPtr = ev.data?.assumingMemoryBound(to: mpv_event_property.self) {
                        let prop = propPtr.pointee
                        let name = prop.name.map { String(cString: $0) } ?? ""
                        let val = Self.extractPropertyValue(prop)
                        DispatchQueue.main.async { [weak self] in
                            self?.handlePropertyChange(name: name, value: val)
                        }
                    }
                case MPV_EVENT_GET_PROPERTY_REPLY:
                    if let propPtr = ev.data?.assumingMemoryBound(to: mpv_event_property.self) {
                        let prop = propPtr.pointee
                        let name = prop.name.map { String(cString: $0) } ?? ""
                        let val = Self.extractPropertyValue(prop)
                        DispatchQueue.main.async { [weak self] in
                            self?.handleGetPropertyReply(reqID: replyUserData, error: errorCode, name: name, value: val)
                        }
                    }
                case MPV_EVENT_COMMAND_REPLY:
                    var resultVal: MPVValue = .none
                    if let cmdPtr = ev.data?.assumingMemoryBound(to: mpv_event_command.self) {
                        resultVal = readMPVNode(cmdPtr.pointee.result)
                    }
                    DispatchQueue.main.async { [weak self] in
                        self?.handleCommandReply(reqID: replyUserData, error: errorCode, result: resultVal)
                    }
                default:
                    break
                }
            }
        }
    }

    private static func extractPropertyValue(_ prop: mpv_event_property) -> MPVValue {
        guard let data = prop.data else { return .none }
        switch prop.format {
        case MPV_FORMAT_NODE:
            return readMPVNode(data.assumingMemoryBound(to: mpv_node.self).pointee)
        case MPV_FORMAT_DOUBLE:
            return .double(data.assumingMemoryBound(to: Double.self).pointee)
        case MPV_FORMAT_INT64:
            return .int64(data.assumingMemoryBound(to: Int64.self).pointee)
        case MPV_FORMAT_FLAG:
            return .flag(data.assumingMemoryBound(to: CInt.self).pointee != 0)
        case MPV_FORMAT_STRING:
            if let cstr = data.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee {
                return .string(String(cString: cstr))
            }
            return .none
        default:
            return .none
        }
    }

    private func handleStartFile(entryID: Int64?) {
        guard !closing else { return }
        startedEntry = entryID
        loadedEntry = nil
    }

    private func handleFileLoaded() {
        guard !closing else { return }
        loadedEntry = startedEntry
        notifyLoadedIfReady()
    }

    private func notifyLoadedIfReady() {
        guard let selected = selectedEntry, loadedEntry == selected else { return }
        loadTimer?.invalidate()
        loadTimer = nil
        if let mpv = handle, let lib {
            for prop in Self.observedProperties {
                requestSeq += 1
                let reqID = requestSeq
                pendingRequests[reqID] = ("property:\(prop)", loadNumber)
                prop.withCString { cName in
                    _ = lib.mpv_get_property_async(mpv, reqID, cName, MPV_FORMAT_NODE)
                }
            }
        }
        delegate?.mpvLoaded()
    }

    private func handlePropertyChange(name: String, value: MPVValue) {
        guard !closing, let selected = selectedEntry, startedEntry == selected else { return }
        delegate?.mpvPropertyChanged(name, value: value)
    }

    private func handleGetPropertyReply(reqID: UInt64, error: CInt, name: String, value: MPVValue) {
        guard !closing, let req = pendingRequests.removeValue(forKey: reqID), req.generation == loadNumber else { return }
        guard error >= 0, let selected = selectedEntry, startedEntry == selected else { return }
        delegate?.mpvPropertyChanged(name, value: value)
    }

    private func handleCommandReply(reqID: UInt64, error: CInt, result: MPVValue) {
        guard !closing, let req = pendingRequests.removeValue(forKey: reqID), req.generation == loadNumber else { return }
        let ok = error >= 0
        if req.action == "load" {
            if ok, case .map(let dict) = result, let entry = dict["playlist_entry_id"]?.intValue {
                selectedEntry = Int64(entry)
                notifyLoadedIfReady()
            } else {
                fail("播放器未能打开这个地址，请重试。", canSwitch: true)
            }
        } else if req.action == "seek", !ok {
            delegate?.mpvSeekFailed("此次定位未成功，播放器仍可继续播放。")
        }
    }

    private func handleEndFile(entryID: Int64?, reason: mpv_end_file_reason?) {
        guard !closing else { return }
        if entryID == startedEntry {
            startedEntry = nil
            loadedEntry = nil
        }
        guard let entryID, entryID == selectedEntry else { return }
        selectedEntry = nil
        loadTimer?.invalidate()
        loadTimer = nil
        if reason == MPV_END_FILE_REASON_EOF {
            delegate?.mpvEnded()
        } else if reason == MPV_END_FILE_REASON_ERROR {
            fail("无法播放这个地址。请检查链接是否有效，或换一个地址重试。", canSwitch: true)
        }
    }

    private func fail(_ message: String, canSwitch: Bool) {
        loadTimer?.invalidate()
        loadTimer = nil
        loadNumber += 1
        selectedEntry = nil
        if !closing {
            delegate?.mpvFailed(message, canSwitch: canSwitch)
        }
    }
}
