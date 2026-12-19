import Foundation

/// 将原生外壳关键运行日志（多路优选、去广告、跑马灯、异常诊断）追加写入 app.log（不记录任何令牌或密钥）。
enum ATPLog {
    private static let queue = DispatchQueue(label: "app.atp.log")
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    private static var logURL: URL {
        if let dir = ProcessInfo.processInfo.environment["ATP_DATA_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir).appendingPathComponent("app.log")
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ATP/app.log")
    }

    static func info(_ message: String) {
        write(level: "INFO", message: message)
    }

    static func warn(_ message: String) {
        write(level: "WARNING", message: message)
    }

    private static func write(level: String, message: String) {
        let stamp = formatter.string(from: Date())
        let line = "\(stamp) \(level) hls.native \(message)\n"
        queue.async {
            let url = logURL
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let data = line.data(using: .utf8) else { return }
            if FileManager.default.fileExists(atPath: url.path),
               let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
    }
}
