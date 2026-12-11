import Darwin
import Foundation
import SystemConfiguration

enum SystemCollectors {
    private static let cacheLock = NSLock()
    private static var listenerCache: [Int: (result: (name: String, bundlePath: String?)?, expiresAt: Date)] = [:]
    private static var routesCache: (routes: [String: [IPv4Subnet]], expiresAt: Date)?
    private static var processEntryCache: [Int32: (startSec: UInt64, entry: ProcessInfoEntry)] = [:]

    static func invalidateNetworkCaches() {
        cacheLock.lock()
        listenerCache.removeAll()
        routesCache = nil
        cacheLock.unlock()
    }

    private static let shellNames: Set<String> = [
        "zsh", "-zsh", "bash", "-bash", "sh", "-sh", "fish", "-fish",
        "dash", "csh", "tcsh", "login", "tmux", "screen"
    ]

    private static let commonProxyPorts: [Int] = [
        1087, 7897, 7890, 7891, 6152, 6153, 9090, 1082, 1080, 10808, 10809, 2080, 20170, 20171, 12334, 1235
    ]

    static func runTool(_ path: String, args: [String], timeout: TimeInterval = 5.0) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            return ""
        }

        var outData = Data()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            _ = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        let killWork = DispatchWorkItem {
            if process.isRunning {
                process.terminate()
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: killWork)

        process.waitUntilExit()
        killWork.cancel()
        _ = group.wait(timeout: .now() + 1.0)

        return String(decoding: outData, as: UTF8.self)
    }

    static func checkTCPPort(host: String = "127.0.0.1", port: Int, timeoutMs: Int32 = 250) -> Bool {
        guard port > 0, port <= 65535 else { return false }
        let sock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { Darwin.close(sock) }

        let flags = Darwin.fcntl(sock, F_GETFL, 0)
        _ = Darwin.fcntl(sock, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        guard host.withCString({ inet_pton(AF_INET, $0, &addr.sin_addr) }) == 1 else {
            return false
        }

        let connRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(sock, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        if connRes == 0 { return true }
        if errno != EINPROGRESS { return false }

        var pfd = pollfd(fd: sock, events: Int16(POLLOUT), revents: 0)
        let pollRes = Darwin.poll(&pfd, 1, timeoutMs)
        guard pollRes > 0, (pfd.revents & Int16(POLLOUT)) != 0 else { return false }

        var soError: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        if Darwin.getsockopt(sock, SOL_SOCKET, SO_ERROR, &soError, &len) == 0 {
            return soError == 0
        }
        return false
    }

    static func identifyListenerName(port: Int) -> String? {
        identifyListener(port: port)?.name
    }

    static func identifyListener(port: Int) -> (name: String, bundlePath: String?)? {
        let now = Date()
        cacheLock.lock()
        if let cached = listenerCache[port], cached.expiresAt > now {
            cacheLock.unlock()
            return cached.result
        }
        cacheLock.unlock()

        let resolved: (name: String, bundlePath: String?)? = {
            let out = runTool("/usr/sbin/lsof", args: ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN"], timeout: 2.0)
            for rawLine in out.split(separator: "\n") {
                let line = String(rawLine).trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("COMMAND") else { continue }
                let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                guard let first = cols.first else { continue }
                let cmd = String(first).replacingOccurrences(of: "\\x20", with: " ")
                let pid: Int32? = cols.count > 1 ? Int32(cols[1]) : nil

                let name = canonicalProxyName(forCommand: cmd)
                var bundlePath: String? = nil
                if let pid {
                    let pidPath = readProcessPath(pid: pid) ?? ""
                    bundlePath = extractAppBundlePath(fromExecArgs: pidPath)
                    if bundlePath == nil {
                        let args = readProcessArgsViaSysctl(pid: pid) ?? ""
                        bundlePath = extractAppBundlePath(fromExecArgs: args)
                    }
                }
                if bundlePath == nil {
                    bundlePath = resolveProxyAppPath(forName: name)
                }
                return (name, bundlePath)
            }
            // lsof 看不到其他用户（root）进程的端口：Clash Verge 服务模式 / TUN 模式下内核以 root 运行，
            // 这时退回从正在运行的进程里找代理客户端。
            return identifyRunningProxyApp(portHint: port)
        }()

        cacheLock.lock()
        listenerCache[port] = (result: resolved, expiresAt: now.addingTimeInterval(resolved != nil ? 30.0 : 5.0))
        cacheLock.unlock()
        return resolved
    }

    /// 代理客户端默认监听端口，只在同时运行了多个客户端时用来挑出最可能占用该端口的那个。
    private static let defaultPortsByProxy: [String: Set<Int>] = [
        "Clash Verge": [7897, 7898, 7899],
        "Clash": [7890, 7891, 7892, 7893],
        "FlClash": [7890],
        "Stash": [7890],
        "Shadowrocket": [1082, 1087],
        "Surge": [6152, 6153],
        "Quantumult X": [9090],
        "sing-box": [2080, 2081],
        "Crown": [1235]
    ]

    /// 从所有用户的进程里识别正在运行的代理客户端（`ps` 能看到 root 进程，lsof 不能）。
    static func identifyRunningProxyApp(portHint: Int? = nil) -> (name: String, bundlePath: String?)? {
        let lines = listAllProcessEntriesNative().values.map(\.args)
        return pickRunningProxyApp(psArgsLines: lines, portHint: portHint)
    }

    static func pickRunningProxyApp(psArgsLines: [String], portHint: Int?) -> (name: String, bundlePath: String?)? {
        var best: (name: String, bundlePath: String?, score: Int)?
        for raw in psArgsLines {
            let args = raw.trimmingCharacters(in: .whitespaces)
            guard !args.isEmpty, !args.contains("AINetGuard") else { continue }
            let bundlePath = extractAppBundlePath(fromExecArgs: args, requireExists: false)
            let hint: String
            if let bundlePath {
                hint = URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent
            } else {
                // 没有 .app 的命令行内核（mihomo / sing-box）：取可执行文件名
                let exec = args.split(separator: " ").first.map(String.init) ?? args
                hint = URL(fileURLWithPath: exec).lastPathComponent
            }
            guard let name = knownProxyName(forCommand: hint) else { continue }
            var score = 1
            if bundlePath != nil { score += 2 }
            if let portHint, defaultPortsByProxy[name]?.contains(portHint) == true { score += 4 }
            if best == nil || score > best!.score {
                let existing = bundlePath.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
                best = (name, existing ?? resolveProxyAppPath(forName: name), score)
            }
        }
        return best.map { ($0.name, $0.bundlePath) }
    }

    private static func canonicalProxyName(forCommand cmd: String) -> String {
        knownProxyName(forCommand: cmd) ?? cmd
    }

    private static func knownProxyName(forCommand cmd: String) -> String? {
        let lower = cmd.lowercased()
        if lower.contains("macpacket") || lower.contains("shadow") { return "Shadowrocket" }
        if lower.contains("flclash") { return "FlClash" }
        if lower.contains("verge") { return "Clash Verge" }
        if lower.contains("stash") { return "Stash" }
        if lower.contains("mihomo") || lower.contains("clash") { return "Clash" }
        if lower.contains("surge") { return "Surge" }
        if lower.contains("quantumult") { return "Quantumult X" }
        if lower.contains("loon") { return "Loon" }
        if lower.contains("surfboard") { return "Surfboard" }
        if lower.contains("hiddify") { return "Hiddify" }
        if lower.contains("sing-box") || lower.contains("singbox") { return "sing-box" }
        if lower.contains("v2ray") || lower.contains("xray") { return "V2Ray/Xray" }
        if lower.contains("nekoray") || lower.contains("nekobox") { return "NekoBox" }
        if lower.contains("crown") { return "Crown" }
        if lower.contains("trojan") { return "Trojan" }
        return nil
    }

    private static func extractAppBundlePath(fromExecArgs args: String, requireExists: Bool = true) -> String? {
        guard !args.isEmpty else { return nil }
        let searchRange = args.startIndex..<args.endIndex
        var cursor = searchRange.lowerBound
        while let range = args.range(of: ".app/", options: .caseInsensitive, range: cursor..<args.endIndex) {
            let candidate = String(args[..<range.lowerBound]) + ".app"
            if !candidate.lowercased().hasSuffix(".appex"),
               !requireExists || FileManager.default.fileExists(atPath: candidate) {
                return candidate
            }
            cursor = range.upperBound
        }
        return nil
    }

    static func resolveProxyAppPath(forName name: String) -> String? {
        let fm = FileManager.default
        let homeApps = NSHomeDirectory() + "/Applications"
        let bundleNamesByKey: [String: [String]] = [
            "Shadowrocket": ["Shadowrocket.app"],
            "FlClash": ["FlClash.app"],
            "Clash Verge": ["Clash Verge.app"],
            "Stash": ["Stash.app"],
            "Clash": ["Mihomo Party.app", "Clash Verge.app", "FlClash.app", "Stash.app", "ClashX Pro.app", "ClashX.app"],
            "Surge": ["Surge.app"],
            "Quantumult X": ["Quantumult X.app"],
            "Loon": ["Loon.app"],
            "Surfboard": ["Surfboard.app"],
            "Hiddify": ["Hiddify.app"],
            "sing-box": ["SFM.app", "sing-box.app"],
            "V2Ray/Xray": ["v2rayN.app", "V2RayU.app"],
            "NekoBox": ["NekoBox.app", "NekoRay.app"],
            "Crown": ["Crown.app"]
        ]
        var bundleNames = bundleNamesByKey[name] ?? []
        let exactBundle = "\(name).app"
        if !bundleNames.contains(exactBundle) {
            bundleNames.append(exactBundle)
        }
        for dir in ["/Applications", homeApps] {
            for bundle in bundleNames {
                let path = "\(dir)/\(bundle)"
                if fm.fileExists(atPath: path) {
                    return path
                }
            }
        }
        return nil
    }

    static func detectActiveProxy(settings: AppSettings) -> (host: String, port: Int, open: Bool, source: String, appName: String?, appPath: String?) {
        let skipPort = settings.guardProxyPort
        if !settings.autoDetectProxy {
            if skipPort > 0 && settings.proxyPort == skipPort {
                return (settings.proxyHost, settings.proxyPort, false, "上游端口与安全闸门端口冲突", nil, nil)
            }
            let isOpen = checkTCPPort(host: settings.proxyHost, port: settings.proxyPort)
            let listener = isOpen ? identifyListener(port: settings.proxyPort) : nil
            let src = isOpen ? "手动 (\(listener?.name ?? "\(settings.proxyPort)"))" : "手动 \(settings.proxyPort) 离线"
            return (settings.proxyHost, settings.proxyPort, isOpen, src, listener?.name, listener?.bundlePath)
        }

        // 1. Check macOS system proxy natively via SystemConfiguration (zero subprocesses)
        let proxyDict = (SCDynamicStoreCopyProxies(nil) as? [String: Any]) ?? [:]
        let httpEnable = ((proxyDict[kSCPropNetProxiesHTTPEnable as String] as? NSNumber)?.intValue ?? 0) != 0
        let httpHost = proxyDict[kSCPropNetProxiesHTTPProxy as String] as? String
        let httpPort = (proxyDict[kSCPropNetProxiesHTTPPort as String] as? NSNumber)?.intValue
        let socksEnable = ((proxyDict[kSCPropNetProxiesSOCKSEnable as String] as? NSNumber)?.intValue ?? 0) != 0
        let socksHost = proxyDict[kSCPropNetProxiesSOCKSProxy as String] as? String
        let socksPort = (proxyDict[kSCPropNetProxiesSOCKSPort as String] as? NSNumber)?.intValue

        if httpEnable, let host = httpHost, let port = httpPort, port != skipPort, checkTCPPort(host: host, port: port) {
            let listener = identifyListener(port: port)
            let proc = listener?.name ?? "系统代理"
            return (host, port, true, "系统代理 · \(proc)", listener?.name, listener?.bundlePath)
        }
        if socksEnable, let host = socksHost, let port = socksPort, port != skipPort, checkTCPPort(host: host, port: port) {
            let listener = identifyListener(port: port)
            let proc = listener?.name ?? "系统 SOCKS"
            return (host, port, true, "系统代理 · \(proc)", listener?.name, listener?.bundlePath)
        }

        // 2. Fallback: probe preferred port first, then common proxy ports on 127.0.0.1
        var candidates: [Int] = []
        if settings.proxyPort > 0 && settings.proxyPort != skipPort {
            candidates.append(settings.proxyPort)
        }
        for p in commonProxyPorts where p != settings.proxyPort && p != skipPort {
            candidates.append(p)
        }
        for port in candidates {
            if checkTCPPort(host: "127.0.0.1", port: port) {
                let listener = identifyListener(port: port)
                let proc = listener?.name ?? "本地端口"
                return ("127.0.0.1", port, true, "自动发现 · \(proc)", listener?.name, listener?.bundlePath)
            }
        }

        cacheLock.lock()
        listenerCache.removeValue(forKey: settings.proxyPort)
        cacheLock.unlock()
        return (settings.proxyHost, settings.proxyPort, false, "未检测到本地代理", nil, nil)
    }

    /// 解析 IPv4 路由表，按网卡汇总“非网卡作用域”的路由。
    /// 带 `I`（IFSCOPE）标志的路由只对绑定了该网卡的 socket 生效，不代表系统默认出口，所以跳过。
    static func parseRoutingTable(_ out: String) -> [String: [IPv4Subnet]] {
        var result: [String: [IPv4Subnet]] = [:]
        for rawLine in out.split(separator: "\n") {
            let cols = rawLine.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard cols.count >= 4 else { continue }
            let flags = cols[2]
            let netif = cols[3]
            if flags.contains("I") { continue }
            guard let subnet = NetworkClassifier.parseRouteDestination(cols[0]) else { continue }
            result[netif, default: []].append(subnet)
        }
        return result
    }

    private static func netmaskPrefixLength(_ raw: String) -> Int? {
        let hex = raw.lowercased().hasPrefix("0x") ? String(raw.dropFirst(2)) : raw
        if let mask = UInt32(hex, radix: 16) {
            return mask.nonzeroBitCount
        }
        if let dotted = NetworkClassifier.parseIPv4(raw) {
            return dotted.nonzeroBitCount
        }
        return nil
    }

    static func collectInterfaceAddressesNative() -> (
        ipv4s: [String: [String]],
        allIPs: [String: Set<String>],
        subnets: [String: [IPv4Subnet]]
    ) {
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else {
            return ([:], [:], [:])
        }
        defer { freeifaddrs(first) }

        var ifaceIPv4s: [String: [String]] = [:]
        var ifaceAllIPs: [String: Set<String>] = [:]
        var ifaceSubnets: [String: [IPv4Subnet]] = [:]
        var addrBuf = [CChar](repeating: 0, count: Int(max(INET_ADDRSTRLEN, INET6_ADDRSTRLEN)) + 16)

        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let ptr = cur {
            let ifa = ptr.pointee
            cur = ifa.ifa_next
            let name = String(cString: ifa.ifa_name)
            guard !name.hasPrefix("lo"), let sa = ifa.ifa_addr else { continue }

            let family = Int32(sa.pointee.sa_family)
            if family == AF_INET {
                let sin = UnsafeRawPointer(sa).assumingMemoryBound(to: sockaddr_in.self).pointee
                var addr = sin.sin_addr
                guard inet_ntop(AF_INET, &addr, &addrBuf, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
                let ip = String(cString: addrBuf)
                ifaceIPv4s[name, default: []].append(ip)
                ifaceAllIPs[name, default: []].insert(ip)

                if let maskPtr = ifa.ifa_netmask {
                    let maskSin = UnsafeRawPointer(maskPtr).assumingMemoryBound(to: sockaddr_in.self).pointee
                    let prefix = UInt32(bigEndian: maskSin.sin_addr.s_addr).nonzeroBitCount
                    if let v4 = NetworkClassifier.parseIPv4(ip) {
                        ifaceSubnets[name, default: []].append(IPv4Subnet(network: v4, prefixLength: prefix))
                    }
                }
            } else if family == AF_INET6 {
                let sin6 = UnsafeRawPointer(sa).assumingMemoryBound(to: sockaddr_in6.self).pointee
                var addr6 = sin6.sin6_addr
                guard inet_ntop(AF_INET6, &addr6, &addrBuf, socklen_t(INET6_ADDRSTRLEN)) != nil else { continue }
                let ip = NetworkClassifier.stripIPv6Scope(String(cString: addrBuf))
                if !ip.lowercased().hasPrefix("fe80:") {
                    ifaceAllIPs[name, default: []].insert(ip)
                }
            }
        }
        return (ifaceIPv4s, ifaceAllIPs, ifaceSubnets)
    }

    private static func cachedRoutingTable() -> [String: [IPv4Subnet]] {
        let now = Date()
        cacheLock.lock()
        if let cached = routesCache, cached.expiresAt > now {
            cacheLock.unlock()
            return cached.routes
        }
        cacheLock.unlock()

        let routesOut = runTool("/usr/sbin/netstat", args: ["-rn", "-f", "inet"], timeout: 2.5)
        let parsed = parseRoutingTable(routesOut)

        cacheLock.lock()
        routesCache = (routes: parsed, expiresAt: now.addingTimeInterval(30.0))
        cacheLock.unlock()
        return parsed
    }

    private static func classifyInterfaces(
        ifaceIPv4s: [String: [String]],
        ifaceAllIPs: [String: Set<String>],
        ifaceSubnets: [String: [IPv4Subnet]],
        routes: [String: [IPv4Subnet]],
        to health: inout TunnelHealth
    ) {
        // 每张网卡的角色由它在路由表里接管了什么决定，不看它的地址长什么样。
        var tunnels: [TunnelInfo] = []
        for (iface, v4s) in ifaceIPv4s.sorted(by: { $0.key < $1.key }) {
            let allIPs = ifaceAllIPs[iface] ?? []
            let isTunnelIface = iface.hasPrefix("utun") || iface.hasPrefix("ipsec") || iface.hasPrefix("ppp") || iface.hasPrefix("tun") || iface.hasPrefix("tap")
            let ifaceRoutes = routes[iface] ?? []

            let role: InterfaceRole
            if !isTunnelIface {
                role = .physical
                health.localSubnets.append(contentsOf: ifaceSubnets[iface] ?? [])
            } else if v4s.contains(where: { NetworkClassifier.isTailscaleCGNAT($0) }) {
                role = .mesh
            } else if NetworkClassifier.isFullTunnel(routes: ifaceRoutes)
                        || v4s.contains(where: { NetworkClassifier.isFakeIP28($0) || NetworkClassifier.isFakeIP198($0) }) {
                // 隧道自身地址在 fake-ip 段（Clash 默认 198.18.0.1、Shadowrocket 28.0.0.1）只可能是代理 TUN，
                // 即使用户自定义了 route-address 只接管部分网段，也按 TUN 处理。
                role = .fullTunnel
            } else {
                role = .splitTunnel
            }
            for ip in allIPs {
                health.localIPRoles[ip] = role
            }

            switch role {
            case .physical:
                break
            case .fullTunnel:
                let isFake28 = v4s.contains(where: { NetworkClassifier.isFakeIP28($0) })
                health.shadowrocketTunnelUp = true
                if health.shadowrocketInterface == nil { health.shadowrocketInterface = iface }
                health.shadowrocketIPs.formUnion(allIPs)
                tunnels.append(TunnelInfo(interface: iface, label: isFake28 ? "SR" : "VPN", ips: Array(allIPs).sorted()))
            case .mesh:
                health.tailscaleTunnelUp = true
                if health.tailscaleInterface == nil { health.tailscaleInterface = iface }
                health.tailscaleIPs.formUnion(allIPs)
                tunnels.append(TunnelInfo(interface: iface, label: "TS", ips: Array(allIPs).sorted()))
            case .splitTunnel:
                // 没有任何网段路由的空闲隧道不展示，免得在状态栏里多一个“内网”。
                guard ifaceRoutes.contains(where: { $0.prefixLength < 32 })
                        || v4s.contains(where: { NetworkClassifier.isPrivateOrATrustRange($0) }) else { break }
                health.aTrustTunnelUp = true
                if health.aTrustInterface == nil { health.aTrustInterface = iface }
                health.aTrustIPs.formUnion(allIPs)
                tunnels.append(TunnelInfo(interface: iface, label: "内网", ips: Array(allIPs).sorted()))
            }
        }
        health.activeTunnels = tunnels
    }

    /// 由 ifconfig 与 netstat 的输出推导每张网卡的角色与隧道信息（纯函数，便于用真实快照测试）。
    static func applyInterfaceRoles(ifconfigOut: String, routesOut: String, to health: inout TunnelHealth) {
        let routes = parseRoutingTable(routesOut)
        var currentIface: String?
        var ifaceIPv4s: [String: [String]] = [:]
        var ifaceAllIPs: [String: Set<String>] = [:]
        var ifaceSubnets: [String: [IPv4Subnet]] = [:]

        for rawLine in ifconfigOut.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if !line.hasPrefix("\t") && !line.hasPrefix(" "), let colonIdx = line.firstIndex(of: ":") {
                let name = String(line[..<colonIdx])
                currentIface = name.hasPrefix("lo") ? nil : name
                continue
            }
            guard let iface = currentIface else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("inet ") {
                let tokens = trimmed.split(separator: " ").map(String.init)
                if tokens.count >= 2 {
                    let ip = tokens[1]
                    ifaceIPv4s[iface, default: []].append(ip)
                    ifaceAllIPs[iface, default: []].insert(ip)
                    if let maskIdx = tokens.firstIndex(of: "netmask"), maskIdx + 1 < tokens.count,
                       let prefix = netmaskPrefixLength(tokens[maskIdx + 1]),
                       let v4 = NetworkClassifier.parseIPv4(ip) {
                        ifaceSubnets[iface, default: []].append(IPv4Subnet(network: v4, prefixLength: prefix))
                    }
                }
            } else if trimmed.hasPrefix("inet6 ") {
                let tokens = trimmed.split(separator: " ")
                if tokens.count >= 2 {
                    let ip = NetworkClassifier.stripIPv6Scope(String(tokens[1]))
                    if !ip.lowercased().hasPrefix("fe80:") {
                        ifaceAllIPs[iface, default: []].insert(ip)
                    }
                }
            }
        }

        classifyInterfaces(
            ifaceIPv4s: ifaceIPv4s,
            ifaceAllIPs: ifaceAllIPs,
            ifaceSubnets: ifaceSubnets,
            routes: routes,
            to: &health
        )
    }

    static func collectTunnelHealth(settings: AppSettings) -> TunnelHealth {
        var health = TunnelHealth()
        let proxyInfo = detectActiveProxy(settings: settings)
        health.detectedProxyHost = proxyInfo.host
        health.detectedProxyPort = proxyInfo.port
        health.detectedProxySource = proxyInfo.source
        health.proxyPortOpen = proxyInfo.open
        health.detectedProxyAppName = proxyInfo.appName
        health.detectedProxyAppPath = proxyInfo.appPath

        let addrs = collectInterfaceAddressesNative()
        let routes = cachedRoutingTable()
        classifyInterfaces(
            ifaceIPv4s: addrs.ipv4s,
            ifaceAllIPs: addrs.allIPs,
            ifaceSubnets: addrs.subnets,
            routes: routes,
            to: &health
        )
        let tunnels = health.activeTunnels
        if health.detectedProxyAppPath == nil && health.shadowrocketTunnelUp,
           let running = identifyRunningProxyApp(portHint: proxyInfo.open ? proxyInfo.port : nil),
           let runningPath = running.bundlePath {
            health.detectedProxyAppPath = runningPath
            if health.detectedProxyAppName == nil {
                health.detectedProxyAppName = running.name
            }
        }
        if health.detectedProxyAppPath == nil && health.shadowrocketTunnelUp,
           let fallbackApp = RuleGenerator.detectedAnyProxyApp() {
            health.detectedProxyAppPath = fallbackApp.path
            if health.detectedProxyAppName == nil {
                health.detectedProxyAppName = fallbackApp.name
            }
        }
        if !health.proxyPortOpen && health.shadowrocketTunnelUp {
            let iface = health.shadowrocketInterface ?? "utun"
            if let appName = health.detectedProxyAppName, !appName.isEmpty {
                health.detectedProxySource = "纯 TUN 隧道 · \(appName) (\(iface))"
            } else {
                health.detectedProxySource = "纯 TUN 隧道 · \(iface)"
            }
        }
        health.activeTunnels = tunnels.sorted { lhs, rhs in
            let lRank = tunnelSortRank(lhs.label)
            let rRank = tunnelSortRank(rhs.label)
            if lRank != rRank { return lRank < rRank }
            let lNum = tunnelInterfaceNumber(lhs.interface)
            let rNum = tunnelInterfaceNumber(rhs.interface)
            if lNum != rNum { return lNum < rNum }
            return lhs.interface < rhs.interface
        }

        let claudeSettingsURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/settings.json")
        if let data = try? Data(contentsOf: claudeSettingsURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let env = json["env"] as? [String: Any] {
            let httpsProxy = (env["HTTPS_PROXY"] as? String) ?? (env["https_proxy"] as? String) ?? ""
            let httpProxy = (env["HTTP_PROXY"] as? String) ?? (env["http_proxy"] as? String) ?? ""
            let portNeedle = ":\(proxyInfo.port)"
            let boundUpstream = httpsProxy.contains(portNeedle) || httpProxy.contains(portNeedle)
            let guardNeedle = settings.guardProxyPort > 0 ? ":\(settings.guardProxyPort)" : ""
            let boundGuard = !guardNeedle.isEmpty && (httpsProxy.contains(guardNeedle) || httpProxy.contains(guardNeedle))
            health.claudeSettingsBound = boundUpstream || boundGuard
            health.claudeBoundToGuardProxy = boundGuard
            if let base = env["ANTHROPIC_BASE_URL"] as? String, !base.isEmpty {
                health.claudeBaseURL = base
            }
        }

        return health
    }

    private static func tunnelSortRank(_ label: String) -> Int {
        switch label {
        case "SR", "VPN": return 0
        case "TS": return 1
        case "内网": return 2
        default: return 3
        }
    }

    private static func tunnelInterfaceNumber(_ iface: String) -> Int {
        Int(iface.drop(while: { !$0.isNumber })) ?? Int.max
    }

    struct ProcessInfoEntry {
        let pid: Int32
        let ppid: Int32
        let args: String
        let executableDisplayName: String
        let executableBasename: String
    }

    static func parseProcessTable(commOut: String, argsOut: String) -> [Int32: ProcessInfoEntry] {
        var argsByPid: [Int32: String] = [:]
        for rawLine in argsOut.split(separator: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 2, let pid = Int32(parts[0]) else { continue }
            argsByPid[pid] = String(parts[1]).trimmingCharacters(in: .whitespaces)
        }

        var entries: [Int32: ProcessInfoEntry] = [:]
        for rawLine in commOut.split(separator: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 3,
                  let pid = Int32(parts[0]),
                  let ppid = Int32(parts[1]) else { continue }
            let commPath = String(parts[2]).trimmingCharacters(in: .whitespaces)
            let args = argsByPid[pid] ?? commPath
            let displayName = URL(fileURLWithPath: commPath).lastPathComponent
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackExec = args.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? args
            let finalDisplay = displayName.isEmpty
                ? URL(fileURLWithPath: fallbackExec).lastPathComponent
                : displayName
            entries[pid] = ProcessInfoEntry(
                pid: pid,
                ppid: ppid,
                args: args,
                executableDisplayName: finalDisplay,
                executableBasename: finalDisplay.lowercased()
            )
        }
        return entries
    }

    private static func readProcessPath(pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4096) // MAXPATHLEN * 4
        let len = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard len > 0 else { return nil }
        return String(cString: buf)
    }

    private static func readProcessArgsViaSysctl(pid: Int32) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: size_t = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size,
              size <= 262_144 else {
            return nil
        }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size else {
            return nil
        }
        buf[size - 1] = 0
        var argc: Int32 = 0
        memcpy(&argc, &buf, MemoryLayout<Int32>.size)
        var idx = MemoryLayout<Int32>.size
        while idx < size && buf[idx] != 0 { idx += 1 }
        while idx < size && buf[idx] == 0 { idx += 1 }
        guard idx < size else { return nil }

        var parts: [String] = []
        let limit = max(1, min(Int(argc), 24))
        buf.withUnsafeBufferPointer { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            while idx < size && parts.count < limit {
                let start = idx
                while idx < size && rawBuf[idx] != 0 { idx += 1 }
                if idx > start {
                    let s = String(cString: base + start)
                    if !s.isEmpty { parts.append(s) }
                }
                idx += 1
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private static func listAllProcessEntriesNative() -> [Int32: ProcessInfoEntry] {
        let estimated = proc_listallpids(nil, 0)
        let cap = max(512, Int(estimated) + 128)
        var pids = [Int32](repeating: 0, count: cap)
        let byteCount = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        guard byteCount > 0 else { return [:] }
        let count = Int(byteCount) / MemoryLayout<Int32>.size

        cacheLock.lock()
        let prevCache = processEntryCache
        cacheLock.unlock()

        var entries: [Int32: ProcessInfoEntry] = Dictionary(minimumCapacity: count)
        var nextCache: [Int32: (startSec: UInt64, entry: ProcessInfoEntry)] = Dictionary(minimumCapacity: count)
        var bsdInfo = proc_bsdinfo()
        let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)

        for i in 0..<count {
            let pid = pids[i]
            guard pid > 0 else { continue }
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, bsdSize) == bsdSize else { continue }

            let startSec = bsdInfo.pbi_start_tvsec
            if let cached = prevCache[pid], cached.startSec == startSec {
                entries[pid] = cached.entry
                nextCache[pid] = cached
                continue
            }

            let ppid = Int32(bsdInfo.pbi_ppid)
            let pbiName = withUnsafePointer(to: bsdInfo.pbi_name) { ptr -> String in
                ptr.withMemoryRebound(to: CChar.self, capacity: 2 * Int(MAXCOMLEN)) { String(cString: $0) }
            }
            let pbiComm = withUnsafePointer(to: bsdInfo.pbi_comm) { ptr -> String in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN)) { String(cString: $0) }
            }
            let path = readProcessPath(pid: pid)
            let args = readProcessArgsViaSysctl(pid: pid) ?? path ?? (pbiName.isEmpty ? pbiComm : pbiName)

            let pathLast = path.map { URL(fileURLWithPath: $0).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            let fallbackName = pbiName.isEmpty ? pbiComm : pbiName
            let displayName = pathLast.isEmpty ? fallbackName : pathLast

            let entry = ProcessInfoEntry(
                pid: pid,
                ppid: ppid,
                args: args,
                executableDisplayName: displayName,
                executableBasename: displayName.lowercased()
            )
            entries[pid] = entry
            nextCache[pid] = (startSec: startSec, entry: entry)
        }

        cacheLock.lock()
        processEntryCache = nextCache
        cacheLock.unlock()
        return entries
    }

    static func collectProcessMap(apps: [MonitoredAppConfig]) -> (pidToAppId: [Int32: String], pidToName: [Int32: String]) {
        let enabledApps = apps.filter { $0.enabled }
        let entries = listAllProcessEntriesNative()

        var pidToAppId: [Int32: String] = [:]
        var pidToName: [Int32: String] = [:]

        for (pid, entry) in entries {
            pidToName[pid] = entry.executableDisplayName.isEmpty ? "pid-\(pid)" : entry.executableDisplayName
            if let matchedApp = matchDirectApp(entry: entry, apps: enabledApps) {
                pidToAppId[pid] = matchedApp.id
            }
        }

        for (pid, entry) in entries where pidToAppId[pid] == nil {
            var currentPPID = entry.ppid
            var depth = 0
            while currentPPID > 1 && depth < 10 {
                if let appId = pidToAppId[currentPPID] {
                    pidToAppId[pid] = appId
                    break
                }
                guard let parent = entries[currentPPID] else { break }
                if shellNames.contains(parent.executableBasename) {
                    break
                }
                currentPPID = parent.ppid
                depth += 1
            }
        }

        return (pidToAppId, pidToName)
    }

    private static func matchDirectApp(entry: ProcessInfoEntry, apps: [MonitoredAppConfig]) -> MonitoredAppConfig? {
        let lowerArgs = entry.args.lowercased()
        for app in apps {
            if let bundlePath = app.bundlePath, !bundlePath.isEmpty {
                let lowerBundle = bundlePath.lowercased()
                if lowerArgs.contains(lowerBundle + "/") || lowerArgs == lowerBundle {
                    return app
                }
            }
            for pattern in app.processPatterns {
                let lowerPattern = pattern.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                guard !lowerPattern.isEmpty else { continue }
                if lowerPattern.contains("/") || lowerPattern.contains(" ") {
                    if lowerArgs.contains(lowerPattern) {
                        return app
                    }
                } else {
                    if entry.executableBasename == lowerPattern || entry.executableBasename == "\(lowerPattern).exe" {
                        return app
                    }
                }
            }
        }
        return nil
    }

    private static func tcpStateName(_ state: Int32) -> String {
        switch state {
        case TSI_S_ESTABLISHED: return "ESTABLISHED"
        case TSI_S_SYN_SENT: return "SYN_SENT"
        case TSI_S_SYN_RECEIVED: return "SYN_RECEIVED"
        case TSI_S__CLOSE_WAIT: return "CLOSE_WAIT"
        case TSI_S_FIN_WAIT_1: return "FIN_WAIT_1"
        case TSI_S_FIN_WAIT_2: return "FIN_WAIT_2"
        case TSI_S_CLOSING: return "CLOSING"
        case TSI_S_LAST_ACK: return "LAST_ACK"
        case TSI_S_TIME_WAIT: return "TIME_WAIT"
        case TSI_S_LISTEN: return "LISTEN"
        case TSI_S_CLOSED: return "CLOSED"
        default: return "TCP"
        }
    }

    private static func extractSocketEndpoints(from inSock: in_sockinfo) -> (localIP: String, localPort: Int, remoteIP: String, remotePort: Int)? {
        let localPort = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: inSock.insi_lport)))
        let remotePort = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: inSock.insi_fport)))
        guard remotePort > 0 else { return nil }

        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN) + 16)

        if (inSock.insi_vflag & UInt8(INI_IPV4)) != 0 {
            var lAddr = inSock.insi_laddr.ina_46.i46a_addr4
            var fAddr = inSock.insi_faddr.ina_46.i46a_addr4
            guard fAddr.s_addr != 0 else { return nil }
            guard inet_ntop(AF_INET, &lAddr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
            let localIP = String(cString: buf)
            guard inet_ntop(AF_INET, &fAddr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
            let remoteIP = String(cString: buf)
            return (localIP, localPort, remoteIP, remotePort)
        }

        if (inSock.insi_vflag & UInt8(INI_IPV6)) != 0 {
            var lAddr6 = inSock.insi_laddr.ina_6
            var fAddr6 = inSock.insi_faddr.ina_6
            guard inet_ntop(AF_INET6, &lAddr6, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil else { return nil }
            var localIP = NetworkClassifier.stripIPv6Scope(String(cString: buf))
            guard inet_ntop(AF_INET6, &fAddr6, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil else { return nil }
            var remoteIP = NetworkClassifier.stripIPv6Scope(String(cString: buf))
            if localIP.hasPrefix("::ffff:") { localIP = String(localIP.dropFirst(7)) }
            if remoteIP.hasPrefix("::ffff:") { remoteIP = String(remoteIP.dropFirst(7)) }
            guard remoteIP != "::" && remoteIP != "0.0.0.0" else { return nil }
            return (localIP, localPort, remoteIP, remotePort)
        }

        return nil
    }

    static func collectConnections(
        pidToAppId: [Int32: String],
        pidToName: [Int32: String],
        proxyHost: String,
        proxyPort: Int,
        tunnelHealth: TunnelHealth,
        customProxyByApp: [String: (host: String, port: Int)] = [:]
    ) -> [String: [ConnectionRecord]] {
        guard !pidToAppId.isEmpty else { return [:] }
        var byApp: [String: [ConnectionRecord]] = [:]
        var seenIds: Set<String> = []

        let fdStride = Int32(MemoryLayout<proc_fdinfo>.size)
        let sockSize = Int32(MemoryLayout<socket_fdinfo>.size)

        for (pid, appId) in pidToAppId {
            let neededBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard neededBytes > 0 else { continue }
            let maxFds = Int(neededBytes / fdStride) + 16
            var fdInfos = [proc_fdinfo](repeating: proc_fdinfo(), count: maxFds)
            let actualBytes = fdInfos.withUnsafeMutableBufferPointer { buf in
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buf.baseAddress, Int32(buf.count) * fdStride)
            }
            guard actualBytes > 0 else { continue }
            let fdCount = Int(actualBytes / fdStride)

            var sockInfo = socket_fdinfo()
            for idx in 0..<fdCount {
                let fdEntry = fdInfos[idx]
                guard fdEntry.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { continue }
                guard proc_pidfdinfo(pid, fdEntry.proc_fd, PROC_PIDFDSOCKETINFO, &sockInfo, sockSize) == sockSize else {
                    continue
                }

                let psi = sockInfo.psi
                let proto: String
                let state: String
                let endpoints: (localIP: String, localPort: Int, remoteIP: String, remotePort: Int)?

                switch psi.soi_kind {
                case Int32(SOCKINFO_TCP):
                    let tcp = psi.soi_proto.pri_tcp
                    guard tcp.tcpsi_state != TSI_S_LISTEN else { continue }
                    proto = "TCP"
                    state = tcpStateName(tcp.tcpsi_state)
                    endpoints = extractSocketEndpoints(from: tcp.tcpsi_ini)
                case Int32(SOCKINFO_IN):
                    guard psi.soi_protocol == IPPROTO_UDP else { continue }
                    proto = "UDP"
                    state = "UDP"
                    endpoints = extractSocketEndpoints(from: psi.soi_proto.pri_in)
                default:
                    continue
                }

                guard let ep = endpoints else { continue }
                let effectiveProxy = customProxyByApp[appId] ?? (host: proxyHost, port: proxyPort)
                guard let routeKind = NetworkClassifier.classify(
                    localIP: ep.localIP,
                    remoteIP: ep.remoteIP,
                    remotePort: ep.remotePort,
                    proxyHost: effectiveProxy.host,
                    proxyPort: effectiveProxy.port,
                    tunnelHealth: tunnelHealth
                ) else { continue }

                let recId = "\(pid)-\(proto)-\(ep.localIP):\(ep.localPort)-\(ep.remoteIP):\(ep.remotePort)"
                guard seenIds.insert(recId).inserted else { continue }
                let isWebRTC = NetworkClassifier.isWebRTCLeakConnection(
                    proto: proto,
                    remotePort: ep.remotePort,
                    routeKind: routeKind
                )

                let record = ConnectionRecord(
                    id: recId,
                    pid: pid,
                    processName: pidToName[pid] ?? "pid-\(pid)",
                    proto: proto,
                    localIP: ep.localIP,
                    localPort: ep.localPort,
                    remoteIP: ep.remoteIP,
                    remotePort: ep.remotePort,
                    state: state,
                    routeKind: routeKind,
                    isWebRTCLeak: isWebRTC
                )
                byApp[appId, default: []].append(record)
            }
        }

        return byApp
    }

    private static func parseEndpoint(_ raw: String) -> (ip: String, port: Int)? {
        guard let lastColon = raw.lastIndex(of: ":") else { return nil }
        let ipPart = String(raw[..<lastColon])
        let portPart = String(raw[raw.index(after: lastColon)...])
        guard let port = Int(portPart) else { return nil }
        let cleanIP = ipPart.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return (cleanIP, port)
    }

    static func collectNettopBytes() -> [Int32: (bytesIn: UInt64, bytesOut: UInt64)] {
        let out = runTool("/usr/bin/nettop", args: ["-P", "-L", "1", "-x", "-J", "bytes_in,bytes_out"], timeout: 6.0)
        var result: [Int32: (bytesIn: UInt64, bytesOut: UInt64)] = [:]

        for rawLine in out.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix(",bytes_in") else { continue }
            let cols = line.split(separator: ",", omittingEmptySubsequences: false)
            guard cols.count >= 3 else { continue }
            let namePid = String(cols[0])
            guard let dotIdx = namePid.lastIndex(of: "."),
                  let pid = Int32(namePid[namePid.index(after: dotIdx)...]),
                  let bytesIn = UInt64(cols[1]),
                  let bytesOut = UInt64(cols[2]) else { continue }
            result[pid] = (bytesIn, bytesOut)
        }

        return result
    }

    static func computeEffectiveLatencyMs(
        pretransferSec: Double?,
        startTransferSec: Double?,
        totalSec: Double?
    ) -> Int? {
        if let pre = pretransferSec, let start = startTransferSec, start > pre {
            return max(1, Int(((start - pre) * 1000.0).rounded()))
        }
        if let total = totalSec, total > 0 {
            return max(1, Int((total * 1000.0).rounded()))
        }
        return nil
    }

    static func probeExitIP(
        targetName: String,
        url: String,
        proxyHost: String,
        proxyPort: Int,
        expectedIP: String?,
        expectedCountry: String?
    ) -> ExitProbeResult {
        var curlArgs = ["-sS", "--max-time", "6"]
        if !proxyHost.isEmpty && proxyPort > 0 {
            curlArgs += ["-x", "http://\(proxyHost):\(proxyPort)"]
        }
        curlArgs += [
            "-w", "\n__TIME_PRE__:%{time_pretransfer}\n__TIME_START__:%{time_starttransfer}\n__TIME_TOTAL__:%{time_total}",
            url
        ]
        let out = runTool(
            "/usr/bin/curl",
            args: curlArgs,
            timeout: 7.5
        )

        var ip: String?
        var loc: String?
        var colo: String?
        var preSec: Double?
        var startSec: Double?
        var totalSec: Double?

        for rawLine in out.split(separator: "\n") {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("ip=") {
                ip = String(line.dropFirst(3))
            } else if line.hasPrefix("loc=") {
                loc = String(line.dropFirst(4))
            } else if line.hasPrefix("colo=") {
                colo = String(line.dropFirst(5))
            } else if line.hasPrefix("__TIME_PRE__:") {
                preSec = Double(line.dropFirst("__TIME_PRE__:".count))
            } else if line.hasPrefix("__TIME_START__:") {
                startSec = Double(line.dropFirst("__TIME_START__:".count))
            } else if line.hasPrefix("__TIME_TOTAL__:") {
                totalSec = Double(line.dropFirst("__TIME_TOTAL__:".count))
            }
        }
        let latencyMs = computeEffectiveLatencyMs(
            pretransferSec: preSec,
            startTransferSec: startSec,
            totalSec: totalSec
        )

        if loc == nil, let gl = extractRegionCodeFromBody(out) {
            loc = gl
            if colo == nil {
                colo = "GL=\(gl)"
            }
        }

        if (ip != nil && !ip!.isEmpty) || (loc != nil && !loc!.isEmpty) {
            var matches: Bool?
            if let expIP = expectedIP, !expIP.isEmpty {
                let countryOk = (expectedCountry == nil || expectedCountry!.isEmpty) || (loc == expectedCountry)
                matches = (ip == expIP) && countryOk
            } else if let expCountry = expectedCountry, !expCountry.isEmpty {
                matches = (loc == expCountry)
            }
            return ExitProbeResult(
                targetName: targetName,
                ip: ip,
                country: loc,
                colo: colo,
                latencyMs: latencyMs,
                error: nil,
                checkedAt: Date(),
                matchesExpected: matches
            )
        } else {
            let errText = out.trimmingCharacters(in: .whitespacesAndNewlines)
            let emptyErr = (proxyHost.isEmpty || proxyPort <= 0)
                ? "TUN 虚拟隧道未响应（已断网保护）"
                : "代理端口 \(proxyPort) 未响应（已断网保护）"
            let cleanErr = errText.isEmpty ? emptyErr : "未能解析出口地区信息（\(url)）"
            return ExitProbeResult(
                targetName: targetName,
                ip: nil,
                country: nil,
                colo: nil,
                latencyMs: latencyMs,
                error: cleanErr,
                checkedAt: Date(),
                matchesExpected: (expectedIP?.isEmpty == false || expectedCountry?.isEmpty == false) ? false : nil
            )
        }
    }

    static func extractRegionCodeFromBody(_ body: String) -> String? {
        for pattern in [#""GL"\s*:\s*"([A-Z]{2})""#, #""countryCode"\s*:\s*"([A-Z]{2})""#] {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
               let range = Range(match.range(at: 1), in: body) {
                return String(body[range]).uppercased()
            }
        }
        return nil
    }

    private static let claudeUnsupportedCountries: Set<String> = [
        "CN", "HK", "MO", "RU", "KP", "IR", "SY", "CU", "BY"
    ]

    private static let datacenterKeywords: [String] = [
        "amazon", "aws", "google cloud", "microsoft", "azure", "digitalocean",
        "vultr", "linode", "akamai", "ovh", "hetzner", "choopa", "oracle",
        "alibaba", "aliyun", "tencent", "huawei", "cloudflare", "fastly",
        "leaseweb", "contabo", "datacamp", "m247", "hosting", "datacenter",
        "data center", "cloud", "vps", "colo", "server"
    ]

    static func classifyExitIPQuality(
        ip: String,
        country: String,
        city: String,
        org: String,
        isp: String,
        asn: String,
        timezone: String? = nil,
        timezoneOffsetSeconds: Int? = nil
    ) -> ExitIPQuality {
        let upperCountry = country.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let unsupported = !upperCountry.isEmpty && claudeUnsupportedCountries.contains(upperCountry)
        let combined = "\(org) \(isp)".lowercased()
        let isDatacenter = datacenterKeywords.contains { combined.contains($0) }

        let verdict: String
        let hint: String?
        if unsupported {
            verdict = "不支持地区 (\(upperCountry))"
            hint = "当前出口地区 \(upperCountry) 不在 Claude 支持范围内，请先在代理客户端切换为美/日/英/新等支持的静态住宅或 ISP 节点。"
        } else if isDatacenter {
            verdict = "疑似机房/云厂商 IP（高风控）"
            hint = "检测到 ASN/ISP 属于数据中心（\(org.isEmpty ? isp : org)），高频使用易触发 Claude 风控或封号，强烈建议切换静态 ISP / 住宅 IP。"
        } else {
            verdict = "住宅 / 静态 ISP 出口（适合 Claude）"
            hint = nil
        }

        return ExitIPQuality(
            ip: ip,
            country: upperCountry,
            city: city,
            org: org,
            isp: isp,
            asn: asn,
            isHostingDatacenter: isDatacenter,
            isUnsupportedForClaude: unsupported,
            verdict: verdict,
            riskHint: hint,
            timezone: timezone,
            timezoneOffsetSeconds: timezoneOffsetSeconds
        )
    }

    static func probeExitIPQuality(proxyHost: String, proxyPort: Int) -> ExitIPQuality? {
        var ipwhoArgs = ["-sS", "--max-time", "6"]
        var ipinfoArgs = ["-sS", "--max-time", "6"]
        if !proxyHost.isEmpty && proxyPort > 0 {
            let proxyURL = "http://\(proxyHost):\(proxyPort)"
            ipwhoArgs += ["-x", proxyURL]
            ipinfoArgs += ["-x", proxyURL]
        }
        ipwhoArgs.append("https://ipwho.is/")
        ipinfoArgs.append("https://ipinfo.io/json")

        // Primary: ipwho.is (returns connection.isp / connection.org / connection.asn / country_code / city / timezone)
        let ipwhoOut = runTool(
            "/usr/bin/curl",
            args: ipwhoArgs,
            timeout: 7.5
        )
        if let data = ipwhoOut.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           (obj["success"] as? Bool) != false,
           let ip = obj["ip"] as? String, !ip.isEmpty {
            let conn = obj["connection"] as? [String: Any]
            let country = (obj["country_code"] as? String) ?? ""
            let city = (obj["city"] as? String) ?? ""
            let org = (conn?["org"] as? String) ?? ""
            let isp = (conn?["isp"] as? String) ?? ""
            let asnVal: String = {
                if let n = conn?["asn"] as? Int { return "AS\(n)" }
                if let s = conn?["asn"] as? String { return s }
                return ""
            }()
            let tzObj = obj["timezone"] as? [String: Any]
            let tzId = (tzObj?["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let tzOffset = (tzObj?["offset"] as? Int) ?? tzId.flatMap { TimeZone(identifier: $0)?.secondsFromGMT() }
            return classifyExitIPQuality(
                ip: ip,
                country: country,
                city: city,
                org: org,
                isp: isp,
                asn: asnVal,
                timezone: tzId,
                timezoneOffsetSeconds: tzOffset
            )
        }

        // Fallback: ipinfo.io/json
        let ipinfoOut = runTool(
            "/usr/bin/curl",
            args: ipinfoArgs,
            timeout: 7.5
        )
        if let data = ipinfoOut.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let ip = obj["ip"] as? String, !ip.isEmpty {
            let country = (obj["country"] as? String) ?? ""
            let city = (obj["city"] as? String) ?? ""
            let org = (obj["org"] as? String) ?? ""
            var asn = ""
            if org.hasPrefix("AS"), let spaceIdx = org.firstIndex(of: " ") {
                asn = String(org[..<spaceIdx])
            }
            let tzId = (obj["timezone"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let tzOffset = tzId.flatMap { TimeZone(identifier: $0)?.secondsFromGMT() }
            return classifyExitIPQuality(
                ip: ip,
                country: country,
                city: city,
                org: org,
                isp: org,
                asn: asn,
                timezone: tzId,
                timezoneOffsetSeconds: tzOffset
            )
        }

        return nil
    }

    // MARK: - DNS Leak & Timezone Consistency Probes

    static func isChinaMainlandDNS(geo: String) -> Bool {
        let lower = geo.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if lower.contains("taiwan") || lower.contains("hong kong") || lower.contains("macao") || lower.contains("macau") {
            return false
        }
        return lower.hasPrefix("china")
            || lower.contains("china mobile")
            || lower.contains("china telecom")
            || lower.contains("china unicom")
            || lower.contains("chinatelecom")
            || lower.contains("chinanet")
            || lower.contains("alibaba")
            || lower.contains("tencent")
            || lower.contains("cnnic")
    }

    private static func shortenDNSGeo(_ geo: String) -> String {
        let trimmed = geo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return trimmed
            .replacingOccurrences(of: " communications corporation", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: " Co., Ltd.", with: "", options: .caseInsensitive)
    }

    static func parseDNSLeakJSON(_ raw: String, exitCountry: String?, checkedAt: Date = Date()) -> DNSLeakProbeResult? {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let dnsObj = obj["dns"] as? [String: Any]
        let ednsObj = obj["edns"] as? [String: Any]
        let dnsIP = (dnsObj?["ip"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let dnsGeo = (dnsObj?["geo"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ednsIP = (ednsObj?["ip"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ednsGeo = (ednsObj?["geo"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let ip = dnsIP, !ip.isEmpty else {
            return nil
        }

        let cleanExitCountry = exitCountry?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let dnsIsCN = dnsGeo.map(isChinaMainlandDNS) ?? false
        let ednsIsCN = ednsGeo.map(isChinaMainlandDNS) ?? false

        if cleanExitCountry != "CN" && (dnsIsCN || ednsIsCN) {
            let leakIP = dnsIsCN ? ip : (ednsIP ?? ip)
            let rawGeo = dnsIsCN ? (dnsGeo ?? "") : (ednsGeo ?? dnsGeo ?? "")
            let shortGeo = shortenDNSGeo(rawGeo)
            let geoSuffix = shortGeo.isEmpty ? "" : "（\(shortGeo)）"
            return DNSLeakProbeResult(
                status: .leaked,
                resolverIP: dnsIP,
                resolverGeo: dnsGeo,
                ednsIP: ednsIP,
                ednsGeo: ednsGeo,
                detail: "检测到国内 DNS 解析出口 \(leakIP)\(geoSuffix)，可能暴露真实归属地",
                checkedAt: checkedAt
            )
        }

        let shortGeo = shortenDNSGeo(dnsGeo ?? "")
        let geoSuffix = shortGeo.isEmpty ? "" : "（\(shortGeo)）"
        return DNSLeakProbeResult(
            status: .safe,
            resolverIP: dnsIP,
            resolverGeo: dnsGeo,
            ednsIP: ednsIP,
            ednsGeo: ednsGeo,
            detail: "DNS 解析出口正常：\(ip)\(geoSuffix)",
            checkedAt: checkedAt
        )
    }

    private static func randomDNSToken(length: Int = 32) -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<length).map { _ in chars[Int.random(in: 0..<chars.count)] })
    }

    private static func formattedGeoSuffix(_ geo: String?) -> String {
        let shortGeo = shortenDNSGeo(geo ?? "")
        return shortGeo.isEmpty ? "" : "（\(shortGeo)）"
    }

    static func combineDNSLeakProbes(
        proxyResult: DNSLeakProbeResult?,
        directResult: DNSLeakProbeResult?,
        checkedAt: Date = Date()
    ) -> DNSLeakProbeResult {
        if let proxy = proxyResult, let direct = directResult {
            let proxyIP = proxy.resolverIP ?? "-"
            let proxySuffix = formattedGeoSuffix(proxy.resolverGeo)
            let directIP = direct.resolverIP ?? "-"
            let directSuffix = formattedGeoSuffix(direct.resolverGeo)

            if proxy.status == .safe && direct.status == .safe {
                return DNSLeakProbeResult(
                    status: .safe,
                    resolverIP: proxy.resolverIP,
                    resolverGeo: proxy.resolverGeo,
                    ednsIP: proxy.ednsIP,
                    ednsGeo: proxy.ednsGeo,
                    proxyResolverIP: proxy.resolverIP,
                    proxyResolverGeo: proxy.resolverGeo,
                    directResolverIP: direct.resolverIP,
                    directResolverGeo: direct.resolverGeo,
                    probeScope: "dual",
                    detail: "代理与系统 DNS 均走海外出口：\(proxyIP)\(proxySuffix)",
                    checkedAt: checkedAt
                )
            }

            if proxy.status == .safe && direct.status == .leaked {
                return DNSLeakProbeResult(
                    status: .splitRouting,
                    resolverIP: proxy.resolverIP,
                    resolverGeo: proxy.resolverGeo,
                    ednsIP: proxy.ednsIP,
                    ednsGeo: proxy.ednsGeo,
                    proxyResolverIP: proxy.resolverIP,
                    proxyResolverGeo: proxy.resolverGeo,
                    directResolverIP: direct.resolverIP,
                    directResolverGeo: direct.resolverGeo,
                    probeScope: "dual",
                    detail: "代理通道 DNS 正常（\(proxyIP)\(proxySuffix)），直连/本地解析走国内 DNS（\(directIP)\(directSuffix)）——规则分流下已走代理的 AI 服务不会泄露 DNS",
                    checkedAt: checkedAt
                )
            }

            if proxy.status == .leaked {
                let dnsIsCN = proxy.resolverGeo.map(isChinaMainlandDNS) ?? false
                let leakIP = dnsIsCN ? proxyIP : (proxy.ednsIP ?? proxyIP)
                let rawGeo = dnsIsCN ? proxy.resolverGeo : (proxy.ednsGeo ?? proxy.resolverGeo)
                let leakSuffix = formattedGeoSuffix(rawGeo)
                return DNSLeakProbeResult(
                    status: .leaked,
                    resolverIP: proxy.resolverIP,
                    resolverGeo: proxy.resolverGeo,
                    ednsIP: proxy.ednsIP,
                    ednsGeo: proxy.ednsGeo,
                    proxyResolverIP: proxy.resolverIP,
                    proxyResolverGeo: proxy.resolverGeo,
                    directResolverIP: direct.resolverIP,
                    directResolverGeo: direct.resolverGeo,
                    probeScope: "dual",
                    detail: "随机未知域名命中了国内 DNS \(leakIP)\(leakSuffix)——若开启规则分流，多因未带 no-resolve 的 IP-CIDR / GEOIP 规则触发本地预解析（GEOIP 常常已带 no-resolve，重点检查排在它前面的 IP-CIDR），已配代理规则的 AI 域名仍由远端解析",
                    checkedAt: checkedAt
                )
            }

            let chosen = proxy.status != .unknown ? proxy : direct
            return DNSLeakProbeResult(
                status: chosen.status,
                resolverIP: chosen.resolverIP,
                resolverGeo: chosen.resolverGeo,
                ednsIP: chosen.ednsIP,
                ednsGeo: chosen.ednsGeo,
                proxyResolverIP: proxy.resolverIP,
                proxyResolverGeo: proxy.resolverGeo,
                directResolverIP: direct.resolverIP,
                directResolverGeo: direct.resolverGeo,
                probeScope: "dual",
                detail: chosen.detail,
                checkedAt: checkedAt
            )
        }

        if let proxy = proxyResult {
            let ip = proxy.resolverIP ?? "-"
            let suffix = formattedGeoSuffix(proxy.resolverGeo)
            let detail: String
            switch proxy.status {
            case .safe:
                detail = "代理通道 DNS 解析出口正常：\(ip)\(suffix)"
            case .leaked:
                let dnsIsCN = proxy.resolverGeo.map(isChinaMainlandDNS) ?? false
                let leakIP = dnsIsCN ? ip : (proxy.ednsIP ?? ip)
                let rawGeo = dnsIsCN ? proxy.resolverGeo : (proxy.ednsGeo ?? proxy.resolverGeo)
                let leakSuffix = formattedGeoSuffix(rawGeo)
                detail = "代理通道对随机测试域名命中了国内 DNS \(leakIP)\(leakSuffix)——若开启规则分流，多因未带 no-resolve 的 IP-CIDR / GEOIP 规则触发本地预解析（GEOIP 常常已带 no-resolve，重点检查排在它前面的 IP-CIDR）"
            case .splitRouting, .unknown:
                detail = proxy.detail
            }
            return DNSLeakProbeResult(
                status: proxy.status,
                resolverIP: proxy.resolverIP,
                resolverGeo: proxy.resolverGeo,
                ednsIP: proxy.ednsIP,
                ednsGeo: proxy.ednsGeo,
                proxyResolverIP: proxy.resolverIP,
                proxyResolverGeo: proxy.resolverGeo,
                directResolverIP: nil,
                directResolverGeo: nil,
                probeScope: "proxy",
                detail: detail,
                checkedAt: checkedAt
            )
        }

        if let direct = directResult {
            let ip = direct.resolverIP ?? "-"
            let suffix = formattedGeoSuffix(direct.resolverGeo)
            let detail: String
            switch direct.status {
            case .safe:
                detail = "DNS 解析出口正常：\(ip)\(suffix)"
            case .leaked:
                let dnsIsCN = direct.resolverGeo.map(isChinaMainlandDNS) ?? false
                let leakIP = dnsIsCN ? ip : (direct.ednsIP ?? ip)
                let rawGeo = dnsIsCN ? direct.resolverGeo : (direct.ednsGeo ?? direct.resolverGeo)
                let leakSuffix = formattedGeoSuffix(rawGeo)
                detail = "随机测试域名命中了国内 DNS \(leakIP)\(leakSuffix)——若开启规则分流，多因未带 no-resolve 的 IP-CIDR / GEOIP 规则触发本地预解析（GEOIP 常常已带 no-resolve，重点检查排在它前面的 IP-CIDR），已配代理规则的 AI 域名仍由远端解析"
            case .splitRouting, .unknown:
                detail = direct.detail
            }
            return DNSLeakProbeResult(
                status: direct.status,
                resolverIP: direct.resolverIP,
                resolverGeo: direct.resolverGeo,
                ednsIP: direct.ednsIP,
                ednsGeo: direct.ednsGeo,
                proxyResolverIP: nil,
                proxyResolverGeo: nil,
                directResolverIP: direct.resolverIP,
                directResolverGeo: direct.resolverGeo,
                probeScope: "direct",
                detail: detail,
                checkedAt: checkedAt
            )
        }

        return DNSLeakProbeResult(
            status: .unknown,
            resolverIP: nil,
            resolverGeo: nil,
            ednsIP: nil,
            ednsGeo: nil,
            proxyResolverIP: nil,
            proxyResolverGeo: nil,
            directResolverIP: nil,
            directResolverGeo: nil,
            probeScope: nil,
            detail: "暂未获取到 DNS 出口信息，可点击「重新体检」重试",
            checkedAt: checkedAt
        )
    }

    /// 泄露展示 IP：解析器在国内用 resolver，仅 EDNS 在国内用 edns。
    private static func leakDisplayIP(_ sample: DNSLeakProbeResult) -> String? {
        if sample.resolverGeo.map(isChinaMainlandDNS) ?? false, let ip = sample.resolverIP, !ip.isEmpty { return ip }
        if sample.ednsGeo.map(isChinaMainlandDNS) ?? false, let ip = sample.ednsIP, !ip.isEmpty { return ip }
        return sample.resolverIP ?? sample.ednsIP
    }

    /// 同一通道 3 次采样（随机域名）：任一采样 status == leaked 即判 leaked（含仅 EDNS 在国内），
    /// resolverIP 列出去重后的泄露解析器 IP。
    static func aggregateChannel(_ results: [DNSLeakProbeResult?]) -> DNSLeakProbeResult? {
        let valid = results.compactMap { $0 }
        guard !valid.isEmpty else { return nil }
        let leaked = valid.filter { $0.status == .leaked }
        guard !leaked.isEmpty else { return valid[0] }
        let ips = leaked.compactMap { leakDisplayIP($0) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let base = leaked[0]
        let suffix = ips.count > 1 ? "（共 \(ips.count) 个解析器：\(ips.joined(separator: ", "))）" : ""
        var detail = base.detail
        if let idx = detail.range(of: "——若开启规则分流") {
            detail = String(detail[..<idx.lowerBound]) + "\(suffix)" + detail[idx.lowerBound...]
        }
        return DNSLeakProbeResult(
            status: base.status, resolverIP: base.resolverIP, resolverGeo: base.resolverGeo,
            ednsIP: base.ednsIP, ednsGeo: base.ednsGeo,
            proxyResolverIP: base.proxyResolverIP, proxyResolverGeo: base.proxyResolverGeo,
            directResolverIP: base.directResolverIP, directResolverGeo: base.directResolverGeo,
            probeScope: base.probeScope, detail: detail, checkedAt: base.checkedAt
        )
    }

    static func probeDNSLeak(proxyHost: String, proxyPort: Int, exitCountry: String?) -> DNSLeakProbeResult {
        let now = Date()
        let samples = 3
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .utility)
        var proxySamples = [DNSLeakProbeResult?](repeating: nil, count: samples)
        var directSamples = [DNSLeakProbeResult?](repeating: nil, count: samples)
        let lock = NSLock()

        // 6 个请求全部并发，单请求上限 4.5s，整体在 8s 内
        for i in 0..<samples {
            if !proxyHost.isEmpty && proxyPort > 0 {
                group.enter()
                queue.async {
                    let tok = randomDNSToken()
                    let out = runTool("/usr/bin/curl",
                        args: ["-sS", "--max-time", "4.5", "-x", "http://\(proxyHost):\(proxyPort)", "http://\(tok).edns.ip-api.com/json"],
                        timeout: 6.0)
                    lock.lock(); proxySamples[i] = parseDNSLeakJSON(out, exitCountry: exitCountry, checkedAt: now); lock.unlock()
                    group.leave()
                }
            }
            group.enter()
            queue.async {
                let tok = randomDNSToken()
                let out = runTool("/usr/bin/curl",
                    args: ["-sS", "--max-time", "4.5", "--noproxy", "*", "http://\(tok).edns.ip-api.com/json"],
                    timeout: 6.0)
                lock.lock(); directSamples[i] = parseDNSLeakJSON(out, exitCountry: exitCountry, checkedAt: now); lock.unlock()
                group.leave()
            }
        }
        _ = group.wait(timeout: .now() + 8.0)

        let proxyRes = aggregateChannel(proxySamples)
        let directRes = aggregateChannel(directSamples)
        if proxyRes != nil || directRes != nil {
            return combineDNSLeakProbes(proxyResult: proxyRes, directResult: directRes, checkedAt: now)
        }

        let scutilOut = runTool("/usr/sbin/scutil", args: ["--dns"], timeout: 2.0)
        let knownCNPublicDNS: Set<String> = [
            "223.5.5.5", "223.6.6.6", "119.29.29.29", "119.28.28.28",
            "114.114.114.114", "114.114.115.115", "180.76.76.76"
        ]
        for line in scutilOut.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("nameserver[") else { continue }
            if let colonIdx = trimmed.firstIndex(of: ":") {
                let dnsIP = trimmed[trimmed.index(after: colonIdx)...].trimmingCharacters(in: .whitespaces)
                if knownCNPublicDNS.contains(dnsIP) {
                    // 仅凭系统 DNS 是国内公共 DNS 不能判定泄露：分流环境下这是常态（L-113），降级为分流提示
                    return DNSLeakProbeResult(
                        status: .splitRouting,
                        resolverIP: dnsIP,
                        resolverGeo: "China Public DNS",
                        ednsIP: nil,
                        ednsGeo: nil,
                        proxyResolverIP: nil,
                        proxyResolverGeo: nil,
                        directResolverIP: dnsIP,
                        directResolverGeo: "China Public DNS",
                        probeScope: "system",
                        detail: "系统 DNS 为国内公共 DNS（\(dnsIP)），这在分流环境下是正常的；请确认 IP 规则带 no-resolve 且浏览器已关闭安全 DNS",
                        checkedAt: now
                    )
                }
            }
        }

        return combineDNSLeakProbes(proxyResult: nil, directResult: nil, checkedAt: now)
    }

    private static func formatUTCOffset(_ seconds: Int) -> String {
        let sign = seconds >= 0 ? "+" : "-"
        let absSec = abs(seconds)
        let hours = absSec / 3600
        let mins = (absSec % 3600) / 60
        if mins == 0 {
            return "UTC\(sign)\(hours)"
        }
        return String(format: "UTC%@%d:%02d", sign, hours, mins)
    }

    private static func inferredTimezoneOffset(forCountry code: String) -> (label: String, offsetSeconds: Int)? {
        switch code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "TW", "SG", "HK", "MO", "MY", "PH":
            return (code.uppercased(), 8 * 3600)
        case "JP", "KR":
            return (code.uppercased(), 9 * 3600)
        case "TH", "VN", "KH":
            return (code.uppercased(), 7 * 3600)
        case "GB", "IE", "PT":
            return (code.uppercased(), 0)
        case "DE", "FR", "NL", "IT", "ES", "CH", "SE", "NO":
            return (code.uppercased(), 3600)
        case "IN":
            return ("IN", 5 * 3600 + 1800)
        default:
            return nil
        }
    }

    static func evaluateTimezoneMatch(
        localTimeZone: TimeZone = .current,
        exitQuality: ExitIPQuality?,
        exitCountry: String?
    ) -> (matched: Bool, detail: String, guidance: String?) {
        let localOffset = localTimeZone.secondsFromGMT()
        let exitLabel: String
        let exitOffset: Int

        if let qOffset = exitQuality?.timezoneOffsetSeconds {
            exitOffset = qOffset
            exitLabel = (exitQuality?.timezone?.isEmpty == false)
                ? exitQuality!.timezone!
                : (exitQuality?.country.isEmpty == false ? exitQuality!.country : (exitCountry ?? "出口地区"))
        } else if let tzId = exitQuality?.timezone, !tzId.isEmpty, let tz = TimeZone(identifier: tzId) {
            exitOffset = tz.secondsFromGMT()
            exitLabel = tzId
        } else if let country = (exitQuality?.country.isEmpty == false ? exitQuality?.country : exitCountry),
                  let inferred = inferredTimezoneOffset(forCountry: country) {
            exitOffset = inferred.offsetSeconds
            exitLabel = inferred.label
        } else {
            return (true, "等待出口探测完成后比对时区", nil)
        }

        let diffSeconds = abs(localOffset - exitOffset)
        let localUTC = formatUTCOffset(localOffset)
        let exitUTC = formatUTCOffset(exitOffset)
        if diffSeconds <= 3600 {
            return (true, "本地时区 (\(localUTC)) 与出口地区 (\(exitLabel) \(exitUTC)) 一致", nil)
        }

        let diffHours = Int((Double(diffSeconds) / 3600.0).rounded())
        return (
            false,
            "本地时区 \(localTimeZone.identifier) (\(localUTC)) 与出口地区 \(exitLabel) (\(exitUTC)) 相差 \(diffHours) 小时",
            "主要影响网页端环境一致性（不扣核心分）；可在系统「日期与时间」调整，或关闭浏览器里旧地区的时区插件。"
        )
    }

    // MARK: - Kill Switch & Safe Launch

    @discardableResult
    static func freezeProcesses(_ pids: [Int32]) -> [Int32] {
        var affected: [Int32] = []
        let selfPid = getpid()
        for pid in pids where pid > 1 && pid != selfPid {
            if Darwin.kill(pid, SIGSTOP) == 0 {
                affected.append(pid)
            }
        }
        return affected
    }

    @discardableResult
    static func resumeProcesses(_ pids: [Int32]) -> [Int32] {
        var affected: [Int32] = []
        let selfPid = getpid()
        for pid in pids where pid > 1 && pid != selfPid {
            if Darwin.kill(pid, SIGCONT) == 0 {
                affected.append(pid)
            }
        }
        return affected
    }

    @discardableResult
    static func terminateProcesses(_ pids: [Int32]) -> [Int32] {
        var affected: [Int32] = []
        let selfPid = getpid()
        for pid in pids where pid > 1 && pid != selfPid {
            if Darwin.kill(pid, SIGTERM) == 0 {
                affected.append(pid)
            }
        }
        return affected
    }

    // MARK: - Active RFC 5389 STUN WebRTC Leak Probe

    static func probeWebRTCLeak(
        knownProxyExitIPs: Set<String>,
        activeWebRTCLeakApps: [String] = []
    ) -> WebRTCProbeResult {
        let now = Date()
        let stunServers: [(host: String, port: UInt16)] = [
            ("stun.cloudflare.com", 3478),
            ("stun.l.google.com", 19302)
        ]

        var stunExposedIP: String? = nil
        var usedServer: String? = nil

        for server in stunServers {
            if let ip = querySTUNPublicIPv4(host: server.host, port: server.port, timeoutMs: 1500) {
                stunExposedIP = ip
                usedServer = "\(server.host):\(server.port)"
                break
            }
        }

        if !activeWebRTCLeakApps.isEmpty {
            let appList = activeWebRTCLeakApps.joined(separator: "、")
            let ipNote = stunExposedIP.map { " · STUN 暴露 \($0)" } ?? ""
            return WebRTCProbeResult(
                status: .leaked,
                stunExposedIP: stunExposedIP,
                stunServer: usedServer,
                activeLeakApps: activeWebRTCLeakApps,
                detail: "检测到应用直连 WebRTC/UDP：\(appList)\(ipNote)",
                checkedAt: now
            )
        }

        if let stunIP = stunExposedIP {
            let matchesProxy = knownProxyExitIPs.isEmpty || knownProxyExitIPs.contains(stunIP)
            if matchesProxy {
                return WebRTCProbeResult(
                    status: .safeProtected,
                    stunExposedIP: stunIP,
                    stunServer: usedServer,
                    activeLeakApps: [],
                    detail: "WebRTC STUN 出口与代理一致 (\(stunIP))",
                    checkedAt: now
                )
            } else {
                return WebRTCProbeResult(
                    status: .leaked,
                    stunExposedIP: stunIP,
                    stunServer: usedServer,
                    activeLeakApps: [],
                    detail: "WebRTC STUN 暴露公网 IP \(stunIP)（与代理出口不一致）",
                    checkedAt: now
                )
            }
        }

        return WebRTCProbeResult(
            status: .safeBlocked,
            stunExposedIP: nil,
            stunServer: nil,
            activeLeakApps: [],
            detail: "公网 UDP STUN 已阻断，无 WebRTC 泄漏",
            checkedAt: now
        )
    }

    private static func querySTUNPublicIPv4(host: String, port: UInt16, timeoutMs: Int32) -> String? {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        hints.ai_protocol = IPPROTO_UDP

        var resPtr: UnsafeMutablePointer<addrinfo>?
        let portStr = "\(port)"
        guard getaddrinfo(host, portStr, &hints, &resPtr) == 0, let addrInfo = resPtr else {
            return nil
        }
        defer { freeaddrinfo(addrInfo) }

        let sock = Darwin.socket(addrInfo.pointee.ai_family, addrInfo.pointee.ai_socktype, addrInfo.pointee.ai_protocol)
        guard sock >= 0 else { return nil }
        defer { Darwin.close(sock) }

        let flags = Darwin.fcntl(sock, F_GETFL, 0)
        _ = Darwin.fcntl(sock, F_SETFL, flags | O_NONBLOCK)

        var txBytes = [UInt8](repeating: 0, count: 12)
        for i in 0..<12 {
            txBytes[i] = UInt8.random(in: 0...255)
        }
        let txData = Data(txBytes)
        let req = NetworkClassifier.buildSTUNBindingRequest(transactionId: txData)

        let sent = req.withUnsafeBytes { rawBuf -> Int in
            guard let base = rawBuf.baseAddress else { return -1 }
            return Darwin.sendto(sock, base, req.count, 0, addrInfo.pointee.ai_addr, addrInfo.pointee.ai_addrlen)
        }
        guard sent == req.count else { return nil }

        var pfd = pollfd(fd: sock, events: Int16(POLLIN), revents: 0)
        let pollRes = Darwin.poll(&pfd, 1, timeoutMs)
        guard pollRes > 0, (pfd.revents & Int16(POLLIN)) != 0 else { return nil }

        var recvBuf = [UInt8](repeating: 0, count: 1024)
        var srcAddr = sockaddr_storage()
        var srcLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let n = withUnsafeMutablePointer(to: &srcAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.recvfrom(sock, &recvBuf, recvBuf.count, 0, sockPtr, &srcLen)
            }
        }
        guard n >= 20 else { return nil }
        return NetworkClassifier.parseSTUNBindingResponse(Data(recvBuf.prefix(n)), expectedTransactionId: txData)
    }

    static func safeLaunchApp(bundlePath: String, proxyHost: String, proxyPort: Int, scheme: String = "socks5") {
        let name = URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent
        _ = runTool("/usr/bin/killall", args: [name], timeout: 2.0)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.35) {
            _ = runTool(
                "/usr/bin/open",
                args: [
                    "-a", bundlePath,
                    "--args",
                    "--proxy-server=\(scheme)://\(proxyHost):\(proxyPort)",
                    "--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE \(proxyHost)"
                ],
                timeout: 4.0
            )
        }
    }
}
