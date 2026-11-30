import Foundation

struct CLIExecutionResult {
    let exitCode: Int32
    let output: String
}

enum CLIRunner {
    static let version = "1.1.1"

    private static let handledCommands: Set<String> = [
        "help", "-h", "--help",
        "version", "-v", "--version",
        "status", "audit", "fix", "rules", "dry-run",
        "install-cli", "mcp-config", "mcp",
        "--self-test", "--dump-snapshot"
    ]

    static func shouldHandle(arguments: [String]) -> Bool {
        guard arguments.count >= 2 else { return false }
        let arg1 = arguments[1]
        if arg1.hasPrefix("-psn_") || arg1.hasPrefix("-NS") || arg1.hasPrefix("-Apple") {
            return false
        }
        return handledCommands.contains(arg1)
    }

    static func run(arguments: [String]) -> Int32 {
        let cmd = arguments.count >= 2 ? arguments[1] : "help"
        let subArgs = Array(arguments.dropFirst(2))

        switch cmd {
        case "--self-test":
            return SelfTest.runAllTests() ? 0 : 1
        case "--dump-snapshot":
            SelfTest.runLiveSnapshotDump()
            return 0
        case "help", "-h", "--help":
            print(helpText())
            return 0
        case "version", "-v", "--version":
            print("AINetGuard \(version)")
            return 0
        case "mcp":
            MCPServer.runStdioLoop()
            return 0
        case "install-cli":
            let customDir = value(after: "--dir", in: subArgs).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            let res = customDir.map { AgentPromptBuilder.installCLI(dir: $0) } ?? AgentPromptBuilder.installCLI()
            switch res {
            case .success(let msg):
                print(msg)
                return 0
            case .failure(let err):
                fputs("安装失败: \(err.localizedDescription)\n", stderr)
                return 1
            }
        case "mcp-config":
            let client = value(after: "--client", in: subArgs) ?? "generic"
            if client == "claude" {
                print(AgentPromptBuilder.claudeMCPAddCommand())
            } else {
                print(AgentPromptBuilder.mcpJSONSnippet())
            }
            return 0
        case "status":
            let asJSON = subArgs.contains("--json")
            let noProbe = subArgs.contains("--no-probe")
            let out = statusOutput(asJSON: asJSON, probeExit: !noProbe)
            print(out)
            return 0
        case "audit":
            let asJSON = subArgs.contains("--json")
            let noProbe = subArgs.contains("--no-probe")
            let (out, passedAll) = auditOutput(asJSON: asJSON, probeExit: !noProbe)
            print(out)
            return passedAll ? 0 : 2
        case "fix":
            let res = runFixCommand(args: subArgs)
            print(res.output)
            return res.exitCode
        case "rules":
            let res = runRulesCommand(args: subArgs)
            print(res.output)
            return res.exitCode
        case "dry-run":
            let asJSON = subArgs.contains("--json")
            let res = dryRunOutput(asJSON: asJSON)
            print(res.output)
            return res.exitCode
        default:
            fputs("未知命令: \(cmd)\n", stderr)
            print(helpText())
            return 1
        }
    }

    static func collectAuditPayload(probeExit: Bool) -> (
        settings: AppSettings,
        health: TunnelHealth,
        snapshots: [AppNetworkSnapshot],
        claudeProbe: ExitProbeResult?,
        report: HealthAuditReport
    ) {
        let settings = ConfigStore.load()
        let health = SystemCollectors.collectTunnelHealth(settings: settings)
        let (pidToAppId, pidToName) = SystemCollectors.collectProcessMap(apps: settings.monitoredApps)
        let connsByApp = SystemCollectors.collectConnections(
            pidToAppId: pidToAppId,
            pidToName: pidToName,
            proxyHost: health.detectedProxyHost,
            proxyPort: health.detectedProxyPort,
            tunnelHealth: health
        )

        var pidsByApp: [String: [Int32]] = [:]
        for (pid, appId) in pidToAppId {
            pidsByApp[appId, default: []].append(pid)
        }

        var claudeProbe: ExitProbeResult? = nil
        if probeExit && health.proxyPortOpen {
            claudeProbe = SystemCollectors.probeExitIP(
                targetName: "Claude",
                url: "https://claude.ai/cdn-cgi/trace",
                proxyHost: health.detectedProxyHost,
                proxyPort: health.detectedProxyPort,
                expectedIP: settings.expectedExitIP,
                expectedCountry: settings.expectedExitCountry
            )
        }

        var snapshots: [AppNetworkSnapshot] = []
        for cfg in settings.monitoredApps where cfg.enabled {
            let pids = (pidsByApp[cfg.id] ?? []).sorted()
            let allRecords = connsByApp[cfg.id] ?? []
            let nonIPC = allRecords.filter { $0.routeKind != .localIPC }
                .sorted { $0.routeKind.priorityRank > $1.routeKind.priorityRank }
            let ipc = allRecords.filter { $0.routeKind == .localIPC }
            let hasDirectLeak = nonIPC.contains { $0.routeKind == .directLeak }
            let hasTunWarning = cfg.requireExplicitProxy && nonIPC.contains { $0.routeKind == .shadowrocketTUN }
            let geoViolation: String? = cfg.hasGeoFenceRule
                ? NetworkClassifier.evaluateGeoFence(
                    expectedCountries: cfg.expectedCountries,
                    expectedIPPrefix: cfg.expectedIPPrefix,
                    actualIP: claudeProbe?.ip,
                    actualCountry: claudeProbe?.country
                )
                : nil

            let exitIPDrift: String? = cfg.freezeOnExitIPChange
                ? NetworkClassifier.evaluateExitIPDrift(
                    expectedExitIP: settings.expectedExitIP,
                    lastStableIP: nil,
                    actualIP: claudeProbe?.ip,
                    actualCountry: claudeProbe?.country,
                    strictLockEnabled: cfg.freezeOnExitIPChange
                )
                : nil

            snapshots.append(AppNetworkSnapshot(
                config: cfg,
                isRunning: !pids.isEmpty,
                pids: pids,
                connections: nonIPC,
                localIPCConnections: ipc,
                totalBytesIn: 0,
                totalBytesOut: 0,
                speedInBps: 0,
                speedOutBps: 0,
                history: [],
                primaryRoute: nonIPC.first?.routeKind ?? (ipc.isEmpty ? nil : .localIPC),
                hasDirectLeak: hasDirectLeak,
                hasTunnelOnlyWarning: hasTunWarning,
                isFrozen: false,
                appExitProbe: claudeProbe,
                geoViolationMessage: geoViolation,
                exitIPDriftMessage: exitIPDrift
            ))
        }

        let report = HealthAuditEngine.runAudit(
            settings: settings,
            tunnelHealth: health,
            snapshots: snapshots,
            claudeProbe: claudeProbe
        )
        return (settings, health, snapshots, claudeProbe, report)
    }

    static func statusOutput(asJSON: Bool, probeExit: Bool) -> String {
        let payload = collectAuditPayload(probeExit: probeExit)
        if asJSON {
            let obj: [String: Any] = [
                "proxy": [
                    "source": payload.health.detectedProxySource,
                    "host": payload.health.detectedProxyHost,
                    "port": payload.health.detectedProxyPort,
                    "portOpen": payload.health.proxyPortOpen,
                    "autoDetect": payload.settings.autoDetectProxy
                ],
                "tunnels": payload.health.activeTunnels.map {
                    ["label": $0.label, "interface": $0.interface, "ips": $0.ips]
                },
                "claudeCLIBound": payload.health.claudeSettingsBound,
                "killSwitch": [
                    "enabled": payload.settings.killSwitchEnabled,
                    "action": payload.settings.killSwitchAction.rawValue
                ],
                "exitProbe": payload.claudeProbe.map { p in
                    [
                        "ip": p.ip ?? "",
                        "country": p.country ?? "",
                        "colo": p.colo ?? "",
                        "latencyMs": p.latencyMs ?? -1,
                        "matchesExpected": p.matchesExpected as Any,
                        "error": p.error ?? ""
                    ] as [String: Any]
                } as Any,
                "apps": payload.snapshots.map { snap in
                    [
                        "id": snap.id,
                        "name": snap.config.name,
                        "running": snap.isRunning,
                        "pidCount": snap.pids.count,
                        "primaryRoute": snap.primaryRoute?.rawValue ?? "none",
                        "hasDirectLeak": snap.hasDirectLeak,
                        "geoViolation": snap.geoViolationMessage ?? "",
                        "connections": snap.connections.prefix(15).map {
                            [
                                "process": $0.processName,
                                "pid": $0.pid,
                                "remote": $0.remoteEndpoint,
                                "route": $0.routeKind.rawValue
                            ] as [String: Any]
                        }
                    ] as [String: Any]
                }
            ]
            return prettyJSON(obj)
        }

        var lines: [String] = []
        lines.append("AI NetGuard \(version) 状态快照")
        lines.append("代理: \(payload.health.detectedProxySource) (\(payload.health.detectedProxyHost):\(payload.health.detectedProxyPort)) · \(payload.health.proxyPortOpen ? "在线" : "离线")")
        let tunText = payload.health.activeTunnels.isEmpty
            ? "无"
            : payload.health.activeTunnels.map { "\($0.label):\($0.interface)" }.joined(separator: ", ")
        lines.append("隧道: \(tunText)")
        if let p = payload.claudeProbe {
            lines.append("出口: \(p.ip ?? "-") (\(p.country ?? "?")/\(p.colo ?? "-"), \(p.latencyMs ?? 0)ms)")
        }
        lines.append("断网保护: \(payload.settings.killSwitchEnabled ? "已开启 (\(payload.settings.killSwitchAction.shortLabel))" : "未开启") | CLI 死绑: \(payload.health.claudeSettingsBound ? "已绑定" : "未绑定")")
        lines.append("")
        for snap in payload.snapshots {
            let route = snap.primaryRoute?.shortLabel ?? (snap.isRunning ? "空闲" : "未运行")
            lines.append("• \(snap.config.name): pids=\(snap.pids.count), route=\(route), conns=\(snap.connections.count)\(snap.hasDirectLeak ? " [LEAK!]" : "")")
        }
        return lines.joined(separator: "\n")
    }

    static func auditOutput(asJSON: Bool, probeExit: Bool) -> (String, Bool) {
        let payload = collectAuditPayload(probeExit: probeExit)
        let report = payload.report
        if asJSON {
            let obj: [String: Any] = [
                "score": report.score,
                "proxy": [
                    "host": payload.health.detectedProxyHost,
                    "port": payload.health.detectedProxyPort,
                    "portOpen": payload.health.proxyPortOpen,
                    "source": payload.health.detectedProxySource
                ],
                "items": report.items.map { item in
                    [
                        "id": item.id,
                        "title": item.title,
                        "detail": item.detail,
                        "guidance": item.guidance ?? "",
                        "points": item.points,
                        "maxPoints": item.maxPoints,
                        "passed": item.passed,
                        "fixAction": item.fixAction?.rawValue ?? "",
                        "secondaryAction": item.secondaryAction?.rawValue ?? ""
                    ] as [String: Any]
                },
                "agentFixPrompt": AgentPromptBuilder.auditFixPrompt(
                    report: report,
                    health: payload.health,
                    settings: payload.settings
                )
            ]
            return (prettyJSON(obj), report.items.allSatisfy(\.passed))
        }

        var lines: [String] = []
        lines.append("AI NetGuard 安全体检评分: \(report.score)/100")
        lines.append("代理通道: \(payload.health.detectedProxySource) (\(payload.health.detectedProxyHost):\(payload.health.detectedProxyPort))")
        lines.append("")
        for item in report.items {
            let mark = item.passed ? (item.points == item.maxPoints ? "PASS" : "WARN") : "FAIL"
            lines.append("[\(mark)] \(item.title) (\(item.points)/\(item.maxPoints)) - \(item.detail)")
            if let g = item.guidance, (!item.passed || item.points < item.maxPoints) {
                lines.append("       指引: \(g)")
            }
        }
        return (lines.joined(separator: "\n"), report.items.allSatisfy(\.passed))
    }

    static func runFixCommand(args: [String]) -> CLIExecutionResult {
        guard let target = args.first else {
            return CLIExecutionResult(exitCode: 1, output: "缺少修复子命令。可选: kill-switch | claude-cli | lock-exit | proxy | geo | all")
        }
        let rest = Array(args.dropFirst())
        var settings = ConfigStore.load()
        let health = SystemCollectors.collectTunnelHealth(settings: settings)

        switch target {
        case "kill-switch":
            if rest.contains("--off") {
                settings.killSwitchEnabled = false
            } else if rest.contains("--on") || (!rest.contains("--ip-drift-on") && !rest.contains("--ip-drift-off")) {
                settings.killSwitchEnabled = true
            }
            if rest.contains("--ip-drift-on") {
                settings.killSwitchOnExitIPDrift = true
            } else if rest.contains("--ip-drift-off") {
                settings.killSwitchOnExitIPDrift = false
            }
            if let act = value(after: "--action", in: rest) {
                switch act.lowercased() {
                case "freeze", "sigstop": settings.killSwitchAction = .freezeSIGSTOP
                case "terminate", "sigterm", "kill": settings.killSwitchAction = .terminateSIGTERM
                case "alert", "alertonly": settings.killSwitchAction = .alertOnly
                default: return CLIExecutionResult(exitCode: 1, output: "未知 action: \(act)（支持 freeze | terminate | alert）")
                }
            }
            ConfigStore.save(settings)
            return CLIExecutionResult(
                exitCode: 0,
                output: "已更新断网保护: \(settings.killSwitchEnabled ? "开启" : "关闭")（策略: \(settings.killSwitchAction.shortLabel)，IP漂移联动: \(settings.killSwitchOnExitIPDrift ? "开启" : "关闭")）"
            )

        case "claude-cli":
            let unbind = rest.contains("--unbind")
            let host = value(after: "--host", in: rest) ?? health.detectedProxyHost
            let port = value(after: "--port", in: rest).flatMap(Int.init) ?? health.detectedProxyPort
            switch ConfigStore.toggleClaudeCLIProxyLock(enable: !unbind, host: host, port: port) {
            case .success(let msg): return CLIExecutionResult(exitCode: 0, output: msg)
            case .failure(let err): return CLIExecutionResult(exitCode: 1, output: "操作失败: \(err.localizedDescription)")
            }

        case "lock-exit":
            guard health.proxyPortOpen else {
                return CLIExecutionResult(exitCode: 1, output: "当前代理端口 \(health.detectedProxyHost):\(health.detectedProxyPort) 未在线，无法探测并锁定出口 IP")
            }
            let probe = SystemCollectors.probeExitIP(
                targetName: "Claude",
                url: "https://claude.ai/cdn-cgi/trace",
                proxyHost: health.detectedProxyHost,
                proxyPort: health.detectedProxyPort,
                expectedIP: nil,
                expectedCountry: nil
            )
            guard let ip = probe.ip, !ip.isEmpty else {
                return CLIExecutionResult(exitCode: 1, output: "出口探测失败: \(probe.error ?? "无响应")")
            }
            settings.expectedExitIP = ip
            settings.expectedExitCountry = probe.country ?? ""
            ConfigStore.save(settings)
            return CLIExecutionResult(exitCode: 0, output: "已锁定基准出口: \(ip) (\(probe.country ?? "?"))")

        case "proxy":
            if rest.contains("--auto") {
                settings.autoDetectProxy = true
                ConfigStore.save(settings)
                return CLIExecutionResult(exitCode: 0, output: "已启用自动识别系统/本地代理端口")
            }
            guard let host = value(after: "--host", in: rest),
                  let portStr = value(after: "--port", in: rest),
                  let port = Int(portStr) else {
                return CLIExecutionResult(exitCode: 1, output: "用法: ai-netguard fix proxy --auto 或 --host 127.0.0.1 --port 7890")
            }
            settings.autoDetectProxy = false
            settings.proxyHost = host
            settings.proxyPort = port
            ConfigStore.save(settings)
            return CLIExecutionResult(exitCode: 0, output: "已固定代理为 \(host):\(port)")

        case "geo":
            guard let appId = value(after: "--app", in: rest),
                  let idx = settings.monitoredApps.firstIndex(where: { $0.id.lowercased() == appId.lowercased() || $0.name.lowercased() == appId.lowercased() }) else {
                let ids = settings.monitoredApps.map(\.id).joined(separator: ", ")
                return CLIExecutionResult(exitCode: 1, output: "未找到应用。可选 --app: \(ids)")
            }
            if let countries = value(after: "--countries", in: rest) {
                settings.monitoredApps[idx].expectedCountries = countries.uppercased()
            }
            if let prefix = value(after: "--ip-prefix", in: rest) {
                settings.monitoredApps[idx].expectedIPPrefix = prefix
            }
            ConfigStore.save(settings)
            let app = settings.monitoredApps[idx]
            return CLIExecutionResult(exitCode: 0, output: "已更新 \(app.name) 地理围栏: countries='\(app.expectedCountries)', ipPrefix='\(app.expectedIPPrefix)'")

        case "ip-lock":
            guard let appId = value(after: "--app", in: rest),
                  let idx = settings.monitoredApps.firstIndex(where: { $0.id.lowercased() == appId.lowercased() || $0.name.lowercased() == appId.lowercased() }) else {
                let ids = settings.monitoredApps.map(\.id).joined(separator: ", ")
                return CLIExecutionResult(exitCode: 1, output: "未找到应用。可选 --app: \(ids)")
            }
            let enabled = !rest.contains("--off")
            settings.monitoredApps[idx].freezeOnExitIPChange = enabled
            if enabled {
                settings.monitoredApps[idx].protectWithKillSwitch = true
                settings.killSwitchOnExitIPDrift = true
            }
            ConfigStore.save(settings)
            let app = settings.monitoredApps[idx]
            return CLIExecutionResult(exitCode: 0, output: "已\(enabled ? "开启" : "关闭") \(app.name) 出口 IP 变动断网锁")

        case "all":
            var logs: [String] = []
            if !settings.killSwitchEnabled {
                settings.killSwitchEnabled = true
                settings.killSwitchAction = .freezeSIGSTOP
                logs.append("• 已开启断网保护 (冻结防漏 SIGSTOP)")
            }
            if !health.claudeSettingsBound {
                switch ConfigStore.toggleClaudeCLIProxyLock(enable: true, host: health.detectedProxyHost, port: health.detectedProxyPort) {
                case .success(let msg): logs.append("• \(msg)")
                case .failure(let err): logs.append("• CLI 绑定失败: \(err.localizedDescription)")
                }
            }
            if health.proxyPortOpen && settings.expectedExitIP.isEmpty {
                let probe = SystemCollectors.probeExitIP(
                    targetName: "Claude",
                    url: "https://claude.ai/cdn-cgi/trace",
                    proxyHost: health.detectedProxyHost,
                    proxyPort: health.detectedProxyPort,
                    expectedIP: nil,
                    expectedCountry: nil
                )
                if let ip = probe.ip, !ip.isEmpty {
                    settings.expectedExitIP = ip
                    settings.expectedExitCountry = probe.country ?? ""
                    logs.append("• 已锁定基准出口 IP: \(ip) (\(probe.country ?? "?"))")
                }
            }
            ConfigStore.save(settings)
            let refreshed = collectAuditPayload(probeExit: health.proxyPortOpen).report
            logs.append("• 当前体检总分: \(refreshed.score)/100")
            return CLIExecutionResult(exitCode: 0, output: logs.joined(separator: "\n"))

        default:
            return CLIExecutionResult(exitCode: 1, output: "未知 fix 目标: \(target)")
        }
    }

    static func runRulesCommand(args: [String]) -> CLIExecutionResult {
        let formatStr = (value(after: "--format", in: args) ?? "shadowrocket").lowercased()
        let format: RuleClientFormat
        switch formatStr {
        case "shadowrocket", "sr": format = .shadowrocket
        case "clash", "mihomo": format = .clash
        case "surge": format = .surge
        case "quantumultx", "quanx", "qx": format = .quantumultX
        default:
            return CLIExecutionResult(exitCode: 1, output: "未知格式: \(formatStr)（支持 shadowrocket | clash | surge | quantumultx）")
        }

        let policy = value(after: "--policy", in: args) ?? "PROXY"
        let servicesRaw = value(after: "--services", in: args) ?? "claude,openai,cursor"
        var services = Set<RuleServiceGroup>()
        for token in servicesRaw.split(separator: ",") {
            switch token.trimmingCharacters(in: .whitespaces).lowercased() {
            case "claude", "anthropic": services.insert(.claude)
            case "openai", "chatgpt": services.insert(.openai)
            case "cursor": services.insert(.cursor)
            case "grok", "xai": services.insert(.grok)
            case "gemini", "antigravity": services.insert(.gemini)
            default: break
            }
        }
        if services.isEmpty { services = [.claude, .openai, .cursor] }

        let generated = RuleGenerator.generate(format: format, services: services, policyName: policy)
        if let outPath = value(after: "--out", in: args) {
            let expanded = (outPath as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded)
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try generated.write(to: url, atomically: true, encoding: .utf8)
                return CLIExecutionResult(exitCode: 0, output: "已生成 \(format.rawValue) 规则至 \(url.path)（\(generated.count) 字符）")
            } catch {
                return CLIExecutionResult(exitCode: 1, output: "写入失败: \(error.localizedDescription)")
            }
        }
        return CLIExecutionResult(exitCode: 0, output: generated)
    }

    static func dryRunOutput(asJSON: Bool) -> CLIExecutionResult {
        let settings = ConfigStore.load()
        let health = SystemCollectors.collectTunnelHealth(settings: settings)
        let report = HealthAuditEngine.runKillSwitchDryRun(settings: settings, tunnelHealth: health)
        if asJSON {
            let obj: [String: Any] = [
                "overallPassed": report.overallPassed,
                "steps": report.steps.map {
                    ["id": $0.id, "title": $0.title, "detail": $0.detail, "passed": $0.passed] as [String: Any]
                }
            ]
            return CLIExecutionResult(exitCode: report.overallPassed ? 0 : 1, output: prettyJSON(obj))
        }
        var lines: [String] = ["Kill Switch 沙盒演练结果: \(report.overallPassed ? "通过" : "异常")"]
        for step in report.steps {
            lines.append("[\(step.passed ? "PASS" : "FAIL")] \(step.title) - \(step.detail)")
        }
        return CLIExecutionResult(exitCode: report.overallPassed ? 0 : 1, output: lines.joined(separator: "\n"))
    }

    private static func value(after flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    static func prettyJSON(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    private static func helpText() -> String {
        """
        AI NetGuard CLI & MCP Server (\(version))

        用法:
          ai-netguard install-cli [--dir ~/.local/bin]        创建命令行软链到 PATH
          ai-netguard status [--json] [--no-probe]           查看代理、隧道、AI 进程连接状态
          ai-netguard audit [--json] [--no-probe]            运行 6 项安全体检与获取修复指引
          ai-netguard fix kill-switch --on|--off [--action freeze|terminate|alert] [--ip-drift-on|--ip-drift-off]
          ai-netguard fix ip-lock --app ID --on|--off         按应用开启/关闭出口 IP 变动自动断网锁
          ai-netguard fix claude-cli [--host IP] [--port PORT] [--unbind]
          ai-netguard fix lock-exit                          锁定当前出口 IP/国家为基准
          ai-netguard fix proxy --auto | --host IP --port PORT
          ai-netguard fix geo --app ID [--countries JP] [--ip-prefix PREFIX]
          ai-netguard fix all                                一键应用安全推荐修复项
          ai-netguard rules [--format shadowrocket|clash|surge|quantumultx] [--policy PROXY] [--services claude,openai,cursor] [--out FILE]
          ai-netguard dry-run [--json]                       运行无破坏断网保护沙盒演练
          ai-netguard mcp-config [--client claude|generic]   输出 MCP Server 接入命令或 JSON
          ai-netguard mcp                                    启动 stdio MCP Server (JSON-RPC 2.0)
        """
    }
}
