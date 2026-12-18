import Foundation

/// 播放器本地偏好设置，首次启动时自动兼容迁移旧版 Qt `player.ini`。
public final class PlayerSettings {
    private let defaults: UserDefaults
    private let prefix: String

    public init(defaults: UserDefaults = .standard, prefix: String = "atp.", legacyIniURL: URL? = nil) {
        self.defaults = defaults
        self.prefix = prefix
        migrateLegacyIniIfNeeded(url: legacyIniURL ?? Self.defaultLegacyIniURL())
    }

    public static func defaultLegacyIniURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ATP/player.ini")
    }

    public var volume: Int {
        get {
            if defaults.object(forKey: key("volume")) == nil { return 50 }
            return max(0, min(100, defaults.integer(forKey: key("volume"))))
        }
        set {
            defaults.set(max(0, min(100, newValue)), forKey: key("volume"))
        }
    }

    public var muted: Bool {
        get { defaults.bool(forKey: key("muted")) }
        set { defaults.set(newValue, forKey: key("muted")) }
    }

    public var autoLine: Bool {
        get {
            if defaults.object(forKey: key("auto_line")) == nil { return true }
            return defaults.bool(forKey: key("auto_line"))
        }
        set { defaults.set(newValue, forKey: key("auto_line")) }
    }

    public var skipAds: Bool {
        get {
            if defaults.object(forKey: key("skip_ads")) == nil { return true }
            return defaults.bool(forKey: key("skip_ads"))
        }
        set { defaults.set(newValue, forKey: key("skip_ads")) }
    }

    public var marqueeMode: String {
        get { MarqueeModes.normalize(defaults.string(forKey: key("marquee_mode"))) }
        set { defaults.set(MarqueeModes.normalize(newValue), forKey: key("marquee_mode")) }
    }

    private func key(_ name: String) -> String { prefix + name }

    private func migrateLegacyIniIfNeeded(url: URL) {
        guard !defaults.bool(forKey: key("migrated_legacy_ini")) else { return }
        defer { defaults.set(true, forKey: key("migrated_legacy_ini")) }
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return }
        let parsed = Self.parseLegacyIni(content)
        if let v = parsed["player/volume"].flatMap(Int.init) {
            defaults.set(max(0, min(100, v)), forKey: key("volume"))
        }
        if let m = parsed["player/muted"].flatMap(Self.parseBool) {
            defaults.set(m, forKey: key("muted"))
        }
        if let a = parsed["online/auto_line"].flatMap(Self.parseBool) {
            defaults.set(a, forKey: key("auto_line"))
        }
        if let s = parsed["online/skip_ads"].flatMap(Self.parseBool) {
            defaults.set(s, forKey: key("skip_ads"))
        }
        if let mode = parsed["player/marquee_mode"] {
            defaults.set(MarqueeModes.normalize(mode), forKey: key("marquee_mode"))
        }
    }

    public static func parseLegacyIni(_ content: String) -> [String: String] {
        var result: [String: String] = [:]
        var section = ""
        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                section = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            var v = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if v.hasPrefix("\"") && v.hasSuffix("\"") && v.count >= 2 {
                v = String(v.dropFirst().dropLast())
            }
            let fullKey = section.isEmpty ? k : "\(section)/\(k)"
            result[fullKey] = v
        }
        return result
    }

    private static func parseBool(_ raw: String) -> Bool? {
        switch raw.lowercased() {
        case "true", "1", "yes": return true
        case "false", "0", "no": return false
        default: return nil
        }
    }
}
