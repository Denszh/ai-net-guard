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

    static func isPrivateOrATrustRange(_ ip: String) -> Bool {
        let clean = stripIPv6Scope(ip).lowercased()
        if let v4 = parseIPv4(clean) {
            return matchesCIDR(v4, network: ipv4(10, 0, 0, 0), prefixLength: 8)
                || matchesCIDR(v4, network: ipv4(172, 16, 0, 0), prefixLength: 12)
                || matchesCIDR(v4, network: ipv4(192, 168, 0, 0), prefixLength: 16)
                || matchesCIDR(v4, network: ipv4(198, 18, 0, 0), prefixLength: 15)
                || matchesCIDR(v4, network: ipv4(169, 254, 0, 0), prefixLength: 16)
        }
        if clean.hasPrefix("fc") || clean.hasPrefix("fd") {
            return true
        }
        return false
    }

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

        if tunnelHealth.shadowrocketIPs.contains(cleanLocal) || isFakeIP28(cleanRemote) || isFakeIP28(cleanLocal) {
            return .shadowrocketTUN
        }

        if tunnelHealth.aTrustIPs.contains(cleanLocal) {
            return .aTrust
        }

        if tunnelHealth.tailscaleIPs.contains(cleanLocal) || isTailscaleCGNAT(cleanRemote) || isTailscaleCGNAT(cleanLocal) {
            return .tailscale
        }

        if isPrivateOrATrustRange(cleanRemote) {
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
        guard let ip = actualIP, !ip.isEmpty else { return nil }

        let countryTokens = expectedCountries
            .uppercased()
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "，" })
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        if !countryTokens.isEmpty {
            let actual = (actualCountry ?? "").uppercased()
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
        if !prefix.isEmpty && !ip.hasPrefix(prefix) {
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
}
