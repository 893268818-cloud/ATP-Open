import Darwin
import Foundation
import Network

/// 局域网 SMB 设备发现：
/// 并行运行 Bonjour `_smb._tcp` 发现 + `/24` 子网 TCP 445 快速扫描 + UDP 137 NetBIOS 设备名解析，
/// 确保像雷克沙时光机 M1（`LEXAR_M1_9B88`）这类不发 mDNS 广播的设备也能被 Apple TV 自动发现。
enum NASDiscovery {
    static func discoverHosts(timeoutSeconds: Double = 3.2) async -> [DiscoveredNASHost] {
        async let bonjourHosts = discoverViaBonjour(timeoutSeconds: timeoutSeconds)
        async let activeHosts = discoverViaActiveSMBScan()

        let (bonjour, active) = await (bonjourHosts, activeHosts)
        var merged: [String: DiscoveredNASHost] = [:]
        for host in active {
            merged[host.host] = host
        }
        for host in bonjour {
            if let existing = merged[host.host] {
                if existing.displayName == existing.host && !host.displayName.isEmpty {
                    merged[host.host] = host
                }
            } else {
                merged[host.host] = host
            }
        }
        return merged.values.sorted { lhs, rhs in
            let lLexar = lhs.displayName.localizedCaseInsensitiveContains("lexar")
            let rLexar = rhs.displayName.localizedCaseInsensitiveContains("lexar")
            if lLexar != rLexar { return lLexar }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }

    // MARK: - Bonjour `_smb._tcp`

    private static func discoverViaBonjour(timeoutSeconds: Double) async -> [DiscoveredNASHost] {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "app.atp.nas.bonjour")
            let browser = NWBrowser(for: .bonjour(type: "_smb._tcp", domain: nil), using: .tcp)
            var found: [DiscoveredNASHost] = []
            var finished = false

            func finish() {
                guard !finished else { return }
                finished = true
                browser.cancel()
                continuation.resume(returning: found)
            }

            browser.browseResultsChangedHandler = { results, _ in
                for result in results {
                    if case .service(let name, _, _, _) = result.endpoint {
                        let hostCandidate = "\(name).local"
                        if !found.contains(where: { $0.displayName == name }) {
                            found.append(DiscoveredNASHost(
                                host: hostCandidate,
                                displayName: name,
                                port: 445,
                                discoverySource: "Bonjour"
                            ))
                        }
                    }
                }
            }
            browser.stateUpdateHandler = { state in
                if case .failed = state { finish() }
            }
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                finish()
            }
        }
    }

    // MARK: - Active Subnet TCP 445 + NetBIOS Name Query

    private static func discoverViaActiveSMBScan() async -> [DiscoveredNASHost] {
        guard let (localIP, prefix) = localIPv4Subnet() else { return [] }
        let candidates = (1...254).map { "\(prefix).\($0)" }.filter { $0 != localIP }

        return await withTaskGroup(of: DiscoveredNASHost?.self) { group in
            var results: [DiscoveredNASHost] = []
            var iterator = candidates.makeIterator()
            let maxConcurrent = 48

            func enqueueNext() {
                if let ip = iterator.next() {
                    group.addTask {
                        guard probeTCPPort(ip: ip, port: 445, timeoutMs: 420) else { return nil }
                        let nbName = queryNetBIOSName(ip: ip, timeoutMs: 350)
                        let display = (nbName?.isEmpty == false) ? nbName! : ip
                        return DiscoveredNASHost(
                            host: ip,
                            displayName: display,
                            port: 445,
                            discoverySource: "局域网扫描"
                        )
                    }
                }
            }

            for _ in 0..<maxConcurrent { enqueueNext() }
            while let item = await group.next() {
                if let item { results.append(item) }
                enqueueNext()
            }
            return results
        }
    }

    static func localIPv4Subnet() -> (localIP: String, prefix: String)? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var fallback: (String, String)?
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: current.pointee.ifa_name)
                var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: hostBuf)
                    let parts = ip.split(separator: ".")
                    if parts.count == 4, (ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.")) {
                        let prefix = "\(parts[0]).\(parts[1]).\(parts[2])"
                        if name == "en0" || name == "en1" {
                            return (ip, prefix)
                        }
                        if fallback == nil {
                            fallback = (ip, prefix)
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return fallback
    }

    private static func probeTCPPort(ip: String, port: UInt16, timeoutMs: Int32) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        let origFlags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, origFlags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return false }

        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result == 0 { return true }
        guard errno == EINPROGRESS else { return false }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let ready = poll(&pfd, 1, timeoutMs)
        guard ready > 0, (pfd.revents & Int16(POLLOUT)) != 0 else { return false }

        var sockErr: Int32 = 0
        var errLen = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &sockErr, &errLen)
        return sockErr == 0
    }

    /// 发送标准 NetBIOS NBSTAT (`*`) UDP 137 查询包以解析主机名（例如 `LEXAR_M1_9B88`）。
    static func queryNetBIOSName(ip: String, timeoutMs: Int32 = 350) -> String? {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var tv = timeval(tv_sec: 0, tv_usec: timeoutMs * 1000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(137).bigEndian
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return nil }

        // 50-byte standard NetBIOS Node Status Request for wildcard "*"
        let packet: [UInt8] = [
            0xA2, 0x48, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x20, 0x43, 0x4B, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41,
            0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41,
            0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x00,
            0x00, 0x21, 0x00, 0x01
        ]

        let sent = packet.withUnsafeBytes { bytes in
            withUnsafePointer(to: &addr) { addrPtr in
                addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    sendto(fd, bytes.baseAddress, bytes.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent == packet.count else { return nil }

        var buf = [UInt8](repeating: 0, count: 512)
        let received = recv(fd, &buf, buf.count, 0)
        // Header(12) + Name(34) + Type(2) + Class(2) + TTL(4) + RDLen(2) + NumNames(1) = 57
        guard received > 57 else { return nil }
        let numNames = Int(buf[56])
        var offset = 57
        for _ in 0..<numNames {
            guard offset + 18 <= received else { break }
            let suffix = buf[offset + 15]
            let flags = (UInt16(buf[offset + 16]) << 8) | UInt16(buf[offset + 17])
            let isGroup = (flags & 0x8000) != 0
            // 0x00 (Workstation) or 0x20 (File Server Service) unique name
            if !isGroup && (suffix == 0x20 || suffix == 0x00) {
                let rawName = Data(buf[offset..<(offset + 15)])
                if let name = String(data: rawName, encoding: .ascii)?
                    .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)),
                   !name.isEmpty {
                    return name
                }
            }
            offset += 18
        }
        return nil
    }
}
