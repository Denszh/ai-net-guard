import Foundation

struct ProxyGroupInfo: Identifiable, Equatable, Sendable {
    var id: String { name }
    let name: String
    let type: String
    let now: String
    let all: [String]
    let canSwitch: Bool
    let nodeDelays: [String: Int]
}

struct ProxyControllerSnapshot: Equatable, Sendable {
    let available: Bool
    let source: String
    let groups: [ProxyGroupInfo]
    let error: String?
}

enum ProxyControllerClient {
    private static let switchableTypes: Set<String> = ["Selector", "Fallback", "URLTest", "LoadBalance"]

    private struct ControllerTarget: Sendable {
        let source: String
        let unixSocket: String?
        let baseURL: String
        let secret: String?
    }

    static func parseProxiesJSON(_ data: Data) -> [ProxyGroupInfo] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let proxies = obj["proxies"] as? [String: [String: Any]] else {
            return []
        }

        var delaysByName: [String: Int] = [:]
        for (key, item) in proxies {
            let name = (item["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? key
            if let history = item["history"] as? [[String: Any]],
               let last = history.last,
               let delay = last["delay"] as? Int,
               delay > 0 {
                delaysByName[name] = delay
            }
        }

        var groups: [ProxyGroupInfo] = []
        for (key, item) in proxies {
            let gType = (item["type"] as? String) ?? ""
            guard switchableTypes.contains(gType),
                  let all = item["all"] as? [String],
                  !all.isEmpty else {
                continue
            }
            let name = (item["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? key
            let now = (item["now"] as? String) ?? ""
            var nd: [String: Int] = [:]
            for member in all {
                if let d = delaysByName[member] {
                    nd[member] = d
                }
            }
            groups.append(ProxyGroupInfo(
                name: name,
                type: gType,
                now: now,
                all: all,
                canSwitch: gType == "Selector",
                nodeDelays: nd
            ))
        }

        groups.sort { a, b in
            if a.name == "GLOBAL" && b.name != "GLOBAL" { return false }
            if b.name == "GLOBAL" && a.name != "GLOBAL" { return true }
            if a.canSwitch != b.canSwitch { return a.canSwitch }
            return a.name.lowercased() < b.name.lowercased()
        }
        return groups
    }

    static func inferBestGroup(appName: String, customPolicyName: String, groups: [ProxyGroupInfo]) -> String? {
        guard !groups.isEmpty else { return nil }
        func findCI(_ target: String) -> String? {
            let t = target.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return nil }
            return groups.first(where: { $0.name.caseInsensitiveCompare(t) == .orderedSame })?.name
        }

        if let explicit = findCI(customPolicyName) {
            return explicit
        }

        let low = appName.lowercased()
        var hints: [String] = []
        if low.contains("google") || low.contains("chrome") || low.contains("gemini") || low.contains("antigravity") {
            hints = ["Google", "Gemini", "AI"]
        } else if low.contains("claude") {
            hints = ["Claude", "Anthropic", "AI", "OpenAI"]
        } else if low.contains("chatgpt") || low.contains("openai") || low.contains("codex") {
            hints = ["OpenAI", "ChatGPT", "AI"]
        } else if low.contains("telegram") {
            hints = ["Telegram"]
        } else if low.contains("youtube") {
            hints = ["YouTube"]
        } else if low.contains("cursor") {
            hints = ["Cursor", "AI", "OpenAI"]
        } else if low.contains("microsoft") || low.contains("edge") {
            hints = ["Microsoft", "Bing"]
        }

        for h in hints {
            if let match = findCI(h) {
                return match
            }
        }

        for fallback in ["Proxies", "PROXY", "Proxy", "节点选择", "Select", "Final", "MATCH"] {
            if let match = findCI(fallback) {
                return match
            }
        }
        return groups.first(where: { $0.canSwitch && $0.name != "GLOBAL" })?.name ?? groups.first?.name
    }

    private static func readMacControllerHints() -> (tcpAddr: String?, secret: String?, extraSockets: [String]) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let configs = [
            "\(home)/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/clash-verge.yaml",
            "\(home)/.config/clash.meta/config.yaml",
            "\(home)/.config/mihomo/config.yaml"
        ]
        var tcpAddr: String?
        var secret: String?
        var extraSockets: [String] = []

        for path in configs {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            for raw in text.components(separatedBy: .newlines) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("#") || line.isEmpty { continue }
                if line.hasPrefix("external-controller:") {
                    let val = stripQuotes(String(line.dropFirst("external-controller:".count)))
                    if !val.isEmpty { tcpAddr = val }
                } else if line.hasPrefix("secret:") {
                    let val = stripQuotes(String(line.dropFirst("secret:".count)))
                    if !val.isEmpty { secret = val }
                } else if line.hasPrefix("external-controller-unix:") {
                    let val = stripQuotes(String(line.dropFirst("external-controller-unix:".count)))
                    if !val.isEmpty { extraSockets.append(val) }
                }
            }
            if tcpAddr != nil || secret != nil || !extraSockets.isEmpty {
                break
            }
        }
        return (tcpAddr, secret, extraSockets)
    }

    private static func stripQuotes(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.count >= 2, (t.hasPrefix("'") && t.hasSuffix("'")) || (t.hasPrefix("\"") && t.hasSuffix("\"")) {
            t = String(t.dropFirst().dropLast())
        }
        return t
    }

    private static func discoverTargets() -> [ControllerTarget] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let hints = readMacControllerHints()

        var socketPaths = hints.extraSockets + [
            "/tmp/verge/verge-mihomo.sock",
            "\(home)/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/verge-mihomo.sock",
            "/tmp/mihomo.sock"
        ]
        var seenSock = Set<String>()
        socketPaths = socketPaths.filter { seenSock.insert($0).inserted }

        var targets: [ControllerTarget] = []
        for sock in socketPaths where fm.fileExists(atPath: sock) {
            targets.append(ControllerTarget(
                source: "Clash/Mihomo Socket (\(sock))",
                unixSocket: sock,
                baseURL: "http://localhost",
                secret: hints.secret
            ))
        }

        var tcpPorts: [String] = []
        if let rawTCP = hints.tcpAddr {
            var clean = rawTCP
                .replacingOccurrences(of: "http://", with: "")
                .replacingOccurrences(of: "https://", with: "")
            if clean.hasPrefix(":") { clean = "127.0.0.1" + clean }
            if clean.hasPrefix("0.0.0.0:") { clean = "127.0.0.1:" + clean.dropFirst("0.0.0.0:".count) }
            tcpPorts.append(clean)
        }
        tcpPorts.append(contentsOf: ["127.0.0.1:9097", "127.0.0.1:9090", "127.0.0.1:9099", "127.0.0.1:54321"])

        var seenTCP = Set<String>()
        for addr in tcpPorts where seenTCP.insert(addr).inserted {
            targets.append(ControllerTarget(
                source: "Clash/Mihomo Controller (\(addr))",
                unixSocket: nil,
                baseURL: "http://\(addr)",
                secret: hints.secret
            ))
        }
        return targets
    }

    static func listGroups() async -> ProxyControllerSnapshot {
        await Task.detached(priority: .userInitiated) {
            let targets = discoverTargets()
            for t in targets {
                var args = ["-sS", "--max-time", "1.5"]
                if let sock = t.unixSocket {
                    args.append(contentsOf: ["--unix-socket", sock])
                }
                if let sec = t.secret, !sec.isEmpty {
                    args.append(contentsOf: ["-H", "Authorization: Bearer \(sec)"])
                }
                args.append("\(t.baseURL)/proxies")

                let out = SystemCollectors.runTool("/usr/bin/curl", args: args, timeout: 2.2)
                guard let data = out.data(using: .utf8) else { continue }
                let groups = parseProxiesJSON(data)
                if !groups.isEmpty {
                    return ProxyControllerSnapshot(
                        available: true,
                        source: t.source,
                        groups: groups,
                        error: nil
                    )
                }
            }
            return ProxyControllerSnapshot(
                available: false,
                source: "",
                groups: [],
                error: "当前客户端未开启或不支持本地热切控制通道"
            )
        }.value
    }

    static func switchNode(group: String, node: String) async -> (ok: Bool, error: String?) {
        let g = group.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = node.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !g.isEmpty, !n.isEmpty else {
            return (false, "策略组与节点名不能为空")
        }

        return await Task.detached(priority: .userInitiated) {
            guard let bodyData = try? JSONSerialization.data(withJSONObject: ["name": n]),
                  let bodyText = String(data: bodyData, encoding: .utf8) else {
                return (false, "序列化请求体失败")
            }
            let encodedGroup = g.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? g
            let targets = discoverTargets()
            var lastErr = "未检测到可用的 Clash / Mihomo 控制接口"

            for t in targets {
                var args = ["-sS", "--max-time", "2.5", "-X", "PUT", "-w", "\n%{http_code}"]
                if let sock = t.unixSocket {
                    args.append(contentsOf: ["--unix-socket", sock])
                }
                args.append(contentsOf: ["-H", "Content-Type: application/json"])
                if let sec = t.secret, !sec.isEmpty {
                    args.append(contentsOf: ["-H", "Authorization: Bearer \(sec)"])
                }
                args.append(contentsOf: ["-d", bodyText, "\(t.baseURL)/proxies/\(encodedGroup)"])

                let raw = SystemCollectors.runTool("/usr/bin/curl", args: args, timeout: 3.0)
                let lines = raw.components(separatedBy: .newlines)
                if let codeStr = lines.last?.trimmingCharacters(in: .whitespacesAndNewlines),
                   let code = Int(codeStr),
                   code >= 200 && code < 300 {
                    return (true, nil)
                } else if let codeStr = lines.last?.trimmingCharacters(in: .whitespacesAndNewlines), !codeStr.isEmpty {
                    lastErr = "HTTP \(codeStr)"
                }
            }
            return (false, lastErr)
        }.value
    }
}
