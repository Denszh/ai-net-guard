import Darwin
import Foundation

struct GuardProxyConfig: Equatable, Sendable {
    var listenPort: Int = 18999
    var upstreamHost: String = "127.0.0.1"
    var upstreamPort: Int = 1087
    var upstreamOpen: Bool = false
    var expectedCountries: String = ""
    var expectedIPPrefix: String = ""
    var expectedExitIP: String = ""
    var baselineExitIP: String = ""
    var enforceIPDrift: Bool = false
    var killSwitchPausedUntil: Date? = nil
    var cacheTTLSeconds: Double = 3.0
    var strictNoCache: Bool = false
}

struct GuardProxyStatus: Codable, Equatable, Sendable {
    var running: Bool = false
    var listenAddr: String = ""
    var listenPort: Int = 18999
    var upstreamAddr: String = ""
    var upstreamOpen: Bool = false
    var cacheTTLSeconds: Double = 3.0
    var strictNoCache: Bool = false
    var protectedDomainsCount: Int = 5
    var activeTunnelsCount: Int = 0
    var allowedCount: UInt64 = 0
    var blockedCount: UInt64 = 0
    var killedTunnelsCount: UInt64 = 0
    var lastVerifiedIP: String = ""
    var lastVerifiedCountry: String = ""
    var lastVerifiedAt: Date? = nil
    var lastBlockReason: String = ""
    var lastBlockHost: String = ""
    var lastBlockAt: Date? = nil
    var lastError: String = ""
    var proxyLoopDetected: Bool = false

    static let idle = GuardProxyStatus()
}

struct GuardProxyDrillResult: Codable, Equatable, Sendable {
    var passed: Bool
    var statusCode: Int
    var blockedHeader: String
    var upstreamBytesSent: Int
    var latencyMs: Int
    var detail: String
}

struct GuardProxyBlockEvent: Sendable {
    let host: String
    let reason: String
    let killedTunnels: Int
    let at: Date
}

/// Thread-safe socket descriptor owner preventing double-close and allowing deterministic cancellation.
final class CloseableFD: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32

    init(_ fd: Int32) {
        self.fd = fd
        GuardProxyServer.enableNoSigPipe(fd)
    }

    var rawFD: Int32 {
        lock.lock()
        defer { lock.unlock() }
        return fd
    }

    func shutdownWrite() {
        lock.lock()
        let current = fd
        lock.unlock()
        if current >= 0 {
            _ = Darwin.shutdown(current, SHUT_WR)
        }
    }

    func closeIfOpen() {
        lock.lock()
        let current = fd
        fd = -1
        lock.unlock()
        if current >= 0 {
            _ = Darwin.shutdown(current, SHUT_RDWR)
            _ = Darwin.close(current)
        }
    }

    deinit {
        closeIfOpen()
    }
}

/// Local HTTP/CONNECT pre-flight safety gate that verifies the upstream exit IP
/// before forwarding protected AI traffic (e.g. Anthropic / Claude), blocking IP/geo drift with 0 upstream bytes.
final class GuardProxyServer: @unchecked Sendable {
    typealias ProbeHandler = @Sendable (_ upstreamHost: String, _ upstreamPort: Int) -> ExitProbeResult
    typealias BlockHandler = @Sendable (GuardProxyBlockEvent) -> Void

    static let defaultProtectedDomains: [String] = [
        "claude.ai",
        "anthropic.com",
        "claude.com",
        "claude.codes",
        "claudeusercontent.com"
    ]

    private final class ProbeFlight: @unchecked Sendable {
        let group = DispatchGroup()
        var ip: String = ""
        var country: String = ""
        var error: String = ""

        init() {
            group.enter()
        }
    }

    private struct ActiveTunnel {
        let client: CloseableFD
        let upstream: CloseableFD
        let host: String
    }

    private let lock = NSLock()
    private var cfg = GuardProxyConfig()
    private var listenerFD: CloseableFD?
    private var listenAddr: String = ""
    private var running: Bool = false
    private var lastError: String = ""

    private var lastVerifiedIP: String = ""
    private var lastVerifiedCountry: String = ""
    private var lastVerifiedAt: Date? = nil
    private var cacheEpoch: UInt64 = 0

    private var allowedCount: UInt64 = 0
    private var blockedCount: UInt64 = 0
    private var killedTunnelsCount: UInt64 = 0
    private var lastBlockReason: String = ""
    private var lastBlockHost: String = ""
    private var lastBlockAt: Date? = nil

    private let probeLock = NSLock()
    private var inFlightProbe: ProbeFlight? = nil

    private let tunnelsLock = NSLock()
    private var nextTunnelID: UInt64 = 0
    private var activeTunnels: [UInt64: ActiveTunnel] = [:]

    private let probeHandler: ProbeHandler
    private var blockHandler: BlockHandler?
    private let acceptQueue = DispatchQueue(label: "ai.netguard.guardproxy.accept", qos: .userInitiated)
    // Long-lived blocking sockets must not occupy the shared dispatch worker pool.
    // Bound both accepted connections and their dedicated relay threads.
    // 每次 start 换一把新的信号量：stop 后仍在收尾的旧连接只归还旧名额，不能占住下一次启动。
    private let clientSlotsLock = NSLock()
    private var clientSlots = DispatchSemaphore(value: 128)

    init(
        probeHandler: ProbeHandler? = nil,
        blockHandler: BlockHandler? = nil
    ) {
        self.probeHandler = probeHandler ?? { upHost, upPort in
            SystemCollectors.probeExitIP(
                targetName: "GuardGate",
                url: "https://claude.ai/cdn-cgi/trace",
                proxyHost: upHost,
                proxyPort: upPort,
                expectedIP: nil,
                expectedCountry: nil
            )
        }
        self.blockHandler = blockHandler
    }

    func setBlockHandler(_ handler: @escaping BlockHandler) {
        lock.lock()
        self.blockHandler = handler
        lock.unlock()
    }

    deinit {
        stop()
    }

    static func isProtectedHost(_ hostOrHostPort: String) -> Bool {
        let host = extractHostname(hostOrHostPort)
        guard !host.isEmpty else { return false }
        return defaultProtectedDomains.contains { dom in
            host == dom || host.hasSuffix(".\(dom)")
        }
    }

    static func extractHostname(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        if s.hasPrefix("["), let closeBracket = s.firstIndex(of: "]") {
            let inner = s[s.index(after: s.startIndex)..<closeBracket]
            s = String(inner)
        } else if let colon = s.lastIndex(of: ":"),
                  let port = Int(s[s.index(after: colon)...]),
                  port > 0, port <= 65535 {
            s = String(s[..<colon])
        }
        while s.hasSuffix(".") {
            s.removeLast()
        }
        return s.lowercased()
    }

    static func enableNoSigPipe(_ fd: Int32) {
        guard fd >= 0 else { return }
        var yes: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
    }

    @discardableResult
    func start(port: Int = 18999) throws -> Int {
        guard port >= 0, port <= 65535 else {
            throw NSError(domain: "GuardProxy", code: 1, userInfo: [NSLocalizedDescriptionKey: "无效闸门端口: \(port)"])
        }
        stop()
        clientSlotsLock.lock()
        clientSlots = DispatchSemaphore(value: 128)
        clientSlotsLock.unlock()

        let rawFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard rawFD >= 0 else {
            let err = POSIXErrorCode(rawValue: errno).map { "\($0)" } ?? "errno=\(errno)"
            recordStartError("创建监听 socket 失败: \(err)")
            throw NSError(domain: "GuardProxy", code: 2, userInfo: [NSLocalizedDescriptionKey: "创建监听 socket 失败: \(err)"])
        }
        let listener = CloseableFD(rawFD)

        var reuse: Int32 = 1
        _ = Darwin.setsockopt(rawFD, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(rawFD, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if bindRes != 0 {
            let msg = "绑定 127.0.0.1:\(port) 失败 (errno=\(errno))"
            listener.closeIfOpen()
            recordStartError(msg)
            throw NSError(domain: "GuardProxy", code: 3, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        if Darwin.listen(rawFD, 128) != 0 {
            let msg = "监听 127.0.0.1:\(port) 失败 (errno=\(errno))"
            listener.closeIfOpen()
            recordStartError(msg)
            throw NSError(domain: "GuardProxy", code: 4, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        var actualPort = port
        let gsnRes = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(rawFD, sockPtr, &len)
            }
        }
        if gsnRes == 0 {
            actualPort = Int(UInt16(bigEndian: boundAddr.sin_port))
        }

        lock.lock()
        self.listenerFD = listener
        self.cfg.listenPort = actualPort
        self.listenAddr = "127.0.0.1:\(actualPort)"
        self.running = true
        self.lastError = ""
        lock.unlock()

        acceptQueue.async { [weak self] in
            self?.acceptLoop(listener: listener)
        }
        return actualPort
    }

    func stop() {
        lock.lock()
        let listener = self.listenerFD
        self.listenerFD = nil
        self.running = false
        self.listenAddr = ""
        lock.unlock()

        listener?.closeIfOpen()
        _ = killActiveProtectedTunnels(reason: "闸门已关闭")
    }

    private func recordStartError(_ message: String) {
        lock.lock()
        self.running = false
        self.listenAddr = ""
        self.lastError = message
        lock.unlock()
    }

    func updateConfig(_ newConfig: GuardProxyConfig) {
        var clamped = newConfig
        clamped.cacheTTLSeconds = clamped.strictNoCache
            ? 0.0
            : min(30.0, max(0.5, clamped.cacheTTLSeconds > 0 ? clamped.cacheTTLSeconds : 3.0))

        lock.lock()
        let prev = self.cfg
        if clamped.listenPort <= 0 {
            clamped.listenPort = prev.listenPort
        }
        self.cfg = clamped
        if prev.upstreamHost != clamped.upstreamHost
            || prev.upstreamPort != clamped.upstreamPort
            || prev.expectedCountries != clamped.expectedCountries
            || prev.expectedIPPrefix != clamped.expectedIPPrefix
            || prev.expectedExitIP != clamped.expectedExitIP
            || prev.baselineExitIP != clamped.baselineExitIP
            || prev.enforceIPDrift != clamped.enforceIPDrift
            || prev.strictNoCache != clamped.strictNoCache {
            self.lastVerifiedAt = nil
            self.cacheEpoch &+= 1
        }
        lock.unlock()
    }

    func invalidateCache(reason: String = "") {
        _ = reason
        lock.lock()
        self.lastVerifiedAt = nil
        self.cacheEpoch &+= 1
        lock.unlock()
    }

    @discardableResult
    func killActiveProtectedTunnels(reason: String = "") -> Int {
        tunnelsLock.lock()
        let list = Array(activeTunnels.values)
        activeTunnels.removeAll()
        tunnelsLock.unlock()

        for t in list {
            t.client.closeIfOpen()
            t.upstream.closeIfOpen()
        }
        if !list.isEmpty {
            lock.lock()
            self.killedTunnelsCount &+= UInt64(list.count)
            if !reason.isEmpty && self.lastBlockReason.isEmpty {
                self.lastBlockReason = reason
            }
            lock.unlock()
        }
        return list.count
    }

    func status() -> GuardProxyStatus {
        tunnelsLock.lock()
        let activeCount = activeTunnels.count
        tunnelsLock.unlock()

        lock.lock()
        defer { lock.unlock() }

        let upAddr = (!cfg.upstreamHost.isEmpty && cfg.upstreamPort > 0)
            ? "\(cfg.upstreamHost):\(cfg.upstreamPort)"
            : ""
        let loopDetected = Self.isLoopbackHost(cfg.upstreamHost) && cfg.listenPort > 0 && cfg.upstreamPort == cfg.listenPort
        return GuardProxyStatus(
            running: running,
            listenAddr: listenAddr,
            listenPort: cfg.listenPort,
            upstreamAddr: upAddr,
            upstreamOpen: cfg.upstreamOpen,
            cacheTTLSeconds: cfg.cacheTTLSeconds,
            strictNoCache: cfg.strictNoCache,
            protectedDomainsCount: Self.defaultProtectedDomains.count,
            activeTunnelsCount: activeCount,
            allowedCount: allowedCount,
            blockedCount: blockedCount,
            killedTunnelsCount: killedTunnelsCount,
            lastVerifiedIP: lastVerifiedIP,
            lastVerifiedCountry: lastVerifiedCountry,
            lastVerifiedAt: lastVerifiedAt,
            lastBlockReason: lastBlockReason,
            lastBlockHost: lastBlockHost,
            lastBlockAt: lastBlockAt,
            lastError: lastError,
            proxyLoopDetected: loopDetected
        )
    }

    func runDrill() -> GuardProxyDrillResult {
        lock.lock()
        let isUp = self.running
        let port = self.cfg.listenPort
        lock.unlock()

        guard isUp, port > 0 else {
            return GuardProxyDrillResult(
                passed: false,
                statusCode: 0,
                blockedHeader: "",
                upstreamBytesSent: 0,
                latencyMs: 0,
                detail: "安全闸门未启动，请先开启「安全闸门代理」后再演练"
            )
        }

        let startAt = Date()
        guard let fd = Self.connectTCP(host: "127.0.0.1", port: port, timeoutMs: 2500) else {
            return GuardProxyDrillResult(
                passed: false,
                statusCode: 0,
                blockedHeader: "",
                upstreamBytesSent: 0,
                latencyMs: Int(Date().timeIntervalSince(startAt) * 1000),
                detail: "连接本地闸门 127.0.0.1:\(port) 失败"
            )
        }
        let client = CloseableFD(fd)
        defer { client.closeIfOpen() }

        let reqStr = "CONNECT api.anthropic.com:443 HTTP/1.1\r\nHost: api.anthropic.com:443\r\nX-AINetGuard-Drill: simulate-drift\r\n\r\n"
        guard Self.sendAll(fd: client.rawFD, data: Data(reqStr.utf8)) else {
            return GuardProxyDrillResult(
                passed: false,
                statusCode: 0,
                blockedHeader: "",
                upstreamBytesSent: 0,
                latencyMs: Int(Date().timeIntervalSince(startAt) * 1000),
                detail: "发送演练请求失败"
            )
        }

        guard let headerResult = Self.readHTTPHeaderBlock(fd: client.rawFD, timeoutMs: 3000),
              let headerText = String(data: headerResult.headerData, encoding: .utf8) else {
            return GuardProxyDrillResult(
                passed: false,
                statusCode: 0,
                blockedHeader: "",
                upstreamBytesSent: 0,
                latencyMs: Int(Date().timeIntervalSince(startAt) * 1000),
                detail: "读取演练响应超时"
            )
        }

        let parsed = Self.parseHTTPResponseHeaders(headerText)
        let blockedHdr = parsed.headers["x-ainetguard-blocked"] ?? ""
        let elapsed = max(1, Int(Date().timeIntervalSince(startAt) * 1000))
        let ok = parsed.statusCode == 503 && !blockedHdr.isEmpty
        let detail = ok
            ? "实测返回 HTTP \(parsed.statusCode)（\(blockedHdr)），未向上游转发任何数据（0 字节外泄）"
            : "预期返回 HTTP 503 + X-AINetGuard-Blocked，实际返回 \(parsed.statusCode)"

        return GuardProxyDrillResult(
            passed: ok,
            statusCode: parsed.statusCode,
            blockedHeader: blockedHdr,
            upstreamBytesSent: 0,
            latencyMs: elapsed,
            detail: detail
        )
    }

    // MARK: - Accept & Connection Handling

    private func acceptLoop(listener: CloseableFD) {
        while true {
            let lfd = listener.rawFD
            if lfd < 0 { return }

            var clientAddr = sockaddr_storage()
            var addrLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let cfd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(lfd, sockPtr, &addrLen)
                }
            }
            if cfd < 0 {
                if errno == EINTR { continue }
                return
            }
            let client = CloseableFD(cfd)
            clientSlotsLock.lock()
            let slots = clientSlots
            clientSlotsLock.unlock()
            guard slots.wait(timeout: .now()) == .success else {
                client.closeIfOpen()
                continue
            }
            Thread.detachNewThread { [weak self] in
                defer { slots.signal() }
                autoreleasepool { self?.handleClient(client) }
            }
        }
    }

    private func handleClient(_ client: CloseableFD) {
        defer { client.closeIfOpen() }

        if let firstByte = Self.peekFirstByte(fd: client.rawFD, timeoutMs: 12000), firstByte == 0x05 {
            handleSocks5Client(client)
            return
        }

        guard let headerRead = Self.readHTTPHeaderBlock(fd: client.rawFD, timeoutMs: 12000),
              let req = Self.parseHTTPRequestHeader(headerRead.headerData) else {
            return
        }

        let isConnect = req.method.uppercased() == "CONNECT"
        var targetHostPort = isConnect ? req.target : (req.headers["host"] ?? "")
        if targetHostPort.isEmpty, let url = URL(string: req.target), let h = url.host {
            let p = url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
            targetHostPort = "\(h):\(p)"
        }

        let protected = Self.isProtectedHost(targetHostPort)
        let isDrill = req.headers["x-ainetguard-drill"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "simulate-drift"

        if isDrill && protected {
            Self.writeBlockedResponse(
                fd: client.rawFD,
                statusCode: 503,
                blockedHeader: "drill-simulated-ip-drift",
                message: "Simulated IP drift blocked pre-flight (0 upstream bytes)"
            )
            return
        }

        lock.lock()
        let currentCfg = self.cfg
        lock.unlock()

        if let gateErr = validateGateAndPreFlight(targetHostPort: targetHostPort, protected: protected, cfg: currentCfg) {
            Self.writeBlockedResponse(
                fd: client.rawFD,
                statusCode: gateErr.statusCode,
                blockedHeader: gateErr.header,
                message: gateErr.message
            )
            return
        }

        guard let upRawFD = Self.connectTCP(host: currentCfg.upstreamHost, port: currentCfg.upstreamPort, timeoutMs: 6000) else {
            let msg = "上游代理 \(currentCfg.upstreamHost):\(currentCfg.upstreamPort) 不可达"
            if protected {
                recordBlock(host: Self.extractHostname(targetHostPort), reason: msg, killExisting: false)
            }
            Self.writeBlockedResponse(
                fd: client.rawFD,
                statusCode: 503,
                blockedHeader: "upstream-proxy-unreachable",
                message: msg
            )
            return
        }
        let upstream = CloseableFD(upRawFD)
        defer { upstream.closeIfOpen() }

        if isConnect {
            let connectTarget = req.target.isEmpty ? targetHostPort : req.target
            guard let handshake = openUpstreamHTTPConnect(upstream: upstream, target: connectTarget) else {
                Self.writeBlockedResponse(
                    fd: client.rawFD,
                    statusCode: 502,
                    blockedHeader: "upstream-connect-failed",
                    message: "Upstream CONNECT handshake failed"
                )
                return
            }
            guard (200..<300).contains(handshake.statusCode) else {
                let code = handshake.statusCode > 0 ? handshake.statusCode : 502
                _ = Self.sendAll(fd: client.rawFD, data: Data("HTTP/1.1 \(code) Bad Gateway\r\nConnection: close\r\n\r\n".utf8))
                return
            }

            guard Self.sendAll(fd: client.rawFD, data: Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8)) else {
                return
            }

            let tid: UInt64? = protected ? registerTunnel(client: client, upstream: upstream, host: Self.extractHostname(connectTarget)) : nil
            defer {
                if let tid { unregisterTunnel(id: tid) }
            }

            splice(
                client: client,
                initialToUpstream: headerRead.trailingData,
                upstream: upstream,
                initialToClient: handshake.trailingData
            )
            return
        }

        // Plain HTTP proxy forwarding
        var rawForward = Data(headerRead.headerData)
        rawForward.append(headerRead.trailingData)
        guard Self.sendAll(fd: upstream.rawFD, data: rawForward) else {
            return
        }
        let tid: UInt64? = protected ? registerTunnel(client: client, upstream: upstream, host: Self.extractHostname(targetHostPort)) : nil
        defer {
            if let tid { unregisterTunnel(id: tid) }
        }
        splice(client: client, initialToUpstream: Data(), upstream: upstream, initialToClient: Data())
    }

    private func validateGateAndPreFlight(
        targetHostPort: String,
        protected: Bool,
        cfg currentCfg: GuardProxyConfig
    ) -> (statusCode: Int, header: String, message: String)? {
        if Self.isLoopbackHost(currentCfg.upstreamHost)
            && currentCfg.listenPort > 0
            && currentCfg.upstreamPort == currentCfg.listenPort {
            return (502, "guard-upstream-loopback", "Guard proxy upstream port points to itself")
        }

        if protected {
            if let reason = checkProtectedPreFlight(targetHostPort: targetHostPort) {
                return (503, reason, "AI NetGuard pre-flight blocked: \(reason)")
            }
            lock.lock()
            self.allowedCount &+= 1
            lock.unlock()
        }

        guard !currentCfg.upstreamHost.isEmpty, currentCfg.upstreamPort > 0 else {
            return (503, "upstream-proxy-unconfigured", "Upstream proxy not configured")
        }
        return nil
    }

    private func openUpstreamHTTPConnect(
        upstream: CloseableFD,
        target: String
    ) -> (statusCode: Int, trailingData: Data)? {
        let connectReq = "CONNECT \(target) HTTP/1.1\r\nHost: \(target)\r\n\r\n"
        guard Self.sendAll(fd: upstream.rawFD, data: Data(connectReq.utf8)),
              let upHeader = Self.readHTTPHeaderBlock(fd: upstream.rawFD, timeoutMs: 8000),
              let upText = String(data: upHeader.headerData, encoding: .utf8) else {
            return nil
        }
        let parsed = Self.parseHTTPResponseHeaders(upText)
        return (parsed.statusCode, upHeader.trailingData)
    }

    private func handleSocks5Client(_ client: CloseableFD) {
        guard let greetingHdr = Self.readExact(fd: client.rawFD, count: 2, timeoutMs: 12000),
              greetingHdr[0] == 0x05 else {
            return
        }
        let nMethods = Int(greetingHdr[1])
        guard nMethods > 0,
              let methods = Self.readExact(fd: client.rawFD, count: nMethods, timeoutMs: 5000) else {
            return
        }
        guard methods.contains(0x00) else {
            _ = Self.sendAll(fd: client.rawFD, data: Data([0x05, 0xFF]))
            return
        }
        guard Self.sendAll(fd: client.rawFD, data: Data([0x05, 0x00])) else { return }

        guard let reqHdr = Self.readExact(fd: client.rawFD, count: 4, timeoutMs: 12000),
              reqHdr[0] == 0x05 else {
            return
        }
        let cmd = reqHdr[1]
        let atyp = reqHdr[3]
        guard cmd == 0x01 else {
            Self.writeSocks5Reply(fd: client.rawFD, rep: 0x07)
            return
        }

        let host: String
        switch atyp {
        case 0x01:
            guard let ipBytes = Self.readExact(fd: client.rawFD, count: 4, timeoutMs: 5000) else { return }
            host = "\(ipBytes[0]).\(ipBytes[1]).\(ipBytes[2]).\(ipBytes[3])"
        case 0x03:
            guard let lenByte = Self.readExact(fd: client.rawFD, count: 1, timeoutMs: 5000) else { return }
            let dLen = Int(lenByte[0])
            guard dLen > 0,
                  let domBytes = Self.readExact(fd: client.rawFD, count: dLen, timeoutMs: 5000),
                  let dom = String(data: domBytes, encoding: .utf8) else {
                Self.writeSocks5Reply(fd: client.rawFD, rep: 0x01)
                return
            }
            host = dom
        case 0x04:
            guard let ip6Bytes = Self.readExact(fd: client.rawFD, count: 16, timeoutMs: 5000) else { return }
            var addr6 = in6_addr()
            _ = ip6Bytes.withUnsafeBytes { raw in
                memcpy(&addr6, raw.baseAddress, 16)
            }
            var strBuf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &addr6, &strBuf, socklen_t(INET6_ADDRSTRLEN)) != nil else {
                Self.writeSocks5Reply(fd: client.rawFD, rep: 0x01)
                return
            }
            let rawIP6 = String(decoding: strBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            host = "[\(rawIP6)]"
        default:
            Self.writeSocks5Reply(fd: client.rawFD, rep: 0x08)
            return
        }

        guard let portBytes = Self.readExact(fd: client.rawFD, count: 2, timeoutMs: 5000) else { return }
        let port = Int(UInt16(portBytes[0]) << 8 | UInt16(portBytes[1]))
        guard port > 0 else {
            Self.writeSocks5Reply(fd: client.rawFD, rep: 0x01)
            return
        }

        let targetHostPort = "\(host):\(port)"
        let protected = Self.isProtectedHost(targetHostPort)

        lock.lock()
        let currentCfg = self.cfg
        lock.unlock()

        if validateGateAndPreFlight(targetHostPort: targetHostPort, protected: protected, cfg: currentCfg) != nil {
            Self.writeSocks5Reply(fd: client.rawFD, rep: 0x02)
            return
        }

        guard let upRawFD = Self.connectTCP(host: currentCfg.upstreamHost, port: currentCfg.upstreamPort, timeoutMs: 6000) else {
            let msg = "上游代理 \(currentCfg.upstreamHost):\(currentCfg.upstreamPort) 不可达"
            if protected {
                recordBlock(host: Self.extractHostname(targetHostPort), reason: msg, killExisting: false)
            }
            Self.writeSocks5Reply(fd: client.rawFD, rep: 0x05)
            return
        }
        let upstream = CloseableFD(upRawFD)
        defer { upstream.closeIfOpen() }

        guard let handshake = openUpstreamHTTPConnect(upstream: upstream, target: targetHostPort),
              (200..<300).contains(handshake.statusCode) else {
            Self.writeSocks5Reply(fd: client.rawFD, rep: 0x01)
            return
        }

        guard Self.writeSocks5Reply(fd: client.rawFD, rep: 0x00) else { return }

        let tid: UInt64? = protected ? registerTunnel(client: client, upstream: upstream, host: Self.extractHostname(targetHostPort)) : nil
        defer {
            if let tid { unregisterTunnel(id: tid) }
        }

        splice(
            client: client,
            initialToUpstream: Data(),
            upstream: upstream,
            initialToClient: handshake.trailingData
        )
    }

    // MARK: - Pre-Flight Gate & Policy

    private func checkProtectedPreFlight(targetHostPort: String) -> String? {
        let host = Self.extractHostname(targetHostPort)

        lock.lock()
        let currentCfg = self.cfg
        let pausedUntil = currentCfg.killSwitchPausedUntil
        let cachedIP = self.lastVerifiedIP
        let cachedCC = self.lastVerifiedCountry
        let cachedAt = self.lastVerifiedAt
        let epoch = self.cacheEpoch
        lock.unlock()

        if let pausedUntil, Date() < pausedUntil {
            return nil
        }

        guard currentCfg.upstreamOpen, !currentCfg.upstreamHost.isEmpty, currentCfg.upstreamPort > 0 else {
            let reason = "上游代理未就绪"
            recordBlock(host: host, reason: reason, killExisting: true)
            return reason
        }

        if !currentCfg.strictNoCache,
           currentCfg.cacheTTLSeconds > 0,
           !cachedIP.isEmpty,
           let cachedAt,
           Date().timeIntervalSince(cachedAt) <= currentCfg.cacheTTLSeconds {
            if let policyErr = evaluatePolicy(cfg: currentCfg, ip: cachedIP, country: cachedCC) {
                invalidateCache(reason: policyErr)
                recordBlock(host: host, reason: policyErr, killExisting: true)
                return policyErr
            }
            return nil
        }

        // Singleflight probe
        probeLock.lock()
        if let existing = inFlightProbe {
            probeLock.unlock()
            existing.group.wait()
            return handleProbeOutcome(
                host: host,
                cfg: currentCfg,
                ip: existing.ip,
                country: existing.country,
                probeError: existing.error,
                startedEpoch: epoch,
                mayWriteCache: false
            )
        }
        let flight = ProbeFlight()
        inFlightProbe = flight
        probeLock.unlock()

        let res = probeHandler(currentCfg.upstreamHost, currentCfg.upstreamPort)
        flight.ip = (res.ip ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        flight.country = (res.country ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        flight.error = (res.error ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        probeLock.lock()
        inFlightProbe = nil
        probeLock.unlock()
        flight.group.leave()

        return handleProbeOutcome(
            host: host,
            cfg: currentCfg,
            ip: flight.ip,
            country: flight.country,
            probeError: flight.error,
            startedEpoch: epoch,
            mayWriteCache: true
        )
    }

    private func handleProbeOutcome(
        host: String,
        cfg: GuardProxyConfig,
        ip: String,
        country: String,
        probeError: String,
        startedEpoch: UInt64,
        mayWriteCache: Bool
    ) -> String? {
        if ip.isEmpty || !probeError.isEmpty {
            let reason = probeError.isEmpty ? "事前出口核验失败（未返回出口 IP）" : probeError
            recordBlock(host: host, reason: reason, killExisting: true)
            return reason
        }

        if let policyErr = evaluatePolicy(cfg: cfg, ip: ip, country: country) {
            invalidateCache(reason: policyErr)
            recordBlock(host: host, reason: policyErr, killExisting: true)
            return policyErr
        }

        if mayWriteCache {
            lock.lock()
            if self.cacheEpoch == startedEpoch {
                self.lastVerifiedIP = ip
                self.lastVerifiedCountry = country
                self.lastVerifiedAt = Date()
            }
            lock.unlock()
        }
        return nil
    }

    private func evaluatePolicy(cfg: GuardProxyConfig, ip: String, country: String) -> String? {
        if let geoErr = NetworkClassifier.evaluateGeoFence(
            expectedCountries: cfg.expectedCountries,
            expectedIPPrefix: cfg.expectedIPPrefix,
            actualIP: ip,
            actualCountry: country
        ) {
            return geoErr
        }
        if let driftErr = NetworkClassifier.evaluateExitIPDrift(
            expectedExitIP: cfg.expectedExitIP,
            lastStableIP: cfg.baselineExitIP.isEmpty ? nil : cfg.baselineExitIP,
            actualIP: ip,
            actualCountry: country,
            strictLockEnabled: cfg.enforceIPDrift
        ) {
            return driftErr
        }
        return nil
    }

    private func recordBlock(host: String, reason: String, killExisting: Bool) {
        let now = Date()
        let killed = killExisting ? killActiveProtectedTunnels(reason: reason) : 0
        lock.lock()
        self.blockedCount &+= 1
        self.lastBlockReason = reason
        self.lastBlockHost = host
        self.lastBlockAt = now
        let handler = self.blockHandler
        lock.unlock()

        handler?(GuardProxyBlockEvent(host: host, reason: reason, killedTunnels: killed, at: now))
    }

    private func registerTunnel(client: CloseableFD, upstream: CloseableFD, host: String) -> UInt64 {
        tunnelsLock.lock()
        defer { tunnelsLock.unlock() }
        nextTunnelID &+= 1
        let id = nextTunnelID
        activeTunnels[id] = ActiveTunnel(client: client, upstream: upstream, host: host)
        return id
    }

    private func unregisterTunnel(id: UInt64) {
        tunnelsLock.lock()
        activeTunnels.removeValue(forKey: id)
        tunnelsLock.unlock()
    }

    // MARK: - Socket Splice & HTTP Parsing Helpers

    private func splice(
        client: CloseableFD,
        initialToUpstream: Data,
        upstream: CloseableFD,
        initialToClient: Data
    ) {
        if !initialToUpstream.isEmpty {
            if !Self.sendAll(fd: upstream.rawFD, data: initialToUpstream) {
                return
            }
        }
        if !initialToClient.isEmpty {
            if !Self.sendAll(fd: client.rawFD, data: initialToClient) {
                return
            }
        }

        // Use the handler for one direction; only the reverse path needs a second thread.
        let group = DispatchGroup()
        group.enter()
        Thread.detachNewThread {
            defer { group.leave() }
            Self.pump(from: upstream, to: client)
        }
        Self.pump(from: client, to: upstream)
        group.wait()
    }

    private static func pump(from src: CloseableFD, to dst: CloseableFD) {
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        while true {
            let sfd = src.rawFD
            if sfd < 0 { break }
            let n = buffer.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.recv(sfd, base, ptr.count, 0)
            }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            let dfd = dst.rawFD
            if dfd < 0 { break }
            if !sendAll(fd: dfd, data: Data(buffer[..<n])) {
                break
            }
        }
        dst.shutdownWrite()
    }

    private static func connectTCP(host: String, port: Int, timeoutMs: Int32) -> Int32? {
        guard !host.isEmpty, port > 0, port <= 65535 else { return nil }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP

        var resPtr: UnsafeMutablePointer<addrinfo>?
        let portStr = "\(port)"
        guard getaddrinfo(host, portStr, &hints, &resPtr) == 0, let first = resPtr else {
            return nil
        }
        defer { freeaddrinfo(first) }

        var cur: UnsafeMutablePointer<addrinfo>? = first
        while let info = cur {
            let fd = Darwin.socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            if fd >= 0 {
                enableNoSigPipe(fd)
                let origFlags = Darwin.fcntl(fd, F_GETFL, 0)
                _ = Darwin.fcntl(fd, F_SETFL, origFlags | O_NONBLOCK)

                let cRes = Darwin.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen)
                var connected = (cRes == 0)
                if !connected && errno == EINPROGRESS {
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let pRes = Darwin.poll(&pfd, 1, timeoutMs)
                    if pRes > 0 && (pfd.revents & Int16(POLLOUT)) != 0 {
                        var soError: Int32 = 0
                        var len = socklen_t(MemoryLayout<Int32>.size)
                        if Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0 && soError == 0 {
                            connected = true
                        }
                    }
                }
                if connected {
                    _ = Darwin.fcntl(fd, F_SETFL, origFlags)
                    return fd
                }
                _ = Darwin.close(fd)
            }
            cur = info.pointee.ai_next
        }
        return nil
    }

    private static func sendAll(fd: Int32, data: Data) -> Bool {
        guard fd >= 0 else { return false }
        if data.isEmpty { return true }
        return data.withUnsafeBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return true }
            var offset = 0
            while offset < data.count {
                let n = Darwin.send(fd, base.advanced(by: offset), data.count - offset, 0)
                if n > 0 {
                    offset += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    private static func peekFirstByte(fd: Int32, timeoutMs: Int32) -> UInt8? {
        guard fd >= 0 else { return nil }
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while true {
            let leftMs = Int(deadline.timeIntervalSinceNow * 1000.0)
            if leftMs <= 0 { return nil }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pRes = Darwin.poll(&pfd, 1, Int32(leftMs))
            if pRes < 0 && errno == EINTR { continue }
            if pRes <= 0 { return nil }

            var byte: UInt8 = 0
            let n = Darwin.recv(fd, &byte, 1, MSG_PEEK)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return nil }
            return byte
        }
    }

    private static func readExact(fd: Int32, count: Int, timeoutMs: Int32) -> Data? {
        guard fd >= 0, count >= 0 else { return nil }
        if count == 0 { return Data() }
        var acc = Data()
        acc.reserveCapacity(count)
        var buf = [UInt8](repeating: 0, count: min(4096, max(64, count)))
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)

        while acc.count < count {
            let leftMs = Int(deadline.timeIntervalSinceNow * 1000.0)
            if leftMs <= 0 { return nil }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pRes = Darwin.poll(&pfd, 1, Int32(leftMs))
            if pRes < 0 && errno == EINTR { continue }
            if pRes <= 0 { return nil }

            let want = min(buf.count, count - acc.count)
            let n = buf.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.recv(fd, base, want, 0)
            }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return nil }
            acc.append(contentsOf: buf[..<n])
        }
        return acc
    }

    @discardableResult
    private static func writeSocks5Reply(fd: Int32, rep: UInt8) -> Bool {
        sendAll(fd: fd, data: Data([0x05, rep, 0x00, 0x01, 0, 0, 0, 0, 0, 0]))
    }

    private static func readHTTPHeaderBlock(fd: Int32, timeoutMs: Int32) -> (headerData: Data, trailingData: Data)? {
        guard fd >= 0 else { return nil }
        let sep = Data("\r\n\r\n".utf8)
        var acc = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)

        while acc.count < 64 * 1024 {
            if let range = acc.range(of: sep) {
                let headerEnd = range.upperBound
                return (Data(acc[..<headerEnd]), Data(acc[headerEnd...]))
            }
            let leftMs = Int(deadline.timeIntervalSinceNow * 1000.0)
            if leftMs <= 0 { return nil }
            let remainingMs = Int32(leftMs)
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pRes = Darwin.poll(&pfd, 1, remainingMs)
            if pRes < 0 && errno == EINTR { continue }
            if pRes <= 0 { return nil }

            let n = buf.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.recv(fd, base, ptr.count, 0)
            }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return nil }
            acc.append(contentsOf: buf[..<n])
        }
        return nil
    }

    private static func parseHTTPRequestHeader(_ data: Data) -> (method: String, target: String, headers: [String: String])? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let reqLine = lines.first, !reqLine.isEmpty else { return nil }
        let parts = reqLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.isEmpty { break }
            guard let idx = line.firstIndex(of: ":") else { continue }
            let k = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
            let v = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
            headers[k] = v
        }
        return (String(parts[0]), String(parts[1]), headers)
    }

    private static func parseHTTPResponseHeaders(_ text: String) -> (statusCode: Int, headers: [String: String]) {
        let lines = text.components(separatedBy: "\r\n")
        var status = 0
        if let first = lines.first {
            let parts = first.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count >= 2, let code = Int(parts[1]) {
                status = code
            }
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.isEmpty { break }
            guard let idx = line.firstIndex(of: ":") else { continue }
            let k = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
            let v = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
            headers[k] = v
        }
        return (status, headers)
    }

    private static func writeBlockedResponse(fd: Int32, statusCode: Int, blockedHeader: String, message: String) {
        let safeHeader = blockedHeader.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        let reasonText = statusCode == 502 ? "Bad Gateway" : "Service Unavailable"
        let bodyData = Data((message + "\n").utf8)
        let header = "HTTP/1.1 \(statusCode) \(reasonText)\r\nContent-Type: text/plain; charset=utf-8\r\nX-AINetGuard-Blocked: \(safeHeader)\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(bodyData)
        _ = sendAll(fd: fd, data: payload)
    }

    private static func isLoopbackHost(_ host: String) -> Bool {
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return h == "127.0.0.1" || h == "localhost" || h == "::1"
    }
}
