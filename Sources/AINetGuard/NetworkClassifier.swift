import Foundation

enum NetworkClassifier {
    static func parseIPv4(_ ip: String) -> UInt32? {
        let clean = stripIPv6Scope(ip)
        let parts = clean.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var result: UInt32 = 0
        for part in parts {
            guard let byte = UInt32(part), byte <= 255 else { return nil }
            result = (result << 8) | byte
        }
        return result
    }

    static func stripIPv6Scope(_ ip: String) -> String {
        if let idx = ip.firstIndex(of: "%") {
            return String(ip[..<idx])
        }
        return ip
    }

    static func matchesCIDR(_ ip: UInt32, network: UInt32, prefixLength: Int) -> Bool {
        if prefixLength == 0 { return true }
        let mask: UInt32 = ~((1 << (32 - prefixLength)) - 1)
        return (ip & mask) == (network & mask)
    }

    static func ipv4(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> UInt32 {
        (UInt32(a) << 24) | (UInt32(b) << 16) | (UInt32(c) << 8) | UInt32(d)
    }

    static func isLoopback(_ ip: String) -> Bool {
        let clean = stripIPv6Scope(ip).lowercased()
        if clean == "::1" || clean == "localhost" { return true }
        if let v4 = parseIPv4(clean) {
            return matchesCIDR(v4, network: ipv4(127, 0, 0, 0), prefixLength: 8)
        }
        return false
    }

    static func isNoiseOrMulticast(_ ip: String) -> Bool {
        let clean = stripIPv6Scope(ip).lowercased()
        if clean.isEmpty || clean == "*" || clean == "::" { return true }
        if let v4 = parseIPv4(clean) {
            if matchesCIDR(v4, network: ipv4(0, 0, 0, 0), prefixLength: 8) { return true }
            if matchesCIDR(v4, network: ipv4(224, 0, 0, 0), prefixLength: 4) { return true }
            if matchesCIDR(v4, network: ipv4(240, 0, 0, 0), prefixLength: 4) { return true }
            if v4 == 0xFFFF_FFFF { return true }
            return false
        }
        if clean.hasPrefix("fe80:") || clean.hasPrefix("ff") {
            return true
        }
        return false
    }

    static func isFakeIP28(_ ip: String) -> Bool {
        guard let v4 = parseIPv4(ip) else { return false }
        return matchesCIDR(v4, network: ipv4(28, 0, 0, 0), prefixLength: 8)
    }

    static func isTailscaleCGNAT(_ ip: String) -> Bool {
        guard let v4 = parseIPv4(ip) else { return false }
        return matchesCIDR(v4, network: ipv4(100, 64, 0, 0), prefixLength: 10)
    }

    /// Clash / Mihomo / Surge / Stash / sing-box 默认的 fake-ip 段，也是 RFC 2544 基准测试保留段。
    static func isFakeIP198(_ ip: String) -> Bool {
        guard let v4 = parseIPv4(ip) else { return false }
        return matchesCIDR(v4, network: ipv4(198, 18, 0, 0), prefixLength: 15)
    }

    /// 私有地址段（RFC 1918 / 链路本地 / IPv6 ULA）。只在连接走物理网卡时用来区分“局域网”与“直连公网”。
    static func isPrivateOrATrustRange(_ ip: String) -> Bool {
        let clean = stripIPv6Scope(ip).lowercased()
        if let v4 = parseIPv4(clean) {
            return matchesCIDR(v4, network: ipv4(10, 0, 0, 0), prefixLength: 8)
                || matchesCIDR(v4, network: ipv4(172, 16, 0, 0), prefixLength: 12)
                || matchesCIDR(v4, network: ipv4(192, 168, 0, 0), prefixLength: 16)
                || matchesCIDR(v4, network: ipv4(169, 254, 0, 0), prefixLength: 16)
        }
        if clean.hasPrefix("fc") || clean.hasPrefix("fd") {
            return true
        }
        return false
    }

    // MARK: - 路由表解析

    /// 解析 `netstat -rn -f inet` 的 Destination 列：`default`、`1`、`2/7`、`128.0/1`、`10.74.17`、`8.8.8.8`。
    /// 省略的八位组补 0，没写前缀时按写出的八位组数推断（`10` = /8，`10.74.17` = /24）。
    static func parseRouteDestination(_ raw: String) -> IPv4Subnet? {
        let dest = raw.trimmingCharacters(in: .whitespaces)
        if dest == "default" { return IPv4Subnet(network: 0, prefixLength: 0) }
        let pieces = dest.split(separator: "/", maxSplits: 1).map(String.init)
        guard let addrPart = pieces.first, !addrPart.isEmpty else { return nil }
        let octets = addrPart.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(octets.count) else { return nil }
        var value: UInt32 = 0
        for i in 0..<4 {
            var byte: UInt32 = 0
            if i < octets.count {
                guard let b = UInt32(octets[i]), b <= 255 else { return nil }
                byte = b
            }
            value = (value << 8) | byte
        }
        let prefix: Int
        if pieces.count == 2 {
            guard let p = Int(pieces[1]), (0...32).contains(p) else { return nil }
            prefix = p
        } else {
            prefix = octets.count * 8
        }
        return IPv4Subnet(network: value, prefixLength: prefix)
    }

    /// 一组路由覆盖了多少 IPv4 地址空间（0…1）。重叠的路由按包含关系去重。
    static func ipv4Coverage(_ routes: [IPv4Subnet]) -> Double {
        let sorted = routes.sorted { $0.prefixLength < $1.prefixLength }
        var kept: [IPv4Subnet] = []
        for r in sorted where !kept.contains(where: { $0.contains(r.network) }) {
            kept.append(r)
        }
        let total = kept.reduce(0.0) { $0 + pow(2.0, Double(32 - $1.prefixLength)) }
        return min(1.0, total / pow(2.0, 32))
    }

    /// 隧道是否接管了默认出口：有非网卡作用域的 default，或拆分路由覆盖了至少 1/4 地址空间
    /// （Clash 的 0/1 + 128.0/1、Mihomo 的 1/8 … 128/1 都满足）。
    static func isFullTunnel(routes: [IPv4Subnet]) -> Bool {
        if routes.contains(where: { $0.prefixLength == 0 }) { return true }
        return ipv4Coverage(routes) >= 0.25
    }

    // MARK: - 连接分类

    static func classify(
        localIP: String,
        remoteIP: String,
        remotePort: Int,
        proxyHost: String,
        proxyPort: Int,
        tunnelHealth: TunnelHealth
    ) -> RouteKind? {
        let cleanLocal = stripIPv6Scope(localIP)
        let cleanRemote = stripIPv6Scope(remoteIP)

        if isNoiseOrMulticast(cleanRemote) {
            return nil
        }

        if isLoopback(cleanRemote) {
            if (cleanRemote == proxyHost || isLoopback(cleanRemote)) && remotePort == proxyPort {
                return .proxyLock
            }
            return .localIPC
        }

        // 主判断：本机地址是系统按路由表选出来的出口网卡地址，网卡角色就是这条连接真正走的路。
        if let role = tunnelHealth.localIPRoles[cleanLocal] {
            switch role {
            case .fullTunnel:
                return .shadowrocketTUN
            case .mesh:
                return .tailscale
            case .splitTunnel:
                return .aTrust
            case .physical:
                return classifyOverPhysical(remote: cleanRemote, tunnelHealth: tunnelHealth)
            }
        }

        // 兜底：本机地址对不上任何网卡（采集失败、地址刚变）时，退回按地址段推断。
        if tunnelHealth.shadowrocketIPs.contains(cleanLocal) || isFakeIP28(cleanRemote) || isFakeIP28(cleanLocal) {
            return .shadowrocketTUN
        }
        if tunnelHealth.shadowrocketTunnelUp && (isFakeIP198(cleanRemote) || isFakeIP198(cleanLocal)) {
            return .shadowrocketTUN
        }

        if tunnelHealth.aTrustIPs.contains(cleanLocal) {
            return .aTrust
        }

        if tunnelHealth.tailscaleIPs.contains(cleanLocal) || isTailscaleCGNAT(cleanRemote) || isTailscaleCGNAT(cleanLocal) {
            return .tailscale
        }

        if isPrivateOrATrustRange(cleanRemote) || isFakeIP198(cleanRemote) {
            return .aTrust
        }

        return .directLeak
    }

    /// 走物理网卡的连接：对端在本机子网或私有地址段里算局域网，其余都是直连公网。
    private static func classifyOverPhysical(remote: String, tunnelHealth: TunnelHealth) -> RouteKind {
        if let v4 = parseIPv4(remote) {
            if tunnelHealth.localSubnets.contains(where: { $0.contains(v4) }) {
                return .aTrust
            }
            // 198.18/15 是基准测试保留段，公网上不存在，走物理网卡时不会是外网。
            if isFakeIP198(remote) {
                return .aTrust
            }
        }
        if isPrivateOrATrustRange(remote) {
            return .aTrust
        }
        return .directLeak
    }

    /// Evaluates per-app geo-fence rules (`"JP"`, `"US,SG"`, `"!CN"`, and/or IP prefix).
    /// Returns nil if compliant or no rule configured; otherwise a human-readable violation reason.
    static func evaluateGeoFence(
        expectedCountries: String,
        expectedIPPrefix: String,
        actualIP: String?,
        actualCountry: String?
    ) -> String? {
        let ip = (actualIP ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let actual = (actualCountry ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !ip.isEmpty || !actual.isEmpty else { return nil }

        let countryTokens = expectedCountries
            .uppercased()
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "，" })
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        if !countryTokens.isEmpty {
            let blocked = countryTokens.filter { $0.hasPrefix("!") }.map { String($0.dropFirst()) }
            let allowed = countryTokens.filter { !$0.hasPrefix("!") }

            if blocked.contains(actual) && !actual.isEmpty {
                return "地区黑名单命中: \(actual) (禁止 \(blocked.joined(separator: ",")))"
            }
            if !allowed.isEmpty && !allowed.contains(actual) {
                return "地区不符: \(actual.isEmpty ? "?" : actual) ∉ [\(allowed.joined(separator: ","))]"
            }
        }

        let prefix = expectedIPPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prefix.isEmpty && !ip.isEmpty && !ip.hasPrefix(prefix) {
            return "IP 不符: \(ip) ≠ \(prefix)*"
        }

        return nil
    }

    /// Detects exact exit-IP drift (including same-country residential -> datacenter switches)
    /// when strict per-app exit-IP locking (`freezeOnExitIPChange`) is enabled.
    static func evaluateExitIPDrift(
        expectedExitIP: String,
        lastStableIP: String?,
        actualIP: String?,
        actualCountry: String?,
        strictLockEnabled: Bool
    ) -> String? {
        guard strictLockEnabled, let ip = actualIP, !ip.isEmpty else {
            return nil
        }

        let trimmedBaseline = expectedExitIP.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBaseline.isEmpty {
            if ip != trimmedBaseline {
                return "出口 IP 偏离基准：\(ip) (\(actualCountry ?? "?")) ≠ \(trimmedBaseline)"
            }
            return nil
        }

        if let prev = lastStableIP?.trimmingCharacters(in: .whitespacesAndNewlines),
           !prev.isEmpty,
           ip != prev {
            return "出口 IP 突变：\(prev) → \(ip) (\(actualCountry ?? "?"))"
        }

        return nil
    }

    // MARK: - WebRTC / STUN UDP Leak Detection

    static let webRTCStunTurnPorts: Set<Int> = [3478, 3479, 5349, 5350, 19302, 19303, 19305, 19307, 19309]
    static let stunMagicCookie: [UInt8] = [0x21, 0x12, 0xA4, 0x42]

    static func isWebRTCLeakConnection(proto: String, remotePort: Int, routeKind: RouteKind) -> Bool {
        guard routeKind == .directLeak else { return false }
        if webRTCStunTurnPorts.contains(remotePort) { return true }
        if proto.uppercased() == "UDP" && remotePort != 53 && remotePort != 123 { return true }
        return false
    }

    static func buildSTUNBindingRequest(transactionId: Data) -> Data {
        var packet = Data()
        packet.append(contentsOf: [0x00, 0x01]) // Binding Request
        packet.append(contentsOf: [0x00, 0x00]) // Length: 0
        packet.append(contentsOf: stunMagicCookie)
        if transactionId.count >= 12 {
            packet.append(transactionId.prefix(12))
        } else {
            packet.append(transactionId)
            packet.append(contentsOf: repeatElement(UInt8(0), count: 12 - transactionId.count))
        }
        return packet
    }

    static func parseSTUNBindingResponse(_ data: Data, expectedTransactionId: Data) -> String? {
        guard data.count >= 20 else { return nil }
        let bytes = [UInt8](data)
        // Binding Success Response (0x0101) + Magic Cookie
        guard bytes[0] == 0x01, bytes[1] == 0x01,
              bytes[4] == stunMagicCookie[0],
              bytes[5] == stunMagicCookie[1],
              bytes[6] == stunMagicCookie[2],
              bytes[7] == stunMagicCookie[3] else {
            return nil
        }
        if expectedTransactionId.count >= 12 {
            let txBytes = [UInt8](expectedTransactionId.prefix(12))
            guard Array(bytes[8..<20]) == txBytes else { return nil }
        }

        let msgLen = (Int(bytes[2]) << 8) | Int(bytes[3])
        let endIdx = min(bytes.count, 20 + msgLen)
        var offset = 20
        var fallbackIP: String? = nil

        while offset + 4 <= endIdx {
            let attrType = (Int(bytes[offset]) << 8) | Int(bytes[offset + 1])
            let attrLen = (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
            let valStart = offset + 4
            let valEnd = valStart + attrLen
            guard valEnd <= endIdx else { break }

            // 0x0020 = XOR-MAPPED-ADDRESS, 0x0001 = MAPPED-ADDRESS
            if (attrType == 0x0020 || attrType == 0x0001), attrLen >= 8 {
                let family = bytes[valStart + 1]
                if family == 0x01 { // IPv4
                    if attrType == 0x0020 {
                        let b0 = bytes[valStart + 4] ^ stunMagicCookie[0]
                        let b1 = bytes[valStart + 5] ^ stunMagicCookie[1]
                        let b2 = bytes[valStart + 6] ^ stunMagicCookie[2]
                        let b3 = bytes[valStart + 7] ^ stunMagicCookie[3]
                        return "\(b0).\(b1).\(b2).\(b3)"
                    } else if fallbackIP == nil {
                        fallbackIP = "\(bytes[valStart + 4]).\(bytes[valStart + 5]).\(bytes[valStart + 6]).\(bytes[valStart + 7])"
                    }
                }
            }

            let paddedLen = (attrLen + 3) & ~3
            offset = valStart + paddedLen
        }
        return fallbackIP
    }
}
