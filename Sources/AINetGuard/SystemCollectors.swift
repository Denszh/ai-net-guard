import Darwin
import Foundation

enum SystemCollectors {
    private static let shellNames: Set<String> = [
        "zsh", "-zsh", "bash", "-bash", "sh", "-sh", "fish", "-fish",
        "dash", "csh", "tcsh", "login", "tmux", "screen"
    ]

    private static let commonProxyPorts: [Int] = [1087, 7897, 7890, 6152, 1082, 1080, 20171]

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
        let out = runTool("/usr/sbin/lsof", args: ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN"], timeout: 2.0)
        for rawLine in out.split(separator: "\n") {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("COMMAND") else { continue }
            guard let cmd = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) else { continue }
            let lower = cmd.lowercased()
            if lower.contains("macpacket") || lower.contains("shadow") { return "Shadowrocket" }
            if lower.contains("mihomo") || lower.contains("clash") { return "Clash" }
            if lower.contains("surge") { return "Surge" }
            if lower.contains("v2ray") || lower.contains("xray") { return "V2Ray/Xray" }
            if lower.contains("sing-box") { return "sing-box" }
            if lower.contains("nekoray") || lower.contains("nekobox") { return "Nekoray" }
            if lower.contains("quantumult") { return "Quantumult X" }
            return cmd.replacingOccurrences(of: "\\x20", with: " ")
        }
        return nil
    }

    static func detectActiveProxy(settings: AppSettings) -> (host: String, port: Int, open: Bool, source: String) {
        if !settings.autoDetectProxy {
            let isOpen = checkTCPPort(host: settings.proxyHost, port: settings.proxyPort)
            let proc = isOpen ? identifyListenerName(port: settings.proxyPort) : nil
            let src = isOpen ? "手动 (\(proc ?? "\(settings.proxyPort)"))" : "手动 \(settings.proxyPort) 离线"
            return (settings.proxyHost, settings.proxyPort, isOpen, src)
        }

        // 1. Check macOS system proxy via scutil --proxy
        let scOut = runTool("/usr/sbin/scutil", args: ["--proxy"], timeout: 2.0)
        var httpEnable = false
        var httpHost: String?
        var httpPort: Int?
        var socksEnable = false
        var socksHost: String?
        var socksPort: Int?

        for rawLine in scOut.split(separator: "\n") {
            let parts = rawLine.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            let val = parts[1].trimmingCharacters(in: .whitespaces)
            switch key {
            case "HTTPEnable": httpEnable = (val == "1")
            case "HTTPProxy": httpHost = val
            case "HTTPPort": httpPort = Int(val)
            case "SOCKSEnable": socksEnable = (val == "1")
            case "SOCKSProxy": socksHost = val
            case "SOCKSPort": socksPort = Int(val)
            default: break
            }
        }

        if httpEnable, let host = httpHost, let port = httpPort, checkTCPPort(host: host, port: port) {
            let proc = identifyListenerName(port: port) ?? "系统代理"
            return (host, port, true, "系统代理 · \(proc)")
        }
        if socksEnable, let host = socksHost, let port = socksPort, checkTCPPort(host: host, port: port) {
            let proc = identifyListenerName(port: port) ?? "系统 SOCKS"
            return (host, port, true, "系统代理 · \(proc)")
        }

        // 2. Fallback: probe preferred port first, then common proxy ports on 127.0.0.1
        var candidates = [settings.proxyPort]
        for p in commonProxyPorts where p != settings.proxyPort {
            candidates.append(p)
        }
        for port in candidates {
            if checkTCPPort(host: "127.0.0.1", port: port) {
                let proc = identifyListenerName(port: port) ?? "本地端口"
                return ("127.0.0.1", port, true, "自动发现 · \(proc)")
            }
        }

        return (settings.proxyHost, settings.proxyPort, false, "未检测到本地代理")
    }

    private static func defaultRouteInterface() -> String? {
        let out = runTool("/usr/sbin/netstat", args: ["-rn", "-f", "inet"], timeout: 2.5)
        for rawLine in out.split(separator: "\n") {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("default ") || line.hasPrefix("default\t") else { continue }
            let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if let netif = cols.last {
                let name = String(netif)
                if name.hasPrefix("utun") {
                    return name
                }
            }
            break
        }
        return nil
    }

    static func collectTunnelHealth(settings: AppSettings) -> TunnelHealth {
        var health = TunnelHealth()
        let proxyInfo = detectActiveProxy(settings: settings)
        health.detectedProxyHost = proxyInfo.host
        health.detectedProxyPort = proxyInfo.port
        health.detectedProxySource = proxyInfo.source
        health.proxyPortOpen = proxyInfo.open

        let defaultUTun = defaultRouteInterface()
        let ifconfigOut = runTool("/sbin/ifconfig", args: [])
        var currentIface: String?
        var ifaceIPv4s: [String: [String]] = [:]
        var ifaceAllIPs: [String: Set<String>] = [:]

        for rawLine in ifconfigOut.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if !line.hasPrefix("\t") && !line.hasPrefix(" "), let colonIdx = line.firstIndex(of: ":") {
                let name = String(line[..<colonIdx])
                currentIface = name.hasPrefix("utun") ? name : nil
                continue
            }
            guard let iface = currentIface else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("inet ") {
                let tokens = trimmed.split(separator: " ")
                if tokens.count >= 2 {
                    let ip = String(tokens[1])
                    ifaceIPv4s[iface, default: []].append(ip)
                    ifaceAllIPs[iface, default: []].insert(ip)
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

        var tunnels: [TunnelInfo] = []
        for (iface, v4s) in ifaceIPv4s.sorted(by: { $0.key < $1.key }) {
            let allIPs = ifaceAllIPs[iface] ?? []
            let isFake28 = v4s.contains(where: { NetworkClassifier.isFakeIP28($0) })
            let isTailscale = v4s.contains(where: { NetworkClassifier.isTailscaleCGNAT($0) })
            let isDefaultVPN = (iface == defaultUTun) && !isTailscale

            if isFake28 || isDefaultVPN {
                health.shadowrocketTunnelUp = true
                health.shadowrocketInterface = iface
                health.shadowrocketIPs.formUnion(allIPs)
                tunnels.append(TunnelInfo(interface: iface, label: isFake28 ? "SR" : "VPN", ips: Array(allIPs).sorted()))
            } else if isTailscale {
                health.tailscaleTunnelUp = true
                health.tailscaleInterface = iface
                health.tailscaleIPs.formUnion(allIPs)
                tunnels.append(TunnelInfo(interface: iface, label: "TS", ips: Array(allIPs).sorted()))
            } else if v4s.contains(where: { ip in
                guard let v4 = NetworkClassifier.parseIPv4(ip) else { return false }
                return NetworkClassifier.matchesCIDR(v4, network: NetworkClassifier.ipv4(10, 0, 0, 0), prefixLength: 8)
                    || NetworkClassifier.matchesCIDR(v4, network: NetworkClassifier.ipv4(172, 16, 0, 0), prefixLength: 12)
                    || NetworkClassifier.matchesCIDR(v4, network: NetworkClassifier.ipv4(198, 18, 0, 0), prefixLength: 15)
            }) {
                health.aTrustTunnelUp = true
                health.aTrustInterface = iface
                health.aTrustIPs.formUnion(allIPs)
                tunnels.append(TunnelInfo(interface: iface, label: "内网", ips: Array(allIPs).sorted()))
            }
        }
        health.activeTunnels = tunnels

        let claudeSettingsURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/settings.json")
        if let data = try? Data(contentsOf: claudeSettingsURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let env = json["env"] as? [String: Any] {
            let httpsProxy = (env["HTTPS_PROXY"] as? String) ?? (env["https_proxy"] as? String) ?? ""
            let httpProxy = (env["HTTP_PROXY"] as? String) ?? (env["http_proxy"] as? String) ?? ""
            let portNeedle = ":\(proxyInfo.port)"
            health.claudeSettingsBound = httpsProxy.contains(portNeedle) || httpProxy.contains(portNeedle)
            if let base = env["ANTHROPIC_BASE_URL"] as? String, !base.isEmpty {
                health.claudeBaseURL = base
            }
        }

        return health
    }

    struct ProcessInfoEntry {
        let pid: Int32
        let ppid: Int32
        let args: String
        let executableBasename: String
    }

    static func collectProcessMap(apps: [MonitoredAppConfig]) -> (pidToAppId: [Int32: String], pidToName: [Int32: String]) {
        let enabledApps = apps.filter { $0.enabled }
        let psOut = runTool("/bin/ps", args: ["-axo", "pid=,ppid=,args="])

        var entries: [Int32: ProcessInfoEntry] = [:]
        for rawLine in psOut.split(separator: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 3,
                  let pid = Int32(parts[0]),
                  let ppid = Int32(parts[1]) else { continue }
            let args = String(parts[2])
            let execToken = args.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? args
            let basename = URL(fileURLWithPath: execToken).lastPathComponent.lowercased()
            entries[pid] = ProcessInfoEntry(pid: pid, ppid: ppid, args: args, executableBasename: basename)
        }

        var pidToAppId: [Int32: String] = [:]
        var pidToName: [Int32: String] = [:]

        for (pid, entry) in entries {
            pidToName[pid] = entry.executableBasename.isEmpty ? "pid-\(pid)" : entry.executableBasename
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

    static func collectConnections(
        pidToAppId: [Int32: String],
        pidToName: [Int32: String],
        proxyHost: String,
        proxyPort: Int,
        tunnelHealth: TunnelHealth
    ) -> [String: [ConnectionRecord]] {
        let pids = pidToAppId.keys.sorted()
        guard !pids.isEmpty else { return [:] }
        let pidArg = pids.map(String.init).joined(separator: ",")
        let lsofOut = runTool("/usr/sbin/lsof", args: ["-nP", "-a", "-p", pidArg, "-iTCP", "-iUDP"], timeout: 5.0)
        var byApp: [String: [ConnectionRecord]] = [:]
        var seenIds: Set<String> = []

        for rawLine in lsofOut.split(separator: "\n") {
            let line = String(rawLine)
            guard line.contains("->") else { continue }
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count >= 9, let pid = Int32(fields[1]) else { continue }
            guard let appId = pidToAppId[pid] else { continue }

            guard let nodeIdx = fields.firstIndex(where: { $0 == "TCP" || $0 == "UDP" }),
                  nodeIdx + 1 < fields.count else { continue }
            let proto = String(fields[nodeIdx])
            let endpointStr = String(fields[nodeIdx + 1])
            let rawState = (nodeIdx + 2 < fields.count) ? String(fields[nodeIdx + 2]) : ""
            let state = rawState.trimmingCharacters(in: CharacterSet(charactersIn: "()"))

            let arrowParts = endpointStr.components(separatedBy: "->")
            guard arrowParts.count == 2,
                  let local = parseEndpoint(arrowParts[0]),
                  let remote = parseEndpoint(arrowParts[1]) else { continue }

            guard let routeKind = NetworkClassifier.classify(
                localIP: local.ip,
                remoteIP: remote.ip,
                remotePort: remote.port,
                proxyHost: proxyHost,
                proxyPort: proxyPort,
                tunnelHealth: tunnelHealth
            ) else { continue }

            let recId = "\(pid)-\(proto)-\(local.ip):\(local.port)-\(remote.ip):\(remote.port)"
            guard seenIds.insert(recId).inserted else { continue }

            let record = ConnectionRecord(
                id: recId,
                pid: pid,
                processName: pidToName[pid] ?? String(fields[0]),
                proto: proto,
                localIP: local.ip,
                localPort: local.port,
                remoteIP: remote.ip,
                remotePort: remote.port,
                state: state.isEmpty ? proto : state,
                routeKind: routeKind
            )
            byApp[appId, default: []].append(record)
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

    static func probeExitIP(
        targetName: String,
        url: String,
        proxyHost: String,
        proxyPort: Int,
        expectedIP: String?,
        expectedCountry: String?
    ) -> ExitProbeResult {
        let proxyURL = "http://\(proxyHost):\(proxyPort)"
        let out = runTool(
            "/usr/bin/curl",
            args: ["-sS", "--max-time", "6", "-x", proxyURL, "-w", "\n__TIME_SEC__:%{time_total}", url],
            timeout: 7.5
        )

        var ip: String?
        var loc: String?
        var colo: String?
        var latencyMs: Int?

        for rawLine in out.split(separator: "\n") {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("ip=") {
                ip = String(line.dropFirst(3))
            } else if line.hasPrefix("loc=") {
                loc = String(line.dropFirst(4))
            } else if line.hasPrefix("colo=") {
                colo = String(line.dropFirst(5))
            } else if line.hasPrefix("__TIME_SEC__:") {
                if let sec = Double(line.dropFirst("__TIME_SEC__:".count)) {
                    latencyMs = Int((sec * 1000.0).rounded())
                }
            }
        }

        if let ip, !ip.isEmpty {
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
            let cleanErr = errText.isEmpty ? "代理端口 \(proxyPort) 未响应（已断网保护）" : errText
            return ExitProbeResult(
                targetName: targetName,
                ip: nil,
                country: nil,
                colo: nil,
                latencyMs: nil,
                error: cleanErr,
                checkedAt: Date(),
                matchesExpected: (expectedIP?.isEmpty == false || expectedCountry?.isEmpty == false) ? false : nil
            )
        }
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

    static func safeLaunchApp(bundlePath: String, proxyHost: String, proxyPort: Int) {
        let name = URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent
        _ = runTool("/usr/bin/killall", args: [name], timeout: 2.0)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.35) {
            _ = runTool(
                "/usr/bin/open",
                args: [
                    "-a", bundlePath,
                    "--args",
                    "--proxy-server=socks5://\(proxyHost):\(proxyPort)",
                    "--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE \(proxyHost)"
                ],
                timeout: 4.0
            )
        }
    }
}
