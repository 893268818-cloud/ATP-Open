import ATPCore
import Foundation
import Security

enum BackendError: LocalizedError {
    case helperNotFound
    case startupFailed(String)
    case apiError(String)

    var errorDescription: String? {
        switch self {
        case .helperNotFound:
            return "找不到片库后台服务组件（atp-server）。"
        case .startupFailed(let msg):
            return msg
        case .apiError(let msg):
            return msg
        }
    }
}

/// 管理本机无界面 Python 后端进程（127.0.0.1 随机端口 + Bearer Token）并提供异步 API 客户端。
final class BackendProcess {
    let token: String
    private(set) var port: Int = 0
    private(set) var baseURL: URL!

    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private let session: URLSession
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init() {
        self.token = Self.generateToken()
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:] // 本机请求绝不走系统代理
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        self.session = URLSession(configuration: config)
    }

    deinit {
        stop()
    }

    func start() async throws {
        let (executableURL, arguments, workingDir) = try locateBackend()
        let proc = Process()
        proc.executableURL = executableURL
        proc.arguments = arguments
        if let workingDir {
            proc.currentDirectoryURL = workingDir
        }

        var env = ProcessInfo.processInfo.environment
        env["HLS_TOKEN"] = token
        env["ATP_WATCH_STDIN"] = "1"
        if env["ATP_DATA_DIR"] == nil {
            let dataDir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/ATP")
            env["ATP_DATA_DIR"] = dataDir.path
            env["HLS_DATA_DIR"] = dataDir.path
        } else if env["HLS_DATA_DIR"] == nil {
            env["HLS_DATA_DIR"] = env["ATP_DATA_DIR"]
        }
        proc.environment = env

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        self.stdinPipe = inPipe
        self.stdoutPipe = outPipe
        self.process = proc

        try proc.run()

        // 在后台阻塞读取第一行 JSON 握手（{"port": ..., "pid": ...}）
        let handshake: [String: Any] = try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let handle = outPipe.fileHandleForReading
                var buffer = Data()
                let deadline = Date().addingTimeInterval(15)
                while Date() < deadline {
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        break
                    }
                    buffer.append(chunk)
                    if let nl = buffer.firstIndex(of: 0x0A) {
                        let lineData = buffer.subdata(in: 0..<nl)
                        if let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                           obj["port"] is Int {
                            cont.resume(returning: obj)
                            return
                        }
                    }
                }
                let errData = errPipe.fileHandleForReading.availableData
                let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let msg = errText.isEmpty ? "片库后台服务启动超时，请查看 app.log。" : "片库后台服务启动失败：\(errText.prefix(240))"
                cont.resume(throwing: BackendError.startupFailed(msg))
            }
        }

        guard let listeningPort = handshake["port"] as? Int, listeningPort > 0 else {
            throw BackendError.startupFailed("片库后台服务返回了无效端口。")
        }
        self.port = listeningPort
        self.baseURL = URL(string: "http://127.0.0.1:\(listeningPort)")!

        // 排空后续标准输出与错误输出，避免缓冲区写满阻塞子进程
        outPipe.fileHandleForReading.readabilityHandler = { h in _ = h.availableData }
        errPipe.fileHandleForReading.readabilityHandler = { h in _ = h.availableData }
    }

    func stop() {
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        if let pipe = stdinPipe {
            try? pipe.fileHandleForWriting.close()
            stdinPipe = nil
        }
        guard let proc = process else { return }
        process = nil
        if proc.isRunning {
            proc.terminate()
            let deadline = Date().addingTimeInterval(1.5)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.03)
            }
            if proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
        }
    }

    private func locateBackend() throws -> (URL, [String], URL?) {
        let fm = FileManager.default
        if let override = ProcessInfo.processInfo.environment["ATP_SERVER_BIN"], !override.isEmpty,
           fm.isExecutableFile(atPath: override) {
            let url = URL(fileURLWithPath: override)
            return (url, [], url.deletingLastPathComponent())
        }
        if let resURL = Bundle.main.resourceURL {
            let bundled = resURL.appendingPathComponent("atp-server/atp-server")
            if fm.isExecutableFile(atPath: bundled.path) {
                return (bundled, [], bundled.deletingLastPathComponent())
            }
        }
        // 开发模式回退：从当前目录或可执行文件向上查找仓库根目录
        let searchRoots = [
            URL(fileURLWithPath: fm.currentDirectoryPath),
            Bundle.main.bundleURL,
            Bundle.main.executableURL?.deletingLastPathComponent(),
        ].compactMap { $0 }

        for start in searchRoots {
            var dir = start
            for _ in 0..<6 {
                let helper = dir.appendingPathComponent("server_helper.py")
                let venvPy = dir.appendingPathComponent(".venv/bin/python")
                if fm.fileExists(atPath: helper.path) && fm.isExecutableFile(atPath: venvPy.path) {
                    return (venvPy, [helper.path], dir)
                }
                let parent = dir.deletingLastPathComponent()
                if parent.path == dir.path { break }
                dir = parent
            }
        }
        throw BackendError.helperNotFound
    }

    private static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - HTTP 辅助

    private func requestData(
        method: String,
        path: String,
        body: Data? = nil,
        timeout: TimeInterval = 10
    ) async throws -> Data {
        guard let baseURL else {
            throw BackendError.apiError("片库服务尚未就绪。")
        }
        let url = URL(string: path, relativeTo: baseURL) ?? baseURL.appendingPathComponent(path)
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw BackendError.apiError("片库服务没有响应，请重试。")
        }
        guard let http = response as? HTTPURLResponse else {
            throw BackendError.apiError("片库服务返回了无效响应。")
        }
        guard (200...299).contains(http.statusCode) else {
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let detail = obj["detail"] as? String {
                throw BackendError.apiError(detail)
            }
            throw BackendError.apiError("片库服务出错（\(http.statusCode)）。")
        }
        return data
    }

    private func requestJSON<T: Decodable>(
        method: String,
        path: String,
        bodyObj: [String: Any]? = nil,
        timeout: TimeInterval = 10
    ) async throws -> T {
        let body = try bodyObj.map { try JSONSerialization.data(withJSONObject: $0) }
        let data = try await requestData(method: method, path: path, body: body, timeout: timeout)
        return try decoder.decode(T.self, from: data)
    }

    // MARK: - 业务接口封装

    func fetchEpisode(id: Int) async throws -> EpisodeInfo {
        try await requestJSON(method: "GET", path: "/api/episodes/\(id)")
    }

    func fetchPlaybackTitle(ref: String) async throws -> OnlineDetailsPayload {
        let encoded = ref.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ref
        return try await requestJSON(method: "GET", path: "/api/desktop/playback-title/\(encoded)")
    }

    func extractMedia(html: String) async throws -> String {
        struct ExtractResp: Decodable { let url: String }
        let resp: ExtractResp = try await requestJSON(
            method: "POST",
            path: "/api/desktop/extract-media",
            bodyObj: ["html": html],
            timeout: 8
        )
        return resp.url
    }

    func probeStream(
        url: String,
        skipAds: Bool,
        forcedVariantURL: String = "",
        isPreferred: Bool = false,
        hasPending4KHint: Bool = false,
        registerClean: Bool = true
    ) async throws -> ProbeStreamResponse {
        try await requestJSON(
            method: "POST",
            path: "/api/desktop/probe-stream",
            bodyObj: [
                "url": url,
                "skip_ads": skipAds,
                "forced_variant_url": forcedVariantURL,
                "is_preferred": isPreferred,
                "has_pending_4k_hint": hasPending4KHint,
                "register_clean": registerClean,
            ],
            timeout: 12
        )
    }

    func detectMarquee(
        rgbData: Data,
        width: Int,
        height: Int,
        stride: Int,
        mode: String,
        osdDims: OSDDimensions?
    ) async throws -> MarqueeDetectResponse {
        var payload: [String: Any] = [
            "width": width,
            "height": height,
            "stride": stride,
            "rgb_base64": rgbData.base64EncodedString(),
            "mode": mode,
        ]
        if let d = osdDims {
            payload["osd_dims"] = ["w": d.w, "h": d.h, "ml": d.ml, "mr": d.mr, "mt": d.mt, "mb": d.mb]
        }
        return try await requestJSON(
            method: "POST",
            path: "/api/desktop/marquee-detect",
            bodyObj: payload,
            timeout: 5
        )
    }

    func computeMarqueeAction(
        mode: String,
        detection: MarqueeDetectionPayload?,
        osdDims: OSDDimensions?
    ) async throws -> MarqueeActionPayload {
        var payload: [String: Any] = [
            "mode": mode,
            "detected": detection?.detected ?? false,
            "top_pct": detection?.topPct ?? 0.0,
            "bottom_pct": detection?.bottomPct ?? 0.0,
            "has_bottom_bar": detection?.hasBottomBar ?? false,
        ]
        if let d = osdDims {
            payload["osd_dims"] = ["w": d.w, "h": d.h, "ml": d.ml, "mr": d.mr, "mt": d.mt, "mb": d.mb]
        }
        return try await requestJSON(
            method: "POST",
            path: "/api/desktop/marquee-action",
            bodyObj: payload,
            timeout: 5
        )
    }

    func queryResume(key: String, previousKeys: [String]) async -> Double {
        struct Resp: Decodable { let seconds: Double }
        do {
            let res: Resp = try await requestJSON(
                method: "POST",
                path: "/api/desktop/resume/query",
                bodyObj: ["key": key, "previous_keys": previousKeys],
                timeout: 4
            )
            return max(0, res.seconds)
        } catch {
            return 0
        }
    }

    func saveResume(key: String, seconds: Double) async {
        guard seconds.isFinite, seconds >= 0 else { return }
        let body = try? JSONSerialization.data(withJSONObject: ["key": key, "seconds": seconds])
        _ = try? await requestData(method: "PUT", path: "/api/desktop/resume", body: body, timeout: 4)
    }

    func reportEpisodeProgress(episodeID: Int, seconds: Double, duration: Double?) async {
        var payload: [String: Any] = ["seconds": max(0, seconds)]
        if let duration, duration.isFinite, duration > 0 {
            payload["duration"] = duration
        }
        let body = try? JSONSerialization.data(withJSONObject: payload)
        _ = try? await requestData(method: "PUT", path: "/api/episodes/\(episodeID)/progress", body: body, timeout: 4)
    }

    func reportOnlineHistory(
        workID: String,
        name: String,
        poster: String,
        lineID: String,
        episodeLabel: String,
        progressKey: String,
        seconds: Double,
        duration: Double?
    ) async {
        var payload: [String: Any] = [
            "work_id": workID,
            "name": name,
            "poster": poster,
            "line_id": lineID,
            "episode_label": episodeLabel.isEmpty ? "正片" : episodeLabel,
            "progress_key": progressKey,
            "seconds": max(0, seconds),
        ]
        if let duration, duration.isFinite, duration > 0 {
            payload["duration"] = duration
        }
        let body = try? JSONSerialization.data(withJSONObject: payload)
        _ = try? await requestData(method: "PUT", path: "/api/online/history", body: body, timeout: 4)
    }

    func addSource(path: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["path": path])
        _ = try await requestData(method: "POST", path: "/api/sources", body: body, timeout: 8)
    }

    func clearCleanPlaylists() async {
        _ = try? await requestData(method: "POST", path: "/api/desktop/clear-clean-playlists", body: nil, timeout: 4)
    }

    func absoluteURL(forCleanPath path: String) -> String {
        guard !path.isEmpty, let baseURL else { return "" }
        return URL(string: path, relativeTo: baseURL)?.absoluteString ?? ""
    }
}
